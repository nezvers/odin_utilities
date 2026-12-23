package demo_common

import "core:math"
import "core:math/rand"
import splats ".."

// The procedural scenes of dcsplat that are not its garden (tools/procedural_scenes.py: fireworks over water, an aurora over a snowfield,
// jellyfish in marine snow), made in code like the garden so they need no file and every run draws the same splats. Shapes follow its
// helpers: a line is an ellipsoid long along a tangent, a disc is a flat pancake with a normal, a ball is round. dcsplat's weights (which
// parts matter most when the budget is small) become the order `SplatsOrder` gives by alpha and size.
SCENE_COUNT :: 6 // the garden and these five

SceneBuilder :: struct {
    out: []splats.Splat,
    n:   int,
    gen: rand.Generator,
}

sbUniform :: proc(b: ^SceneBuilder, lo, hi: f32) -> f32 {
    return rand.float32_range(lo, hi, b.gen)
}

sbNormal :: proc(b: ^SceneBuilder, mean, sigma: f32) -> f32 {
    return rand.float32_normal(mean, sigma, b.gen)
}

sbSphere :: proc(b: ^SceneBuilder) -> [3]f32 {
    for {
        d: [3]f32 = {sbNormal(b, 0, 1), sbNormal(b, 0, 1), sbNormal(b, 0, 1)}
        length: f32 = math.sqrt(dot(d, d))
        if length > 1e-4 {
            return d / length
        }
    }
}

sbByte :: proc(v: f32) -> u8 {
    return u8(math.clamp(v, 0, 1) * 255 + 0.5)
}

sbRgb :: proc(h, s, v: f32) -> [3]f32 {
    c: [3]u8 = hsvToRgb(h, s, v)
    return {f32(c.r), f32(c.g), f32(c.b)} / 255
}

sbAdd :: proc(b: ^SceneBuilder, position: [3]f32, scale: [3]f32, rotation: [4]f32, rgb: [3]f32, alpha: f32) {
    if b.n >= len(b.out) {
        return
    }
    p: [3]f32 = position
    b.out[b.n] = splats.SplatMake(p[:], {scale.x, scale.y, scale.z}, {sbByte(rgb.r), sbByte(rgb.g), sbByte(rgb.b), sbByte(alpha)}, rotation)
    b.n += 1
}

// Long along `tangent` (dcsplat cov_line)
sbLine :: proc(b: ^SceneBuilder, position, tangent: [3]f32, along, across: f32, rgb: [3]f32, alpha: f32) {
    sbAdd(b, position, {along, across, across}, rotationBetween({1, 0, 0}, normalised(tangent)), rgb, alpha)
}

// A flat pancake facing `normal` (cov_disc)
sbDisc :: proc(b: ^SceneBuilder, position, normal: [3]f32, radius, thickness: f32, rgb: [3]f32, alpha: f32) {
    sbAdd(b, position, {radius, radius, thickness}, rotationBetween({0, 0, 1}, normalised(normal)), rgb, alpha)
}

sbBall :: proc(b: ^SceneBuilder, position: [3]f32, radius: f32, rgb: [3]f32, alpha: f32) {
    sbAdd(b, position, {radius, radius, radius}, {1, 0, 0, 0}, rgb, alpha)
}

sbUp :: proc(b: ^SceneBuilder, spread: f32) -> [3]f32 {
    return {sbNormal(b, 0, spread), 1 + sbNormal(b, 0, spread), sbNormal(b, 0, spread)}
}

sbBegin :: proc(out: []splats.Splat, state: ^rand.Default_Random_State, seed: u64) -> SceneBuilder {
    state^ = rand.create(seed)
    return SceneBuilder{out = out, gen = rand.default_random_generator(state)}
}

