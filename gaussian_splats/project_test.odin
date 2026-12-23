#+build !js
package splats

import "core:math"
import "core:math/rand"
import "core:testing"

@(test)
view_puts_the_target_in_the_middle_with_up_up_and_right_right :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 640, 360, 60)
    p: Projected
    centre: Splat = SplatMake({0, 0, 0}, {0.01, 0.01, 0.01}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, SplatProject(centre, view, &p))
    testing.expect(t, abs(p.centre.x - 320) < 1e-3 && abs(p.centre.y - 180) < 1e-3)
    testing.expect(t, abs(p.depth - 10) < 1e-4)
    // Looking down -z from +z with y up, +x is to the right of the picture.
    right: Splat = SplatMake({1, 0, 0}, {0.01, 0.01, 0.01}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, SplatProject(right, view, &p))
    testing.expect(t, p.centre.x > 320)
    above: Splat = SplatMake({0, 1, 0}, {0.01, 0.01, 0.01}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, SplatProject(above, view, &p))
    testing.expect(t, p.centre.y < 180)
}

@(test)
splats_behind_or_outside_are_culled :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 640, 360, 60)
    p: Projected
    behind: Splat = SplatMake({0, 0, 20}, {0.1, 0.1, 0.1}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, !SplatProject(behind, view, &p))
    far_side: Splat = SplatMake({50, 0, 0}, {0.1, 0.1, 0.1}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, !SplatProject(far_side, view, &p))
    // A big splat whose centre is outside but whose ellipse reaches in is kept.
    big: Splat = SplatMake({7, 0, 0}, {3, 3, 3}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, SplatProject(big, view, &p))
    out: [2]Projected
    list: [3]Splat = {behind, big, big}
    testing.expect_value(t, SplatsProject(list[:], view, out[:]), 2)
    testing.expect_value(t, out[0].source, 1)
    testing.expect_value(t, out[1].source, 2)
}

// The screen covariance of the EWA formula against the covariance of many sample points of the 3D Gaussian pushed through the
// true perspective division: they agree when the splat is small against its distance (the Jacobian is a first order term).
@(test)
ewa_matches_the_projected_samples :: proc(t: ^testing.T) {
    state: rand.Default_Random_State = rand.create(11)
    gen: rand.Generator = rand.default_random_generator(&state)
    view: View = ViewMake({3, 2, 12}, {0.5, 0, 0}, {0, 1, 0}, 800, 600, 50)
    rotations: [3][4]f32 = {{1, 0, 0, 0}, {0.9, 0.3, -0.2, 0.1}, {0.5, -0.4, 0.6, 0.5}}
    for rotation in rotations {
        s: Splat = SplatMake({0.4, 0.3, -0.5}, {0.25, 0.1, 0.04}, {255, 255, 255, 255}, rotation)
        p: Projected
        testing.expect(t, SplatProject(s, view, &p))
        samples: int = 40000
        sum: [2]f64
        sxx, sxy, syy: f64
        points: [dynamic][2]f64
        defer delete(points)
        for _ in 0 ..< samples {
            g: [3]f32 = {rand.float32_normal(0, 1, gen), rand.float32_normal(0, 1, gen), rand.float32_normal(0, 1, gen)}
            world: [3]f32 = s.position + s.axes[0] * g.x + s.axes[1] * g.y + s.axes[2] * g.z
            cam: [3]f32 = view.rotation * (world - view.eye)
            sx: f64 = f64(view.centre.x + view.focal.x * cam.x / cam.z)
            sy: f64 = f64(view.centre.y + view.focal.y * cam.y / cam.z)
            append(&points, [2]f64{sx, sy})
            sum += {sx, sy}
        }
        mean: [2]f64 = sum / f64(samples)
        for q in points {
            sxx += (q.x - mean.x) * (q.x - mean.x)
            sxy += (q.x - mean.x) * (q.y - mean.y)
            syy += (q.y - mean.y) * (q.y - mean.y)
        }
        sxx /= f64(samples)
        sxy /= f64(samples)
        syy /= f64(samples)
        a: f64 = f64(p.covariance[0] - LOW_PASS)
        b: f64 = f64(p.covariance[1])
        c: f64 = f64(p.covariance[2] - LOW_PASS)
        scale: f64 = max(sxx, syy)
        testing.expect(t, abs(a - sxx) < 0.06 * scale, "A")
        testing.expect(t, abs(c - syy) < 0.06 * scale, "C")
        testing.expect(t, abs(b - sxy) < 0.06 * scale, "B")
    }
}

@(test)
ellipse_axes_are_orthogonal_and_carry_the_covariance :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 640, 360, 60)
    s: Splat = SplatMake({0.3, -0.2, 0}, {0.5, 0.1, 0.1}, {255, 255, 255, 200}, {0.9, 0.1, 0.2, 0.3})
    p: Projected
    testing.expect(t, SplatProject(s, view, &p))
    testing.expect(t, abs(p.major.x * p.minor.x + p.major.y * p.minor.y) < 1e-3)
    // Rebuild the covariance from the two half axes: sum of outer products over EXTENT_SIGMAS^2.
    k: f32 = EXTENT_SIGMAS * EXTENT_SIGMAS
    a: f32 = (p.major.x * p.major.x + p.minor.x * p.minor.x) / k
    b: f32 = (p.major.x * p.major.y + p.minor.x * p.minor.y) / k
    c: f32 = (p.major.y * p.major.y + p.minor.y * p.minor.y) / k
    testing.expect(t, abs(a - p.covariance[0]) < 1e-2 * a && abs(c - p.covariance[2]) < 1e-2 * c && abs(b - p.covariance[1]) < 1e-2 * (abs(b) + 1))
    testing.expect(t, math.sqrt(p.major.x * p.major.x + p.major.y * p.major.y) >= math.sqrt(p.minor.x * p.minor.x + p.minor.y * p.minor.y))
}

@(test)
alpha_falls_off_as_a_gaussian :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 640, 360, 60)
    s: Splat = SplatMake({0, 0, 0}, {0.5, 0.5, 0.5}, {255, 255, 255, 204}, {1, 0, 0, 0})
    p: Projected
    testing.expect(t, SplatProject(s, view, &p))
    testing.expect(t, abs(ProjectedAlpha(p, p.centre.x, p.centre.y) - 0.8) < 1e-4)
    // Rescaled so the quad's edge is exactly 0 and half way is between: 0.8 * (exp(-0.5) ... at r = 0.5 of the half size
    testing.expect(t, ProjectedAlpha(p, p.centre.x + p.major.x, p.centre.y + p.major.y) < 1e-6)
    half: f32 = ProjectedAlpha(p, p.centre.x + p.major.x * 0.5, p.centre.y + p.major.y * 0.5)
    want: f32 = 0.8 * (math.exp(f32(-0.5) * EXTENT_SIGMAS * EXTENT_SIGMAS * 0.25) - EDGE) / (1 - EDGE)
    testing.expect(t, abs(half - want) < 1e-4)
}
