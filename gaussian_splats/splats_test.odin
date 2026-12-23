#+build !js
package splats

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:os"
import "core:testing"

record_bytes :: proc(position: [3]f32, scale: [3]f32, rgba: [4]u8, rotation: [4]u8) -> [SPLAT_RECORD_BYTES]u8 {
    out: [SPLAT_RECORD_BYTES]u8
    floats: [6]f32 = {position.x, position.y, position.z, scale.x, scale.y, scale.z}
    for i in 0 ..< 24 {
        out[i] = (^[24]u8)(&floats)[i]
    }
    for i in 0 ..< 4 {
        out[24 + i] = rgba[i]
        out[28 + i] = rotation[i]
    }
    return out
}

near :: proc(a, b: [3]f32, eps: f32) -> bool {
    d: [3]f32 = a - b
    return abs(d.x) < eps && abs(d.y) < eps && abs(d.z) < eps
}

@(test)
splat_is_two_cache_lines :: proc(t: ^testing.T) {
    testing.expect_value(t, size_of(Splat), 64)
}

@(test)
decode_reads_position_colour_and_the_rotated_axes :: proc(t: ^testing.T) {
    // 90 degrees about z: (w, z) = (0.7071, 0.7071) -> bytes 128 + 0.7071 * 128 = 218.5, read back as 218 (normalised on decode).
    a: [SPLAT_RECORD_BYTES]u8 = record_bytes({1, 2, 3}, {3, 1, 1}, {10, 20, 30, 255}, {218, 128, 128, 218})
    b: [SPLAT_RECORD_BYTES]u8 = record_bytes({0, 0, 0}, {2, 2, 2}, {1, 2, 3, 128}, {255, 128, 128, 128})
    bytes: [2 * SPLAT_RECORD_BYTES]u8
    copy(bytes[:SPLAT_RECORD_BYTES], a[:])
    copy(bytes[SPLAT_RECORD_BYTES:], b[:])
    out: [4]Splat
    testing.expect_value(t, SplatCount(bytes[:]), 2)
    n: int = SplatDecode(bytes[:], out[:])
    testing.expect_value(t, n, 2)
    testing.expect(t, near(out[0].position, {1, 2, 3}, 1e-6))
    testing.expect_value(t, out[0].color, [4]u8{10, 20, 30, 255})
    // The long axis (3 along x) now points along +y.
    testing.expect(t, near(out[0].axes[0], {0, 3, 0}, 0.05), fmt.tprint(out[0].axes[0]))
    testing.expect(t, near(out[1].axes[0], {2, 0, 0}, 0.02))
    // Stops at the end of the buffer instead of growing.
    short: [1]Splat
    testing.expect_value(t, SplatDecode(bytes[:], short[:]), 1)
}

@(test)
normal_is_the_shortest_axis_scaled_by_flatness :: proc(t: ^testing.T) {
    flat: Splat = SplatMake({0, 0, 0}, {1, 1, 0.01}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, near(SplatNormal(flat), {0, 0, 0.99}, 1e-3), fmt.tprint(flat.normal))
    round: Splat = SplatMake({0, 0, 0}, {1, 1, 1}, {255, 255, 255, 255}, {1, 0, 0, 0})
    testing.expect(t, near(SplatNormal(round), {}, 1e-6))
}

@(test)
importance_orders_the_big_opaque_splats_first :: proc(t: ^testing.T) {
    splats: [3]Splat = {
        SplatMake({0, 0, 0}, {0.1, 0.1, 0.1}, {0, 0, 0, 255}, {1, 0, 0, 0}),
        SplatMake({0, 0, 0}, {1, 1, 1}, {0, 0, 0, 255}, {1, 0, 0, 0}),
        SplatMake({0, 0, 0}, {1, 1, 1}, {0, 0, 0, 25}, {1, 0, 0, 0}),
    }
    SplatsOrder(splats[:])
    testing.expect_value(t, splats[0].color.a, 255)
    testing.expect_value(t, splats[0].axes[0].x, 1)
    testing.expect_value(t, splats[1].color.a, 25)
    testing.expect_value(t, splats[2].axes[0].x, 0.1)
}

@(test)
import_drops_faint_giant_and_far_splats_and_fits_the_rest :: proc(t: ^testing.T) {
    splats: [dynamic]Splat
    defer delete(splats)
    // A ring of 100 ordinary splats at radius 1 (the fit scales it to 3), then three that must go.
    for i in 0 ..< 100 {
        angle: f32 = f32(i) / 100 * 2 * math.PI
        append(&splats, SplatMake({math.cos(angle), 0, math.sin(angle)}, {0.01, 0.01, 0.01}, {9, 9, 9, 255}, {1, 0, 0, 0}))
    }
    append(&splats, SplatMake({0, 0, 0}, {0.01, 0.01, 0.01}, {9, 9, 9, 2}, {1, 0, 0, 0}))      // faint
    append(&splats, SplatMake({0, 0, 0}, {5, 5, 5}, {9, 9, 9, 255}, {1, 0, 0, 0}))             // giant
    append(&splats, SplatMake({100, 0, 0}, {0.01, 0.01, 0.01}, {9, 9, 9, 255}, {1, 0, 0, 0}))  // background
    scratch: [dynamic]f32
    defer delete(scratch)
    resize(&scratch, len(splats))
    n: int = SplatsImport(splats[:], scratch[:])
    testing.expect_value(t, n, 100)
    for s in splats[:n] {
        testing.expect(t, abs(math.sqrt(s.position.x * s.position.x + s.position.z * s.position.z) - 3) < 0.1)
    }
    // Axes scale with the positions.
    testing.expect(t, abs(splats[0].axes[0].x - 0.03) < 1e-3)
}

