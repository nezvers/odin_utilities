package splats

// Projection of a splat to a screen ellipse (EWA splatting, Zwicker et al. 2001, as dcsplat and 3D Gaussian splatting do it):
// the centre goes through the camera, the three axes of the factored covariance go through the camera rotation and the
// perspective Jacobian, and the 2x2 screen covariance is the sum of their outer products. A renderer on the CPU, in a vertex
// shader or in a compute pass repeats these few lines; this is the reference they are tested against.
//
// Limits: pinhole camera only; the Jacobian is taken at the centre (a splat that spans a large part of the view is a little
// off, as in every EWA splatter) and clamped near the frustum edge.

import "core:math"

// Added to the diagonal of the screen covariance (pixels squared): a splat never shrinks under a pixel and vanishes.
LOW_PASS :: 0.3
// The quad of a splat reaches this many standard deviations: 2.0 looked the same as 2.5 and costs a quarter less fill.
EXTENT_SIGMAS :: 2.0
// The centre may be this far outside the view (in view widths of the frustum) before the Jacobian stops following it.
FRUSTUM_SLACK :: 1.3

// A pinhole camera. Camera space: x right, y up, z forward (depth). `focal.y` is negative because screen y points down.
View :: struct {
    rotation: matrix[3, 3]f32, // world to camera: rows are right, up, forward
    eye:      [3]f32,
    focal:    [2]f32,          // pixels
    centre:   [2]f32,          // principal point, pixels
    size:     [2]f32,          // viewport, pixels
    near:     f32,
}

// The same camera for a target of half the width and height (the half pass of a hook draws into one): the focal length and the viewport halve
ViewHalf :: proc(view: View) -> View {
    half: View = view
    half.focal *= 0.5
    half.centre *= 0.5
    half.size *= 0.5
    return half
}

// A camera looking from `eye` at `target`, `up` is the world up (not parallel to the view direction).
ViewMake :: proc(eye, target, up: [3]f32, width, height: int, fov_y_degrees: f32, near: f32 = 0.1) -> View {
    forward: [3]f32 = target - eye
    forward /= math.sqrt(dot3(forward, forward))
    right: [3]f32 = cross3(forward, up)
    right /= math.sqrt(dot3(right, right))
    camera_up: [3]f32 = cross3(right, forward)
    f: f32 = f32(height) / 2 / math.tan(math.to_radians(fov_y_degrees) / 2)
    return View{
        rotation = matrix[3, 3]f32{
            right.x, right.y, right.z,
            camera_up.x, camera_up.y, camera_up.z,
            forward.x, forward.y, forward.z,
        },
        eye = eye,
        focal = {f, -f},
        centre = {f32(width) / 2, f32(height) / 2},
        size = {f32(width), f32(height)},
        near = near,
    }
}

// A splat on the screen: an ellipse with its two half axes (already scaled to EXTENT_SIGMAS).
Projected :: struct {
    centre:     [2]f32,    // pixels
    depth:      f32,       // distance along the view direction (sort key)
    depth_extent: f32,     // half the thickness of the ellipsoid along one ray through its centre (EXTENT_SIGMAS sigmas of the depth given the pixel): at a pixel the splat covers depth + depth_slope . (pixel - centre) +- this * sqrt(1 - r2)
    depth_slope: [2]f32,   // how the middle of that range moves with the pixel (depth per pixel in x and y): a floor seen at a grazing angle is thin along each ray but its depth runs along the screen
    major:      [2]f32,    // half axis along the long side, pixels
    minor:      [2]f32,    // half axis along the short side
    covariance: [3]f32,    // A, B, C of [[A B] [B C]] in pixels squared, low pass included
    color:      [4]u8,
    source:     u32,       // index of the splat in the array that was projected
    grow:       f32,       // the factor its axes were grown by (a GPU draw grows them the same way)
}

