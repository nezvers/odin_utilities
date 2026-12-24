package widgets

import "core:math"
import "core:testing"
import "core:time"
import tui ".."

// Two line loading states of cli-kit (see progress_art.odin), drawn in braille dots: eight for the holidays and two desk toys.
// Each is a strip 44 dots wide and 8 tall: 22 cells by 2 rows. A character has one color, as in a real terminal.
LoadingToyKind :: enum u8 {
    JINGLE_BELLS,                                        // five bells on strings, the end ones swing
    SLEIGH,                                              // glides across and leaves a track
    TOY_TRAIN,                                           // three cars and an engine pull in, with smoke
    TREES,                                               // five trees grow one at a time and get a star
    CANDY_CANE,                                          // stripes fill in from the straight end, the hook last
    SNOWFALL,                                            // flakes fall, the snow on the ground builds up
    SLINKY,                                              // a wave runs down the coil until it settles
    REINDEER,                                            // four trot in, the one in front has a red nose
    FIDGET,                                              // five fidget spinners that slow to a stop
    PRESENTS,                                            // five boxes drop in one at a time and get a bow
}

LOADING_TOY_COLUMNS :: 22

LoadingToyOptions :: struct {
    after: f64,                                          // 0..1 for the moment after it reached 100%: the bells stop, the slinky settles
    style: tui.Style,                                    // patched over theme.text
    name: string,                                        // what it lists itself as; "" is "Loading"
}

// The layers of the strip; a cell takes the first colored layer that has dots in it, else bright and dim together.
@(private = "file")
ToyLayer :: enum u8 { BRIGHT, DIM, RED, YELLOW, GREEN, BLUE }

@(private = "file")
Toy :: struct {
    storage: [ToyLayer][LOADING_TOY_COLUMNS * 2]u8,
    layers: [ToyLayer]ArtDots,
}

@(private = "file")
TOY_FIVE := [5]f64{6, 14, 22, 30, 38}

@(private = "file")
TOY_DEER := [6]string{".....#.#.", "......#..", "......##.", "#.....#..", ".######..", ".######.."}

@(private = "file")
TOY_LEGS := [3][2]string{{".#....#..", ".#....#.."}, {".#....#..", "#......#."}, {".#....#..", "..#..#..."}}

@(private = "file")
TOY_SLEIGH := [8]string{"##...........", ".##..........", ".##.......##.", ".###.....##..", ".##########..", "..########...", "...#....#...#", ".###########."}

// three cars and the engine, 37 dots long
@(private = "file")
TOY_TRAIN := [7]string{
    "...........................####....#.",
    "...........................####....#.",
    "...........................####....#.",
    "#######..#######..#######..####.#####",
    "#######..#######..#######..##########",
    "#####################################",
    "##...##..##...##..##...##...##.##.##.",
}

// The candy cane one character at a time, from the straight end to the tip of the hook: the cell (row * 22 + column) and its dots.
@(private = "file")
TOY_CANE := [25][2]int{
    {23, 246}, {24, 246}, {25, 246}, {26, 246}, {27, 246}, {28, 246}, {29, 246}, {30, 246}, {31, 246}, {32, 246}, {33, 246}, {34, 246}, {35, 246},
    {36, 246}, {37, 246}, {38, 246}, {39, 246}, {40, 246}, {41, 246}, {42, 126}, {43, 15}, {21, 198}, {20, 183}, {19, 126}, {18, 240},
}

// A two line loading state at the top left of `area` (22 cells by 2 rows, cut to the area). `elapsed` drives the motion, `ratio` is 0..1.
LoadingToy :: proc(ui: ^Ui, area: tui.Rect, kind: LoadingToyKind, ratio: f64, elapsed: time.Duration, options: LoadingToyOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    p: f64 = ArtClamp(ratio)
    UiAccess(ui, {role = .GAUGE, name = options.name if options.name != "" else "Loading", value = f32(p), rect = {area.x, area.y, min(area.width, LOADING_TOY_COLUMNS), min(area.height, 2)}})
    rows: [2]ArtRow
    LoadingToyRows(&rows, kind, p, ArtTick(time.duration_seconds(elapsed)), options.after)
    base: tui.Style = StylePatch(ui.theme.text, options.style)
    for row in 0 ..< min(area.height, 2) {
        ArtDraw(ui.t, area.x, area.y + row, &rows[row], area.width, base)
    }
    ui.animating = true
}

