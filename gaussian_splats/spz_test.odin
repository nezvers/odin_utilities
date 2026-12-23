#+build !js
package splats

import "core:compress/deflate"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:testing"

// A version 3 file of two splats with degree 1 harmonics, the way the writer packs it.
spzFile :: proc(version: u32 = 3, count: u32 = 2) -> []u8 {
    out: [dynamic]u8
    magic: [4]u32 = {SPZ_MAGIC, version, count, 0}
    append(&out, ..mem.ptr_to_bytes(&magic, 1)[:12])
    append(&out, 1, 12, 0, 0) // degree 1, 12 fractional bits
    // positions, 24 bit: splat 0 (1.5, -0.5, 0), splat 1 (0, 0, 2)
    position24 :: proc(out: ^[dynamic]u8, value: f32) {
        fixed: i32 = i32(value * 4096)
        append(out, u8(fixed & 0xff), u8((fixed >> 8) & 0xff), u8((fixed >> 16) & 0xff))
    }
    for value in ([6]f32{1.5, -0.5, 0, 0, 0, 2}) { position24(&out, value) }
    append(&out, 255, 128)                         // alphas
    append(&out, 128, 128, 128, 255, 255, 255)     // colours: grey, white
    append(&out, 123, 123, 123, 123, 123, 123)     // scales: exp(123 / 16 - 10) = 0.099
    // rotations (smallest three): splat 0 identity (largest = w, the rest zero), splat 1 all components 0.5 (largest = x)
    identity: u32 = 3 << 30
    half: u32 = 361 | 361 << 10 | 361 << 20
    append(&out, ..mem.ptr_to_bytes(&identity, 1)[:4])
    append(&out, ..mem.ptr_to_bytes(&half, 1)[:4])
    // harmonics, coefficient after coefficient, three channels each: splat 0 has 0.5 in (j 0, red) and -0.5 in (j 1, blue)
    append(&out, 192, 128, 128, 128, 128, 64, 128, 128, 128) // j 0: r g b, j 1: r g b, j 2: r g b
    append(&out, 128, 128, 128, 128, 128, 128, 128, 128, 128)
    return out[:]
}

@(test)
spz_decodes_position_colour_scale_and_rotation :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    plain: []u8 = spzFile()
    testing.expect_value(t, SpzCount(plain), 2)
    out: [2]Splat
    n, ok := SpzDecode(plain, out[:])
    testing.expect(t, ok && n == 2)
    testing.expect(t, abs(out[0].position.x - 1.5) < 1e-6 && abs(out[0].position.y + 0.5) < 1e-6 && out[1].position.z == 2, "24 bit fixed point, signed")
    testing.expect(t, out[0].color.a == 255 && out[1].color.a == 128)
    testing.expect(t, abs(int(out[0].color.r) - 128) <= 1 && out[1].color.r == 255)
    scales: [3]f32 = SplatScales(out[0])
    testing.expect(t, abs(scales[0] - 0.0990) < 1e-3, fmt.tprint(scales))
    // identity: the axes are the unit axes times the scale; all 0.5: a rotation of 120 degrees about (1, 1, 1), which turns x onto y
    testing.expect(t, abs(out[0].axes[0].x - scales[0]) < 1e-5)
    testing.expect(t, abs(out[1].axes[0].y - scales[0]) < 2e-3, fmt.tprint(out[1].axes[0]))
    one: [1]Splat
    n, ok = SpzDecode(plain, one[:])
    testing.expect(t, ok && n == 1)
    degree: int = SpzShDegree(plain)
    testing.expect_value(t, degree, 1)
    sh: [18]f16
    testing.expect_value(t, SpzDecodeSh(plain, sh[:]), 1)
    testing.expect_value(t, sh[0], f16(0.5)) // red, coefficient 0
    testing.expect_value(t, sh[2 * 3 + 1], f16(-0.5)) // blue, coefficient 1
    testing.expect_value(t, sh[9], f16(0)) // the second splat is at zero
}

@(test)
spz_refuses_what_it_cannot_read :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    out: [2]Splat
    plain: []u8 = spzFile()
    _, ok := SpzDecode(plain[:len(plain) - 5], out[:])
    testing.expect(t, !ok, "a cut file")
    _, ok = SpzDecode(spzFile(4), out[:])
    testing.expect(t, !ok, "version 4 is a zstd container")
    bad: []u8 = spzFile()
    bad[0] = 'X'
    _, ok = SpzDecode(bad, out[:])
    testing.expect(t, !ok)
}

// A real file from the library's samples (git ignored): gunzipped, then read.
@(test)
real_spz_decodes :: proc(t: ^testing.T) {
    path: string = #directory + "../assets/gaussian_splats/hornedlizard.spz"
    packed, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        fmt.println("SKIPPED: assets/gaussian_splats/hornedlizard.spz is not there (git ignored, a sample of github.com/nianticlabs/spz)")
        return
    }
    defer delete(packed)
    unpacked: [dynamic]u8
    defer delete(unpacked)
    testing.expect(t, deflate.decompress_gzip(&unpacked, packed) == nil)
    plain: []u8 = unpacked[:]
    count: int = SpzCount(plain)
    testing.expect(t, count > 100000, fmt.tprint(count))
    all: []Splat = make([]Splat, count)
    defer delete(all)
    n, ok := SpzDecode(plain, all)
    testing.expect(t, ok && n == count)
    faint: int = 0
    for s in all {
        scales: [3]f32 = SplatScales(s)
        testing.expect(t, scales[0] > 0 && scales[0] < 1e3 && !math.is_nan(s.position.x))
        if s.color.a < 16 { faint += 1 }
    }
    testing.expect(t, faint < count / 2, fmt.tprint(faint, count))
    degree: int = SpzShDegree(plain)
    if degree > 0 {
        sh: []f16 = make([]f16, count * ShPerSplat(degree))
        defer delete(sh)
        testing.expect_value(t, SpzDecodeSh(plain, sh), degree)
    }
}
