package widgets

import "core:testing"
import tui ".."

// Real pixels for `Image`: the kitty graphics protocol (RGB(A) sent as base64 in chunks, the terminal scales it to the cells) and sixel (colors
// quantized to 3-3-2 bits, the picture scaled here to the pixels of the cells: sixel cannot scale). Both write into a buffer of the caller (`ImageOptions.buffer`)
// and fail, so that the image falls back to half blocks, when the buffer is too small. The bytes go to the terminal through `tui.TuiRaw`.
// Nothing asks the terminal whether it can show them: that is the program's choice (`ImageOptions.graphics`).

Graphics :: enum u8 {
    NONE,                                                // half blocks (every terminal with true color)
    SIXEL,
    KITTY,
    AUTO,                                                // what the terminal said it can (`tui.TuiTerminal`): kitty, else sixel, else half blocks
}

SIXEL_WIDTH_MAX :: 4096                                  // pixels of one picture row

@(private)
GraphicsWriter :: struct {
    buffer: []u8,
    length: int,
    ok: bool,
}

@(private)
GraphicsByte :: proc(w: ^GraphicsWriter, b: u8) {
    if w.length < len(w.buffer) {
        w.buffer[w.length] = b
        w.length += 1
    } else {
        w.ok = false
    }
}

@(private)
GraphicsText :: proc(w: ^GraphicsWriter, text: string) {
    for index in 0 ..< len(text) {
        GraphicsByte(w, text[index])
    }
}

@(private)
GraphicsNumber :: proc(w: ^GraphicsWriter, value: int) {
    digits: [20]u8
    count: int
    rest: int = max(value, 0)
    for {
        digits[count] = u8('0' + rest % 10)
        count += 1
        rest /= 10
        if rest == 0 {
            break
        }
    }
    for count > 0 {
        count -= 1
        GraphicsByte(w, digits[count])
    }
}

// What takes a kitty image away again (for `TuiRaw`'s erase).
ImageKittyErase :: proc(id: int, into: []u8) -> string {
    w: GraphicsWriter = {buffer = into, ok = true}
    GraphicsText(&w, "\x1b_Ga=d,d=I,i=")
    GraphicsNumber(&w, id)
    GraphicsText(&w, ",q=2\x1b\\")
    return string(into[:w.length])
}

KITTY_CHUNK :: 3072                                      // bytes of pixels per escape sequence (4096 characters of base64)

// The kitty graphics sequences for `image` in `columns` x `rows` cells, in `into`. The cursor does not move (C=1) and no answer is asked (q=2).
ImageEncodeKitty :: proc(image: ^Image, columns: int, rows: int, id: int, into: []u8) -> (data: []u8, ok: bool) {
    if !ImageValid(image) || columns <= 0 || rows <= 0 {
        return nil, false
    }
    channels: int = ImageChannels(image)
    total: int = image.width * image.height * channels
    w: GraphicsWriter = {buffer = into, ok = true}
    base64: string = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for from := 0; from < total; from += KITTY_CHUNK {
        to: int = min(from + KITTY_CHUNK, total)
        more: bool = to < total
        GraphicsText(&w, "\x1b_G")
        if from == 0 {
            GraphicsText(&w, "a=T,f=")
            GraphicsNumber(&w, 32 if channels == 4 else 24)
            GraphicsText(&w, ",s=")
            GraphicsNumber(&w, image.width)
            GraphicsText(&w, ",v=")
            GraphicsNumber(&w, image.height)
            GraphicsText(&w, ",c=")
            GraphicsNumber(&w, columns)
            GraphicsText(&w, ",r=")
            GraphicsNumber(&w, rows)
            GraphicsText(&w, ",i=")
            GraphicsNumber(&w, id)
            GraphicsText(&w, ",C=1,q=2,m=")
        } else {
            GraphicsText(&w, "q=2,m=")
        }
        GraphicsByte(&w, '1' if more else '0')
        GraphicsByte(&w, ';')
        for at := from; at < to; at += 3 {
            b0: int = int(image.pixels[at])
            b1: int = int(image.pixels[at + 1]) if at + 1 < to else 0
            b2: int = int(image.pixels[at + 2]) if at + 2 < to else 0
            group: int = b0 << 16 | b1 << 8 | b2
            GraphicsByte(&w, base64[group >> 18 & 63])
            GraphicsByte(&w, base64[group >> 12 & 63])
            GraphicsByte(&w, base64[group >> 6 & 63] if at + 1 < to else '=')
            GraphicsByte(&w, base64[group & 63] if at + 2 < to else '=')
        }
        GraphicsText(&w, "\x1b\\")
        if !w.ok {
            return nil, false
        }
    }
    return into[:w.length], w.ok
}