// The two rows of a toy without drawing them: `ratio` 0..1, `tick` 30 a second, `after` 0..1 once done.
LoadingToyRows :: proc(rows: ^[2]ArtRow, kind: LoadingToyKind, ratio: f64, tick: int, after: f64 = 0) {
    toy: Toy
    for layer in ToyLayer {
        ArtDotsInit(&toy.layers[layer], toy.storage[layer][:], LOADING_TOY_COLUMNS, 2)
    }
    p: f64 = ArtClamp(ratio)
    f: int = max(tick, 0)
    h: f64 = ArtClamp(after)
    bright: ^ArtDots = &toy.layers[.BRIGHT]
    dim: ^ArtDots = &toy.layers[.DIM]
    switch kind {
    case .JINGLE_BELLS:
        swing: f64 = 0.7 * (1 - ArtEase(h)) * math.sin(f64(f) / 30 * math.TAU / 1.2)
        ArtDotLine(dim, 10, 0, 34, 0)
        for index in 0 ..< 5 {
            x: f64 = f64(14 + 4 * index)
            angle: f64 = swing if (index == 0 && swing < 0) || (index == 4 && swing > 0) else 0
            bx: f64 = x + 5.5 * math.sin(angle)
            by: f64 = 5.5 * math.cos(angle)
            ArtDotLine(dim, x, 1, bx, by - 2)
            ArtDotDisc(bright, bx, by, 1.5)
        }
    case .SLEIGH:
        x: int = ArtRound(31 * ArtEase(p))
        for index := 0; index < x; index += 2 {
            ArtDotSet(dim, f64(index), 7)
        }
        ArtDotPicture(bright, x, TOY_SLEIGH[:])
    case .TOY_TRAIN:
        x: int = ArtRound(-27 + 34 * p)
        for index := 0; index < 44; index += 2 {
            if index < x - 1 || index > x + 37 {
                ArtDotSet(dim, f64(index), 7)
            }
        }
        ArtDotPicture(bright, x, TOY_TRAIN[:])
        for k in 0 ..< 3 {
            puff: int = x + 24 - 7 * k - (f / 5) % 7
            if f64(k) >= 3 * h && puff >= 0 {
                ArtDotSet(bright, f64(puff), 0)
                if k < 2 {
                    ArtDotSet(bright, f64(puff + 1), 0)
                }
            }
        }
    case .TREES:
        widths: [7]int = {1, 3, 5, 3, 5, 7, 1}
        for cx, k in TOY_FIVE {
            q: f64 = ArtClamp(p * 5 - f64(k))
            if q == 0 {
                ToyGround(dim, cx)
                continue
            }
            n: int = max(1, ArtRound(q * 7))
            for width, j in widths {
                if j >= 7 - n {
                    for x in 0 ..< width {
                        ArtDotSet(bright, cx - f64(width >> 1) + f64(x), f64(j + 1))
                    }
                }
            }
            if q >= 1 {
                ArtDotSet(bright, cx, 0)
            }
        }
    case .CANDY_CANE:
        n: int = ArtRound(p * len(TOY_CANE))
        turn: int = f / 10 if p < 1 else 0
        for piece, index in TOY_CANE {
            layer: ToyLayer = .DIM if index >= n else .RED if (index + turn) % 2 == 1 else .BRIGHT
            toy.storage[layer][piece[0]] |= u8(piece[1])
        }
    case .SNOWFALL:
        seconds: f64 = f64(f) / 30
        ground: int = ArtRound(p * 44)
        Top :: proc(x: int, ground: int) -> int {
            return 8 - min(ArtRound(3.6 + 1.3 * math.sin(f64(x) * 0.45) + 0.5 * math.sin(f64(x) * 1.3 + 1)), ground - x)
        }
        for x in 0 ..< ground {
            for y in Top(x, ground) ..< 8 {
                ArtDotSet(bright, f64(x), f64(y))
            }
        }
        for index in 0 ..< 16 {
            x: int = (index * 7 + 3) % 44 + ArtRound(math.sin(seconds * 1.3 + f64(index)))
            y: int = ArtFloor(math.mod(seconds * f64(3 + index % 3) + f64(index) * 2.7, 10)) - 1
            if f64(y) < 9 * h - 1 || x < 0 || x > 43 || (x < ground && y >= Top(x, ground) - 1) {
                continue
            }
            ArtDotSet(bright, f64(x), f64(y))
        }
    case .SLINKY:
        rest: f64 = 1 - ArtEase(h)
        for index in 0 ..= 600 {
            s: f64 = f64(index) / 600
            x: f64 = 1.5 + s * 41 + 2.4 * rest * math.sin(math.TAU * (s * 2.5 - f64(f) / 30 / 1.2)) * math.sin(math.PI * s)
            ArtDotSet(bright, x, 3.5 + 3.4 * math.sin(math.TAU * 10 * s))
        }
    case .REINDEER:
        for k in 0 ..< 4 {
            back: f64 = max(0, f64(k + 1) / 4 - p) * 136
            x: int = ArtRound(34 - 11 * f64(k) - back)
            if x < -8 {
                continue
            }
            ArtDotPicture(bright, x, TOY_DEER[:])
            legs: int = 1 + (ArtFloor(back / 3) & 1) if back > 0 else 0
            ArtDotPicture(bright, x, TOY_LEGS[legs][:], 6)
            ArtDotSet(&toy.layers[.RED] if k == 0 && back <= 0 else bright, f64(x + 8), 2)
        }
    case .FIDGET:
        a0: f64 = -math.PI / 2 - 40.5 + (81 * (p - p * p / 2) if p < 1 else 40.5)
        for cx, index in TOY_FIVE {
            for k in 0 ..< 3 {
                angle: f64 = (-1 if index % 2 == 1 else 1) * a0 + f64(k) * math.TAU / 3
                ArtDotDisc(bright, cx + 2.9 * math.cos(angle), 3.5 + 2.9 * math.sin(angle), 0.8)
            }
            ArtDotSet(bright, cx, 3)
            ArtDotSet(bright, cx, 4)
        }
    case .PRESENTS:
        for cx, k in TOY_FIVE {
            q: f64 = ArtClamp(p * 5 - f64(k))
            if q == 0 {
                ToyGround(dim, cx)
                continue
            }
            drop: int = -ArtRound(max(0, 1 - q / 0.7) * 5)
            for x in -3 ..= 3 {
                ArtDotSet(bright, cx + f64(x), f64(3 + drop))
                if x != 0 {
                    for y in 4 ..< 8 {
                        ArtDotSet(bright, cx + f64(x), f64(y + drop))
                    }
                }
            }
            if q >= 1 {
                ArtDotSet(bright, cx - 1, 1)
                ArtDotSet(bright, cx + 1, 1)
                ArtDotSet(bright, cx, 2)
            }
        }
    }

    // a character has one color: the first colored layer with dots wins, else bright and dim together (bright if any of it is bright)
    COLORED := [4]ToyLayer{.RED, .YELLOW, .GREEN, .BLUE}
    TONES := [4]ArtTone{.RED, .YELLOW, .GREEN, .BLUE}
    for row in 0 ..< 2 {
        rows[row].count = 0
        for column in 0 ..< LOADING_TOY_COLUMNS {
            at: int = row * LOADING_TOY_COLUMNS + column
            dots: u8 = 0
            tone: ArtTone = .BRIGHT
            for layer, index in COLORED {
                if dots == 0 && toy.storage[layer][at] != 0 {
                    dots = toy.storage[layer][at]
                    tone = TONES[index]
                }
            }
            if dots == 0 {
                dots = toy.storage[.BRIGHT][at] | toy.storage[.DIM][at]
                tone = .BRIGHT if toy.storage[.BRIGHT][at] != 0 || dots == 0 else .DIM
            }
            ArtAdd(&rows[row], ArtBraille(dots), tone)
        }
    }
}

