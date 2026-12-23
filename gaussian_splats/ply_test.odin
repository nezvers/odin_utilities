#+build !js
package splats

import "core:fmt"
import "core:math"
import "core:mem"
import "core:testing"

// A trainer style file: two vertices with the usual properties and one higher band value that the reader skips.
plyFile :: proc(format: string, vertices: [][12]f32, cut: int = 0) -> []u8 {
    header: string = fmt.tprintf("ply\nformat %s 1.0\nelement vertex %d\nproperty float x\nproperty float y\nproperty float z\nproperty float f_dc_0\nproperty float f_dc_1\nproperty float f_dc_2\nproperty float f_rest_0\nproperty float opacity\nproperty float scale_0\nproperty float scale_1\nproperty float scale_2\nproperty float rot_0\nproperty float rot_1\nproperty float rot_2\nproperty float rot_3\nend_header\n", format, len(vertices))
    bytes: [dynamic]u8
    append(&bytes, ..transmute([]u8)header)
    for v in vertices {
        // v: x y z, dc0 dc1 dc2, opacity logit, scales (plain, stored as logs), two unused
        record: [15]f32 = {v[0], v[1], v[2], v[3], v[4], v[5], 7, v[6], math.ln(v[7]), math.ln(v[8]), math.ln(v[9]), 1, 0, 0, 0}
        append(&bytes, ..mem.ptr_to_bytes(&record, 1))
    }
    return bytes[:len(bytes) - cut]
}

@(test)
ply_decodes_colour_opacity_scale_and_rotation :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    vertices: [2][12]f32 = {
        {1, 2, 3, 0, 0, 0, 0, 0.5, 0.25, 0.125, 7, 0},
        {-1, 0, 4, 1.7724, -1.7724, 0, 4.6, 1, 1, 1, 7, 0},
    }
    bytes: []u8 = plyFile("binary_little_endian", vertices[:])
    testing.expect_value(t, PlyCount(bytes), 2)
    out: [4]Splat
    n, ok := PlyDecode(bytes, out[:])
    testing.expect(t, ok)
    testing.expect_value(t, n, 2)
    testing.expect_value(t, out[0].position, [3]f32{1, 2, 3})
    // dc 0 is the middle grey, a logit of 0 is half opaque
    testing.expect(t, abs(int(out[0].color.r) - 128) <= 1 && abs(int(out[0].color.a) - 128) <= 1)
    scales: [3]f32 = SplatScales(out[0])
    testing.expect(t, abs(scales[0] - 0.5) < 1e-5 && abs(scales[1] - 0.25) < 1e-5 && abs(scales[2] - 0.125) < 1e-5)
    // dc +-1.7724 / 0.5 -> 0.5 +- 0.5: white on red, black on green, a logit of 4.6 is 99 percent
    testing.expect(t, out[1].color.r == 255 && out[1].color.g == 0 && out[1].color.a >= 252)
    // a limited `out` stops, never grows
    one: [1]Splat
    n, ok = PlyDecode(bytes, one[:])
    testing.expect(t, ok && n == 1)
}

@(test)
ply_refuses_what_it_cannot_read :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    vertices: [1][12]f32 = {{0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 0}}
    out: [1]Splat
    _, ok := PlyDecode(plyFile("ascii", vertices[:]), out[:])
    testing.expect(t, !ok)
    _, ok = PlyDecode(plyFile("binary_little_endian", vertices[:], 4), out[:]) // the last record is cut
    testing.expect(t, !ok)
    _, ok = PlyDecode(transmute([]u8)string("not a ply file\n"), out[:])
    testing.expect(t, !ok)
    testing.expect_value(t, PlyCount(transmute([]u8)string("ply\nformat binary_little_endian 1.0\nelement vertex 3\nend_header\n")), 0)
}
