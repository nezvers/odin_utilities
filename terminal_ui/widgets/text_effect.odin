package widgets

import "core:math"
import "core:testing"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"
import tui ".."

// Twelve ways to show one line of text arriving, from cli-kit (see progress_art.odin). Each draws the line as it is `elapsed` into the effect and
// the plain text once it has finished (`TextEffectSeconds`). Every effect uses whole characters in whole cells.
TextEffectKind :: enum u8 {
    TYPEWRITER,                                          // typed with a cursor
    FLIP,                                                // a split flap board: each letter flips through the alphabet onto its own
    DECODE,                                              // noise turns into the text, left to right
    SLIDE,                                               // slides in from the right
    UNFOLD,                                              // opens from the middle between brackets
    SQUEEZE,                                             // spread out, then pulled together
    WAVE,                                                // a capital wave runs across
    FADE,                                                // fades in from gray, left to right
    HIGHLIGHT,                                           // selected, then let go
    SHUFFLE,                                             // the letters, mixed up, find their places
    GLITCH,                                              // red and cyan noise that settles
    RAIN,                                                // drops fall into letters
}

TEXT_EFFECT_CLUSTERS_MAX :: 256

TextEffectOptions :: struct {
    style: tui.Style,                                    // patched over theme.text
    tick: Maybe(int),                                    // the noise and the cursor blink on a tick of 30 a second; nil: from `elapsed`
}

@(private = "file")
TEXT_EFFECT_NOISE := [12]rune{'#', '%', '&', '$', '?', '!', '/', '<', '>', '*', '+', '='}

@(private = "file")
TEXT_EFFECT_DROPS := [4]rune{'\'', '·', '.', '_'}

// One place of the line: a cluster of the text (`cluster` >= 0) or a character of the effect.
@(private = "file")
EffectSlot :: struct {
    cluster: i32,
    character: rune,
    tone: ArtTone,
    level: u8,
    set: bool,
}

@(private = "file")
EffectText :: struct {
    starts: [TEXT_EFFECT_CLUSTERS_MAX + 1]int,           // byte offsets of the clusters, the last is the end
    cells: [TEXT_EFFECT_CLUSTERS_MAX]int,
    count: int,
}

// How long the effect takes for `text`, in seconds.
TextEffectSeconds :: proc(kind: TextEffectKind, text: string) -> f64 {
    l: f64 = f64(min(TextEffectClusterCount(text), TEXT_EFFECT_CLUSTERS_MAX))
    switch kind {
    case .TYPEWRITER: return l * 0.125
    case .FLIP:       return 0.5 + l * 0.08
    case .DECODE:     return 0.3 + l * 0.1
    case .SLIDE:      return 0.9
    case .UNFOLD:     return 0.9
    case .SQUEEZE:    return 1.1
    case .WAVE:       return 1.5
    case .FADE:       return 0.6 + l * 0.07
    case .HIGHLIGHT:  return 1.25
    case .SHUFFLE:    return 0.25 + l * 0.08
    case .GLITCH:     return 1.3
    case .RAIN:       return 1.25
    }
    return 0
}

// The line with the effect on the first row of `area` (cut to it). Returns true once the effect has finished and the plain text shows.
// Text longer than TEXT_EFFECT_CLUSTERS_MAX characters is cut there.
//
//   TextEffect(ui, area, .DECODE, "shipping it", time.tick_since(start))
TextEffect :: proc(ui: ^Ui, area: tui.Rect, kind: TextEffectKind, text: string, elapsed: time.Duration, options: TextEffectOptions = {}) -> (finished: bool) {
    seconds: f64 = max(time.duration_seconds(elapsed), 0)
    finished = seconds >= TextEffectSeconds(kind, text)
    if area.width <= 0 || area.height <= 0 {
        return
    }
    UiAccess(ui, {role = .TEXT, name = text, text = text, rect = area})
    base: tui.Style = StylePatch(ui.theme.text, options.style)
    tui.TuiClip(ui.t, {area.x, area.y, area.width, 1})
    defer tui.TuiClipEnd(ui.t)
    clusters: EffectText
    TextEffectSplit(&clusters, text)
    if finished {
        tui.TuiText(ui.t, area.x, area.y, text[:clusters.starts[clusters.count]], base)
        return
    }
    ui.animating = true
    slots: [2 * TEXT_EFFECT_CLUSTERS_MAX + 16]EffectSlot
    count: int = TextEffectSlots(slots[:], &clusters, text, kind, seconds, options.tick.? or_else ArtTick(seconds))
    column: int = area.x
    for index in 0 ..< count {
        slot: EffectSlot = slots[index]
        if column >= area.x + area.width {
            break
        }
        style: tui.Style = ArtStyle(base, slot.tone, slot.level)
        switch {
        case !slot.set:
            tui.TuiPut(ui.t, column, area.y, ' ', base)
            column += 1
        case slot.cluster >= 0:
            tui.TuiPutCluster(ui.t, column, area.y, text[clusters.starts[slot.cluster]:clusters.starts[slot.cluster + 1]], style)
            column += max(clusters.cells[slot.cluster], 1)
        case:
            // the characters of the effects are all one cell: noise, drops, the cursor, brackets, letters
            tui.TuiPut(ui.t, column, area.y, slot.character, style)
            column += 1
        }
    }
    return
}