// Where a tree or a present will be: four dim dots on the ground.
@(private = "file")
ToyGround :: proc(dim: ^ArtDots, cx: f64) {
    for dx in ([4]f64{-3, -1, 1, 3}) {
        ArtDotSet(dim, cx + dx, 7)
    }
}

@(test)
LoadingToyTest :: proc(t: ^testing.T) {
    rows: [2]ArtRow
    // every toy is 22 cells by 2 rows at every stage, and has something to show from the start to the end
    for kind in LoadingToyKind {
        for step in 0 ..= 10 {
            LoadingToyRows(&rows, kind, f64(step) / 10, step * 13, 0)
            testing.expect_value(t, rows[0].count, LOADING_TOY_COLUMNS)
            testing.expect_value(t, rows[1].count, LOADING_TOY_COLUMNS)
            lit: int = 0
            for row in 0 ..< 2 {
                for index in 0 ..< LOADING_TOY_COLUMNS {
                    character: rune = rows[row].cells[index].character
                    testing.expect(t, character == ' ' || (character >= 0x2800 && character <= 0x28FF))
                    if character != ' ' {
                        lit += 1
                    }
                }
            }
            testing.expectf(t, lit > 0, "%v at %d draws nothing", kind, step)
        }
    }

    // the candy cane at the start is all dim; done, its stripes are red and bright; the hook tip is the dots of cli-kit
    LoadingToyRows(&rows, .CANDY_CANE, 0, 0)
    testing.expect_value(t, rows[1].cells[1].tone, ArtTone.DIM)
    LoadingToyRows(&rows, .CANDY_CANE, 1, 0)
    testing.expect_value(t, rows[1].cells[1].tone, ArtTone.BRIGHT)
    testing.expect_value(t, rows[1].cells[2].tone, ArtTone.RED)
    testing.expect_value(t, rows[0].cells[18].character, rune(0x2800 + 240))

    // the reindeer in front has its red nose once it is in
    LoadingToyRows(&rows, .REINDEER, 1, 0)
    red: bool = false
    for index in 0 ..< LOADING_TOY_COLUMNS {
        red = red || rows[0].cells[index].tone == .RED
    }
    testing.expect(t, red)

    // trees: none grown at the start (only the ground), all five with stars at the end
    LoadingToyRows(&rows, .TREES, 0, 0)
    testing.expect_value(t, rows[0].cells[3].character, ' ')
    LoadingToyRows(&rows, .TREES, 1, 0)
    for cx in ([5]int{3, 7, 11, 15, 19}) {
        testing.expect(t, rows[0].cells[cx].character != ' ')
    }

    // drawn into a rig: one row of room shows the top row, the area cuts the width
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 3)
    defer UiRigDestroy(rig)
    UiRigBegin(rig)
    LoadingToy(&rig.ui, {0, 0, 10, 2}, .SLINKY, 0.5, time.Second, {name = "Coil"})
    LoadingToy(&rig.ui, {0, 2, 22, 1}, .TREES, 1, 0)
    UiRigEnd(rig)
    node, ok := UiAccessFind(&rig.ui, .GAUGE, "Coil")
    testing.expect(t, ok && node.value == 0.5 && node.rect == tui.Rect{0, 0, 10, 2})
    testing.expect(t, rig.ui.animating)
    testing.expect(t, UiRigCell(rig, 3, 2).character != ' ')
    testing.expect_value(t, UiRigCell(rig, 10, 0).character, ' ')
}
