package ui_default

// A picture of the program with round corners (immediate_ui/image.odin), drawn with nothing but `painter.draw_texture`, so every glue has it: a corner is made of rows one pixel high, each as long as the
// curve leaves it, and the pixels the curve goes through are drawn one by one, as strong as they are covered. All of it is one texture, so it stays one batch: about 60 pieces for a radius of 8.
//
// Limits: the whole picture stands on whole pixels; the glue has to say how big the texture is (`painter.texture_size`) when the picture is all of it, else the corners are square; a texture that is
//     upside down in the kit (kit.TextureWrap with `flipped`) is not put right row by row: give it square corners.

import "core:math"
import ui ".."

// The radius of the corners a picture was declared with, in logical units
PictureRadius :: proc(theme: ^Theme, info: ^ui.DrawInfo) -> f32 {
    half: f32 = min(info.rect.z, info.rect.w) * 0.5
    switch ui.ImageCorners(info.cursor) {
    case .AUTO, .SQUARE: return 0
    case .THEME: return min(ThemeRadius(theme, info.rect, .CONTROL), half)
    case .RADIUS: return clamp(info.actual, 0, half)
    case .ROUND: return half
    }
    return 0
}

// How much of the pixel `x`, `y` (counted from the corner of the picture) is inside of a corner of `radius` pixels
PictureCover :: proc(radius: f32, x: int, y: int) -> f32 {
    away: ui.Vec2 = {max(radius - f32(x) - 0.5, 0), max(radius - f32(y) - 0.5, 0)}
    return clamp(radius - math.sqrt(away.x * away.x + away.y * away.y) + 0.5, 0, 1)
}

// Draws the part `source` of a texture (zero size: all of it) with round corners
PictureRounded :: proc(painter: ^Painter, texture: u32, source: ui.Rect, rect: ui.Rect, radius: f32, tint: ui.Color = {255, 255, 255, 255}) {
    from: ui.Rect = source
    if (from.z <= 0 || from.w <= 0) && painter.texture_size != nil {
        size: ui.Vec2 = painter.texture_size(painter, texture)
        from = {0, 0, size.x, size.y}
    }
    Piece :: struct {
        painter: ^Painter,
        texture: u32,
        from: ui.Rect,
        place: ui.Vec2,         // the corner of the picture on the screen, whole pixels
        count: [2]int,          // its size in pixels
        scale: f32,
        tint: ui.Color,
    }
    scale: f32 = PainterScale(painter)
    box: ui.Rect = PaintRect(painter, rect)
    place: ui.Vec2 = {math.floor(box.x + 0.5), math.floor(box.y + 0.5)}
    piece: Piece = {painter, texture, from, place, {int(math.floor(box.x + box.z + 0.5) - place.x), int(math.floor(box.y + box.w + 0.5) - place.y)}, scale, tint}
    width, height: int = piece.count.x, piece.count.y
    around: f32 = min(radius * scale, f32(min(width, height)) * 0.5)
    if around <= 0.5 || from.z <= 0 || from.w <= 0 {
        painter.draw_texture(painter, texture, source, rect, tint)
        return
    }
    draw :: proc(piece: ^Piece, x: int, y: int, width: int, height: int, cover: f32 = 1) {
        if width <= 0 || height <= 0 { return }
        color: ui.Color = piece.tint
        color.a = u8(f32(color.a) * cover + 0.5)
        if color.a == 0 { return }
        step: ui.Vec2 = {piece.from.z / f32(piece.count.x), piece.from.w / f32(piece.count.y)}
        part: ui.Rect = {piece.from.x + f32(x) * step.x, piece.from.y + f32(y) * step.y, f32(width) * step.x, f32(height) * step.y}
        corner: ui.Vec2 = (piece.place + {f32(x), f32(y)} - piece.painter.offset) / piece.scale
        piece.painter.draw_texture(piece.painter, piece.texture, part, {corner.x, corner.y, f32(width) / piece.scale, f32(height) / piece.scale}, color)
    }
    rows: int = min(int(math.ceil(around)), height / 2)
    for row in 0 ..< rows {
        below: int = height - 1 - row
        x: int = 0
        for x < width / 2 {
            cover: f32 = PictureCover(around, x, row)
            if cover > 0.998 { break }
            for y in ([2]int{row, below}) {
                draw(&piece, x, y, 1, 1, cover)
                draw(&piece, width - 1 - x, y, 1, 1, cover)
            }
            x += 1
        }
        draw(&piece, x, row, width - 2 * x, 1)
        draw(&piece, x, below, width - 2 * x, 1)
    }
    draw(&piece, 0, rows, width, height - 2 * rows)
}
