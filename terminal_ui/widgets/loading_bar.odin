package widgets

import "core:math"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import tui ".."

// One line loading states of cli-kit (see progress_art.odin): 24 bars, 10 animals and 12 bars of tqdm's own `ascii` strings.
LoadingBarKind :: enum u8 {
    // the 24 loading states
    SMOOTH,                                              // eighths of a block, never jumps a whole character
    FADE,                                                // a soft front edge
    WATER,                                               // fills from the bottom and settles as it gets there
    BRICKS,                                              // bricks slide in from the right and stack up
    SNAKE,                                               // eats its way across and gets longer
    TRAIN,                                               // one more carriage every few percent
    DOMINO,                                              // each one knocks over the next
    ZIP,                                                 // teeth meet behind the slider
    MOW,                                                 // cuts the grass
    LIGHTS,                                              // a string of lights that twinkles once they are all on
    FUSE,                                                // burns down to the end
    ALMOST,                                              // types what every progress bar means
    PACMAN,                                              // eats the dots
    CLASSIC,                                             // [####------]
    PONG,                                                // the ball gets less and less room
    DECODE,                                              // noise turns into words
    FISH,                                                // swims across
    HEARTS,                                              // lives in a video game
    BARCODE,                                             // prints, then gets scanned
    BATTERY,                                             // the cell that is charging blinks
    DISCO,                                               // dances until it is done
    BOWLING,                                             // a strike every time
    POPCORN,                                             // kernels pop in no particular order
    VOLUME,                                              // louder and louder
    // the 10 animals
    BUNNY,                                               // hops along a row of carrots and eats every one
    WORM,                                                // an inchworm bunches up, then stretches
    FROG,                                                // hops from lily pad to lily pad
    LIZARD,                                              // its tongue reaches for a fly, it changes color on the way
    SPIDER,                                              // crawls across and spins the thread behind it
    DUCKS,                                               // five ducklings swim in behind their mother
    SNAIL,                                               // takes its time and leaves a trail
    BAT,                                                 // flaps across the night, the stars come out behind it
    MOUSE,                                               // follows the crumbs to the cheese and eats it
    CRAB,                                                // walks sideways and waves when it gets there
    // the 12 tqdm bars: `LOADING_BAR_TQDM` has the string for tqdm's `ascii`
    EIGHTHS,
    ARROW,
    PIES,
    SHADE,
    TILES,
    BUBBLES,
    BRAILLE,
    LINES,
    STARS,
    RISE,
    DOTS,
    STICKS,
}

// The first character is empty, the last full, the ones between are the steps of the leading edge (tqdm's rule).
@(rodata)
LOADING_BAR_TQDM := [LoadingBarKind]string {
    .SMOOTH ..= .CRAB = "",
    .EIGHTHS = " ▏▎▍▌▋▊▉█",
    .ARROW = " >=",
    .PIES = "○◔◑◕●",
    .SHADE = " ░▒▓█",
    .TILES = "▱▰",
    .BUBBLES = " .oO@",
    .BRAILLE = " ⠁⠃⠇⡇⣇⣧⣷⣿",
    .LINES = "-=≡",
    .STARS = "☆★",
    .RISE = " ▁▂▃▄▅▆▇█",
    .DOTS = "·•●",
    .STICKS = "_/|",
}

// Kinds that look the same whatever the time: they do not ask for frames.
LOADING_BAR_STILL :: bit_set[LoadingBarKind]{.SMOOTH, .FADE, .BRICKS, .DOMINO, .ZIP, .ALMOST, .CLASSIC, .HEARTS, .POPCORN, .VOLUME, .WORM, .FROG, .EIGHTHS, .ARROW, .PIES, .SHADE, .TILES, .BUBBLES, .BRAILLE, .LINES, .STARS, .RISE, .DOTS, .STICKS}

// The width the shapes were made for; 20 or more looks right, ALMOST and DECODE spell a sentence of 26.
LOADING_BAR_WIDTH :: 26

LoadingBarOptions :: struct {
    after: f64,                                          // 0..1 for the moment after it reached 100%: the fuse goes boom, the crab waves, the lights twinkle
    style: tui.Style,                                    // patched over theme.text: the bright parts (dim parts are this, dimmed)
    name: string,                                        // what it lists itself as; "" is "Loading"
}

