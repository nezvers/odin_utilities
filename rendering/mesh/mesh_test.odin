#+build !js
package render_mesh

import "core:testing"

@(test)
ZeroPartTest :: proc(t: ^testing.T) {
    // a part made by hand with only a range and a color has no texture, is opaque and one sided
    part: Part = {index_offset = 3, index_count = 6, color = {1, 0, 0, 1}}
    testing.expect_value(t, part.image, 0)
    testing.expect_value(t, part.alpha_mode, PartAlpha.Opaque)
    testing.expect(t, !part.double_sided)
    for slot in part.maps { testing.expect_value(t, slot, 0) }
    // the layout the file formats rely on: 8 floats per vertex
    testing.expect_value(t, size_of(Vertex), 32)
}