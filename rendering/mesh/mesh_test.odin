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

@(test)
FrameTest :: proc(t: ^testing.T) {
    // a quad in the xy plane whose u runs along x and whose v runs down along -y: the tangent points along +x, the bitangent against v (up, +y)
    vertices: [4]Vertex = {
        {position = {0, 1, 0}, normal = {0, 0, 1}, uv = {0, 0}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 0}},
        {position = {1, 0, 0}, normal = {0, 0, 1}, uv = {1, 1}},
        {position = {0, 0, 0}, normal = {0, 0, 1}, uv = {0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    frames: [4][2][3]f32
    VertexFrames(vertices[:], indices[:], frames[:])
    for frame in frames {
        testing.expect(t, frame[0].x > 0 && abs(frame[0].y) < 1e-5, "the tangent follows u")
        testing.expect(t, frame[1].y > 0 && abs(frame[1].x) < 1e-5, "the bitangent points against v")
    }
    // uvs without an area give no frame
    flat: [3]Vertex = {{position = {0, 0, 0}}, {position = {1, 0, 0}}, {position = {0, 1, 0}}}
    _, _, ok := TriangleFrame(flat[0], flat[1], flat[2])
    testing.expect(t, !ok)
}
