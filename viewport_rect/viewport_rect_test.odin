#+build !js
package viewport_rect

import "core:testing"

// --- Tests ---

@(test)
test_viewport_ratios :: proc(t: ^testing.T) {
    testing.expect_value(t, Min(2, 3), f32(2))
    testing.expect_value(t, Max(2, 3), f32(3))

    testing.expect_value(t, ViewportGetAspectratioPixel({320, 180}, {1000, 700}), i32(3))
    testing.expect_value(t, ViewportGetAspectratioPixel({320, 180}, {800, 600}), i32(2))   // the tighter side decides
    testing.expect_value(t, ViewportGetAspectratioPixel({320, 180}, {100, 100}), i32(1))   // never below one pixel

    testing.expect_value(t, ViewportGetAspectratio({320, 180}, {800, 600}), f32(2.5))      // smooth scaling keeps the fraction
    testing.expect_value(t, ViewportGetAspectratio({320, 180}, {0, 0}), f32(0.001))   // never zero
}

@(test)
test_viewport_keep_aspect :: proc(t: ^testing.T) {
    original, scaled: Rect

    ViewportKeepAspectPixel(&original, &scaled, {320, 180}, {1000, 700})
    testing.expect_value(t, original, Rect{0, 0, 320, 180})
    testing.expect_value(t, scaled, Rect{20, 80, 960, 540})                                // centred, integer scale

    ViewportKeepAspect(&original, &scaled, {320, 180}, {800, 600})
    testing.expect_value(t, original, Rect{0, 0, 320, 180})
    testing.expect_value(t, scaled, Rect{0, 75, 800, 450})                                 // bars above and below
}

@(test)
test_viewport_keep_height :: proc(t: ^testing.T) {
    original, scaled: Rect

    ViewportKeepHeight(&original, &scaled, {320, 180}, {800, 600})
    testing.expect_value(t, original, Rect{0, 0, 320, 180})
    testing.expect_value(t, scaled, Rect{0, 75, 800, 450})

    ViewportKeepHeightPixel(&original, &scaled, {320, 180}, {1000, 700})                   // ratio 3
    testing.expect_value(t, original.h, f32(180))
    testing.expect_value(t, original.w, f32(333))                                          // the view grows sideways to fill the window
    testing.expect_value(t, scaled.h, f32(540))
    testing.expect_value(t, scaled.w, f32(999))
}

@(test)
test_viewport_keep_width :: proc(t: ^testing.T) {
    original, scaled: Rect

    ViewportKeepWidth(&original, &scaled, {320, 180}, {800, 600})
    testing.expect_value(t, original.w, f32(320))
    testing.expect_value(t, original.h, f32(240))                                          // grows downward to fill the window
    testing.expect_value(t, scaled, Rect{0, 0, 800, 600})

    ViewportKeepWidthPixel(&original, &scaled, {320, 180}, {800, 600})                     // ratio 2
    testing.expect_value(t, original, Rect{0, 0, 320, 300})
    testing.expect_value(t, scaled, Rect{80, 0, 640, 600})
}