// Peony bursts of streaks drooping under gravity, a gold willow, rising trails, their reflections broken up in dark water.
sceneFireworks :: proc(out: []splats.Splat) -> int {
    state: rand.Default_Random_State
    b: SceneBuilder = sbBegin(out, &state, 11)
    Burst :: struct {
        centre: [3]f32,
        hue:    f32,
        radius: f32,
    }
    bursts: [5]Burst = {{{-2.2, 3.6, -1.0}, 0.95, 1.4}, {{1.6, 4.4, -1.8}, 0.55, 1.6}, {{0.4, 2.9, 0.8}, 0.33, 1.1}, {{2.8, 2.6, 0.6}, 0.75, 0.9}, {{-0.8, 4.9, -2.8}, 0.15, 1.5}}
    for burst in bursts {
        R: f32 = burst.radius
        path :: proc(d: [3]f32, R, u: f32) -> [3]f32 {
            return d * R * u + {0, -0.35 * R * u * u, 0}
        }
        for _ in 0 ..< 150 {
            d: [3]f32 = sbSphere(&b)
            per: int = 9
            for j in 0 ..< per {
                u: f32 = 0.35 + 0.65 * f32(j) / f32(per - 1)
                p: [3]f32 = path(d, R, u)
                tangent: [3]f32 = path(d, R, u + 1e-3) - p
                rgb: [3]f32 = sbRgb(burst.hue + sbNormal(&b, 0, 0.02), 0.75 - 0.5 * u * u * u * u, 0.5 + 0.5 * u)
                sbLine(&b, p + burst.centre, tangent, 0.06 * R, 0.012, rgb, 0.2 + 0.75 * u)
                if j == per - 1 { // a bright spark at the tip
                    sbBall(&b, p + burst.centre, 0.035, sbRgb(burst.hue, 0.3, 1), 0.95)
                }
            }
        }
    }
    // the gold willow: long drooping trails
    willow :: proc(d: [3]f32, u: f32) -> [3]f32 {
        return d * 1.5 * u + {0, -2.4 * u * u, 0}
    }
    for _ in 0 ..< 70 {
        d: [3]f32 = sbSphere(&b)
        d.y = abs(d.y) * 0.6 + 0.1
        per: int = 22
        for j in 0 ..< per {
            u: f32 = 0.1 + 0.9 * f32(j) / f32(per - 1)
            p: [3]f32 = willow(d, u)
            sbLine(&b, p + {-0.2, 4.2, -0.4}, willow(d, u + 1e-3) - p, 0.07, 0.01, sbRgb(0.11, 0.7, 1 - 0.5 * u), 0.85 - 0.6 * u)
        }
    }
    // rising trails
    Trail :: struct {
        x, z, top: f32,
    }
    for trail in ([?]Trail{{1.0, 1.4, 2.4}, {-1.6, 0.4, 3.0}}) {
        for _ in 0 ..< 160 {
            t: f32 = sbUniform(&b, 0, 1)
            p: [3]f32 = {trail.x + 0.05 * math.sin(t * 9), t * trail.top, trail.z + sbNormal(&b, 0, 0.02)}
            sbLine(&b, p, {0, 1, 0}, 0.05, 0.01, sbRgb(0.08, 0.6, 0.9), 0.15 + 0.6 * t)
        }
    }
    // reflections: a third of everything above, mirrored, squashed and rippled
    above: int = b.n
    for i in 0 ..< above {
        if sbUniform(&b, 0, 1) >= 0.3 {
            continue
        }
        s: splats.Splat = out[i]
        if b.n >= len(out) {
            break
        }
        s.position.y = -s.position.y * 0.55
        s.position.x += 0.06 * math.sin(s.position.y * 20)
        for k in 0 ..< 3 {
            s.axes[k].y = -s.axes[k].y * 0.63 // sqrt(0.4): dcsplat flattens the mirrored covariance in y
        }
        s.color.r = u8(f32(s.color.r) * 0.55)
        s.color.g = u8(f32(s.color.g) * 0.55)
        s.color.b = u8(f32(s.color.b) * 0.55)
        s.color.a = u8(f32(s.color.a) * 0.45)
        splats.SplatSetNormal(&s)
        out[b.n] = s
        b.n += 1
    }
    // dark water
    for _ in 0 ..< 1600 {
        radius: f32 = 6.5 * math.sqrt(sbUniform(&b, 0, 1))
        angle: f32 = sbUniform(&b, 0, 2 * math.PI)
        sbDisc(&b, {radius * math.cos(angle), sbNormal(&b, -0.02, 0.01), radius * math.sin(angle)}, {0, 1, 0}, sbUniform(&b, 0.15, 0.3), 0.01, {0.03, 0.05, 0.10}, sbUniform(&b, 0.7, 0.9))
    }
    splats.SplatsOrder(out[:b.n])
    return b.n
}

