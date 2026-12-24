package widgets

import "core:testing"
import tui ".."

// An image from pixels of the caller, drawn with half blocks: every cell shows two pixels above each other as `▀` with the upper one in the
// foreground color and the lower one in the background color. Terminal cells are about twice as tall as wide, so a cell holds a square pair of
// pixels and the picture keeps its proportions. The image is scaled to the cells with nearest neighbor sampling, nothing is allocated or kept.
//
// With `ImageOptions.graphics` set to sixel or kitty (and a buffer for the encoding) the picture is sent to the terminal as real pixels through
// `tui.TuiRaw` (image_graphics.odin); half blocks work in every terminal with true color and are the fallback.

// Pixels to show: rows from the top, 3 (RGB) or 4 (RGBA) bytes per pixel, no padding. They stay yours and must be there whenever the image is drawn.
Image :: struct {
    pixels: []u8,
    width: int,
    height: int,
    channels: int,                                       // 3 or 4 (0: 4)
}

ImageOptions :: struct {
    name: string,                                        // what a screen reader calls the picture (its description); "" is "Image"
    // Under pixels that are not opaque. With an RGB color the picture is blended with it and fills its cells; with the default color a pixel that
    // is more than half transparent shows the terminal's own background, and a cell with two such pixels is not touched at all.
    background: tui.Color,
    stretch: bool,                                           // fill the area, ignoring the proportions of the image
    shrink_only: bool,                                       // never draw larger than one pixel per half cell (small icons stay small)
    graphics: Graphics,                                      // real pixels: sixel, kitty, or AUTO (what the terminal answered to the query at the start)
    buffer: []u8,                                            // where the pixels are encoded for `graphics` (kept while the frame is presented); too small: half blocks
    cell_width: int,                                         // pixels of a terminal cell, for sixel (0: what the terminal said, else 10 x 20)
    cell_height: int,
    graphics_id: int,                                        // kitty: the id of this picture, different for pictures shown together (0: 1)
}

// The bytes per pixel the image has.
ImageChannels :: proc(image: ^Image) -> int {
    return 3 if image.channels == 3 else 4
}

// Whether the image has all the pixels its size says.
ImageValid :: proc(image: ^Image) -> bool {
    return image.width > 0 && image.height > 0 && len(image.pixels) >= image.width * image.height * ImageChannels(image)
}

// The pixel at (x, y) as red, green, blue, alpha (a blank pixel outside the image or when the image is not valid).
ImagePixel :: proc(image: ^Image, x: int, y: int) -> [4]u8 {
    if !ImageValid(image) || x < 0 || y < 0 || x >= image.width || y >= image.height {
        return {}
    }
    channels: int = ImageChannels(image)
    at: int = (y * image.width + x) * channels
    return {image.pixels[at], image.pixels[at + 1], image.pixels[at + 2], image.pixels[at + 3] if channels == 4 else 255}
}

// The cells the image takes in `max_columns` x `max_rows` cells: as large as fits with its proportions kept (0 x 0 when it is not valid or
// there is no room).
ImageFit :: proc(image: ^Image, max_columns: int, max_rows: int, options: ImageOptions = {}) -> (columns: int, rows: int) {
    if !ImageValid(image) || max_columns <= 0 || max_rows <= 0 {
        return 0, 0
    }
    w: int = image.width
    h: int = image.height
    if options.stretch {
        columns, rows = max_columns, max_rows
    } else if max_columns * h <= max_rows * 2 * w {
        columns = max_columns
        rows = (max_columns * h + w) / (2 * w)          // rounded
    } else {
        rows = max_rows
        columns = (max_rows * 2 * w + h / 2) / h
    }
    if options.shrink_only {
        columns = min(columns, w)
        rows = min(rows, (h + 1) / 2)
    }
    return clamp(columns, 1, max_columns), clamp(rows, 1, max_rows)
}

// Draws the image as large as fits in `area`, centered. Returns the cells it covers (an empty rectangle when nothing was drawn). Cells outside
// the clip are not computed.
ImageDraw :: proc(ui: ^Ui, area: tui.Rect, image: ^Image, options: ImageOptions = {}) -> (drawn: tui.Rect) {
    columns, rows := ImageFit(image, area.width, area.height, options)
    if columns == 0 {
        return {area.x, area.y, 0, 0}
    }
    drawn = {area.x + (area.width - columns) / 2, area.y + (area.height - rows) / 2, columns, rows}
    UiAccess(ui, {role = .CHART, name = options.name if options.name != "" else "Image", rect = drawn})
    if options.graphics != .NONE && len(options.buffer) > 0 && ImageDrawPixels(ui, drawn, image, options) {
        return drawn
    }
    visible: tui.Rect = tui.TuiRectIntersect(drawn, tui.TuiClipRect(ui.t))
    scaled_height: int = rows * 2
    for y in visible.y ..< visible.y + visible.height {
        for x in visible.x ..< visible.x + visible.width {
            cx: int = x - drawn.x
            cy: int = y - drawn.y
            top, top_shown := ImageColor(ImagePixel(image, ImageSample(cx, columns, image.width), ImageSample(cy * 2, scaled_height, image.height)), options.background)
            bottom, bottom_shown := ImageColor(ImagePixel(image, ImageSample(cx, columns, image.width), ImageSample(cy * 2 + 1, scaled_height, image.height)), options.background)
            if top_shown || bottom_shown {
                tui.TuiPut(ui.t, x, y, '▀', {fg = top, bg = bottom})
            }
        }
    }
    return drawn
}

