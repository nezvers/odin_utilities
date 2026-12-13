package mux

import "core:strconv"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// The styles of tmux (`fg=red,bg=#303030,bold`), as options (`status-style`) and inside of formats (`#[fg=yellow]`), after `style_parse` and
// `colour_fromstring` of tmux 3.6. Read and ignored: `align=`, `range=`, `list=`, `fill=` and the like. Not here: the names of X11's and themes' colours.

// A colour by its name (any case): `default`/`terminal` is the terminal's own.
ColorFromName :: proc(name: string) -> (color: tui.Color, ok: bool) {
    @(static, rodata) NAMES := [8]string{"black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"}
    lower: string = strings.to_lower(name, context.temp_allocator)
    switch {
    case lower == "default" || lower == "terminal":
        return tui.COLOR_DEFAULT, true
    case len(lower) == 7 && lower[0] == '#':
        value, valid := strconv.parse_u64_of_base(lower[1:], 16)
        return tui.TuiColorRgb(u8(value >> 16), u8(value >> 8), u8(value)), valid
    case strings.has_prefix(lower, "colour") || strings.has_prefix(lower, "color"):
        number, valid := strconv.parse_uint(lower[6 if lower[4] == 'u' else 5:], 10)
        return tui.TuiColorIndexed(u8(number)), valid && number < 256
    }
    bright: bool = strings.has_prefix(lower, "bright")
    word: string = lower[6:] if bright else lower
    for known, i in NAMES {
        if word == known {
            return tui.TuiColorIndexed(u8(i + 8 if bright else i)), true
        }
    }
    number, valid := strconv.parse_uint(lower, 10)
    switch {
    case valid && number < 8:
        return tui.TuiColorIndexed(u8(number)), true
    case valid && number >= 90 && number <= 97:
        return tui.TuiColorIndexed(u8(number - 90 + 8)), true
    }
    return {}, false
}

@(private = "file")
AttrFromName :: proc(name: string) -> (attrs: tui.Attrs, ok: bool) {
    switch name {
    case "bright", "bold":
        return {.BOLD}, true
    case "dim":
        return {.DIM}, true
    case "italics":
        return {.ITALIC}, true
    case "underscore", "double-underscore", "curly-underscore", "dotted-underscore", "dashed-underscore":
        return {.UNDERLINE}, true
    case "blink":
        return {.BLINK}, true
    case "reverse":
        return {.REVERSE}, true
    case "strikethrough":
        return {.STRIKE}, true
    case "hidden", "overline", "acs":
        return {}, true                                  // known, not drawn
    }
    return {}, false
}

// Adds the words of `text` onto `style`; `default` goes back to `base`. False (and `style` as it was) when a word is none.
StyleApply :: proc(style: ^tui.Style, base: tui.Style, text: string) -> bool {
    result: tui.Style = style^
    rest: string = strings.to_lower(text, context.temp_allocator)
    for part in strings.fields_iterator(&rest) {
        list: string = part
        for word in strings.split_iterator(&list, ",") {
            switch {
            case word == "":
            case word == "default":
                result = base
            case word == "none":
                result.attrs = {}
            case word == "noattr" || word == "nolink" || word == "ignore" || word == "noignore" || word == "nolist" || word == "norange" || word == "noalign" || word == "nl":
            case word == "push-default" || word == "pop-default" || word == "set-default":
            case strings.has_prefix(word, "align=") || strings.has_prefix(word, "range=") || strings.has_prefix(word, "list="):
            case strings.has_prefix(word, "fill=") || strings.has_prefix(word, "dim=") || strings.has_prefix(word, "us="):
            case strings.has_prefix(word, "width=") || strings.has_prefix(word, "pad=") || strings.has_prefix(word, "link="):
            case strings.has_prefix(word, "fg=") || strings.has_prefix(word, "bg="):
                color, ok := ColorFromName(word[3:])
                if !ok {
                    return false
                }
                if word[0] == 'f' {
                    result.fg = base.fg if word[3:] == "default" else color
                } else {
                    result.bg = base.bg if word[3:] == "default" else color
                }
            case strings.has_prefix(word, "no"):
                attrs, ok := AttrFromName(word[2:])
                if !ok {
                    return false
                }
                result.attrs -= attrs
            case:
                attrs, ok := AttrFromName(word)
                if !ok {
                    return false
                }
                result.attrs += attrs
            }
        }
    }
    style^ = result
    return true
}

// Text of one style.
Align :: enum u8 {
    LEFT,
    CENTRE,
    RIGHT,
}

RangeKind :: enum u8 {
    NONE,
    WINDOW,                                              // `range=window|2`: the window's number
    PANE,                                                // `range=pane|%3`
    SESSION,                                             // `range=session|$1`
}

// What a click on a part of a status line is for (`#[range=...]` up to `#[norange]`).
StatusRange :: struct {
    kind: RangeKind,
    id: int,
}

Segment :: struct {
    text: string,
    style: tui.Style,
    align: Align,                                        // of the last `#[align=...]` before it (a status line of a format)
    range: StatusRange,
}