// Three folded curtains of light, green at the foot to violet at the top, over a snowfield ringed with dark pines, under the stars.
sceneAurora :: proc(out: []splats.Splat) -> int {
    state: rand.Default_Random_State
    b: SceneBuilder = sbBegin(out, &state, 13)
    Curtain :: struct {
        radius, y0, a0, span, phase: f32,
        count:                       int,
    }
    for c in ([?]Curtain{{7.0, 3.0, 0.0, 4.4, 0.0, 3400}, {8.2, 3.5, 3.0, 4.0, 2.1, 3000}, {6.2, 2.7, 4.9, 2.6, 4.0, 2000}}) {
        for _ in 0 ..< c.count {
            a: f32 = c.a0 + sbUniform(&b, 0, c.span)
            h: f32 = math.pow(sbUniform(&b, 0, 1), 1.6) // denser at the foot
            rr: f32 = c.radius + 0.9 * math.sin(a * 2.3 + c.phase) + 0.35 * math.sin(a * 7.1 + c.phase)
            height: f32 = 2.6 + 0.9 * math.sin(a * 3.1 + c.phase)
            y: f32 = c.y0 + 0.5 * math.sin(a * 1.7 + c.phase * 2) + h * height
            p: [3]f32 = {rr * math.cos(a) + sbNormal(&b, 0, 0.02), y + sbNormal(&b, 0, 0.02), rr * math.sin(a) + sbNormal(&b, 0, 0.02)}
            tangent: [3]f32 = {sbNormal(&b, 0, 0.04), 1 + sbNormal(&b, 0, 0.04), sbNormal(&b, 0, 0.04)}
            hue: f32 = 0.37 - 0.08 * h + 0.5 * math.clamp(h - 0.6, 0, 1) // green, teal, violet
            ripple: f32 = 0.4 + 0.6 * math.pow(math.sin(a * 22 + c.phase * 3), 4)
            rgb: [3]f32 = sbRgb(hue, 0.7, 1) * ripple
            sbLine(&b, p, tangent, sbUniform(&b, 0.2, 0.35), sbUniform(&b, 0.012, 0.02), rgb, 0.05 + 0.35 * math.pow(1 - h, 1.5))
        }
    }
    // the snowfield, tinted by the sky
    for _ in 0 ..< 2600 {
        rad: f32 = 6.5 * math.sqrt(sbUniform(&b, 0, 1))
        ang: f32 = sbUniform(&b, 0, 2 * math.PI)
        glow: f32 = math.clamp(rad / 6.5, 0, 1)
        glow *= glow
        rgb: [3]f32 = [3]f32{0.42, 0.48, 0.62} * (1 - 0.5 * glow) + [3]f32{0.25, 0.75, 0.5} * 0.5 * glow
        rgb *= math.clamp(1.15 - rad / 8, 0.3, 1)
        sbDisc(&b, {rad * math.cos(ang), sbNormal(&b, 0, 0.01), rad * math.sin(ang)}, sbUp(&b, 0.05), sbUniform(&b, 0.14, 0.3), 0.01, rgb, sbUniform(&b, 0.6, 0.9))
    }
    // pines around the edge
    for _ in 0 ..< 22 {
        a: f32 = sbUniform(&b, 0, 2 * math.PI)
        rr: f32 = sbUniform(&b, 4.8, 6.2)
        height: f32 = sbUniform(&b, 0.9, 1.6)
        for _ in 0 ..< 70 {
            t: f32 = sbUniform(&b, 0, 1)
            w: f32 = (1 - t) * 0.32 * height
            angle: f32 = sbUniform(&b, 0, 2 * math.PI)
            p: [3]f32 = {rr * math.cos(a) + w * math.cos(angle) * 0.5, t * height, rr * math.sin(a) + w * math.sin(angle) * 0.5}
            sbLine(&b, p, {math.cos(angle), -0.4, math.sin(angle)}, w * 0.6 + 0.03, 0.02, {0.05, 0.12, 0.10}, 0.95)
        }
    }
    // stars
    for _ in 0 ..< 1300 {
        d: [3]f32 = sbSphere(&b)
        d.y = abs(d.y) * 0.8 + 0.2
        sbBall(&b, d * 9 + {0, 0.5, 0}, sbUniform(&b, 0.015, 0.03), sbRgb(sbUniform(&b, 0, 1), 0.1, 1), sbUniform(&b, 0.5, 1))
    }
    splats.SplatsOrder(out[:b.n])
    return b.n
}