@(private = "file")
LOADING_BAR_RAMP := [8]rune{'▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'}

@(private = "file")
LOADING_BAR_NOISE := [12]rune{'#', '%', '&', '$', '?', '!', '/', '<', '>', '*', '+', '='}

// A loading state on the first row of `area`, as wide as the area. `elapsed` drives the motion (the time since it started), `ratio` is 0..1.
//
//   LoadingBar(ui, area, .HEARTS, f64(done) / f64(total), time.tick_since(start))
LoadingBar :: proc(ui: ^Ui, area: tui.Rect, kind: LoadingBarKind, ratio: f64, elapsed: time.Duration, options: LoadingBarOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    p: f64 = ArtClamp(ratio)
    UiAccess(ui, {role = .GAUGE, name = options.name if options.name != "" else "Loading", value = f32(p), rect = area})
    row: ArtRow
    LoadingBarRow(&row, kind, p, area.width, ArtTick(time.duration_seconds(elapsed)), options.after)
    ArtDraw(ui.t, area.x, area.y, &row, area.width, StylePatch(ui.theme.text, options.style))
    if kind not_in LOADING_BAR_STILL || (options.after > 0 && options.after < 1) {
        ui.animating = true
    }
}

// The cells of a loading state without drawing them: `p` 0..1, `width` cells, `tick` 30 a second, `after` 0..1 once done.
LoadingBarRow :: proc(row: ^ArtRow, kind: LoadingBarKind, ratio: f64, width: int, tick: int, after: f64 = 0) {
    row.count = 0
    p: f64 = ArtClamp(ratio)
    w: int = min(width, ART_ROW_MAX)
    f: int = max(tick, 0)
    h: f64 = ArtClamp(after)
    fw: f64 = f64(w)
    switch kind {
    case .SMOOTH:
        n: int = ArtRound(p * fw * 8)
        full: int = n >> 3
        part: int = n & 7
        ArtRepeat(row, '█', full, .BRIGHT)
        if part > 0 {
            ArtAdd(row, PARTIAL_BLOCK[part], .BRIGHT)
        }
        ArtRepeat(row, '·', w - full - (1 if part > 0 else 0), .DIM)
    case .FADE:
        x: f64 = p * (fw + 3)
        n: int = 0
        for index in 0 ..< w {
            d: f64 = x - f64(index)
            character: rune
            switch {
            case d >= 4 || p >= 1: character = '█'
            case d >= 3:           character = '▓'
            case d >= 2:           character = '▒'
            case d >= 1:           character = '░'
            }
            if character == 0 {
                break
            }
            ArtAdd(row, character, .BRIGHT)
            n += 1
        }
        ArtRepeat(row, '·', w - n, .DIM)
    case .WATER:
        a: f64 = 1.7 * min(1, p * 5) * min(1, (1 - p) * 4)
        for index in 0 ..< w {
            i: f64 = f64(index)
            v: f64 = p * 7 + 1 + a * math.sin(i * 0.62 - f64(f) * math.TAU / 40) + a * 0.5 * math.sin(i * 0.29 + f64(f) * math.TAU / 60)
            ArtAdd(row, LOADING_BAR_RAMP[clamp(ArtRound(v) - 1, 0, 7)], .BRIGHT)
        }
    case .BRICKS:
        n: int = w / 2
        q: f64 = p * f64(n)
        k: int = min(n, ArtFloor(q))
        r: f64 = q - f64(k)
        from: int = 2 * n - 2
        slide: f64 = min(1, r * 1.25)
        at: int = ArtRound(f64(from) + f64(2 * k - from) * slide * slide)
        ArtStrings(row, "█▌", k, .BRIGHT)
        if k < n {
            ArtRepeat(row, ' ', at - 2 * k, .BRIGHT)
            ArtString(row, "█▌", .BRIGHT)
        }
        row.count = min(row.count, w)
        ArtRepeat(row, ' ', w - row.count, .BRIGHT)
    case .SNAKE:
        x: int = min(w - 1, ArtFloor(p * fw))
        for index in 0 ..< x {
            ArtAdd(row, '~' if (index + f / 9) % 2 == 1 else '-', .BRIGHT)
        }
        ArtAdd(row, '@', .BRIGHT)
        for index in x + 1 ..< w {
            ArtAdd(row, '•' if index % 3 == 2 else ' ', .DIM)
        }
    case .TRAIN:
        x: int = ArtRound(p * fw)
        car: string = "[oo]-" if (f / 9) % 2 == 1 else "[••]-"
        // the train is 12 cars and an engine: its last x characters are in view
        train: [64]rune
        count: int = 0
        for _ in 0 ..< 12 {
            for character in car {
                train[count] = character
                count += 1
            }
        }
        for character in "[##>" {
            train[count] = character
            count += 1
        }
        for index in max(count - x, 0) ..< count {
            ArtAdd(row, train[index], .BRIGHT)
        }
        ArtRepeat(row, '─', w - x, .DIM)
    case .DOMINO:
        x: int = ArtFloor(p * (fw + 2))
        d: int = max(0, x - 2)
        l: int = min(w, x) - d
        ArtRepeat(row, '▁', d, .BRIGHT)
        ArtRepeat(row, '/', l, .BRIGHT)
        ArtRepeat(row, '|', w - d - max(l, 0), .DIM)
    case .ZIP:
        x: int = ArtFloor(p * fw)
        ArtRepeat(row, '╪', x, .BRIGHT)
        if x < w {
            ArtAdd(row, '◆', .BRIGHT)
        }
        ArtRepeat(row, ':', w - x - 1, .DIM)
    case .MOW:
        mower: string = "\\o=o"
        x: int = ArtFloor(p * fw)
        body: string = mower[max(0, 4 - x):]
        n: int = x - len(body)
        ArtRepeat(row, '.', n - 1, .BRIGHT)
        if n > 0 {
            ArtAdd(row, '\'' if p < 1 && (f >> 2) % 2 == 1 else '.', .BRIGHT)
        }
        ArtString(row, "...." if p >= 1 else body, .BRIGHT)
        ArtRepeat(row, '"', w - x, .DIM)
    case .LIGHTS:
        n: int = w / 2
        on: int = ArtFloor(p * f64(n) + 1e-9)
        for index in 0 ..< n {
            ArtAdd(row, '─', .DIM)
            twinkle: bool = h > 0 && (index + (f >> 2)) % 3 == 0
            if index < on {
                ArtAdd(row, '○' if twinkle else '●', .BRIGHT)
            } else {
                ArtAdd(row, '○', .DIM)
            }
        }
        if w % 2 == 1 {
            ArtAdd(row, ' ', .DIM)
        }
    case .FUSE:
        if p >= 1 {
            boom: string
            switch {
            case h < 0.18: boom = "*"
            case h < 0.34: boom = "* *"
            case h < 0.5:  boom = "*  ·  *"
            case:          boom = "*  · boom ·  *"
            }
            length: int = TextCells(boom)
            a: int = ArtFloor(f64(w - length) / 2)
            ArtRepeat(row, ' ', a, .BRIGHT)
            ArtString(row, boom, .BRIGHT)
            ArtRepeat(row, ' ', w - a - length, .BRIGHT)
        } else {
            x: int = ArtFloor(p * (fw - 1))
            ArtRepeat(row, ' ', x, .BRIGHT)
            sparks: [4]rune = {'*', '+', 'x', '+'}
            ArtAdd(row, sparks[(f >> 1) % 4], .BRIGHT)
            ArtRepeat(row, '─', w - x - 2, .DIM)
            ArtAdd(row, '●', .BRIGHT)
        }
    case .ALMOST:
        LoadingBarSentence(row, "i said i was almost there.", ArtRound(p * fw), w, '█', ' ')
    case .PACMAN:
        x: int = min(w - 1, ArtFloor(p * fw))
        if p >= 1 {
            ArtRepeat(row, '-', w - 1, .DIM)
            ArtAdd(row, 'C', .BRIGHT)
        } else {
            ArtRepeat(row, '-', x, .DIM)
            ArtAdd(row, 'C' if (f >> 2) % 2 == 1 else 'c', .BRIGHT)
            for index in x + 1 ..< w {
                ArtAdd(row, '•' if index % 3 == 1 else ' ', .BRIGHT)
            }
        }
    case .CLASSIC:
        x: int = ArtRound(p * (fw - 2))
        ArtAdd(row, '[', .BRIGHT)
        ArtRepeat(row, '#', x, .BRIGHT)
        ArtRepeat(row, '-', w - 2 - x, .DIM)
        ArtAdd(row, ']', .BRIGHT)
    case .PONG:
        x: int = ArtFloor(p * (fw - 1))
        room: int = w - 1 - x
        if room < 1 {
            ArtRepeat(row, '█', w - 1, .BRIGHT)
            ArtAdd(row, '|', .BRIGHT)
        } else {
            span: f64 = f64(max(1, room - 1))
            q: f64 = math.mod(f64(f) * 0.55, 2 * span)
            b: int = min(room - 1, ArtRound(q if q < span else 2 * span - q))
            ArtRepeat(row, '█', x, .BRIGHT)
            ArtRepeat(row, ' ', b, .BRIGHT)
            ArtAdd(row, 'o', .BRIGHT)
            ArtRepeat(row, ' ', room - 1 - b, .BRIGHT)
            ArtAdd(row, '|', .BRIGHT)
        }
    case .DECODE:
        message: string = "worth every second of it.."
        x: int = ArtFloor(p * fw)
        for index in 0 ..< x {
            ArtAdd(row, rune(message[index]) if index < len(message) else '.', .BRIGHT)
        }
        for index in x ..< w {
            ArtAdd(row, LOADING_BAR_NOISE[ArtFloor(ArtHash(f64(index), f64(f >> 1)) * 12)], .DIM)
        }
    case .FISH:
        fish: [7]rune = {'>', '-', '(', '(', '(', 'º', '>'}
        if (f >> 3) % 2 == 1 {
            fish[1] = '<'
        }
        x: int = ArtRound(p * fw)
        body: []rune = fish[max(0, 7 - x):]
        n: int = x - len(body)
        for index in 0 ..< n {
            ArtAdd(row, '~' if (index + (f >> 2)) % 6 < 3 else '-', .DIM)
        }
        for character in body {
            ArtAdd(row, character, .BRIGHT)
        }
        for index in x ..< w {
            ArtAdd(row, '~' if (index + (f >> 2)) % 6 < 3 else '-', .DIM)
        }
    case .HEARTS:
        all: int = w / 2
        n: int = ArtFloor(p * f64(all) + 1e-6)
        ArtStrings(row, "♥ ", n, .BRIGHT)
        ArtStrings(row, "♡ ", all - n, .DIM)
        ArtRepeat(row, ' ', w % 2, .DIM)
    case .BARCODE:
        code: [26]rune = {'▌', '▏', '█', '▌', '▎', '▌', '▏', '█', '█', '▌', '▏', '▎', '█', '▌', '▌', '▏', '█', '▎', '▌', '█', '█', '▏', '▌', '▎', '█', '▌'}
        x: int = ArtFloor(p * fw)
        scan: int = ArtFloor((h - 0.1) / 0.65 * fw) if h > 0.1 && h < 0.75 else -1
        for index in 0 ..< w {
            switch {
            case index == scan: ArtAdd(row, '│', .RED)
            case index < x:     ArtAdd(row, code[index % 26], .BRIGHT)
            case:               ArtAdd(row, '·', .DIM)
            }
        }
    case .BATTERY:
        cells: int = max(0, (w - 2) / 3)
        n: int = ArtFloor(p * f64(cells) + 1e-6)
        ArtAdd(row, '[', .BRIGHT)
        for index in 0 ..< cells {
            on: bool = index < n || (index == n && (f >> 3) % 2 == 1)
            ArtString(row, "██" if on else "░░", .BRIGHT if on else .DIM)
            if index < cells - 1 {
                ArtAdd(row, ' ', .DIM)
            }
        }
        ArtString(row, "]▪", .BRIGHT)
        ArtRepeat(row, ' ', w - cells * 3 - 2, .DIM)
    case .DISCO:
        x: int = ArtRound(p * fw)
        for index in 0 ..< x {
            v: f64 = (math.sin(f64(f) * math.TAU / 20 + f64(index) * 1.9) + math.sin(f64(f) * math.TAU / 30 + f64(index) * 0.8) + 2) / 4
            ArtAdd(row, LOADING_BAR_RAMP[clamp(ArtFloor(v * 8), 0, 7)], .BRIGHT)
        }
        ArtRepeat(row, '▁', w - x, .DIM)
    case .BOWLING:
        lane: int = w - 5
        if p >= 1 {
            a: int = ArtFloor(f64(w - 9) / 2)
            if h < 0.45 {
                pins: string = "\\/i\\/" if h < 0.15 else "_\\_/_" if h < 0.3 else "_____"
                ArtRepeat(row, '_', lane, .DIM)
                ArtString(row, pins, .BRIGHT)
            } else {
                ArtRepeat(row, '_', a, .DIM)
                ArtString(row, " strike! ", .BRIGHT)
                ArtRepeat(row, '_', w - 9 - a, .DIM)
            }
        } else {
            x: int = max(0, min(lane - 1, ArtFloor(p * f64(lane))))
            ArtRepeat(row, '_', x, .DIM)
            ArtAdd(row, '●', .BRIGHT)
            ArtRepeat(row, '_', lane - x - 1, .DIM)
            ArtString(row, "iiiii", .BRIGHT)
        }
    case .POPCORN:
        n: int = ArtFloor(p * fw + 1e-6)
        // a kernel pops when its turn in a fixed shuffled order comes: its turn is its rank by hash
        for index in 0 ..< w {
            mine: f64 = ArtHash(f64(index), 4)
            turn: int = 0
            for other in 0 ..< w {
                theirs: f64 = ArtHash(f64(other), 4)
                if theirs < mine || (theirs == mine && other < index) {
                    turn += 1
                }
            }
            if turn >= n {
                ArtAdd(row, '.', .DIM)
            } else if p < 1 && turn == n - 1 {
                ArtAdd(row, '*', .BRIGHT)
            } else {
                ArtAdd(row, 'O' if ArtHash(f64(index), 9) > 0.5 else 'o', .BRIGHT)
            }
        }
    case .VOLUME:
        x: int = ArtRound(p * fw)
        for index in 0 ..< w {
            ArtAdd(row, LOADING_BAR_RAMP[min(7, ArtFloor(f64(index) / fw * 8))], .BRIGHT if index < x else .DIM)
        }
    case .BUNNY:
        x: int = ArtFloor(p * (fw - 5))
        for index in 0 ..< x {
            ArtAdd(row, '.' if index % 3 == 1 && index != x - 1 && index != x + 5 else ' ', .BRIGHT)
        }
        face: string = ("(^.^)" if h > 0.4 else "(\\_/)") if p >= 1 else ("(|_|)" if x % 3 != 0 else "(\\_/)")
        ArtString(row, face, .BRIGHT)
        for index in x + 5 ..< w {
            ArtAdd(row, 'v' if index % 3 == 1 && index != x - 1 && index != x + 5 else ' ', .DIM)
        }
    case .WORM:
        k: int = ArtFloor(p * 2 * f64((w - 5) / 2) + 1e-9)
        x: int = w - 5 if p >= 1 else 2 * (k >> 1)
        if k & 1 == 1 {
            ArtRepeat(row, '_', x + 2, .BRIGHT)
            ArtString(row, "/\\o", .GREEN)
        } else {
            ArtRepeat(row, '_', x, .BRIGHT)
            ArtString(row, "----o", .GREEN)
        }
        ArtRepeat(row, '·', w - x - 5, .DIM)
    case .FROG:
        jump: [5]rune = {'.', '·', '\'', '·', '.'}
        n: int = (w - 2) / 6
        s: f64 = p * f64(n)
        k: int = min(n, ArtFloor(s + 1e-9))
        q: f64 = s - f64(k) if k < n else 0
        air: int = 1 + min(4, ArtFloor((q - 0.6) / 0.4 * 5)) if q > 0.6 else 0
        for index in 0 ..< w {
            j: int = ArtFloor(f64(index - 1) / 6)
            d: int = index - 1 - 6 * j
            switch {
            case index < 1 || j > n || (j == n && d != 0):
                ArtAdd(row, ' ', .DIM)
            case d == 0:
                if j == k && air == 0 {
                    ArtAdd(row, '@', .GREEN)
                } else {
                    ArtAdd(row, 'o', .BRIGHT if j <= k else .DIM)
                }
            case j < k:
                ArtAdd(row, jump[d - 1], .BRIGHT)
            case j == k && air > 0:
                switch {
                case d == air: ArtAdd(row, '@', .GREEN)
                case d < air:  ArtAdd(row, jump[d - 1], .BRIGHT)
                case:          ArtAdd(row, ' ', .DIM)
                }
            case:
                ArtAdd(row, ' ', .DIM)
            }
        }
    case .LIZARD:
        reach: int = w - 6
        length: int = ArtFloor(p * f64(reach)) if p < 1 else ArtFloor(f64(reach) * (1 - h) + 1e-9)
        color: ArtTone = .BLUE if p < 1.0 / 3 else .YELLOW if p < 2.0 / 3 else .GREEN
        ArtString(row, "@=(o>", color)
        switch {
        case p >= 1 && h >= 1:
            ArtRepeat(row, ' ', w - 5, .DIM)
        case p < 1:
            ArtRepeat(row, '─', length, .RED)
            ArtRepeat(row, ' ', reach - length, .DIM)
            ArtAdd(row, '*' if (f >> 2) % 2 == 1 else '+', .BRIGHT)
        case:
            ArtRepeat(row, '─', length, .RED)
            ArtAdd(row, '*', .RED)
            ArtRepeat(row, ' ', reach - length, .DIM)
        }
    case .SPIDER:
        x: int = ArtFloor(p * (fw - 1))
        ArtRepeat(row, '─', x, .BRIGHT)
        ArtAdd(row, 'Ж' if p < 1 && (f >> 3) % 2 == 1 else 'ж', .BRIGHT)
        ArtRepeat(row, '·', w - 1 - x, .DIM)
    case .DUCKS:
        s: f64 = p * 5
        n: int = min(5, ArtFloor(s + 1e-9))
        for index in 0 ..< w {
            ArtAdd(row, '~' if (index + (f >> 3)) % 4 < 2 else '-', .DIM)
        }
        LoadingBarStamp(row, w - 5, "_(o)>", .BRIGHT)
        for k in 0 ..< 5 {
            slot: int = w - 5 - 4 * (k + 1)
            if k < n {
                LoadingBarStamp(row, slot, "_o>", .YELLOW)
            } else if k == n {
                LoadingBarStamp(row, ArtFloor((s - f64(n)) * f64(slot + 3)) - 3, "_o>", .YELLOW)
            }
        }
    case .SNAIL:
        x: int = ArtFloor(p * (fw - 3))
        ArtRepeat(row, '_', x, .BRIGHT)
        ArtString(row, "_@ " if p >= 1 && h > 0.5 else "_@\"" if (f >> 4) % 4 != 0 else "_@'", .BRIGHT)
        ArtRepeat(row, '_', w - 3 - x, .DIM)
    case .BAT:
        x: int = ArtFloor(p * (fw - 9))
        for index in 0 ..< x {
            ArtAdd(row, '*' if ArtHash(f64(index), 3) > 0.62 else ' ', .BRIGHT)
        }
        bat: string = "\\/^-.-^\\/" if p >= 1 && h > 0.4 else "\\/^._.^\\/" if (f >> 2) % 2 == 1 else "/\\^._.^/\\"
        ArtString(row, bat, .BRIGHT)
        for index in x + 9 ..< w {
            ArtAdd(row, '.' if ArtHash(f64(index), 3) > 0.62 else ' ', .DIM)
        }
    case .MOUSE:
        x: int = ArtFloor(p * (fw - 10))
        bite: int = 0 if p < 1 else min(4, ArtFloor(h * 5 + 1e-9))
        ArtRepeat(row, ' ', x + bite, .DIM)
        ArtString(row, "~(_)°>", .BRIGHT)
        for index in x + 6 ..< w - 4 {
            ArtAdd(row, '.' if index % 2 == 1 else ' ', .DIM)
        }
        cheese: string = "[o°]"
        // the cheese is all one byte characters but the degree sign: cut by characters
        eaten: int = 0
        for character in cheese {
            if eaten >= bite {
                ArtAdd(row, character, .YELLOW)
            }
            eaten += 1
        }
    case .CRAB:
        x: int = ArtFloor(p * (fw - 7))
        ArtRepeat(row, '.', x, .BRIGHT)
        crab: string
        if p >= 1 {
            crab = "\\(;,;)/" if (f >> 2) % 2 == 1 && h < 1 else "V(;,;)V"
        } else {
            crab = "v(;,;)v" if (f >> 3) % 2 == 1 else "V(;,;)V"
        }
        ArtString(row, crab, .RED)
        ArtRepeat(row, '.', w - 7 - x, .DIM)
    case .EIGHTHS, .ARROW, .PIES, .SHADE, .TILES, .BUBBLES, .BRAILLE, .LINES, .STARS, .RISE, .DOTS, .STICKS:
        LoadingBarTqdm(row, LOADING_BAR_TQDM[kind], p, w)
    }
    row.count = min(row.count, w)
}

