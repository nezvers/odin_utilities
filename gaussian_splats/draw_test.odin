#+build !js
package splats

import "core:testing"

clear_pixels :: proc(pixels: []u8, grey: u8) {
    for i in 0 ..< len(pixels) / 4 {
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = grey, grey, grey, 255
    }
}

@(test)
draw_blends_back_to_front_and_leaves_the_far_pixels :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    // Two opaque splats at the same place: red far, green near. Drawn far to near the middle pixel is green.
    red: Splat = SplatMake({0, 0, -2}, {1, 1, 1}, {255, 0, 0, 255}, {1, 0, 0, 0})
    green: Splat = SplatMake({0, 0, 2}, {1, 1, 1}, {0, 255, 0, 255}, {1, 0, 0, 0})
    scene: [2]Splat = {green, red}
    projected: [2]Projected
    testing.expect_value(t, SplatsProject(scene[:], view, projected[:]), 2)
    order: [2]u32
    keys: [2]u16
    counts: [SORT_BUCKETS]u32
    SplatsSort(projected[:], order[:], keys[:], &counts)
    testing.expect_value(t, order, [2]u32{1, 0})   // the red one (input 1) is farther: first
    pixels: [64 * 36 * 4]u8
    clear_pixels(pixels[:], 10)
    blended: int = SplatsDraw(projected[:], order[:], pixels[:], 64, 36)
    testing.expect(t, blended > 100)
    middle: int = (18 * 64 + 32) * 4
    testing.expect(t, pixels[middle + 1] > 240 && pixels[middle] < 20, "the near green splat covers the far red one")
    corner: int = 0
    testing.expect(t, pixels[corner] == 10 && pixels[corner + 1] == 10 && pixels[corner + 2] == 10, "pixels outside every splat keep the background")
    // The wrong order gives the other colour: the order is what the sort is for.
    clear_pixels(pixels[:], 10)
    SplatsDraw(projected[:], {0, 1}, pixels[:], 64, 36)
    testing.expect(t, pixels[middle] > 240 && pixels[middle + 1] < 20)
}

@(test)
draw_clips_to_the_buffer_and_blends_by_opacity :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    half: Splat = SplatMake({0, 0, 0}, {0.3, 0.3, 0.3}, {200, 200, 200, 128}, {1, 0, 0, 0})
    edge: Splat = SplatMake({1.2, 0, 0}, {0.5, 0.5, 0.5}, {200, 0, 0, 255}, {1, 0, 0, 0})   // reaches over the right edge of the buffer
    scene: [2]Splat = {half, edge}
    projected: [2]Projected
    n: int = SplatsProject(scene[:], view, projected[:])
    testing.expect_value(t, n, 2)
    pixels: [64 * 36 * 4]u8
    clear_pixels(pixels[:], 0)
    SplatsDraw(projected[:n], {0, 1}, pixels[:], 64, 36)
    middle: int = (18 * 64 + 32) * 4
    // About half of 200 at the centre of a half opaque splat (the falloff is 1 there).
    testing.expect(t, abs(int(pixels[middle]) - 100) <= 3, "half opacity gives half the colour")
}
