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
