package widgets

import "core:testing"
import tui ".."

// A drawing surface of braille dots over `area`: each cell holds 2x4 dots, so it is `area.width * 2` dots wide and `area.height * 4` tall,
// with (0, 0) at the top left. Dots outside it are ignored.
//
// A cell has one color: the color of the last dot set in it. The default color is theme.accent.
//
//   bits: [40 * 10]u8                                   // one byte and one color per cell: the caller owns the dots
//   colors: [40 * 10]tui.Color
//   canvas, ok := CanvasInit(area, bits[:], colors[:])
//   CanvasLine(&canvas, 0, 0, canvas.width - 1, canvas.height - 1)
//   CanvasCircle(&canvas, canvas.width / 2, canvas.height / 2, 10, tui.TuiColorRgb(255, 140, 66), fill = true)
//   CanvasDraw(ui, &canvas)
Canvas :: struct {
    name: string,                                        // what a screen reader calls it; "" is "Canvas"
    area: tui.Rect,
    width, height: int,                                  // in dots
    bits: []u8,                                          // per cell, the braille dots set
    colors: []tui.Color,                                 // per cell
}

CANVAS_CROSSINGS_MAX :: 64                               // a filled polygon takes this many edge crossings per row (more are ignored)

// Braille dot layout (Unicode U+2800 block), as bits:
//   1 4      0x01 0x08
//   2 5      0x02 0x10
//   3 6      0x04 0x20
//   7 8      0x40 0x80
@(rodata)
BRAILLE_BIT := [4][2]u8{{0x01, 0x08}, {0x02, 0x10}, {0x04, 0x20}, {0x40, 0x80}}

// A canvas over `area` with the dots kept in `bits` and `colors` (each `area.width * area.height` long at least, cleared here). False when the
// storage is too small.
CanvasInit :: proc(area: tui.Rect, bits: []u8, colors: []tui.Color) -> (canvas: Canvas, ok: bool) {
    width, height: int = max(area.width, 0), max(area.height, 0)
    if len(bits) < width * height || len(colors) < width * height {
        return {}, false
    }
    canvas = {
        area = {area.x, area.y, width, height},
        width = width * 2,
        height = height * 4,
        bits = bits[:width * height],
        colors = colors[:width * height],
    }
    CanvasClear(&canvas)
    return canvas, true
}

// Every dot off.
CanvasClear :: proc(canvas: ^Canvas) {
    for &bits in canvas.bits {
        bits = 0
    }
    for &color in canvas.colors {
        color = {}
    }
}

CanvasSet :: proc(canvas: ^Canvas, x: int, y: int, color: tui.Color = {}) {
    if x < 0 || y < 0 || x >= canvas.width || y >= canvas.height {
        return
    }
    index: int = (y / 4) * canvas.area.width + x / 2
    canvas.bits[index] |= BRAILLE_BIT[y % 4][x % 2]
    canvas.colors[index] = color
}

// Clears the dot at (x, y). The cell keeps its color.
CanvasUnset :: proc(canvas: ^Canvas, x: int, y: int) {
    if x < 0 || y < 0 || x >= canvas.width || y >= canvas.height {
        return
    }
    canvas.bits[(y / 4) * canvas.area.width + x / 2] &~= BRAILLE_BIT[y % 4][x % 2]
}

// Whether the dot at (x, y) is set; false outside the canvas.
CanvasGet :: proc(canvas: ^Canvas, x: int, y: int) -> bool {
    if x < 0 || y < 0 || x >= canvas.width || y >= canvas.height {
        return false
    }
    return canvas.bits[(y / 4) * canvas.area.width + x / 2] & BRAILLE_BIT[y % 4][x % 2] != 0
}