// A pixel of the picture scaled to `width` x `height`, as a 3-3-2 color index, or -1 for transparent.
@(private)
SixelColor :: proc(image: ^Image, x: int, y: int, width: int, height: int) -> int {
    pixel: [4]u8 = ImagePixel(image, ImageSample(x, width, image.width), ImageSample(y, height, image.height))
    if pixel.a < 128 {
        return -1
    }
    return int(pixel.r >> 5) << 5 | int(pixel.g >> 5) << 2 | int(pixel.b >> 6)
}

// The sixel picture of `image` scaled to `columns * cell_width` x `rows * cell_height` pixels, in `into`.
ImageEncodeSixel :: proc(image: ^Image, columns: int, rows: int, cell_width: int, cell_height: int, into: []u8) -> (data: []u8, ok: bool) {
    width: int = columns * cell_width
    height: int = rows * cell_height
    if !ImageValid(image) || width <= 0 || height <= 0 || width > SIXEL_WIDTH_MAX {
        return nil, false
    }
    w: GraphicsWriter = {buffer = into, ok = true}
    GraphicsText(&w, "\x1bP0;1;0q\"1;1;")
    GraphicsNumber(&w, width)
    GraphicsByte(&w, ';')
    GraphicsNumber(&w, height)
    // the palette: the colors the picture uses, in percent
    used: [256]bool
    for y in 0 ..< height {
        for x in 0 ..< width {
            if index := SixelColor(image, x, y, width, height); index >= 0 {
                used[index] = true
            }
        }
    }
    for index in 0 ..< 256 {
        if used[index] {
            GraphicsByte(&w, '#')
            GraphicsNumber(&w, index)
            GraphicsText(&w, ";2;")
            GraphicsNumber(&w, (index >> 5) * 100 / 7)
            GraphicsByte(&w, ';')
            GraphicsNumber(&w, (index >> 2 & 7) * 100 / 7)
            GraphicsByte(&w, ';')
            GraphicsNumber(&w, (index & 3) * 100 / 3)
        }
    }
    band: [SIXEL_WIDTH_MAX * 6]i16
    for top := 0; top < height; top += 6 {
        present: [256]bool
        for row in 0 ..< 6 {
            for x in 0 ..< width {
                color: int = -1
                if top + row < height {
                    color = SixelColor(image, x, top + row, width, height)
                }
                band[row * width + x] = i16(color)
                if color >= 0 {
                    present[color] = true
                }
            }
        }
        first: bool = true
        for color in 0 ..< 256 {
            if !present[color] {
                continue
            }
            if !first {
                GraphicsByte(&w, '$')                    // back to the left for the next color of the same band
            }
            first = false
            GraphicsByte(&w, '#')
            GraphicsNumber(&w, color)
            run: int
            last: u8
            for x in 0 ..< width + 1 {
                bits: u8
                if x < width {
                    for row in 0 ..< 6 {
                        if int(band[row * width + x]) == color {
                            bits |= 1 << uint(row)
                        }
                    }
                }
                character: u8 = 63 + bits
                if x < width && run > 0 && character == last {
                    run += 1
                    continue
                }
                if run > 3 {
                    GraphicsByte(&w, '!')
                    GraphicsNumber(&w, run)
                    GraphicsByte(&w, last)
                } else {
                    for _ in 0 ..< run {
                        GraphicsByte(&w, last)
                    }
                }
                run, last = 1, character
                if x == width {
                    run = 0
                }
            }
        }
        GraphicsByte(&w, '-')                            // next band
        if !w.ok {
            return nil, false
        }
    }
    GraphicsText(&w, "\x1b\\")
    return into[:w.length], w.ok
}

@(test)
ImageGraphicsTest :: proc(t: ^testing.T) {
    // 2x2 pixels: red, green / blue, transparent
    pixels: [16]u8 = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 9, 9, 9, 0}
    image: Image = {pixels = pixels[:], width = 2, height = 2}
    buffer: [512]u8
    data, ok := ImageEncodeKitty(&image, 2, 1, 7, buffer[:])
    testing.expect(t, ok)
    // 16 bytes of RGBA are one chunk
    testing.expect_value(t, string(data[:48]), "\x1b_Ga=T,f=32,s=2,v=2,c=2,r=1,i=7,C=1,q=2,m=0;/wAA")
    testing.expect_value(t, string(data[len(data) - 2:]), "\x1b\\")
    small: [20]u8
    _, ok = ImageEncodeKitty(&image, 2, 1, 7, small[:])
    testing.expect(t, !ok)
    erase: [32]u8
    testing.expect_value(t, ImageKittyErase(7, erase[:]), "\x1b_Ga=d,d=I,i=7,q=2\x1b\\")

    // sixel at 1 pixel per cell wide and 6 per cell tall: two colors in one band; the transparent pixel has no bits
    data, ok = ImageEncodeSixel(&image, 2, 1, 1, 6, buffer[:])
    testing.expect(t, ok)
    text: string = string(data)
    testing.expect(t, len(text) > 10 && text[:15] == "\x1bP0;1;0q\"1;1;2;6"[:15])
    testing.expect_value(t, text[len(text) - 3:], "-\x1b\\")
    _, ok = ImageEncodeSixel(&image, 2, 1, 1, 6, small[:])
    testing.expect(t, !ok)
}

