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
