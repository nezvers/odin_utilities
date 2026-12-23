package demo_common

import "core:math"
import "core:math/rand"
import splats ".."

// The "splat garden" of dcsplat (tools/make_scene.py, `procedural`), the scene its screenshots show, so our picture can be compared with
// theirs: a torus knot of 5 200 splats stretched along the curve, 3 600 flat discs for the ground, 1 600 grass blades and 1 000
// fireflies and haze blobs. Made in code, so the demo needs no file and its pictures are the same everywhere. Returns the count.
sceneProcedural :: proc(out: []splats.Splat) -> int {
    state: rand.Default_Random_State = rand.create(7)
    gen: rand.Generator = rand.default_random_generator(&state)
    n: int = 0
    add :: proc(out: []splats.Splat, n: ^int, splat: splats.Splat) {
        if n^ < len(out) {
            out[n^] = splat
            n^ += 1
        }
    }
    uniform :: proc(lo, hi: f32, gen: rand.Generator) -> f32 {
        return rand.float32_range(lo, hi, gen)
    }
    normal :: proc(sigma: f32, gen: rand.Generator) -> f32 {
        return rand.float32_normal(0, sigma, gen)
    }
    byte :: proc(v: f32) -> u8 {
        return u8(math.clamp(v, 0, 1) * 255 + 0.5)
    }
    knot :: proc(s: f32) -> [3]f32 {
        r: f32 = 1.5 + 0.6 * math.cos(3 * s)
        return {r * math.cos(2 * s), 1.6 + 0.6 * 1.4 * math.sin(3 * s), r * math.sin(2 * s)}
    }
    // 1. the knot
    for _ in 0 ..< 5200 {
        s: f32 = uniform(0, 2 * math.PI, gen)
        centre: [3]f32 = knot(s)
        tangent: [3]f32 = knot(s + 1e-3) - centre
        tangent = normalised(tangent)
        jitter: [3]f32 = {normal(0.075, gen), normal(0.075, gen), normal(0.075, gen)}
        jitter -= tangent * dot(jitter, tangent)
        rgb: [3]u8 = hsvToRgb(s / (2 * math.PI) * 2, 0.75, 1)
        light: f32 = 0.55 + 0.45 * math.clamp(jitter.y * 8 + 0.5, 0, 1)
        p: [3]f32 = centre + jitter
        along: f32 = uniform(0.06, 0.13, gen)
        across: f32 = uniform(0.014, 0.026, gen)
        add(out, &n, splats.SplatMake(p[:], {along, across, across}, {byte(f32(rgb.r) / 255 * light), byte(f32(rgb.g) / 255 * light), byte(f32(rgb.b) / 255 * light), byte(uniform(0.55, 0.95, gen))}, rotationBetween({1, 0, 0}, tangent)))
    }
    // 2. the ground: flat discs in rings
    for _ in 0 ..< 3600 {
        radius: f32 = 6 * math.sqrt(uniform(0, 1, gen))
        angle: f32 = uniform(0, 2 * math.PI, gen)
        p: [3]f32 = {radius * math.cos(angle), normal(0.01, gen), radius * math.sin(angle)}
        up: [3]f32 = normalised({normal(0.08, gen), 1 + normal(0.08, gen), normal(0.08, gen)})
        ring: f32 = 0.5 + 0.5 * math.cos(radius * 3.2 + 0.6 * math.sin(angle * 5))
        fade: f32 = math.clamp(1.15 - radius / 7, 0.2, 1)
        r: f32 = (0.10 * (1 - ring) + 0.25 * ring) * fade
        g: f32 = (0.18 * (1 - ring) + 0.75 * ring) * fade
        b: f32 = (0.32 * (1 - ring) + 0.70 * ring) * fade
        size: f32 = uniform(0.12, 0.3, gen)
        add(out, &n, splats.SplatMake(p[:], {size, size, 0.01}, {byte(r), byte(g), byte(b), byte(uniform(0.6, 0.9, gen))}, rotationBetween({0, 0, 1}, up)))
    }
    // 3. grass blades at the edge of the disc
    for _ in 0 ..< 1600 {
        radius: f32 = uniform(3.6, 5.6, gen)
        angle: f32 = uniform(0, 2 * math.PI, gen)
        h: f32 = uniform(0.15, 0.45, gen)
        p: [3]f32 = {radius * math.cos(angle), h * 0.9, radius * math.sin(angle)}
        lean: [3]f32 = normalised({normal(0.25, gen), 1, normal(0.25, gen)})
        rgb: [3]u8 = hsvToRgb(uniform(0.22, 0.36, gen), 0.7, uniform(0.45, 0.9, gen))
        across: f32 = uniform(0.012, 0.02, gen)
        add(out, &n, splats.SplatMake(p[:], {h, across, across}, {rgb.r, rgb.g, rgb.b, byte(uniform(0.7, 1, gen))}, rotationBetween({1, 0, 0}, lean)))
    }
    // 4. fireflies (small, bright) and haze (big, faint) swirling round the knot
    for _ in 0 ..< 1000 {
        t: f32 = uniform(0, 1, gen)
        angle: f32 = t * 6 * math.PI + normal(0.3, gen)
        radius: f32 = 3 + 0.6 * math.sin(t * 9) + normal(0.3, gen)
        p: [3]f32 = {radius * math.cos(angle), 0.4 + t * 3.6, radius * math.sin(angle)}
        big: bool = uniform(0, 1, gen) < 0.15
        size: f32 = uniform(0.25, 0.5, gen) if big else uniform(0.012, 0.025, gen)
        rgb: [3]u8 = hsvToRgb(0.75 + 0.1 * t, 0.6, 0.6) if big else hsvToRgb(0.12 + 0.05 * t, 0.5, 1)
        alpha: f32 = uniform(0.05, 0.12, gen) if big else uniform(0.8, 1, gen)
        add(out, &n, splats.SplatMake(p[:], {size, size, size}, {rgb.r, rgb.g, rgb.b, byte(alpha)}, {1, 0, 0, 0}))
    }
    splats.SplatsOrder(out[:n])
    return n
}

dot :: proc(a, b: [3]f32) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}

normalised :: proc(v: [3]f32) -> [3]f32 {
    return v / math.sqrt(dot(v, v))
}

// The quaternion (w, x, y, z) that turns the unit vector `from` onto the unit vector `to` (not for opposite vectors).
rotationBetween :: proc(from, to: [3]f32) -> [4]f32 {
    axis: [3]f32 = {from.y * to.z - from.z * to.y, from.z * to.x - from.x * to.z, from.x * to.y - from.y * to.x}
    return {1 + dot(from, to), axis.x, axis.y, axis.z}
}

hsvToRgb :: proc(h, s, v: f32) -> [3]u8 {
    sector: f32 = (h - math.floor(h)) * 6
    i: int = int(sector) % 6
    f: f32 = sector - math.floor(sector)
    p: f32 = v * (1 - s)
    q: f32 = v * (1 - s * f)
    t: f32 = v * (1 - s * (1 - f))
    rgb: [3]f32
    switch i {
    case 0: rgb = {v, t, p}
    case 1: rgb = {q, v, p}
    case 2: rgb = {p, v, t}
    case 3: rgb = {p, q, v}
    case 4: rgb = {t, p, v}
    case: rgb = {v, p, q}
    }
    return {u8(rgb.r * 255), u8(rgb.g * 255), u8(rgb.b * 255)}
}
