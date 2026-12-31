package splats

// Which splats can shadow what the camera sees. A cloud casts into the sun's cascades whole (a splat out of the view still shades the ground
// in it), but most of a big cloud has no receiver: its light ray (from the splat, away from the sun, `reach` long) never enters the camera's
// frustum. `CastSelect` keeps the splats whose ray, widened by the splat's radius, touches the frustum; the others cost four cascades of
// quads for nothing. Conservative: a segment is dropped only when both ends lie outside the same frustum plane. `floor` is the height of the lowest
// receiver (the ground): a ray ends there, since nothing under it takes a shadow (without it a splat's ray runs the whole `reach` through the ground).

import "core:math"

CAST_SIGMAS :: 3.0   // the reach of a splat's Gaussian, in standard deviations: its axes are one

// `view` takes the world to the camera's space (it looks along -z, as the glue's frames), `tan_half_fov` is the vertical one, `to_sun` is the
// direction toward the sun. Returns the kept splats, written to the front of `out` (`len(out) >= len(all)`).
CastSelect :: proc(all: []Splat, view: matrix[4, 4]f32, tan_half_fov, aspect, near, far: f32, to_sun: [3]f32, reach: f32, out: []Splat, floor: f32 = -math.F32_MAX) -> []Splat {
    assert(len(out) >= len(all))
    sun_length: f32 = math.sqrt(to_sun.x * to_sun.x + to_sun.y * to_sun.y + to_sun.z * to_sun.z)
    if sun_length == 0 {
        copy(out, all)
        return out[:len(all)]
    }
    away: [3]f32 = -to_sun * (reach / sun_length)
    down: f32 = to_sun.y / sun_length   // how much of the ray's length falls in height
    tan_y: f32 = tan_half_fov
    tan_x: f32 = tan_y * aspect
    norm_x: f32 = 1 / math.sqrt(1 + tan_x * tan_x)
    norm_y: f32 = 1 / math.sqrt(1 + tan_y * tan_y)
    kept: int = 0
    for &s in all {
        radius: f32 = CAST_SIGMAS * math.sqrt(max(
            s.axes[0].x * s.axes[0].x + s.axes[0].y * s.axes[0].y + s.axes[0].z * s.axes[0].z,
            s.axes[1].x * s.axes[1].x + s.axes[1].y * s.axes[1].y + s.axes[1].z * s.axes[1].z,
            s.axes[2].x * s.axes[2].x + s.axes[2].y * s.axes[2].y + s.axes[2].z * s.axes[2].z))
        a: [3]f32 = castViewPoint(view, s.position)
        ray: [3]f32 = away
        if floor > -math.F32_MAX && down > 1e-4 {
            // the ray ends where it reaches the floor (a splat under it casts nowhere)
            ray *= clamp((s.position.y - floor) / (down * reach), 0, 1)
        }
        b: [3]f32 = castViewPoint(view, s.position + ray)
        // signed distances inside the frustum of both ends, the splat's radius widens each plane
        outside: bool =
            (-a.z - near < -radius && -b.z - near < -radius) ||
            (far + a.z < -radius && far + b.z < -radius) ||
            ((tan_x * -a.z + a.x) * norm_x < -radius && (tan_x * -b.z + b.x) * norm_x < -radius) ||
            ((tan_x * -a.z - a.x) * norm_x < -radius && (tan_x * -b.z - b.x) * norm_x < -radius) ||
            ((tan_y * -a.z + a.y) * norm_y < -radius && (tan_y * -b.z + b.y) * norm_y < -radius) ||
            ((tan_y * -a.z - a.y) * norm_y < -radius && (tan_y * -b.z - b.y) * norm_y < -radius)
        if outside { continue }
        out[kept] = s
        kept += 1
    }
    return out[:kept]
}

@(private = "file")
castViewPoint :: #force_inline proc "contextless" (view: matrix[4, 4]f32, p: [3]f32) -> [3]f32 {
    return {
        view[0, 0] * p.x + view[0, 1] * p.y + view[0, 2] * p.z + view[0, 3],
        view[1, 0] * p.x + view[1, 1] * p.y + view[1, 2] * p.z + view[1, 3],
        view[2, 0] * p.x + view[2, 1] * p.y + view[2, 2] * p.z + view[2, 3],
    }
}