// One jellyfish: a flattened dome of discs with a bright rim, four glowing gonads, swaying tentacles and frilly oral arms
sbJelly :: proc(b: ^SceneBuilder, centre: [3]f32, size, hue: f32) {
    cmax: f32 = math.cos(math.to_radians(f32(98)))
    sx, sy: f32 = size, 0.68 * size
    for _ in 0 ..< int(2100 * size) {
        ct: f32 = 1 - sbUniform(b, 0, 1) * (1 - cmax) // area uniform on the dome
        phi: f32 = math.acos(ct)
        th: f32 = sbUniform(b, 0, 2 * math.PI)
        p: [3]f32 = {sx * math.sin(phi) * math.cos(th), sy * math.cos(phi), sx * math.sin(phi) * math.sin(th)}
        normal: [3]f32 = {p.x / (sx * sx), p.y / (sy * sy), p.z / (sx * sx)}
        u: f32 = phi / math.to_radians(f32(98)) // 0 top .. 1 rim
        rim: f32 = math.clamp((u - 0.85) / 0.15, 0, 1)
        rgb: [3]f32 = sbRgb(hue + 0.04 * math.sin(th * 3), 0.55 - 0.3 * rim, 0.75 + 0.25 * rim)
        sbDisc(b, p + centre, normal, sbUniform(b, 0.05, 0.1) * size, 0.01 * size, rgb, 0.16 + 0.12 * (1 - u) + 0.5 * rim)
    }
    for _ in 0 ..< int(360 * size) {
        a: f32 = f32(rand.int_max(4, b.gen)) * math.PI / 2 + math.PI / 4 + sbNormal(b, 0, 0.25)
        rr: f32 = 0.38 * size + sbNormal(b, 0, 0.06) * size
        p: [3]f32 = {rr * math.cos(a), 0.38 * size + sbNormal(b, 0, 0.05) * size, rr * math.sin(a)}
        sbBall(b, p + centre, sbUniform(b, 0.02, 0.04) * size, sbRgb(hue + 0.08, 0.7, 1), sbUniform(b, 0.45, 0.7))
    }
    // tentacles from the rim, swaying as they hang
    TENTACLES :: 14
    per: int = int(110 * size + 40)
    length: f32 = 3 * size
    for i in 0 ..< TENTACLES {
        a0: f32 = f32(i) * 2 * math.PI / TENTACLES
        phase: f32 = sbUniform(b, 0, 2 * math.PI)
        tentacle :: proc(t, a0, phase, size, length: f32) -> [3]f32 {
            rr: f32 = size * 0.95 * (1 - 0.25 * t)
            sway: f32 = 0.22 * size * math.sin(2.2 * math.PI * t + phase) * t
            return {rr * math.cos(a0) + sway * math.cos(a0 + 1.3), -0.1 * size - length * t, rr * math.sin(a0) + sway * math.sin(a0 + 1.3)}
        }
        for j in 0 ..< per {
            t: f32 = f32(j) / f32(per - 1)
            c: [3]f32 = tentacle(t, a0, phase, size, length)
            tangent: [3]f32 = tentacle(t + 1e-3, a0, phase, size, length) - c
            sbLine(b, c + centre, tangent, 0.05 * size, 0.008 * size, sbRgb(hue - 0.03, 0.35, 0.95), 0.75 * (1 - t) + 0.1)
        }
    }
    // oral arms: four frilly ribbons twisting down the middle
    for _ in 0 ..< int(900 * size) {
        t: f32 = sbUniform(b, 0, 1)
        a: f32 = f32(rand.int_max(4, b.gen)) * math.PI / 2 + 3.5 * math.PI * t
        rr: f32 = 0.14 * size * (1 + 0.6 * t)
        p: [3]f32 = {rr * math.cos(a) + sbNormal(b, 0, 0.05 * size), -0.05 * size - 1.6 * size * t + sbNormal(b, 0, 0.05 * size), rr * math.sin(a) + sbNormal(b, 0, 0.05 * size)}
        sbDisc(b, p + centre, sbSphere(b), sbUniform(b, 0.04, 0.07) * size, 0.008 * size, sbRgb(hue + 0.05, 0.6, 1), 0.5 * (1 - t) + 0.15)
    }
}