// A sentence typed up to `x` characters with a cursor after it, the rest dotted.
@(private = "file")
LoadingBarSentence :: proc(row: ^ArtRow, message: string, x: int, w: int, cursor: rune, pad: rune) {
    for index in 0 ..< min(x, w) {
        ArtAdd(row, rune(message[index]) if index < len(message) else pad, .BRIGHT)
    }
    if x < w {
        ArtAdd(row, cursor, .BRIGHT)
        ArtRepeat(row, '·', w - x - 1, .DIM)
    }
}

// Writes text over cells that are already in the row, from `at` (may be below zero: the part inside shows).
@(private = "file")
LoadingBarStamp :: proc(row: ^ArtRow, at: int, text: string, tone: ArtTone) {
    index: int = at
    for character in text {
        if index >= 0 && index < row.count {
            row.cells[index] = {character, tone, 0}
        }
        index += 1
    }
}

// tqdm's own rule for drawing a bar from one of its `ascii` strings (Bar.__format__ in tqdm/std.py).
@(private = "file")
LoadingBarTqdm :: proc(row: ^ArtRow, set: string, p: f64, w: int) {
    characters: [16]rune
    count: int = 0
    for character in set {
        characters[count] = character
        count += 1
    }
    steps: int = count - 1
    v: int = ArtFloor(p * f64(w) * f64(steps))
    full: int = v / steps
    part: int = v % steps
    if full >= w {
        ArtRepeat(row, characters[steps], w, .BRIGHT)
        return
    }
    ArtRepeat(row, characters[steps], full, .BRIGHT)
    if part > 0 {
        ArtAdd(row, characters[part], .BRIGHT)
    }
    ArtRepeat(row, characters[0], w - full - (1 if part > 0 else 0), .DIM)
}

