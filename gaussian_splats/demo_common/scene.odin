package demo_common

import "core:math"
import "core:math/rand"
import splats ".."

// A scene made in code, so the demo needs no file and its pictures are the same everywhere: a torus knot of round splats, a
// disc of flat ones for the ground and a few soft big ones as haze. Returns how many splats it wrote.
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
    for _ in 0 ..< 3000 {
        s: f32 = rand.float32_range(0, 2 * math.PI, gen)
        radius: f32 = 1.5 + 0.6 * math.cos(3 * s)
        centre: [3]f32 = {radius * math.cos(2 * s), 1.6 + 0.84 * math.sin(3 * s), radius * math.sin(2 * s)}
        jitter: [3]f32 = {rand.float32_normal(0, 0.06, gen), rand.float32_normal(0, 0.06, gen), rand.float32_normal(0, 0.06, gen)}
        p: [3]f32 = centre + jitter
        colour: [3]u8 = hsvToRgb(s / (2 * math.PI) * 2, 0.75, 1)
        size: f32 = rand.float32_range(0.04, 0.09, gen)
        add(out, &n, splats.SplatMake(p[:], {size, size, size}, {colour.r, colour.g, colour.b, u8(rand.float32_range(150, 240, gen))}, {1, 0, 0, 0}))
    }
    for _ in 0 ..< 2500 {
        radius: f32 = 6 * math.sqrt(rand.float32_range(0, 1, gen))
        angle: f32 = rand.float32_range(0, 2 * math.PI, gen)
        p: [3]f32 = {radius * math.cos(angle), 0, radius * math.sin(angle)}
        ring: f32 = 0.5 + 0.5 * math.cos(radius * 3.2)
        shade: f32 = (0.25 + 0.75 * ring) * math.clamp(1.15 - radius / 7, 0.2, 1)
        // A quarter turn about x lays the splat's short axis (z) along +y: a flat disc on the ground.
        append_ground: splats.Splat = splats.SplatMake(p[:], {0.28, 0.28, 0.012}, {u8(40 * shade + 20), u8(200 * shade), u8(190 * shade), 230}, {0.70710678, -0.70710678, 0, 0})
        add(out, &n, append_ground)
    }
    for _ in 0 ..< 150 {
        angle: f32 = rand.float32_range(0, 2 * math.PI, gen)
        radius: f32 = rand.float32_range(2.5, 4.5, gen)
        p: [3]f32 = {radius * math.cos(angle), rand.float32_range(0.2, 4, gen), radius * math.sin(angle)}
        size: f32 = rand.float32_range(0.3, 0.55, gen)
        add(out, &n, splats.SplatMake(p[:], {size, size, size}, {120, 90, 200, 14}, {1, 0, 0, 0}))
    }
    splats.SplatsOrder(out[:n])
    return n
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