// A straight line from (x0, y0) to (x1, y1), both ends included.
CanvasLine :: proc(canvas: ^Canvas, x0: int, y0: int, x1: int, y1: int, color: tui.Color = {}) {
    // Entirely on one side of the canvas: nothing to draw, and no walk along a long line that is off screen.
    if (x0 < 0 && x1 < 0) || (y0 < 0 && y1 < 0) || (x0 >= canvas.width && x1 >= canvas.width) || (y0 >= canvas.height && y1 >= canvas.height) {
        return
    }
    dx: int = abs(x1 - x0)
    dy: int = -abs(y1 - y0)
    sx: int = 1 if x0 < x1 else -1
    sy: int = 1 if y0 < y1 else -1
    err: int = dx + dy
    x, y: int = x0, y0
    for {
        CanvasSet(canvas, x, y, color)
        if x == x1 && y == y1 {
            break
        }
        e2: int = 2 * err
        if e2 >= dy {
            err += dy
            x += sx
        }
        if e2 <= dx {
            err += dx
            y += sy
        }
    }
}

// The `width` x `height` dot rectangle with its top left at (x, y): its outline, or every dot in it with `fill`.
CanvasRect :: proc(canvas: ^Canvas, x: int, y: int, width: int, height: int, color: tui.Color = {}, fill: bool = false) {
    if width <= 0 || height <= 0 {
        return
    }
    if fill {
        for yy in max(y, 0) ..< min(y + height, canvas.height) {
            for xx in max(x, 0) ..< min(x + width, canvas.width) {
                CanvasSet(canvas, xx, yy, color)
            }
        }
        return
    }
    right, bottom: int = x + width - 1, y + height - 1
    CanvasLine(canvas, x, y, right, y, color)
    CanvasLine(canvas, x, bottom, right, bottom, color)
    CanvasLine(canvas, x, y, x, bottom, color)
    CanvasLine(canvas, right, y, right, bottom, color)
}

// The circle of radius `radius` dots around (cx, cy): its outline, or the disc with `fill`. A dot is about square (a cell is 2 dots wide and 4
// tall, and about twice as tall as wide), so it looks round.
CanvasCircle :: proc(canvas: ^Canvas, cx: int, cy: int, radius: int, color: tui.Color = {}, fill: bool = false) {
    if radius < 0 {
        return
    }
    // Midpoint circle: walk one octant, mirror it into the other seven.
    x, y: int = radius, 0
    err: int = 1 - radius
    for x >= y {
        if fill {
            CanvasHLine(canvas, cx - x, cx + x, cy + y, color)
            CanvasHLine(canvas, cx - x, cx + x, cy - y, color)
            CanvasHLine(canvas, cx - y, cx + y, cy + x, color)
            CanvasHLine(canvas, cx - y, cx + y, cy - x, color)
        } else {
            CanvasSet(canvas, cx + x, cy + y, color)
            CanvasSet(canvas, cx - x, cy + y, color)
            CanvasSet(canvas, cx + x, cy - y, color)
            CanvasSet(canvas, cx - x, cy - y, color)
            CanvasSet(canvas, cx + y, cy + x, color)
            CanvasSet(canvas, cx - y, cy + x, color)
            CanvasSet(canvas, cx + y, cy - x, color)
            CanvasSet(canvas, cx - y, cy - x, color)
        }
        y += 1
        if err < 0 {
            err += 2 * y + 1
        } else {
            x -= 1
            err += 2 * (y - x) + 1
        }
    }
}