@(private = "file")
TextEffectClusterCount :: proc(text: string) -> int {
    count: int = 0
    rest: string = text
    for len(rest) > 0 {
        bytes, _ := TextCluster(rest)
        rest = rest[max(bytes, 1):]
        count += 1
    }
    return count
}

@(private = "file")
TextEffectSplit :: proc(clusters: ^EffectText, text: string) {
    offset: int = 0
    for offset < len(text) && clusters.count < TEXT_EFFECT_CLUSTERS_MAX {
        bytes, cells := TextCluster(text[offset:])
        clusters.starts[clusters.count] = offset
        clusters.cells[clusters.count] = cells
        clusters.count += 1
        offset += max(bytes, 1)
    }
    clusters.starts[clusters.count] = offset
}

// The single code point of a cluster, or 0 when it has several (an accent, a flag): those are never flipped or capitalized.
@(private = "file")
TextEffectRune :: proc(clusters: ^EffectText, text: string, index: int) -> rune {
    piece: string = text[clusters.starts[index]:clusters.starts[index + 1]]
    character, size := utf8.decode_rune_in_string(piece)
    return character if size == len(piece) else 0
}

// A letter or digit `left` steps before it lands, on a split flap board.
@(private = "file")
TextEffectFlap :: proc(character: rune, left: int) -> rune {
    switch character {
    case 'a' ..= 'z': return 'a' + rune(((int(character - 'a') - left) % 26 + 26) % 26)
    case 'A' ..= 'Z': return 'A' + rune(((int(character - 'A') - left) % 26 + 26) % 26)
    case '0' ..= '9': return '0' + rune(((int(character - '0') - left) % 10 + 10) % 10)
    }
    return character
}

// A gray of the 256 colors for a brightness 0..1 of the effect (1 is the plain text).
@(private = "file")
TextEffectGray :: proc(level: f64) -> (ArtTone, u8) {
    if level >= 1 {
        return .BRIGHT, 0
    }
    return .GRAY, u8(ArtRound(level * 21))
}