@(test)
flip_and_rotate_keep_the_shape :: proc(t: ^testing.T) {
    s: [1]Splat = {SplatMake({1, 2, 3}, {3, 1, 0.1}, {0, 0, 0, 255}, {0.9, 0.1, 0.2, 0.3})}
    before: Splat = s[0]
    SplatsFlipY(s[:])
    testing.expect(t, near(s[0].position, {1, -2, 3}, 1e-6))
    testing.expect(t, near(SplatNormal(s[0]), {f32(before.normal.x), -f32(before.normal.y), f32(before.normal.z)}, 1e-6))
    // A half turn about y: x and z change sign, lengths of the axes do not.
    SplatsRotate(s[:], matrix[3, 3]f32{-1, 0, 0, 0, 1, 0, 0, 0, -1})
    testing.expect(t, near(s[0].position, {-1, -2, -3}, 1e-6))
    after: [3]f32 = SplatScales(s[0])
    scales: [3]f32 = SplatScales(before)
    testing.expect(t, near(after, scales, 1e-5))
}

@(test)
level_turns_a_tilted_floor_to_horizontal :: proc(t: ^testing.T) {
    // A floor of 2 000 points tilted 20 degrees about x, with 500 points above it.
    tilt: f32 = math.to_radians(f32(20))
    up: [3]f32 = {0, math.cos(tilt), math.sin(tilt)}
    across: [3]f32 = {1, 0, 0}
    along: [3]f32 = {0, -math.sin(tilt), math.cos(tilt)}
    state: rand.Default_Random_State = rand.create(5)
    gen: rand.Generator = rand.default_random_generator(&state)
    splats: [dynamic]Splat
    defer delete(splats)
    for _ in 0 ..< 2000 {
        p: [3]f32 = across * (rand.float32_range(-3, 3, gen)) + along * (rand.float32_range(-3, 3, gen))
        append(&splats, SplatMake(p[:], {0.05, 0.05, 0.05}, {1, 1, 1, 255}, {1, 0, 0, 0}))
    }
    for _ in 0 ..< 500 {
        p: [3]f32 = across * (rand.float32_range(-1, 1, gen)) + along * (rand.float32_range(-1, 1, gen)) + up * rand.float32_range(0.2, 2, gen)
        append(&splats, SplatMake(p[:], {0.05, 0.05, 0.05}, {1, 1, 1, 255}, {1, 0, 0, 0}))
    }
    sample: [1500][3]f32
    distances: [1500]f32
    r, found := SplatsLevel(splats[:], sample[:], distances[:], 7)
    testing.expect(t, found)
    turned: [3]f32 = r * up
    testing.expect(t, near(turned, {0, 1, 0}, 0.02), fmt.tprint(turned))
    // A wall (a plane whose normal is horizontal) is no floor.
    wall: [dynamic]Splat
    defer delete(wall)
    for _ in 0 ..< 500 {
        p: [3]f32 = {0, rand.float32_range(-1, 1, gen), rand.float32_range(-1, 1, gen)}
        append(&wall, SplatMake(p[:], {0.05, 0.05, 0.05}, {1, 1, 1, 255}, {1, 0, 0, 0}))
    }
    _, wall_found := SplatsLevel(wall[:], sample[:], distances[:], 7)
    testing.expect(t, !wall_found)
}

@(test)
rotation_onto_handles_equal_and_opposite_vectors :: proc(t: ^testing.T) {
    testing.expect(t, near(RotationOnto({0, 1, 0}, {0, 1, 0}) * [3]f32{1, 2, 3}, {1, 2, 3}, 1e-6))
    r: matrix[3, 3]f32 = RotationOnto({0, -1, 0}, {0, 1, 0})
    testing.expect(t, near(r * [3]f32{0, -1, 0}, {0, 1, 0}, 1e-6))
    q: matrix[3, 3]f32 = RotationOnto({1, 0, 0}, {0, 1, 0})
    testing.expect(t, near(q * [3]f32{1, 0, 0}, {0, 1, 0}, 1e-6))
}

@(test)
real_capture_imports :: proc(t: ^testing.T) {
    path: string = #directory + "../assets/gaussian_splats/plush.splat"
    bytes, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        fmt.println("SKIPPED: assets/gaussian_splats/plush.splat is not there (git ignored, see its source in rendering/docs/SPLATS_DCSPLAT.md)")
        return
    }
    defer delete(bytes)
    count: int = SplatCount(bytes)
    splats: [dynamic]Splat
    defer delete(splats)
    resize(&splats, count)
    scratch: [dynamic]f32
    defer delete(scratch)
    resize(&scratch, count)
    testing.expect_value(t, SplatDecode(bytes, splats[:]), count)
    n: int = SplatsImport(splats[:], scratch[:])
    testing.expect(t, n > count / 10 && n <= count, fmt.tprint(n, count))
    SplatsOrder(splats[:n])
    testing.expect(t, SplatImportance(splats[0]) >= SplatImportance(splats[n - 1]))
    for s in splats[:n] {
        testing.expect(t, math.sqrt(dot3(s.position, s.position)) < 3 * 2.5 + 1e-3)
    }
}