@(test)
LoadingBarTest :: proc(t: ^testing.T) {
    row: ^ArtRow = new(ArtRow)
    defer free(row)
    text: [ART_ROW_MAX * 4]byte
    Text :: proc(row: ^ArtRow, buffer: []byte) -> string {
        length: int = 0
        for index in 0 ..< row.count {
            bytes, count := utf8.encode_rune(row.cells[index].character)
            copy(buffer[length:], bytes[:count])
            length += count
        }
        return string(buffer[:length])
    }

    // every kind fills exactly the width it is given, at every stage, also very narrow and right after it finished
    for kind in LoadingBarKind {
        for width in ([]int{1, 5, 12, 26, 40}) {
            for step in 0 ..= 20 {
                LoadingBarRow(row, kind, f64(step) / 20, width, step * 7, 0)
                testing.expectf(t, row.count == width || width < 12, "%v width %d at %d: %d cells", kind, width, step, row.count)
                testing.expect(t, row.count <= width)
            }
            LoadingBarRow(row, kind, 1, width, 3, 0.5)
            testing.expect(t, row.count <= width)
        }
    }

    // the shapes are the ones of cli-kit, at 26
    LoadingBarRow(row, .CLASSIC, 0.5, 26, 0)
    testing.expect_value(t, Text(row, text[:]), "[############------------]")
    LoadingBarRow(row, .SMOOTH, 0.5, 26, 0)
    testing.expect_value(t, Text(row, text[:]), "█████████████·············")
    LoadingBarRow(row, .HEARTS, 0.5, 26, 0)
    testing.expect_value(t, Text(row, text[:]), "♥ ♥ ♥ ♥ ♥ ♥ ♡ ♡ ♡ ♡ ♡ ♡ ♡ ")
    testing.expect_value(t, row.cells[0].tone, ArtTone.BRIGHT)
    testing.expect_value(t, row.cells[13].tone, ArtTone.DIM)
    LoadingBarRow(row, .ALMOST, 0.5, 26, 0)
    testing.expect_value(t, Text(row, text[:]), "i said i was █············")
    LoadingBarRow(row, .STARS, 0.5, 26, 0)
    testing.expect_value(t, Text(row, text[:]), "★★★★★★★★★★★★★☆☆☆☆☆☆☆☆☆☆☆☆☆")
    LoadingBarRow(row, .EIGHTHS, 0.3, 4, 0)
    testing.expect_value(t, Text(row, text[:]), "█▏  ")
    LoadingBarRow(row, .FUSE, 1, 26, 0, 0.9)
    testing.expect_value(t, Text(row, text[:]), "      *  · boom ·  *      ")
    LoadingBarRow(row, .CRAB, 1, 20, 0, 1)
    testing.expect_value(t, Text(row, text[:]), ".............V(;,;)V")
    testing.expect_value(t, row.cells[13].tone, ArtTone.RED)

    // the same tick gives the same noise; a NaN ratio is the start
    LoadingBarRow(row, .DECODE, 0.25, 26, 10)
    first: string = Text(row, text[:])
    copied: [ART_ROW_MAX * 4]byte
    copy(copied[:], first)
    LoadingBarRow(row, .DECODE, 0.25, 26, 10)
    testing.expect_value(t, Text(row, text[:]), string(copied[:len(first)]))
    LoadingBarRow(row, .CLASSIC, math.nan_f64(), 6, 0)
    testing.expect_value(t, Text(row, text[:]), "[----]")

    // popcorn pops every kernel once, in an order of its own
    LoadingBarRow(row, .POPCORN, 1, 26, 0)
    for index in 0 ..< 26 {
        testing.expect(t, row.cells[index].character == 'o' || row.cells[index].character == 'O')
    }
}