// The polygon through `points` (closed back to the first): its outline, or with `fill` its inside as well, by the even-odd rule, so a
// self-crossing star has a hole in the middle.
CanvasPolygon :: proc(canvas: ^Canvas, points: [][2]int, color: tui.Color = {}, fill: bool = false) {
    count: int = len(points)
    if count == 0 {
        return
    }
    if fill && count >= 3 {
        low, high: int = points[0].y, points[0].y
        for point in points {
            low, high = min(low, point.y), max(high, point.y)
        }
        crossings: [CANVAS_CROSSINGS_MAX]f64
        for y in max(low, 0) ..= min(high, canvas.height - 1) {
            // Where the center line of the row crosses each edge.
            line: f64 = f64(y) + 0.5
            found: int
            for index in 0 ..< count {
                a, b: [2]int = points[index], points[(index + 1) % count]
                ay, by: f64 = f64(a.y), f64(b.y)
                if (ay <= line) == (by <= line) || found == CANVAS_CROSSINGS_MAX {
                    continue                             // does not cross this row
                }
                at: f64 = f64(a.x) + (line - ay) / (by - ay) * f64(b.x - a.x)
                position: int = found                    // insertion sort: the list is short and nothing may allocate
                for position > 0 && crossings[position - 1] > at {
                    crossings[position] = crossings[position - 1]
                    position -= 1
                }
                crossings[position] = at
                found += 1
            }
            for pair := 0; pair + 1 < found; pair += 2 {
                CanvasHLine(canvas, int(crossings[pair] + 0.5), int(crossings[pair + 1] - 0.5), y, color)
            }
        }
    }
    for index in 0 ..< count {
        a, b: [2]int = points[index], points[(index + 1) % count]
        CanvasLine(canvas, a.x, a.y, b.x, b.y, color)
    }
}

// Puts the canvas on the screen. Empty cells are left as they were, so a canvas can be drawn over a background.
CanvasDraw :: proc(ui: ^Ui, canvas: ^Canvas) {
    UiAccess(ui, {role = .CHART, name = canvas.name if canvas.name != "" else "Canvas", rect = canvas.area})
    for row in 0 ..< canvas.area.height {
        for column in 0 ..< canvas.area.width {
            index: int = row * canvas.area.width + column
            bits: u8 = canvas.bits[index]
            if bits == 0 {
                continue
            }
            style: tui.Style = ui.theme.accent
            if canvas.colors[index].kind != .DEFAULT {
                style = {fg = canvas.colors[index]}
            }
            tui.TuiPut(ui.t, canvas.area.x + column, canvas.area.y + row, rune(0x2800) + rune(bits), style)
        }
    }
}

@(private = "file")
CanvasHLine :: proc(canvas: ^Canvas, x0: int, x1: int, y: int, color: tui.Color) {
    if y < 0 || y >= canvas.height {
        return
    }
    for x in max(x0, 0) ..= min(x1, canvas.width - 1) {
        CanvasSet(canvas, x, y, color)
    }
}