// Three translucent bells in drifting marine snow
sceneJellyfish :: proc(out: []splats.Splat) -> int {
    state: rand.Default_Random_State
    b: SceneBuilder = sbBegin(out, &state, 17)
    sbJelly(&b, {0.2, 2.6, 0}, 1.15, 0.92)
    sbJelly(&b, {-2.3, 3.4, -1.2}, 0.7, 0.53)
    sbJelly(&b, {2.2, 1.5, 1.3}, 0.55, 0.76)
    for _ in 0 ..< 1500 { // marine snow
        sbBall(&b, {sbUniform(&b, -5, 5), sbUniform(&b, -0.5, 5.5), sbUniform(&b, -5, 5)}, sbUniform(&b, 0.008, 0.018), sbRgb(0.55, 0.15, 1), sbUniform(&b, 0.4, 0.85))
    }
    splats.SplatsOrder(out[:b.n])
    return b.n
}

// The turn about x by `degrees` of a vector
sbRotX :: proc(v: [3]f32, degrees: f32) -> [3]f32 {
    c, s: f32 = math.cos(math.to_radians(degrees)), math.sin(math.to_radians(degrees))
    return {v.x, c * v.y - s * v.z, s * v.y + c * v.z}
}

// A spiral galaxy: two arms of blue white stars with pink star forming knots, dark dust lanes on their inner edge, a warm core and
// foreground stars, tilted 24 degrees so the camera sees the spiral.
sceneGalaxy :: proc(out: []splats.Splat) -> int {
    state: rand.Default_Random_State
    b: SceneBuilder = sbBegin(out, &state, 19)
    R0, PITCH :: 0.35, 1.9
    armPoint :: proc(r: f32, arm: int, lag: f32) -> [3]f32 {
        th: f32 = f32(arm) * math.PI + PITCH * math.ln(r / R0) - lag
        return {r * math.cos(th), 0, r * math.sin(th)}
    }
    for _ in 0 ..< 7200 {
        r: f32 = R0 + 3.9 * math.pow(sbUniform(&b, 0, 1), 1.25)
        spread: f32 = 0.10 + 0.06 * r
        p: [3]f32 = armPoint(r, rand.int_max(2, b.gen), 0) + {sbNormal(&b, 0, 1) * spread, sbNormal(&b, 0, 0.05), sbNormal(&b, 0, 1) * spread}
        if sbUniform(&b, 0, 1) < 0.08 { // a pink knot of star formation
            sbBall(&b, p, sbUniform(&b, 0.04, 0.08), sbRgb(0.94, 0.55, 1), sbUniform(&b, 0.35, 0.6))
        } else {
            sbBall(&b, p, sbUniform(&b, 0.012, 0.028), sbRgb(sbUniform(&b, 0.55, 0.66), sbUniform(&b, 0.05, 0.35), sbUniform(&b, 0.7, 1)), sbUniform(&b, 0.75, 1))
        }
    }
    for _ in 0 ..< 1800 { // dust lanes: dark flat discs on the trailing edge of each arm
        r: f32 = R0 + 0.3 + 3.4 * sbUniform(&b, 0, 1)
        p: [3]f32 = armPoint(r, rand.int_max(2, b.gen), 0.32) + {sbNormal(&b, 0, 0.08), sbNormal(&b, 0, 0.02), sbNormal(&b, 0, 0.08)}
        sbDisc(&b, p, {sbNormal(&b, 0, 0.1), 1 + sbNormal(&b, 0, 0.1), sbNormal(&b, 0, 0.1)}, sbUniform(&b, 0.07, 0.16), 0.01, [3]f32{0.10, 0.06, 0.05} * sbUniform(&b, 0.7, 1.2), sbUniform(&b, 0.35, 0.55))
    }
    for _ in 0 ..< 2400 { // the core: dense warm stars in a flattened ball
        p: [3]f32 = {sbNormal(&b, 0, 0.42), sbNormal(&b, 0, 0.18), sbNormal(&b, 0, 0.42)}
        sbBall(&b, p, sbUniform(&b, 0.014, 0.035), sbRgb(sbUniform(&b, 0.08, 0.13), sbUniform(&b, 0.25, 0.55), sbUniform(&b, 0.8, 1)), sbUniform(&b, 0.7, 1))
    }
    for _ in 0 ..< 40 { // its glow: a few big faint splats
        p: [3]f32 = {sbNormal(&b, 0, 0.15), sbNormal(&b, 0, 0.15) * 0.4, sbNormal(&b, 0, 0.15)}
        sbBall(&b, p, sbUniform(&b, 0.3, 0.75), sbRgb(0.1, 0.45, 1), sbUniform(&b, 0.05, 0.1))
    }
    for _ in 0 ..< 900 { // foreground stars all around
        sbBall(&b, sbSphere(&b) * sbUniform(&b, 5, 8), sbUniform(&b, 0.012, 0.022), sbRgb(sbUniform(&b, 0, 1), 0.15, 1), sbUniform(&b, 0.6, 1))
    }
    for i in 0 ..< b.n { // the tilt and the lift of the whole galaxy
        s: ^splats.Splat = &out[i]
        s.position = sbRotX(s.position, 24) + {0, 1.6, 0}
        for k in 0 ..< 3 {
            s.axes[k] = sbRotX(s.axes[k], 24)
        }
        splats.SplatSetNormal(s)
    }
    splats.SplatsOrder(out[:b.n])
    return b.n
}

