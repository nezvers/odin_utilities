#+build !js
package splats

import "core:testing"

@(test)
cast_select_keeps_what_can_shade_the_view :: proc(t: ^testing.T) {
    // the camera at the origin looks along -z (identity view), 90 degrees, 1 to 50 deep, the sun straight above
    all: [4]Splat
    all[0] = SplatMake([]f32{0, 0, -10}, []f32{0.1, 0.1, 0.1}, {200, 200, 200, 255}, {1, 0, 0, 0})   // in the view
    all[1] = SplatMake([]f32{0, 30, -10}, []f32{0.1, 0.1, 0.1}, {200, 200, 200, 255}, {1, 0, 0, 0})  // above the view: its ray falls into it
    all[2] = SplatMake([]f32{200, 0, -10}, []f32{0.1, 0.1, 0.1}, {200, 200, 200, 255}, {1, 0, 0, 0}) // far to the side: the ray falls beside the view
    all[3] = SplatMake([]f32{0, 0, 20}, []f32{0.1, 0.1, 0.1}, {200, 200, 200, 255}, {1, 0, 0, 0})    // behind the camera
    out: [4]Splat
    identity: matrix[4, 4]f32 = 1
    kept := CastSelect(all[:], identity, 1, 1, 1, 50, {0, 1, 0}, 60, out[:])
    testing.expect_value(t, len(kept), 2)
    // the splat above the view (30 up, its ray falls 60 deep): a floor at 28 ends the ray 2 below the splat, before it reaches the view
    short := CastSelect(all[:], identity, 1, 1, 1, 50, {0, 1, 0}, 60, out[:], 28)
    testing.expect_value(t, len(short), 1)
    if len(kept) == 2 {
        testing.expect_value(t, kept[0].position, all[0].position)
        testing.expect_value(t, kept[1].position, all[1].position)
    }
}