// An expanded format with `#[...]` as runs of one style. `##[` is a `#[` to be read as text. Temp memory.
StyleSegments :: proc(text: string, base: tui.Style) -> []Segment {
    list: [dynamic]Segment = make([dynamic]Segment, context.temp_allocator)
    run: strings.Builder = strings.builder_make(context.temp_allocator)
    style: tui.Style = base
    align: Align
    range: StatusRange
    flush :: proc(list: ^[dynamic]Segment, run: ^strings.Builder, style: tui.Style, align: Align, range: StatusRange) {
        if strings.builder_len(run^) > 0 {
            append(list, Segment{strings.clone(strings.to_string(run^), context.temp_allocator), style, align, range})
            strings.builder_reset(run)
        }
    }
    for i := 0; i < len(text); {
        hashes: int
        for i + hashes < len(text) && text[i + hashes] == '#' {
            hashes += 1
        }
        if hashes == 0 || i + hashes >= len(text) || text[i + hashes] != '[' {
            // (`##` without a `[` was made one `#` by the expansion already)
            strings.write_string(&run, text[i:i + max(hashes, 1)])
            i += max(hashes, 1)
            continue
        }
        for _ in 0 ..< hashes / 2 {
            strings.write_byte(&run, '#')
        }
        i += hashes
        if hashes % 2 == 0 {
            continue                                     // the `[` is text
        }
        end: int = strings.index_byte(text[i:], ']')
        if end < 0 {
            break
        }
        flush(&list, &run, style, align, range)
        StyleApply(&style, base, text[i + 1:i + end])
        words: string = text[i + 1:i + end]
        for field in strings.fields_iterator(&words) {
            word: string = strings.trim(field, ",")
            switch word {
            case "align=left", "noalign":
                align = .LEFT
            case "align=centre", "align=absolute-centre":
                align = .CENTRE
            case "align=right":
                align = .RIGHT
            case "norange":
                range = {}
            case:
                if read, ok := RangeRead(word); ok {
                    range = read
                }
            }
        }
        i += end + 1
    }
    flush(&list, &run, style, align, range)
    return list[:]
}

// `range=window|2`, `range=pane|%3`, `range=session|$1`; other ranges of tmux are not clickable here.
@(private)
RangeRead :: proc(word: string) -> (range: StatusRange, ok: bool) {
    rest: string = word
    if !strings.has_prefix(rest, "range=") {
        return {}, false
    }
    rest = rest[len("range="):]
    cut: int = strings.index_byte(rest, '|')
    if cut < 0 {
        return {}, false
    }
    number: string = strings.trim_left(rest[cut + 1:], "%$@")
    switch rest[:cut] {
    case "window":
        range.kind = .WINDOW
    case "pane":
        range.kind = .PANE
    case "session":
        range.kind = .SESSION
    case:
        return {}, false
    }
    range.id, ok = strconv.parse_int(number)
    return range, ok
}

SegmentsWidth :: proc(segments: []Segment) -> (width: int) {
    for segment in segments {
        width += tui.TuiTextWidth(segment.text)
    }
    return
}

@(test)
StyleTest :: proc(t: ^testing.T) {
    Reads :: proc(t: ^testing.T, name: string, wanted: tui.Color, location := #caller_location) {
        color, ok := ColorFromName(name)
        testing.expect(t, ok, name, loc = location)
        testing.expect_value(t, color, wanted, loc = location)
    }
    Reads(t, "Red", tui.COLOR_RED)
    Reads(t, "brightblack", tui.COLOR_GRAY)
    Reads(t, "colour208", tui.TuiColorIndexed(208))
    Reads(t, "color3", tui.COLOR_YELLOW)
    Reads(t, "#FF8000", tui.TuiColorRgb(255, 128, 0))
    Reads(t, "default", tui.COLOR_DEFAULT)
    Reads(t, "97", tui.COLOR_BRIGHT_WHITE)
    for name in ([]string{"", "pink", "colour256", "#12345", "#zzzzzz", "bright"}) {
        _, ok := ColorFromName(name)
        testing.expect(t, !ok, name)
    }

    base: tui.Style = {fg = tui.COLOR_BLACK, bg = tui.COLOR_GREEN}
    style: tui.Style = base
    testing.expect(t, StyleApply(&style, base, "fg=white, bg=#000000,bold,underscore align=left"))
    testing.expect_value(t, style, tui.Style{fg = tui.COLOR_WHITE, bg = tui.TuiColorRgb(0, 0, 0), attrs = {.BOLD, .UNDERLINE}})
    testing.expect(t, StyleApply(&style, base, "nobold,bg=default"))
    testing.expect_value(t, style, tui.Style{fg = tui.COLOR_WHITE, bg = tui.COLOR_GREEN, attrs = {.UNDERLINE}})
    testing.expect(t, !StyleApply(&style, base, "fg=red,sparkly"))
    testing.expect_value(t, style.fg, tui.COLOR_WHITE)
    testing.expect(t, StyleApply(&style, base, "default"))
    testing.expect_value(t, style, base)

    segments: []Segment = StyleSegments("a#[fg=red]b #[bold]c#[default]d ##[e] ###[reverse]f #g", base)
    texts: strings.Builder = strings.builder_make(context.temp_allocator)
    for segment in segments {
        strings.write_string(&texts, segment.text)
        strings.write_byte(&texts, '|')
    }
    testing.expect_value(t, strings.to_string(texts), "a|b |c|d #[e] #|f #g|")
    testing.expect_value(t, segments[2].style, tui.Style{fg = tui.COLOR_RED, bg = tui.COLOR_GREEN, attrs = {.BOLD}})
    testing.expect_value(t, segments[3].style, base)
    testing.expect_value(t, segments[4].style.attrs, tui.Attrs{.REVERSE})
}