// A brass clockwork solar system: a glowing sun on a stepped brass base, six planets on arms and posts, a ringed giant, dotted orbits.
sceneOrrery :: proc(out: []splats.Splat) -> int {
    state: rand.Default_Random_State
    b: SceneBuilder = sbBegin(out, &state, 23)
    hub: [3]f32 = {0, 1.5, 0}
    brass :: proc(b: ^SceneBuilder, v: f32) -> [3]f32 {
        return sbRgb(0.11, 0.6, v * sbUniform(b, 0.7, 1))
    }
    for _ in 0 ..< 900 { // the sun
        d: [3]f32 = sbSphere(&b)
        sbDisc(&b, hub + d * 0.32, d, 0.06, 0.01, sbRgb(sbUniform(&b, 0.09, 0.13), 0.6, 1), 0.95)
    }
    for _ in 0 ..< 24 { // its corona
        sbBall(&b, hub + [3]f32{sbNormal(&b, 0, 0.05), sbNormal(&b, 0, 0.05), sbNormal(&b, 0, 0.05)}, sbUniform(&b, 0.4, 0.65), sbRgb(0.08, 0.7, 1), sbUniform(&b, 0.04, 0.07))
    }
    Step :: struct {
        y, radius: f32,
        count:     int,
    }
    for step in ([?]Step{{0, 1.1, 1500}, {0.18, 0.75, 900}, {0.36, 0.45, 500}}) { // a stepped brass drum
        for _ in 0 ..< step.count {
            rad: f32 = step.radius * math.sqrt(sbUniform(&b, 0, 1))
            a: f32 = sbUniform(&b, 0, 2 * math.PI)
            sbDisc(&b, {rad * math.cos(a), step.y + 0.18, rad * math.sin(a)}, {0, 1, 0}, 0.05, 0.005, brass(&b, 0.85) * (0.75 + 0.25 * math.cos(rad * 30)), 0.95)
        }
        for _ in 0 ..< step.count / 2 { // its rim
            a: f32 = sbUniform(&b, 0, 2 * math.PI)
            sbDisc(&b, {step.radius * math.cos(a), step.y + sbUniform(&b, 0, 0.18), step.radius * math.sin(a)}, {math.cos(a), 0, math.sin(a)}, 0.04, 0.005, brass(&b, 0.6), 0.95)
        }
    }
    for _ in 0 ..< 300 { // the column up to the sun
        sbLine(&b, {sbNormal(&b, 0, 0.02), sbUniform(&b, 0.54, 1.2), sbNormal(&b, 0, 0.02)}, {0, 1, 0}, 0.06, 0.035, brass(&b, 1), 0.95)
    }
    Planet :: struct {
        orbit, radius, hue: f32,
        banded:             bool,
        angle:              f32,
    }
    planets: [6]Planet = {{0.75, 0.07, 0.07, false, 0.4}, {1.15, 0.1, 0.13, false, 2.2}, {1.6, 0.12, 0.58, false, 4.0}, {2.1, 0.09, 0.02, false, 5.3}, {2.75, 0.26, 0.08, true, 1.1}, {3.45, 0.2, 0.13, true, 3.0}}
    for planet, k in planets {
        arm_y: f32 = 1.0 - 0.07 * f32(k)
        p: [3]f32 = {planet.orbit * math.cos(planet.angle), 1.5, planet.orbit * math.sin(planet.angle)}
        for _ in 0 ..< int(500 + 2600 * planet.radius) {
            d: [3]f32 = sbSphere(&b)
            rgb: [3]f32
            if planet.banded {
                band: f32 = 0.5 + 0.5 * math.sin(d.y * 14 + 0.6 * math.sin(d.y * 5))
                rgb = sbRgb(planet.hue + 0.03 * band, 0.45 + 0.2 * band, 0.6 + 0.4 * band)
            } else {
                rgb = sbRgb(planet.hue + sbNormal(&b, 0, 0.015), 0.55, sbUniform(&b, 0.75, 1))
            }
            sbDisc(&b, p + d * planet.radius, d, 0.11 * planet.radius + 0.012, 0.006, rgb, 0.95)
        }
        for _ in 0 ..< int(planet.orbit * 70) { // the arm out from the column
            t: f32 = sbUniform(&b, 0.02, 1)
            sbLine(&b, {p.x * t, arm_y, p.z * t}, {math.cos(planet.angle), 0, math.sin(planet.angle)}, 0.05, 0.012, brass(&b, 1), 0.95)
        }
        for _ in 0 ..< 40 { // the post up to the planet
            sbLine(&b, {p.x, sbUniform(&b, arm_y, 1.5 - planet.radius), p.z}, {0, 1, 0}, 0.04, 0.01, brass(&b, 1), 0.95)
        }
        for _ in 0 ..< int(planet.orbit * 110) { // the dotted orbit
            a: f32 = sbUniform(&b, 0, 2 * math.PI)
            sbBall(&b, {planet.orbit * math.cos(a), 1.5, planet.orbit * math.sin(a)}, 0.01, sbRgb(0.6, 0.2, 0.8), 0.5)
        }
        if k == 4 { // the ringed giant, with a gap
            for _ in 0 ..< 1800 {
                rr: f32 = sbUniform(&b, planet.radius * 1.4, planet.radius * 2.3)
                a: f32 = sbUniform(&b, 0, 2 * math.PI)
                if abs(rr - planet.radius * 1.85) <= 0.08 * planet.radius {
                    continue
                }
                sbBall(&b, sbRotX({rr * math.cos(a), 0, rr * math.sin(a)}, 26) + p, 0.014, sbRgb(0.1, 0.3, 0.6 + 0.4 * math.pow(math.sin(rr * 40), 2)), 0.8)
            }
        }
    }
    splats.SplatsOrder(out[:b.n])
    return b.n
}

// Scene `index`: 0 the garden, 1 fireworks, 2 aurora, 3 jellyfish, 4 galaxy, 5 orrery
sceneByIndex :: proc(index: int, out: []splats.Splat) -> int {
    switch index {
    case 1: return sceneFireworks(out)
    case 2: return sceneAurora(out)
    case 3: return sceneJellyfish(out)
    case 4: return sceneGalaxy(out)
    case 5: return sceneOrrery(out)
    }
    return sceneProcedural(out)
}

SCENE_NAMES :: [SCENE_COUNT]string{"garden", "fireworks", "aurora", "jellyfish", "galaxy", "orrery"}
// where the camera starts: the aurora's stars and the galaxy's are far out
SCENE_DISTANCES :: [SCENE_COUNT]f32{9, 9, 14, 9, 12, 8}