@(test)
LoadingBarScriptTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 3)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        LoadingBar(ui, {0, 0, 26, 1}, .CLASSIC, 0.5, 0, {name = "Download"})
        LoadingBar(ui, {0, 1, 20, 1}, .SNAKE, 0.5, time.Second)
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .GAUGE, "Download")
            return ok && node.value == 0.5 && node.rect == tui.Rect{0, 0, 26, 1}
        }, "the bar lists itself as a gauge with its ratio"),
        Expect(proc(c: ^ScriptContext) -> bool { return TextShown(c, 0, "[############------------]") && TextShown(c, 0, "@") }, "both bars are drawn"),
        Expect(proc(c: ^ScriptContext) -> bool { return c.ui.animating }, "a moving bar asks for frames"),
    }
    report: Report = ScriptRun(rig, script, draw, nil)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)

    // dim parts are dimmed, zero size draws nothing
    UiRigBegin(rig)
    LoadingBar(&rig.ui, {0, 2, 6, 1}, .CLASSIC, 0.5, 0)
    LoadingBar(&rig.ui, {0, 0, 0, 1}, .CLASSIC, 0.5, 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 2), "[##--]")
    testing.expect(t, .DIM in UiRigCell(rig, 3, 2).style.attrs)
    testing.expect(t, .DIM not_in UiRigCell(rig, 1, 2).style.attrs)
}
