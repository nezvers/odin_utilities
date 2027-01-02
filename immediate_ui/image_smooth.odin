package ui

// Smaller copies of a picture (mipmaps), for one that is shown much smaller than it is: a graphics card looks at four pixels of a texture per pixel of the screen, so a picture at a tenth of its size
// shows one pixel of a hundred and its thin lines break up. With the copies it blends the two that are nearest to the size shown.
//
//     texture := ui_raylib.TextureSmooth(rgba, 1024, 1024)      // also in ui_karl2d; the same as ImageMipmaps and an upload
//     logo := ui.Image{texture = ui_raylib.TextureRegister(texture), size = {96, 96}, name = "The logo"}
//
// The generators of the frameworks are not used: they count the color of pixels nobody sees, which is black in most files, and a logo gets a dark rim. Here a pixel counts as much as it is opaque,
// and the pixels that are not seen take the color of what is beside them.
//
// Limits: 8 bits RGBA, not premultiplied; the copies cost a third more memory and are made once (not for a video); a picture that shares its texture with others (`Image.source`) gets a bit of its
//     neighbors when it is shown much smaller: give it a texture of its own.

IMAGE_MIPMAPS :: 16         // enough for a side of 32768 pixels

// How many copies there are, the picture itself is the first, the last one is a single pixel
ImageMipmapCount :: proc(width: int, height: int) -> int {
    count: int = 1
    for side: int = max(width, height); side > 1; side /= 2 { count += 1 }
    return count
}

// The size of a copy (0: the picture): half of the one before it, rounded down
ImageMipmapSize :: proc(width: int, height: int, level: int) -> [2]int {
    return {max(width >> uint(level), 1), max(height >> uint(level), 1)}
}

// The bytes of the picture and all of its copies, one after the other
ImageMipmapBytes :: proc(width: int, height: int) -> int {
    bytes: int = 0
    for level in 0 ..< ImageMipmapCount(width, height) {
        size: [2]int = ImageMipmapSize(width, height, level)
        bytes += size.x * size.y * 4
    }
    return bytes
}

// Writes the picture (`rgba`, top row first) and its copies into `buffer` (ImageMipmapBytes) and says how many there are. 0: the buffer or `rgba` is too small.
ImageMipmaps :: proc(rgba: []u8, width: int, height: int, buffer: []u8) -> int {
    if width <= 0 || height <= 0 || len(rgba) < width * height * 4 || len(buffer) < ImageMipmapBytes(width, height) { return 0 }
    count: int = ImageMipmapCount(width, height)
    copy(buffer, rgba[:width * height * 4])
    at: int = 0
    for level in 1 ..< count {
        from: [2]int = ImageMipmapSize(width, height, level - 1)
        to: [2]int = ImageMipmapSize(width, height, level)
        next: int = at + from.x * from.y * 4
        mipmapHalve(buffer[at:next], from, buffer[next:next + to.x * to.y * 4], to)
        at = next
    }
    // from the smallest to the picture itself: what is not seen takes its color from the smaller copy, for the card mixes the colors of neighbors without asking if they are seen
    for level: int = count - 1; level > 0; level -= 1 {
        small: [2]int = ImageMipmapSize(width, height, level)
        large: [2]int = ImageMipmapSize(width, height, level - 1)
        before: int = at - large.x * large.y * 4
        for y in 0 ..< large.y {
            for x in 0 ..< large.x {
                pixel: []u8 = buffer[before + (y * large.x + x) * 4:][:4]
                if pixel[3] != 0 { continue }
                copy(pixel[:3], buffer[at + (min(y / 2, small.y - 1) * small.x + min(x / 2, small.x - 1)) * 4:][:3])
            }
        }
        at = before
    }
    return count
}

// Each pixel is the average of what it covers, also of a side with an odd number of pixels (then it covers parts of three). A side of n pixels is n * m steps long, with m pixels on the other side.
@(private)
mipmapHalve :: proc(from: []u8, from_size: [2]int, to: []u8, to_size: [2]int) {
    for y in 0 ..< to_size.y {
        top, bottom: int = y * from_size.y, (y + 1) * from_size.y
        for x in 0 ..< to_size.x {
            left, right: int = x * from_size.x, (x + 1) * from_size.x
            color: [3]u64
            alpha: u64
            for row: int = top / to_size.y; row * to_size.y < bottom; row += 1 {
                high: int = min(bottom, (row + 1) * to_size.y) - max(top, row * to_size.y)
                for column: int = left / to_size.x; column * to_size.x < right; column += 1 {
                    wide: int = min(right, (column + 1) * to_size.x) - max(left, column * to_size.x)
                    pixel: []u8 = from[(row * from_size.x + column) * 4:][:4]
                    weight: u64 = u64(high * wide) * u64(pixel[3])
                    alpha += weight
                    for i in 0 ..< 3 { color[i] += weight * u64(pixel[i]) }
                }
            }
            result: []u8 = to[(y * to_size.x + x) * 4:][:4]
            area: u64 = u64(from_size.x * from_size.y)
            result[0], result[1], result[2], result[3] = 0, 0, 0, u8((alpha + area / 2) / area)
            if alpha > 0 { for i in 0 ..< 3 { result[i] = u8((color[i] + alpha / 2) / alpha) } }
        }
    }
}