// The picture as pixels through the raw channel; false when it cannot (no room in the buffer, outside the clip): half blocks then.
@(private)
ImageDrawPixels :: proc(ui: ^Ui, drawn: tui.Rect, image: ^Image, options: ImageOptions) -> bool {
    info: tui.Terminal = tui.TuiTerminal(ui.t)
    graphics: Graphics = options.graphics
    if graphics == .AUTO {
        graphics = .KITTY if info.kitty_graphics else (.SIXEL if info.sixel else .NONE)
    }
    if graphics == .NONE {
        return false
    }
    cell_width: int = options.cell_width if options.cell_width > 0 else (info.cell_width if info.cell_width > 0 else 10)
    cell_height: int = options.cell_height if options.cell_height > 0 else (info.cell_height if info.cell_height > 0 else 20)
    id: int = options.graphics_id if options.graphics_id > 0 else 1
    // the version: what makes the picture another one (the pixels, the cells, the protocol)
    hash: u64 = 14695981039346656037
    for b in image.pixels[:image.width * image.height * ImageChannels(image)] {
        hash = (hash ~ u64(b)) * 1099511628211
    }
    for value in ([?]int{image.width, image.height, drawn.width, drawn.height, int(graphics), cell_width, cell_height, id}) {
        hash = (hash ~ u64(value)) * 1099511628211
    }
    erase: string
    if graphics == .KITTY {
        erase_buffer: [32]u8
        erase = ImageKittyErase(id, erase_buffer[:])
    }
    if tui.TuiRawKept(ui.t, drawn, hash) {
        return tui.TuiRaw(ui.t, drawn, hash, nil, erase)
    }
    data: []u8
    ok: bool
    switch graphics {
    case .KITTY:
        data, ok = ImageEncodeKitty(image, drawn.width, drawn.height, id, options.buffer)
    case .SIXEL:
        data, ok = ImageEncodeSixel(image, drawn.width, drawn.height, cell_width, cell_height, options.buffer)
    case .NONE, .AUTO:
    }
    return ok && tui.TuiRaw(ui.t, drawn, hash, data, erase)
}

// The source pixel under the center of target pixel `index` of `target` pixels.
@(private)
ImageSample :: proc(index: int, target: int, source: int) -> int {
    return min((2 * index + 1) * source / (2 * target), source - 1)
}

// A pixel as a cell color, and whether it is to be drawn at all (see ImageOptions.background).
@(private)
ImageColor :: proc(pixel: [4]u8, background: tui.Color) -> (color: tui.Color, shown: bool) {
    alpha: int = int(pixel.a)
    if background.kind == .RGB {
        // blended, rounded: 255 gives the pixel and 0 the background exactly
        mix :: proc(over: u8, under: u8, alpha: int) -> u8 {
            return u8((int(over) * alpha + int(under) * (255 - alpha) + 127) / 255)
        }
        return tui.TuiColorRgb(mix(pixel.r, background.r, alpha), mix(pixel.g, background.g, alpha), mix(pixel.b, background.b, alpha)), true
    }
    if alpha < 128 {
        return background, false
    }
    return tui.TuiColorRgb(pixel.r, pixel.g, pixel.b), true
}

