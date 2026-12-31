#+build !js
package render_shaders

import "core:strconv"
import "core:strings"
import "core:testing"

// The constants of the settings head read back as the same f32 bits in both languages, so a baked program computes what the rows give
@(test)
test_ao_settings_head_keeps_the_values :: proc(t: ^testing.T) {
    row2: [4]f32 = {0.4371, 0.615, 1.457, 2.2}
    row3: [4]f32 = {2.0, 0.0, 3.3, 9}
    buffer: [AO_SETTINGS_HEAD_SIZE]u8
    for hlsl in ([2]bool{false, true}) {
        head: string = AmbientOcclusionSettingsHead(buffer[:], row2, row3, hlsl)
        testing.expect(t, strings.has_prefix(head, "#define R_GTAO_SETTINGS\n"))
        testing.expect(t, strings.contains(head, "static const float4" if hlsl else "const vec4"))
        values: [dynamic]f32
        values.allocator = context.temp_allocator
        rest: string = head
        for {
            at: int = strings.index_any(rest, "(,")
            if at < 0 { break }
            rest = rest[at + 1:]
            end: int = strings.index_any(rest, ",)")
            if end < 0 { break }
            value, ok := strconv.parse_f32(strings.trim_space(rest[:end]))
            if ok { append(&values, value) }
        }
        testing.expect_value(t, len(values), 8)
        if len(values) != 8 { continue }
        for i in 0 ..< 4 { testing.expect_value(t, values[i], row2[i]) }
        for i in 0 ..< 3 { testing.expect_value(t, values[4 + i], row3[i]) }
    }
    // a buffer too small answers "" rather than a cut head
    small: [40]u8
    testing.expect_value(t, AmbientOcclusionSettingsHead(small[:], row2, row3, false), "")
}

// The half pass: a decal on a slanted ground is not cut by the nearest depth of its block, a particle clearly behind is; the composite
// mixes four half pixels of the pixel's surface bilinearly and takes the nearest in depth at an edge (the smoke behind a crate stays off
// the crate, the smoke in front of it stays on).
@(test)
half_pass_test :: proc(t: ^testing.T) {
    testing.expect(t, !HalfHidden(10, 10.1), "a decal 1 % behind the nearest depth of its block shows")
    testing.expect(t, HalfHidden(10, 10.5), "a particle 5 % behind is hidden")
    testing.expect(t, !HalfHidden(10, 9), "a particle in front shows")
    red: [4]f32 = {1, 0, 0, 1}
    clear: [4]f32 = {}
    colours: [4][4]f32 = {red, clear, red, clear}
    mixed: [4]f32 = HalfUpsample(20, {20, 20.2, 19.9, 20}, colours, {0.25, 0.5})
    testing.expectf(t, abs(mixed.a - 0.75) < 1e-5, "one surface: bilinear, %v", mixed)
    // a crate at depth 10 (the pixel) in front of a wall at 30: the half pixels of the wall carry smoke, those of the crate none
    edge: [4]f32 = HalfUpsample(10, {30, 10.1, 30, 30}, {red, clear, red, red}, {0.25, 0.5})
    testing.expect_value(t, edge, clear)
    wall: [4]f32 = HalfUpsample(30, {30, 10.1, 30, 10}, {red, clear, red, clear}, {0.75, 0.5})
    testing.expect_value(t, wall, red)
    // two half pixels of the wall: mixed between them by their bilinear weights, not one taken whole
    blue: [4]f32 = {0, 0, 1, 1}
    both: [4]f32 = HalfUpsample(30, {30, 30, 10, 10}, {red, blue, clear, clear}, {0.25, 0.25})
    testing.expectf(t, abs(both.r - 0.75) < 1e-5 && abs(both.b - 0.25) < 1e-5 && abs(both.a - 1) < 1e-5, "the wall's two half pixels mixed: %v", both)
}
