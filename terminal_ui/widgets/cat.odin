package widgets

import "core:math"
import "core:testing"
import tui ".."

// A cat for the terminal, from cli-kit (see progress_art.odin), with the poses of the commands that mean what they say: `touch` pets it, `more`
// makes more, `sleep` puts it to sleep, `echo` makes it meow.
CatPose :: enum u8 {
    SIT,
    TOUCH,                                               // hearts and a purr
    MORE,                                                // two kittens join
    SLEEP,                                               // a loaf with z z Z
    MEOW,
}

CatOptions :: struct {
    sleep: f64,                                          // seconds the SLEEP pose takes to fall fully asleep; 0 is 3
    style: tui.Style,                                    // patched over theme.text: the cat
}

CAT_COLUMNS :: 46
CAT_ROWS :: 8

// Seconds a pose moves for; a pose drawn at this time or later is settled. SIT does not move.
CatSeconds :: proc(pose: CatPose, sleep: f64 = 3) -> f64 {
    switch pose {
    case .SIT:   return 0
    case .TOUCH: return 1.5
    case .MORE:  return 0.7
    case .SLEEP: return sleep
    case .MEOW:  return 0.6
    }
    return 0
}

@(private = "file")
CAT_LEFT :: 13

@(private = "file")
CAT_LOAF := [5]string{"   /\\_____/\\", "  /  -   -  \\", " (    =^=    )", "(             )", "(___u_____u___)__"}

@(private = "file")
CAT_KITTEN := [5]string{" /\\___/\\", "( o   o )", "(  =^=  )", " ) | | (", "(__|_|__)"}

@(private = "file")
CatPicture :: struct {
    rows: [CAT_ROWS][CAT_COLUMNS]ArtCell,
    count: int,                                          // rows the pose has
}

// Later pieces sit on top of earlier ones, cell by cell; spaces leave what is under them.
@(private = "file")
CatPut :: proc(picture: ^CatPicture, row: int, column: int, text: string, tone: ArtTone = .BRIGHT, level: u8 = 0) {
    index: int = column
    for character in text {
        if character != ' ' && index >= 0 && index < CAT_COLUMNS {
            picture.rows[row][index] = {character, tone, level}
        }
        index += 1
    }
}

@(private = "file")
CatSitting :: proc(picture: ^CatPicture, eye: string) {
    picture.count = 8
    C :: CAT_LEFT
    CatPut(picture, 0, C, "  /\\       /\\")
    CatPut(picture, 1, C, " /  \\_____/  \\")
    CatPut(picture, 2, C, "/    ")
    CatPut(picture, 2, C + 5, eye)
    CatPut(picture, 2, C + 9, eye)
    CatPut(picture, 2, C + 14, "\\")
    CatPut(picture, 3, C, "\\     =^=     /")
    CatPut(picture, 4, C, " \\           /")
    CatPut(picture, 5, C, "  )         (")
    CatPut(picture, 6, C, " (   |   |   )")
    CatPut(picture, 7, C, " (___|___|___)")
    // the tail
    CatPut(picture, 7, C + 14, "_")
    CatPut(picture, 6, C + 15, "/")
}