@(test)
ImageTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 8)
    defer UiRigDestroy(rig)

    // 2x4 pixels: red, green / blue, white / black, yellow / transparent, gray
    pixels: [32]u8 = {
        255, 0, 0, 255, 0, 255, 0, 255,
        0, 0, 255, 255, 255, 255, 255, 255,
        0, 0, 0, 255, 255, 255, 0, 255,
        9, 9, 9, 0, 128, 128, 128, 255,
    }
    image: Image = {pixels = pixels[:], width = 2, height = 4}
    frame :: proc(rig: ^UiRig, area: tui.Rect, image: ^Image, options: ImageOptions = {}) -> tui.Rect {
        UiRigBegin(rig)
        drawn: tui.Rect = ImageDraw(&rig.ui, area, image, options)
        UiRigEnd(rig)
        return drawn
    }

    // one pixel per half cell: 2 columns x 2 rows, centered in the area
    drawn: tui.Rect = frame(rig, {0, 0, 2, 2}, &image)
    testing.expect_value(t, drawn, tui.Rect{0, 0, 2, 2})
    cell: tui.Cell = UiRigCell(rig, 0, 0)
    testing.expect_value(t, cell.character, '▀')
    testing.expect_value(t, cell.style.fg, tui.TuiColorRgb(255, 0, 0))
    testing.expect_value(t, cell.style.bg, tui.TuiColorRgb(0, 0, 255))
    testing.expect_value(t, UiRigCell(rig, 1, 0).style.fg, tui.TuiColorRgb(0, 255, 0))
    testing.expect_value(t, UiRigCell(rig, 1, 0).style.bg, tui.TuiColorRgb(255, 255, 255))
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, tui.TuiColorRgb(0, 0, 0))
    testing.expect_value(t, UiRigCell(rig, 1, 1).style.fg, tui.TuiColorRgb(255, 255, 0))
    // the transparent pixel shows the terminal background; its cell neighbor is drawn
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.bg, tui.COLOR_DEFAULT)
    testing.expect_value(t, UiRigCell(rig, 1, 1).style.bg, tui.TuiColorRgb(128, 128, 128))

    // proportions are kept and the picture is centered: 2x4 pixels in 10x8 cells is 8 rows (16 pixel rows) so 8 columns
    drawn = frame(rig, {0, 0, 10, 8}, &image)
    testing.expect_value(t, drawn, tui.Rect{1, 0, 8, 8})
    columns, rows := ImageFit(&image, 10, 8)
    testing.expect_value(t, columns, 8)
    testing.expect_value(t, rows, 8)
    columns, rows = ImageFit(&image, 10, 2)
    testing.expect_value(t, columns, 2)
    testing.expect_value(t, rows, 2)
    columns, rows = ImageFit(&image, 10, 8, {shrink_only = true})
    testing.expect_value(t, columns, 2)
    testing.expect_value(t, rows, 2)
    columns, rows = ImageFit(&image, 10, 3, {stretch = true})
    testing.expect_value(t, columns, 10)
    testing.expect_value(t, rows, 3)
    // scaled up by nearest neighbor: the top left block is all red
    frame(rig, {0, 0, 8, 8}, &image)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, tui.TuiColorRgb(255, 0, 0))
    testing.expect_value(t, UiRigCell(rig, 3, 1).style.bg, tui.TuiColorRgb(255, 0, 0))
    testing.expect_value(t, UiRigCell(rig, 4, 0).style.fg, tui.TuiColorRgb(0, 255, 0))

    // a background blends semi transparent pixels and fills a transparent one
    half: [4]u8 = {255, 255, 255, 128}
    solid: Image = {pixels = half[:], width = 1, height = 1}
    frame(rig, {0, 0, 1, 1}, &solid, {background = tui.TuiColorRgb(0, 0, 0)})
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, tui.TuiColorRgb(128, 128, 128))
    // with no background a pixel above half is drawn solid, and a cell of two transparent pixels is left alone
    UiRigBegin(rig)
    tui.TuiText(&rig.screen, 0, 0, "ab", {})
    clear: [4]u8 = {1, 2, 3, 0}
    nothing: Image = {pixels = clear[:], width = 1, height = 1}
    ImageDraw(&rig.ui, {0, 0, 2, 1}, &nothing)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "ab")
    // three bytes per pixel are opaque
    rgb: [3]u8 = {10, 20, 30}
    flat: Image = {pixels = rgb[:], width = 1, height = 1, channels = 3}
    frame(rig, {0, 0, 1, 1}, &flat)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, tui.TuiColorRgb(10, 20, 30))

    // edges: zero size, too few pixels, an empty image, a clip that cuts the picture
    testing.expect_value(t, frame(rig, {0, 0, 0, 5}, &image).width, 0)
    short: Image = {pixels = pixels[:10], width = 2, height = 4}
    testing.expect_value(t, frame(rig, {0, 0, 5, 5}, &short).width, 0)
    testing.expect_value(t, frame(rig, {0, 0, 5, 5}, &Image{}).height, 0)
    UiRigBegin(rig)
    tui.TuiClip(&rig.screen, {0, 0, 1, 1})
    ImageDraw(&rig.ui, {0, 0, 2, 2}, &image)
    tui.TuiClipEnd(&rig.screen)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 1, 0).character, ' ')
    testing.expect_value(t, UiRigCell(rig, 0, 0).character, '▀')
}

@(test)
ImageScriptTest :: proc(t: ^testing.T) {
    draw :: proc(ui: ^Ui, data: rawptr) {
        pixels: [16]u8 = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255}
        image: Image = {pixels = pixels[:], width = 2, height = 2}
        ImageDraw(ui, {1, 1, 6, 4}, &image, {name = "Flag"})
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 10, 6)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .CHART, "Flag")
            return ok && node.rect.width > 0 && node.rect.height > 0
        }, "the image lists the cells it covers"),
    }
    report: Report = ScriptRun(rig, script, draw)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