@(test)
CanvasTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    bits: [10 * 5]u8
    colors: [10 * 5]tui.Color
    canvas, ok := CanvasInit({2, 1, 10, 5}, bits[:], colors[:])
    testing.expect(t, ok)
    testing.expect_value(t, canvas.width, 20)
    testing.expect_value(t, canvas.height, 20)

    // single dots land in the right bit of the right cell: (0,0) is dot 1, (1,3) is dot 8
    CanvasSet(&canvas, 0, 0)
    CanvasSet(&canvas, 3, 3, tui.COLOR_RED)
    CanvasSet(&canvas, -1, 0)                            // outside: ignored
    CanvasSet(&canvas, 20, 0)
    CanvasSet(&canvas, 0, 20)
    testing.expect(t, CanvasGet(&canvas, 0, 0) && CanvasGet(&canvas, 3, 3))
    testing.expect(t, !CanvasGet(&canvas, 1, 0) && !CanvasGet(&canvas, -1, 0) && !CanvasGet(&canvas, 20, 0))
    UiRigBegin(rig)
    CanvasDraw(&rig.ui, &canvas)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "  ⠁⢀")
    testing.expect_value(t, UiRigCell(rig, 2, 1).style.fg, rig.ui.theme.accent.fg)
    testing.expect_value(t, UiRigCell(rig, 3, 1).style.fg, tui.COLOR_RED)
    CanvasUnset(&canvas, 0, 0)
    testing.expect(t, !CanvasGet(&canvas, 0, 0))

    // a diagonal line has both ends and is one dot per step; a horizontal one fills whole braille rows
    CanvasClear(&canvas)
    CanvasLine(&canvas, 0, 0, 7, 7)
    testing.expect(t, CanvasGet(&canvas, 0, 0) && CanvasGet(&canvas, 4, 4) && CanvasGet(&canvas, 7, 7) && !CanvasGet(&canvas, 7, 6))
    CanvasClear(&canvas)
    CanvasLine(&canvas, 0, 0, 3, 0)
    UiRigBegin(rig)
    CanvasDraw(&rig.ui, &canvas)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "  ⠉⠉")
    CanvasLine(&canvas, -100, -100, -5, -3)               // fully outside: nothing, and quick
    CanvasLine(&canvas, 100, 0, 5000, 90)

    // a rectangle: outline leaves the middle empty, fill does not
    CanvasClear(&canvas)
    CanvasRect(&canvas, 2, 2, 6, 6)
    testing.expect(t, CanvasGet(&canvas, 2, 2) && CanvasGet(&canvas, 7, 7) && CanvasGet(&canvas, 5, 2) && !CanvasGet(&canvas, 4, 4))
    CanvasRect(&canvas, 2, 2, 6, 6, fill = true)
    testing.expect(t, CanvasGet(&canvas, 4, 4))
    CanvasRect(&canvas, 0, 0, 0, 5)                       // empty: nothing

    // circles: the outline has the four extremes and not the middle, the disc has the middle; a part outside is cut
    CanvasClear(&canvas)
    CanvasCircle(&canvas, 10, 10, 6)
    testing.expect(t, CanvasGet(&canvas, 16, 10) && CanvasGet(&canvas, 4, 10) && CanvasGet(&canvas, 10, 4) && CanvasGet(&canvas, 10, 16) && !CanvasGet(&canvas, 10, 10))
    CanvasClear(&canvas)
    CanvasCircle(&canvas, 10, 10, 6, fill = true)
    testing.expect(t, CanvasGet(&canvas, 10, 10) && CanvasGet(&canvas, 13, 12) && !CanvasGet(&canvas, 17, 10))
    CanvasCircle(&canvas, 0, 0, 30, fill = true)         // covers everything, no write outside the storage
    testing.expect(t, CanvasGet(&canvas, 19, 19))
    CanvasCircle(&canvas, 5, 5, -1)

    // polygons: a triangle filled, a star by the even-odd rule has a hole in the middle
    CanvasClear(&canvas)
    triangle: [3][2]int = {{2, 2}, {12, 2}, {2, 12}}
    CanvasPolygon(&canvas, triangle[:], fill = true)
    testing.expect(t, CanvasGet(&canvas, 3, 3) && CanvasGet(&canvas, 6, 4) && !CanvasGet(&canvas, 10, 10))
    CanvasClear(&canvas)
    star: [5][2]int = {{10, 1}, {16, 18}, {1, 7}, {19, 7}, {4, 18}}
    CanvasPolygon(&canvas, star[:], fill = true)
    testing.expect(t, CanvasGet(&canvas, 10, 10) == false && CanvasGet(&canvas, 10, 3))
    CanvasPolygon(&canvas, nil)

    // storage that is too small is refused; a zero size canvas is fine and draws nothing
    small: [4]u8
    small_colors: [4]tui.Color
    _, too_small := CanvasInit({0, 0, 3, 3}, small[:], small_colors[:])
    testing.expect(t, !too_small)
    empty, empty_ok := CanvasInit({0, 0, 0, 3}, small[:], small_colors[:])
    testing.expect(t, empty_ok && empty.width == 0)
    UiRigBegin(rig)
    CanvasDraw(&rig.ui, &empty)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "")
}

@(test)
CanvasScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        bits: [40]u8,
        colors: [40]tui.Color,
    }
    program: ^Program = new(Program)
    defer free(program)
    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        canvas, _ := CanvasInit({1, 1, 8, 5}, program.bits[:], program.colors[:])
        canvas.name = "Plot"
        CanvasLine(&canvas, 0, 0, canvas.width - 1, canvas.height - 1)
        CanvasDraw(ui, &canvas)
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 12, 7)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .CHART, "Plot")
            return ok && node.rect == tui.Rect{1, 1, 8, 5}
        }, "the canvas lists its area"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