@(private = "file")
TextEffectSlots :: proc(slots: []EffectSlot, clusters: ^EffectText, text: string, kind: TextEffectKind, s: f64, f: int) -> int {
    count: int = 0
    l: int = clusters.count
    Put :: proc(slots: []EffectSlot, count: ^int, at: int, slot: EffectSlot) {
        if at >= 0 && at < len(slots) {
            slots[at] = slot
            slots[at].set = true
            count^ = max(count^, at + 1)
        }
    }
    Text :: proc(index: int, tone: ArtTone = .BRIGHT, level: u8 = 0) -> EffectSlot {
        return {cluster = i32(index), tone = tone, level = level}
    }
    Char :: proc(character: rune, tone: ArtTone = .BRIGHT, level: u8 = 0) -> EffectSlot {
        return {cluster = -1, character = character, tone = tone, level = level}
    }
    Gray :: proc(character: rune, level: f64) -> EffectSlot {
        tone, shade := TextEffectGray(level)
        return Char(character, tone, shade)
    }
    GrayText :: proc(index: int, level: f64) -> EffectSlot {
        tone, shade := TextEffectGray(level)
        return Text(index, tone, shade)
    }
    space :: proc(clusters: ^EffectText, text: string, index: int) -> bool {
        return text[clusters.starts[index]:clusters.starts[index + 1]] == " "
    }

    switch kind {
    case .TYPEWRITER:
        n: int = min(l, ArtFloor(s / (f64(l) * 0.125) * f64(l + 1)))
        for index in 0 ..< n {
            Put(slots, &count, index, Text(index))
        }
        if n < l || (f >> 4) % 2 == 0 {
            Put(slots, &count, n, Char('█'))
        }
    case .FLIP:
        for index in 0 ..< l {
            if space(clusters, text, index) {
                continue
            }
            left: int = int(math.ceil((0.5 + f64(index) * 0.08 - s) * 15))
            character: rune = TextEffectRune(clusters, text, index)
            if left <= 0 || character == 0 {
                Put(slots, &count, index, Text(index))
            } else {
                Put(slots, &count, index, Gray(TextEffectFlap(character, left), 0.6))
            }
        }
    case .DECODE:
        for index in 0 ..< l {
            if s > 0.25 + f64(index) * 0.1 {
                Put(slots, &count, index, Text(index))
            } else if !space(clusters, text, index) {
                Put(slots, &count, index, Gray(TEXT_EFFECT_NOISE[ArtFloor(ArtHash(f64(index), f64(f >> 1)) * 12)], 0.5))
            }
        }
    case .SLIDE:
        u: f64 = 1 - ArtClamp(s / 0.9)
        x: int = ArtRound(14 * u * u * u)
        for index in 0 ..< l {
            Put(slots, &count, x + index, Text(index))
        }
        for index in 0 ..< x {
            Put(slots, &count, index, Gray('·', 0.3))
        }
    case .UNFOLD:
        half: f64 = f64(l) / 2
        n: int = min(int(math.ceil(half)), int(math.ceil(ArtClamp(s / 0.9) * half)))
        middle: int = ArtFloor(half)
        a: int = max(0, middle - n)
        b: int = min(l, middle + n)
        for index in a ..< b {
            Put(slots, &count, index, Text(index))
        }
        if a >= 1 {
            Put(slots, &count, a - 1, Gray('[', 0.55))
        }
        if b < l {
            Put(slots, &count, b, Gray(']', 0.55))
        }
    case .SQUEEZE:
        gap: f64 = 1 - ArtEase(s / 1.1)
        for index in 0 ..< l {
            Put(slots, &count, index + ArtRound(f64(index) * gap), Text(index))
        }
    case .WAVE:
        x: f64 = -2 + math.mod(s, 1.5) * f64(l + 1)
        for index in 0 ..< l {
            if abs(f64(index) - x) < 1.6 {
                character: rune = TextEffectRune(clusters, text, index)
                upper: rune = unicode.to_upper(character) if character != 0 else 0
                if upper != 0 && upper != character {
                    Put(slots, &count, index, Char(upper))
                } else {
                    Put(slots, &count, index, Text(index))
                }
            } else {
                Put(slots, &count, index, GrayText(index, 0.72))
            }
        }
    case .FADE:
        for index in 0 ..< l {
            v: f64 = ArtClamp((s - f64(index) * 0.07) / 0.6)
            if v > 0.04 {
                Put(slots, &count, index, GrayText(index, math.ceil(v * 5) / 5))
            }
        }
    case .HIGHLIGHT:
        n: int = ArtFloor(ArtClamp(s / 0.5) * f64(l))
        a: int = ArtFloor(ArtClamp((s - 0.75) / 0.5) * f64(l))
        for index in 0 ..< a {
            Put(slots, &count, index, Text(index))
        }
        for index in a ..< n {
            Put(slots, &count, index, Text(index, .INVERSE))
        }
    case .SHUFFLE:
        // where each place's letter comes from: a mixed up order that is the same every time (rank by hash, ties by place)
        from: [TEXT_EFFECT_CLUSTERS_MAX]int
        for index in 0 ..< l {
            rank: int = 0
            mine: f64 = ArtHash(f64(index), 7)
            for other in 0 ..< l {
                theirs: f64 = ArtHash(f64(other), 7)
                if theirs < mine || (theirs == mine && other < index) {
                    rank += 1
                }
            }
            from[rank] = index
        }
        n: int = min(l, max(0, ArtFloor((s - 0.2) / 0.08)))
        for k in 0 ..< n {
            for j in 0 ..< l {
                if from[j] == k {
                    from[j] = from[k]
                    break
                }
            }
            from[k] = k
        }
        for index in 0 ..< l {
            if !space(clusters, text, from[index]) {
                Put(slots, &count, index, Text(from[index]) if index < n else GrayText(from[index], 0.6))
            }
        }
    case .GLITCH:
        for index in 0 ..< l {
            h: f64 = ArtHash(f64(index), f64(f >> 1))
            if s < 1.3 && !space(clusters, text, index) && h > 0.72 {
                Put(slots, &count, index, Char(TEXT_EFFECT_NOISE[ArtFloor(ArtHash(f64(index + 40), f64(f >> 1)) * 12)], .ALERT if h > 0.86 else .TEAL))
            } else {
                Put(slots, &count, index, Text(index))
            }
        }
    case .RAIN:
        for index in 0 ..< l {
            if space(clusters, text, index) {
                continue
            }
            k: int = ArtFloor((s - ArtHash(f64(index), 5) * 0.8) / 0.1)
            if k >= 4 {
                Put(slots, &count, index, Text(index))
            } else if k >= 0 {
                Put(slots, &count, index, Gray(TEXT_EFFECT_DROPS[k], 0.7))
            }
        }
    }
    return count
}

