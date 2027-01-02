#+build !js
package ui

import "core:testing"

@(test)
test_a_picture_keeps_its_shape_in_the_room_it_has :: proc(t: ^testing.T) {
    wide: Image = {texture = 1, size = {640, 360}}
    testing.expect_value(t, ImageSize(wide), Vec2{640, 360})
    testing.expect_value(t, ImageSize(wide, {320, 0}), Vec2{320, 180})
    testing.expect_value(t, ImageSize(wide, {320, 90}), Vec2{160, 90})
    testing.expect_value(t, ImageSize(wide, {2000, 2000}), Vec2{640, 360})               // never bigger than it is
    testing.expect_value(t, ImageSize({texture = 1, source = {64, 0, 32, 16}}), Vec2{32, 16})
    testing.expect_value(t, ImageSize({texture = 1}, {100, 100}), Vec2{})
    testing.expect_value(t, ImageSize({texture = 1, size = {1000, 2}}, {100, 100}), Vec2{100, 1})     // a line stays one
}

@(test)
test_a_picture_is_declared_when_there_is_one :: proc(t: ^testing.T) {
    Test :: struct { storage: Storage(64, 128, 32, 1024), ctx: Context, style: Style }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = DEFAULT_METRICS}
    UiInit(&test.ctx, &test.storage, proc(ctx: ^Context, text: string, font_size: f32) -> Vec2 { return {f32(len(text)) * font_size * 0.5, font_size} })
    UiBegin(&test.ctx, {}, 1.0 / 60, {800, 600}, &test.style)
    if UiWindow(&test.ctx, "window", {0, 0}, {Fixed(400), {}}) {
        UiImage(&test.ctx, {texture = 5, size = {64, 32}, source = {0, 0, 128, 64}, name = "a logo"})
        UiImage(&test.ctx, {size = {64, 32}, name = "not loaded"})
        UiImage(&test.ctx, {texture = 5, name = "no size"})
        UiImage(&test.ctx, {texture = 5, size = {8, 8}})                 // decoration: no name
    }
    UiEnd(&test.ctx)
    drawn: int
    for command in UiCommands(&test.ctx) {
        if command.kind != .DRAW || command.info.kind != .IMAGE { continue }
        drawn += 1
        if drawn > 1 { continue }
        testing.expect_value(t, command.info.texture, u32(5))
        testing.expect_value(t, command.info.source, Rect{0, 0, 128, 64})
        testing.expect_value(t, Vec2{command.info.rect.z, command.info.rect.w}, Vec2{64, 32})
    }
    testing.expect_value(t, drawn, 2)
    nodes: [16]AccessNode
    pictures: int
    for node in nodes[:UiAccessNodes(&test.ctx, nodes[:])] {
        if node.role != .IMAGE { continue }
        pictures += 1
        testing.expect_value(t, node.name, "a logo")
    }
    testing.expect_value(t, pictures, 1)
}

@(test)
test_the_smaller_copies_of_a_picture_are_its_averages :: proc(t: ^testing.T) {
    testing.expect_value(t, ImageMipmapCount(1, 1), 1)
    testing.expect_value(t, ImageMipmapCount(5, 2), 3)
    testing.expect_value(t, ImageMipmapBytes(5, 2), (10 + 2 + 1) * 4)
    buffer: [64]u8
    row: [20]u8          // five gray pixels: 0 100 200 50 250
    for gray, i in ([5]u8{0, 100, 200, 50, 250}) { row[i * 4 + 0], row[i * 4 + 1], row[i * 4 + 2], row[i * 4 + 3] = gray, gray, gray, 255 }
    testing.expect_value(t, ImageMipmaps(row[:], 5, 1, buffer[:]), 3)
    testing.expect_value(t, buffer[20], u8(80))       // (0 + 100 + 200 / 2) / 2.5
    testing.expect_value(t, buffer[24], u8(160))      // (200 / 2 + 50 + 250) / 2.5
    testing.expect_value(t, buffer[28], u8(120))      // the average of all
    testing.expect_value(t, buffer[31], u8(255))
    testing.expect_value(t, ImageMipmaps(row[:], 5, 1, buffer[:31]), 0)
    testing.expect_value(t, ImageMipmaps(row[:19], 5, 1, buffer[:]), 0)
}

@(test)
test_pixels_that_are_not_seen_do_not_darken_a_smaller_copy :: proc(t: ^testing.T) {
    rgba: [4 * 4 * 4]u8         // a red pixel in the corner, the others are black and transparent
    rgba[0], rgba[3] = 200, 255
    buffer: [(16 + 4 + 1) * 4]u8
    testing.expect_value(t, ImageMipmaps(rgba[:], 4, 4, buffer[:]), 3)
    testing.expect_value(t, [4]u8{buffer[64], buffer[65], buffer[66], buffer[67]}, [4]u8{200, 0, 0, 64})
    testing.expect_value(t, [4]u8{buffer[80], buffer[81], buffer[82], buffer[83]}, [4]u8{200, 0, 0, 16})
    for i in 0 ..< 21 { testing.expect_value(t, buffer[i * 4], u8(200)) }       // the hidden ones are red too, and still hidden
    for i in 1 ..< 16 { testing.expect_value(t, buffer[i * 4 + 3], u8(0)) }
}