// The cat at the top left of `area` (46 by 8 at most, cut to the area), `seconds` into the pose; `math.INF_F64` (or any time past
// `CatSeconds`) is the pose once it has settled.
Cat :: proc(ui: ^Ui, area: tui.Rect, pose: CatPose, seconds: f64 = math.INF_F64, options: CatOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    sleep: f64 = options.sleep if options.sleep > 0 else 3
    u: f64 = max(seconds, 0)
    picture: CatPicture
    C :: CAT_LEFT
    switch pose {
    case .SIT:
        CatSitting(&picture, "o")
    case .TOUCH:
        CatSitting(&picture, "^")
        if u >= 0.25 {
            CatPut(&picture, 0, C + 7, "♥", .PINK)
        }
        if u >= 0.6 {
            CatPut(&picture, 2, C + 19, "purr", .GRAY, 12)
        }
        if u >= 0.95 {
            CatPut(&picture, 0, C + 17, "♥", .PINK)
        }
    case .MEOW:
        CatSitting(&picture, "o")
        if u >= 0.3 {
            CatPut(&picture, 4, C + 7, "o")
            CatPut(&picture, 3, C + 19, "meow")
        }
    case .SLEEP:
        picture.count = 5
        for line, row in CAT_LOAF {
            CatPut(&picture, row, C, line)
        }
        z: int = 3 if u >= sleep else ArtFloor(math.mod(u, 1.5) / 0.375 + 1e-6)
        if z >= 1 {
            CatPut(&picture, 2, C + 17, "z")
        }
        if z >= 2 {
            CatPut(&picture, 1, C + 19, "z")
        }
        if z >= 3 {
            CatPut(&picture, 0, C + 21, "Z")
        }
    case .MORE:
        CatSitting(&picture, "o")
        for line, index in CAT_KITTEN {
            CatPut(&picture, 3 + index, 1, line)
            if u >= 0.3 {
                CatPut(&picture, 3 + index, 31, line)
            }
        }
        CatPut(&picture, 7, 10, "_")
        CatPut(&picture, 6, 11, "/")
        if u >= 0.3 {
            CatPut(&picture, 7, 40, "_")
            CatPut(&picture, 6, 41, "/")
        }
    }
    UiAccess(ui, {role = .CHART, name = "Cat", rect = {area.x, area.y, min(area.width, CAT_COLUMNS), min(area.height, picture.count)}})
    base: tui.Style = StylePatch(ui.theme.text, options.style)
    for row in 0 ..< min(area.height, picture.count) {
        for column in 0 ..< min(area.width, CAT_COLUMNS) {
            cell: ArtCell = picture.rows[row][column]
            if cell.character != 0 {
                tui.TuiPut(ui.t, area.x + column, area.y + row, cell.character, ArtStyle(base, cell.tone, cell.level))
            }
        }
    }
    if u < CatSeconds(pose, sleep) {
        ui.animating = true
    }
}

@(test)
CatTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 50, 10)
    defer UiRigDestroy(rig)

    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 50, 10}, .SIT)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "               /\\       /\\")
    testing.expect_value(t, UiRigRow(rig, 2), "             /    o   o    \\")
    testing.expect_value(t, UiRigRow(rig, 6), "              (   |   |   ) /")
    testing.expect_value(t, UiRigRow(rig, 7), "              (___|___|___)_")
    testing.expect(t, !rig.ui.animating)

    // petted: hearts in pink, a gray purr, happy eyes; early on only the first heart
    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 50, 10}, .TOUCH)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "               /\\   ♥   /\\    ♥")
    testing.expect_value(t, UiRigRow(rig, 2), "             /    ^   ^    \\    purr")
    testing.expect_value(t, UiRigCell(rig, 20, 0).style.fg, tui.TuiColorIndexed(211))
    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 50, 10}, .TOUCH, 0.3)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "               /\\   ♥   /\\")
    testing.expect(t, rig.ui.animating)

    // asleep: the loaf and z z Z; more: two kittens, the second after 0.3 s; meow opens the mouth
    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 50, 10}, .SLEEP)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "                /\\_____/\\         Z")
    testing.expect_value(t, UiRigRow(rig, 4), "             (___u_____u___)__")
    testing.expect_value(t, UiRigRow(rig, 5), "")
    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 50, 10}, .MORE, 0.1)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "  /\\___/\\    \\     =^=     /")
    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 50, 10}, .MORE)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 7), " (__|_|__)_   (___|___|___)_   (__|_|__)_")
    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 50, 10}, .MEOW)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "             \\     =^=     /    meow")
    testing.expect_value(t, UiRigRow(rig, 4), "              \\     o     /")

    // the area cuts it
    UiRigBegin(rig)
    Cat(&rig.ui, {0, 0, 16, 1}, .SIT)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "               /")
    testing.expect_value(t, UiRigRow(rig, 1), "")
}
