#+build !js
package ui_default

import "core:testing"
import ui ".."

@(private="file")
SIDE :: 64

// Adds up how strongly each pixel of a small screen was drawn, and notes a piece that shows another part of the texture than the place it is drawn at
@(private="file")
Screen :: struct {
    cover: [SIDE * SIDE]f32,
    moved: bool,
    pieces: int,
    from: ui.Rect,      // where the picture is on the screen: the texture is twice as big
}

@(private="file")
paint :: proc(painter: ^Painter, texture: u32, source: ui.Rect, destination: ui.Rect, tint: ui.Color) {
    screen: ^Screen = cast(^Screen)painter.user
    box: ui.Rect = PaintRect(painter, destination)
    screen.pieces += 1
    expected: ui.Rect = {(box.x - screen.from.x) * 2, (box.y - screen.from.y) * 2, box.z * 2, box.w * 2}
    for axis in 0 ..< 4 { if abs(source[axis] - expected[axis]) > 0.01 { screen.moved = true } }
    for y in 0 ..< SIDE {
        for x in 0 ..< SIDE {
            center: ui.Vec2 = {f32(x) + 0.5, f32(y) + 0.5}
            if center.x >= box.x && center.x < box.x + box.z && center.y >= box.y && center.y < box.y + box.w { screen.cover[y * SIDE + x] += f32(tint.a) / 255 }
        }
    }
}

// Every pixel is drawn once, as strong as it is inside of the corner, at any scale, in even and odd sizes
@(test)
test_a_round_picture_covers_every_pixel_once :: proc(t: ^testing.T) {
    painter: ^Painter = new(Painter)
    defer free(painter)
    screen: ^Screen = new(Screen)
    defer free(screen)
    painter.user, painter.draw_texture = screen, paint
    Case :: struct { rect: ui.Rect, radius: f32, scale: f32 }
    for test in ([]Case{{{4, 6, 40, 20}, 8, 1}, {{3, 2, 31, 31}, 100, 1}, {{4, 4, 24, 16}, 6, 2}, {{3, 5, 30, 21}, 7, 1.25}, {{1, 1, 50, 9}, 4.5, 1}}) {
        screen^ = {}
        painter.scale = test.scale
        box: ui.Rect = PaintRect(painter, test.rect)
        left, top: int = int(box.x + 0.5), int(box.y + 0.5)
        width, height: int = int(box.x + box.z + 0.5) - left, int(box.y + box.w + 0.5) - top
        screen.from = {f32(left), f32(top), f32(width), f32(height)}
        PictureRounded(painter, 1, {0, 0, f32(width) * 2, f32(height) * 2}, test.rect, test.radius)
        testing.expectf(t, !screen.moved, "%v: a piece shows another part of the picture", test)
        radius: f32 = min(test.radius * test.scale, f32(min(width, height)) * 0.5)
        wrong: int
        for y in 0 ..< SIDE {
            for x in 0 ..< SIDE {
                wanted: f32
                if x >= left && x < left + width && y >= top && y < top + height {
                    wanted = PictureCover(radius, min(x - left, left + width - 1 - x), min(y - top, top + height - 1 - y))
                }
                if abs(screen.cover[y * SIDE + x] - wanted) > 0.01 { wrong += 1 }
            }
        }
        testing.expectf(t, wrong == 0, "%v: %d pixels", test, wrong)
        testing.expectf(t, screen.cover[top * SIDE + left] < 0.5, "%v: the corner is there", test)
    }
}

@(test)
test_a_picture_without_a_radius_or_a_known_size_is_drawn_whole :: proc(t: ^testing.T) {
    painter: ^Painter = new(Painter)
    defer free(painter)
    screen: ^Screen = new(Screen)
    defer free(screen)
    painter.user, painter.draw_texture = screen, paint
    PictureRounded(painter, 1, {0, 0, 20, 20}, {0, 0, 10, 10}, 0)
    testing.expect_value(t, screen.pieces, 1)
    PictureRounded(painter, 1, {}, {0, 0, 10, 10}, 4)           // all of a texture of which the glue does not say the size
    testing.expect_value(t, screen.pieces, 2)
    screen^ = {from = {0, 0, 10, 10}}
    painter.texture_size = proc(painter: ^Painter, texture: u32) -> ui.Vec2 { return {20, 20} }
    PictureRounded(painter, 1, {}, {0, 0, 10, 10}, 4)
    testing.expect(t, screen.pieces > 2 && !screen.moved)
}

@(test)
test_the_corners_of_a_picture_follow_the_theme_or_the_program :: proc(t: ^testing.T) {
    theme: Theme = THEME_DARK
    info: ui.DrawInfo = {rect = {0, 0, 60, 40}, actual = 12}
    radius :: proc(theme: ^Theme, info: ^ui.DrawInfo, corners: ui.ImageCorners) -> f32 {
        info.cursor = int(corners)
        return PictureRadius(theme, info)
    }
    testing.expect_value(t, radius(&theme, &info, .AUTO), 0)
    testing.expect_value(t, radius(&theme, &info, .SQUARE), 0)
    testing.expect_value(t, radius(&theme, &info, .RADIUS), 12)
    testing.expect_value(t, radius(&theme, &info, .ROUND), 20)
    testing.expect_value(t, radius(&theme, &info, .THEME), ThemeRadius(&theme, info.rect, .CONTROL))
    theme.rounding = 0
    testing.expect(t, radius(&theme, &info, .THEME) < 0.5)          // a theme with sharp controls
    info.actual = 1000
    testing.expect_value(t, radius(&theme, &info, .RADIUS), 20)
}