@(test)
ImageRawTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 8)
    defer UiRigDestroy(rig)
    pixels: [16]u8 = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 9, 9, 9, 0}
    image: Image = {pixels = pixels[:], width = 2, height = 2}
    buffer: [1024]u8
    options: ImageOptions = {graphics = .KITTY, buffer = buffer[:], stretch = true}
    count :: proc(rig: ^UiRig, text: string) -> int {
        found: int
        data: string = string(rig.memory.written[:])
        for index in 0 ..< len(data) - len(text) + 1 {
            found += 1 if data[index:index + len(text)] == text else 0
        }
        return found
    }
    frame :: proc(rig: ^UiRig, image: ^Image, options: ImageOptions, cover: bool = false) {
        UiRigBegin(rig)
        ImageDraw(&rig.ui, {2, 1, 6, 3}, image, options)
        if cover {
            tui.TuiText(&rig.screen, 3, 2, "popup", {})
        }
        UiRigEnd(rig)                                    // presents
    }
    // the picture is encoded and sent once, however often the frame is drawn
    frame(rig, &image, options)
    frame(rig, &image, options)
    testing.expect_value(t, count(rig, "\x1b_Ga=T,f=32,s=2,v=2,c=6,r=3"), 1)
    // new pixels: sent again; something over it: taken away and not drawn over the popup
    pixels[0] = 1
    frame(rig, &image, options)
    testing.expect_value(t, count(rig, "\x1b_Ga=T,f=32,s=2,v=2,c=6,r=3"), 2)
    frame(rig, &image, options, cover = true)
    testing.expect_value(t, count(rig, "\x1b_Ga=T,f=32,s=2,v=2,c=6,r=3"), 2)
    testing.expect_value(t, count(rig, "\x1b_Ga=d,d=I,i=1,q=2\x1b\\"), 2)
    // no room in the buffer: half blocks
    small: [8]u8
    options.buffer = small[:]
    frame(rig, &image, options)
    testing.expect_value(t, UiRigCell(rig, 2, 1).character, '▀')
}

@(test)
ImageAutoTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 8)
    defer UiRigDestroy(rig)
    pixels: [16]u8 = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 9, 9, 9, 0}
    image: Image = {pixels = pixels[:], width = 2, height = 2}
    buffer: [1024]u8
    options: ImageOptions = {graphics = .AUTO, buffer = buffer[:], stretch = true}
    frame :: proc(rig: ^UiRig, image: ^Image, options: ImageOptions) {
        UiRigBegin(rig)
        ImageDraw(&rig.ui, {2, 1, 6, 3}, image, options)
        UiRigEnd(rig)                                    // presents
    }
    has :: proc(rig: ^UiRig, text: string) -> bool {
        data: string = string(rig.memory.written[:])
        for index in 0 ..< len(data) - len(text) + 1 {
            if data[index:index + len(text)] == text {
                return true
            }
        }
        return false
    }
    // the terminal has said nothing: half blocks
    frame(rig, &image, options)
    testing.expect_value(t, UiRigCell(rig, 2, 1).character, '▀')
    // sixel only: a sixel picture of 6 x 3 cells of 9 x 18 pixels
    tui.TuiFeedBytes(&rig.screen, transmute([]byte)string("\x1b[6;18;9t\x1b[?62;4c"))
    frame(rig, &image, options)
    testing.expect(t, has(rig, "\x1bP0;1;0q\"1;1;54;54"))
    // kitty graphics wins over sixel
    tui.TuiFeedBytes(&rig.screen, transmute([]byte)string("\x1b_Gi=31;OK\x1b\\"))
    options.stretch = false
    frame(rig, &image, options)
    testing.expect(t, has(rig, "\x1b_Ga=T,f=32,s=2,v=2,c=6,r=3") || has(rig, "\x1b_Ga=T,f=32,s=2,v=2,c=6,r=2") || has(rig, "\x1b_Ga=T,f=32,s=2,v=2,c=4,r=2"))
}