// Projects one splat. `grow` scales its axes (a coarse level of a chunk keeps a prefix of the splats and grows each by what the prefix
// leaves uncovered). False when it is behind the near plane or its ellipse lies fully outside the viewport.
SplatProject :: proc(s: Splat, view: View, out: ^Projected, grow: f32 = 1) -> bool {
    t: [3]f32 = view.rotation * (s.position - view.eye)
    if t.z < view.near {
        return false
    }
    // Keep the point the Jacobian is taken at inside a slightly widened frustum (huge off screen splats stay finite).
    limit: [2]f32 = {FRUSTUM_SLACK * view.size.x / 2 / abs(view.focal.x), FRUSTUM_SLACK * view.size.y / 2 / abs(view.focal.y)}
    x: f32 = math.clamp(t.x / t.z, -limit.x, limit.x) * t.z
    y: f32 = math.clamp(t.y / t.z, -limit.y, limit.y) * t.z
    inv_z: f32 = 1 / t.z
    row0: [3]f32 = {view.focal.x * inv_z, 0, -view.focal.x * x * inv_z * inv_z}
    row1: [3]f32 = {0, view.focal.y * inv_z, -view.focal.y * y * inv_z * inv_z}
    // Row of J * (R M): for each axis j the camera space column m, then one number per screen axis.
    a, b, c: f32
    zz: f32 // the same sum of squares along the view direction
    sz: [2]f32 // covariance of the depth with the screen position (pixels)
    for j in 0 ..< 3 {
        m: [3]f32 = view.rotation * s.axes[j]
        zz += m.z * m.z * grow * grow
        u: f32 = dot3(row0, m) * grow
        v: f32 = dot3(row1, m) * grow
        sz += {m.z * grow * u, m.z * grow * v}
        a += u * u
        b += u * v
        c += v * v
    }
    a += LOW_PASS
    c += LOW_PASS
    // The depth given the screen position is Gaussian too: its mean moves with the pixel by `slope`, and its variance is what the position leaves of zz (the low pass keeps the
    // 2 x 2 matrix invertible for a splat that is flat on the screen).
    det: f32 = max(a * c - b * b, 1e-12)
    slope: [2]f32 = {(c * sz.x - b * sz.y) / det, (a * sz.y - b * sz.x) / det}
    depth_variance: f32 = max(zz - (sz.x * slope.x + sz.y * slope.y), 0)
    // Closed form eigen decomposition of [[a b] [b c]].
    mid: f32 = (a + c) / 2
    radius: f32 = math.sqrt(((a - c) / 2) * ((a - c) / 2) + b * b)
    l1: f32 = mid + radius
    l2: f32 = max(mid - radius, 1e-6)
    direction: [2]f32
    if abs(b) > 1e-12 {
        direction = {b, l1 - a}
        direction /= math.sqrt(direction.x * direction.x + direction.y * direction.y)
    } else if a >= c {
        direction = {1, 0}
    } else {
        direction = {0, 1}
    }
    major_length: f32 = EXTENT_SIGMAS * math.sqrt(l1)
    minor_length: f32 = EXTENT_SIGMAS * math.sqrt(l2)
    centre: [2]f32 = {view.centre.x + view.focal.x * t.x * inv_z, view.centre.y + view.focal.y * t.y * inv_z}
    if centre.x + major_length < 0 || centre.x - major_length > view.size.x || centre.y + major_length < 0 || centre.y - major_length > view.size.y {
        return false
    }
    out^ = Projected{
        centre = centre,
        depth = t.z,
        depth_extent = EXTENT_SIGMAS * math.sqrt(depth_variance),
        depth_slope = slope,
        major = direction * major_length,
        minor = {-direction.y, direction.x} * minor_length,
        covariance = {a, b, c},
        color = s.color,
        grow = grow,
    }
    return true
}

// Projects every splat that is in view into `out` (in the order of `splats`, `source` = `first` + its index, so a range of a bigger
// array keeps the index of the whole) and returns how many fit. Stops when `out` is full. `thin` (from `ThinOf`) leaves out the splats that the thinning of
// `ChunksSelect` does not keep.
SplatsProject :: proc(splats: []Splat, view: View, out: []Projected, first: int = 0, grow: f32 = 1, thin: Thin = {}) -> int {
    n: int = 0
    for i in 0 ..< len(splats) {
        if n == len(out) {
            break
        }
        if thin.focus > 0 && !ThinKeeps(thin, i, splats[i].position) {
            continue
        }
        if SplatProject(splats[i], view, &out[n], grow) {
            out[n].source = u32(first + i)
            n += 1
        }
    }
    return n
}

// The opacity of a projected splat at a pixel: its colour opacity times the Gaussian falloff, rescaled so it is 1 at the centre and
// exactly 0 at the edge of the quad (a cut at exp(-EXTENT_SIGMAS^2 / 2) = 13 percent would show the outline of every quad; dcsplat
// rescales its falloff texture the same way).
ProjectedAlpha :: proc(p: Projected, x, y: f32) -> f32 {
    d: [2]f32 = {x - p.centre.x, y - p.centre.y}
    a: f32 = (d.x * p.major.x + d.y * p.major.y) / (p.major.x * p.major.x + p.major.y * p.major.y)
    b: f32 = (d.x * p.minor.x + d.y * p.minor.y) / (p.minor.x * p.minor.x + p.minor.y * p.minor.y)
    return f32(p.color.a) / 255 * falloff(a * a + b * b)
}

// The falloff for a squared distance in units of the quad's half size (0 at the centre, 1 at the edge).
falloff :: proc "contextless" (r2: f32) -> f32 {
    if r2 >= 1 {
        return 0
    }
    return (math.exp(-0.5 * EXTENT_SIGMAS * EXTENT_SIGMAS * r2) - EDGE) / (1 - EDGE)
}

@(private)
EDGE :: 0.1353352832366127 // exp(-EXTENT_SIGMAS^2 / 2) for EXTENT_SIGMAS 2

@(private)
cross3 :: proc "contextless" (a, b: [3]f32) -> [3]f32 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}
