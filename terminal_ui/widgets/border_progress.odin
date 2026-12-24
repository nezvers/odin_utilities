package widgets

import "core:testing"
import tui ".."

// The edge of `area` is the progress bar, from cli-kit (see progress_art.odin): it runs clockwise from the top left corner, heavy and green for
// what is done, light and dim for what is left. Meant for a whole screen (an installer, a setup); put the percent in the window's title with
// `tui.TuiTitle` so it shows on the tab while the person is elsewhere.
BorderProgressOptions :: struct {
    style: tui.Style,                                    // patched over theme.success: the done part
    name: string,                                        // what it lists itself as; "" is "Progress"
}

@(private = "file")
BORDER_LIGHT := [6]rune{'─', '│', '╭', '╮', '╯', '╰'}

@(private = "file")
BORDER_HEAVY := [6]rune{'━', '┃', '┏', '┓', '┛', '┗'}

@(private = "file")
BorderPiece :: enum u8 { HORIZONTAL, VERTICAL, TOP_LEFT, TOP_RIGHT, BOTTOM_RIGHT, BOTTOM_LEFT }

// Where the step `index` of the bar sits: row, column and which piece of the box.
@(private = "file")
BorderEdge :: proc(index: int, width: int, height: int) -> (row: int, column: int, piece: BorderPiece) {
    i: int = index
    if i < width {
        return 0, i, .TOP_LEFT if i == 0 else .TOP_RIGHT if i == width - 1 else .HORIZONTAL
    }
    i -= width
    if i < height - 2 {
        return i + 1, width - 1, .VERTICAL
    }
    i -= height - 2
    if i < width {
        return height - 1, width - 1 - i, .BOTTOM_RIGHT if i == 0 else .BOTTOM_LEFT if i == width - 1 else .HORIZONTAL
    }
    i -= width
    return height - 2 - i, 0, .VERTICAL
}

// Draws the border of `area` at the progress `ratio` (0..1) and returns the inside for the caller's lines: two cells in from the sides and one
// blank row under the top, as cli-kit lays its text out. An area smaller than 3 by 3 draws nothing and is returned as it is.
BorderProgress :: proc(ui: ^Ui, area: tui.Rect, ratio: f64, options: BorderProgressOptions = {}) -> (inside: tui.Rect) {
    if area.width < 3 || area.height < 3 {
        return area
    }
    p: f64 = ArtClamp(ratio)
    UiAccess(ui, {role = .GAUGE, name = options.name if options.name != "" else "Progress", value = f32(p), rect = area})
    steps: int = 2 * (area.width + area.height) - 4
    done: int = ArtRound(p * f64(steps))
    done_style: tui.Style = StylePatch(StylePatch({fg = tui.COLOR_GREEN}, ui.theme.success), options.style)
    rest_style: tui.Style = ArtStyle(ui.theme.text, .DIM)
    for index in 0 ..< steps {
        row, column, piece := BorderEdge(index, area.width, area.height)
        if index < done {
            tui.TuiPut(ui.t, area.x + column, area.y + row, BORDER_HEAVY[piece], done_style)
        } else {
            tui.TuiPut(ui.t, area.x + column, area.y + row, BORDER_LIGHT[piece], rest_style)
        }
    }
    return {area.x + 2, area.y + 2, max(area.width - 4, 0), max(area.height - 3, 0)}
}

@(test)
BorderProgressTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 12)
    defer UiRigDestroy(rig)

    // nothing done: a light rounded box; the inside is two in from the sides, two down
    UiRigBegin(rig)
    inside: tui.Rect = BorderProgress(&rig.ui, {0, 0, 10, 4}, 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "╭────────╮")
    testing.expect_value(t, UiRigRow(rig, 1), "│        │")
    testing.expect_value(t, UiRigRow(rig, 3), "╰────────╯")
    testing.expect_value(t, inside, tui.Rect{2, 2, 6, 1})
    testing.expect(t, .DIM in UiRigCell(rig, 0, 0).style.attrs)

    // 14 of the 24 steps: the top row and the right side are heavy, then the bottom from the right
    UiRigBegin(rig)
    BorderProgress(&rig.ui, {0, 0, 10, 4}, 0.6)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "┏━━━━━━━━┓")
    testing.expect_value(t, UiRigRow(rig, 1), "│        ┃")
    testing.expect_value(t, UiRigRow(rig, 3), "╰───────━┛")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.success.fg)

    // done: all heavy; too small: nothing drawn
    UiRigBegin(rig)
    BorderProgress(&rig.ui, {0, 0, 10, 4}, 1, {name = "Install"})
    small: tui.Rect = BorderProgress(&rig.ui, {20, 0, 2, 5}, 1)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "┃        ┃")
    testing.expect_value(t, UiRigRow(rig, 3), "┗━━━━━━━━┛")
    testing.expect_value(t, small, tui.Rect{20, 0, 2, 5})
    node, ok := UiAccessFind(&rig.ui, .GAUGE, "Install")
    testing.expect(t, ok && node.value == 1)
}
