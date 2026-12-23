#+build !js
package splats

import "core:math"
import "core:math/linalg"
import "core:testing"

@(test)
sh_degree_one_follows_the_direction :: proc(t: ^testing.T) {
    // only the first coefficient of red: -C1 * y
    sh: [9]f16
    sh[0] = 1
    base: [4]u8 = {128, 128, 128, 200}
    up: [4]u8 = ShColor(base, sh[:], 1, {0, 5, 0})
    testing.expect(t, up.r < 10 && up.g == 128 && up.b == 128 && up.a == 200, "looking along +y subtracts C1 from red")
    down: [4]u8 = ShColor(base, sh[:], 1, {0, -2, 0})
    testing.expect(t, down.r > 245, "looking along -y adds it")
    side: [4]u8 = ShColor(base, sh[:], 1, {1, 0, 0})
    testing.expect_value(t, side.r, u8(128))
    testing.expect_value(t, ShColor(base, sh[:], 0, {0, 1, 0}), base)
    testing.expect_value(t, ShPerSplat(3), 45)
}

@(test)
sh_degree_three_is_unit_normalised :: proc(t: ^testing.T) {
    // the harmonics are orthonormal: the mean of the squared basis over the sphere is 1 / (4 pi) of each band's weight, so a
    // coefficient of 1 on one basis function has a root mean square of 1 / sqrt(4 pi) over the sphere
    for basis in 0 ..< 15 {
        sh: [45]f16
        sh[basis] = 1
        sum: f64 = 0
        count: int = 0
        steps: int = 120
        for i in 0 ..< steps {
            theta: f32 = (f32(i) + 0.5) / f32(steps) * math.PI
            for j in 0 ..< 2 * steps {
                phi: f32 = (f32(j) + 0.5) / f32(2 * steps) * 2 * math.PI
                d: [3]f32 = {math.sin(theta) * math.cos(phi), math.cos(theta), math.sin(theta) * math.sin(phi)}
                v: f32 = shChannel(sh[0:15], 3, d)
                sum += f64(v * v) * f64(math.sin(theta))
                count += 1
            }
        }
        integral: f64 = sum * (math.PI / f64(steps)) * (2 * math.PI / f64(2 * steps))
        testing.expect(t, abs(integral - 1) < 0.01, "each basis function has unit norm over the sphere")
    }
}

@(test)
sh_follows_the_scene_through_flip_and_rotation :: proc(t: ^testing.T) {
    sh: [45]f16
    for i in 0 ..< 45 { sh[i] = f16(math.sin(f32(i) * 1.7) * 0.3) }
    original: [1]Splat = {SplatMake({1, 2, 3}, {0.1, 0.1, 0.1}, {100, 150, 200, 255}, {1, 0, 0, 0})}
    eye: [3]f32 = {-2, 1, 8}
    projected: [1]Projected
    projected[0].source = 0
    ShShade(projected[:], original[:], sh[:], 3, ShFrameMake(), eye)
    expected: [4]u8 = projected[0].color

    // the same scene flipped and turned: the eye goes with it and the frame is kept up to date
    moved: [1]Splat = original
    frame: ShFrame = ShFrameMake()
    turn: matrix[3, 3]f32 = RotationOnto({0, 1, 0}, {0.3, 0.9, 0.3})
    SplatsFlipY(moved[:])
    ShFrameFlipY(&frame)
    SplatsRotate(moved[:], turn)
    ShFrameRotate(&frame, turn)
    moved_eye: [3]f32 = turn * [3]f32{eye.x, -eye.y, eye.z}
    ShShade(projected[:], moved[:], sh[:], 3, frame, moved_eye)
    for k in 0 ..< 3 {
        testing.expect(t, abs(int(projected[0].color[k]) - int(expected[k])) <= 1, "the colour does not depend on how the scene was turned")
    }
}

@(test)
ids_follow_the_file_order_through_ordering :: proc(t: ^testing.T) {
    a: [3]Splat
    for i in 0 ..< 3 {
        scale: f32 = f32(3 - i) * 0.1 // the third is the smallest, so the order reverses nothing: make the middle one the biggest
        a[i] = SplatMake({f32(i), 0, 0}, {scale, scale, scale}, {255, 255, 255, 255}, {1, 0, 0, 0})
        a[i].id = u32(i)
    }
    a[1].axes[0] *= 10
    SplatsOrder(a[:])
    testing.expect_value(t, a[0].id, u32(1))
    testing.expect_value(t, a[0].position.x, f32(1))
}

@(test)
sh_pack_row_uses_the_degree_three_layout :: proc(t: ^testing.T) {
    // degree 1: 3 numbers a channel; they land at 0, 15 and 30 of the 48, the rest is zero
    sh: [18]f16
    for i in 0 ..< 18 { sh[i] = f16(i + 1) }
    out: [2 * SH_TEXELS * 4]f16
    ShPackRow(sh[:], 1, 0, 2, out[:])
    testing.expect_value(t, out[0], f16(1))
    testing.expect_value(t, out[2], f16(3))
    testing.expect_value(t, out[3], f16(0))
    testing.expect_value(t, out[15], f16(4))
    testing.expect_value(t, out[30], f16(7))
    testing.expect_value(t, out[47], f16(0))
    testing.expect_value(t, out[48], f16(10)) // the second splat
    testing.expect_value(t, ShTextureHeight(SH_ROW_SPLATS + 1), 2)
}

@(test)
sh_rotation_matrix_reads_the_turned_directions :: proc(t: ^testing.T) {
    // coefficients of three bands, a turn about a skew axis, and directions that are not the ones the matrix was fitted on
    c: [15]f32
    for i in 0 ..< 15 { c[i] = f32((i * 7) % 11) / 5 - 1 }
    turn: matrix[3, 3]f32 = linalg.matrix3_from_quaternion(linalg.quaternion_angle_axis_f32(1.1, linalg.normalize([3]f32{0.3, -0.8, 0.5})))
    m: ShMatrix = ShRotationMake(turn, 3)
    turned: [15]f32 = c
    ShRotateChannel(&m, turned[:], 3)
    original, baked: [15]f16
    for i in 0 ..< 15 { original[i], baked[i] = f16(c[i]), f16(turned[i]) }
    worst: f32
    for i in 0 ..< 40 {
        d: [3]f32 = linalg.normalize([3]f32{math.sin(f32(i) * 1.7) + 0.2, math.cos(f32(i) * 0.9), math.sin(f32(i) * 2.3 + 1)})
        expected: f32 = shChannel(original[:], 3, linalg.transpose(turn) * d)
        worst = max(worst, abs(shChannel(baked[:], 3, d) - expected))
    }
    testing.expect(t, worst < 2e-3, "the baked coefficients read the file's directions through the turn")
    // no turn changes nothing
    identity: ShMatrix = ShRotationMake(ShFrameMake(), 3)
    for i in 0 ..< 15 { testing.expect(t, abs(identity[i][i] - 1) < 1e-4) }
}