@(test)
TextEffectTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 4)
    defer UiRigDestroy(rig)
    Seconds :: proc(s: f64) -> time.Duration {
        return time.Duration(s * f64(time.Second))
    }

    // finished: every effect leaves the plain text, in the plain style
    for kind in TextEffectKind {
        UiRigBegin(rig)
        done: bool = TextEffect(&rig.ui, {0, 0, 40, 1}, kind, "hello, world", Seconds(TextEffectSeconds(kind, "hello, world") + 0.001))
        UiRigEnd(rig)
        testing.expectf(t, done, "%v is not done at its length", kind)
        testing.expect_value(t, UiRigRow(rig, 0), "hello, world")
        testing.expect_value(t, UiRigCell(rig, 0, 0).style, rig.ui.theme.text)
    }

    // the typewriter types characters at the speed of the length, the cursor after them
    UiRigBegin(rig)
    done: bool = TextEffect(&rig.ui, {0, 0, 40, 1}, .TYPEWRITER, "hello", Seconds(0.25), {tick = 0})
    UiRigEnd(rig)
    testing.expect(t, !done && rig.ui.animating)
    testing.expect_value(t, UiRigRow(rig, 0), "he█")

    // decode: noise where the text has not arrived, in gray; spaces stay spaces
    UiRigBegin(rig)
    TextEffect(&rig.ui, {0, 0, 40, 1}, .DECODE, "ab cd", Seconds(0.3), {tick = 0})
    UiRigEnd(rig)
    row: string = UiRigRow(rig, 0)
    testing.expect_value(t, row[:1], "a")
    testing.expect_value(t, UiRigCell(rig, 2, 0).character, ' ')
    testing.expect(t, UiRigCell(rig, 3, 0).character != 'c')
    testing.expect_value(t, UiRigCell(rig, 3, 0).style.fg, tui.TuiColorIndexed(232 + 11))

    // flip lands letters by the alphabet; highlight is the inverse; the slide starts far to the right
    UiRigBegin(rig)
    TextEffect(&rig.ui, {0, 0, 40, 1}, .FLIP, "b", Seconds(0.45), {tick = 0})
    TextEffect(&rig.ui, {0, 1, 40, 1}, .HIGHLIGHT, "abcd", Seconds(0.5), {tick = 0})
    TextEffect(&rig.ui, {0, 2, 40, 1}, .SLIDE, "ab", 0, {tick = 0})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "a")
    testing.expect(t, .REVERSE in UiRigCell(rig, 0, 1).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 2), "··············ab")

    // wide characters and accents are one character each and keep their cells; the area cuts the line
    UiRigBegin(rig)
    TextEffect(&rig.ui, {0, 0, 40, 1}, .WAVE, "世界 e\u0301", Seconds(0.1), {tick = 0})
    TextEffect(&rig.ui, {0, 1, 3, 1}, .SQUEEZE, "abcdef", 0, {tick = 0})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0)[:6], "世界")
    testing.expect_value(t, UiRigRow(rig, 1), "a b")

    // shuffle ends with every letter in its place, partway the letters are a mix of the same letters
    UiRigBegin(rig)
    TextEffect(&rig.ui, {0, 0, 40, 1}, .SHUFFLE, "abcdef", Seconds(0.2), {tick = 0})
    UiRigEnd(rig)
    seen: [6]bool
    for column in 0 ..< 6 {
        character: rune = UiRigCell(rig, column, 0).character
        testing.expect(t, character >= 'a' && character <= 'f')
        seen[character - 'a'] = true
    }
    for found in seen {
        testing.expect(t, found)
    }
}
