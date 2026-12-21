#+build !js
package meshopt_io

import "core:testing"
import mo ".."

@(test)
FormatOfTest :: proc(t: ^testing.T) {
    testing.expect_value(t, FormatOf("a/b.OBJ"), Format.Obj)
    testing.expect_value(t, FormatOf("x.glb"), Format.Glb)
    testing.expect_value(t, FormatOf("x.gltf"), Format.Gltf)
    testing.expect_value(t, FormatOf("x.png"), Format.Unknown)
    testing.expect_value(t, FormatOf("noext"), Format.Unknown)
}

@(test)
ObjRoundTripTest :: proc(t: ^testing.T) {
    // a quad with a negative index and a polygon cut into two triangles
    source: string = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\nf 1/1 2/2 3/3 4/4\nf -4 -3 -2\n"
    vertices, indices, ok := MeshLoad(transmute([]u8)source, .Obj, context.allocator)
    defer { delete(vertices); delete(indices) }
    testing.expect(t, ok)
    testing.expect_value(t, len(indices), 9)
    testing.expect_value(t, len(vertices), 7)  // the last triangle has no uvs: three distinct triples
    testing.expect_value(t, vertices[0].normal, [3]f32{0, 0, 1})

    text := MeshSaveObj(vertices, indices, context.allocator)
    defer delete(text)
    again, again_indices, again_ok := MeshLoad(text, .Obj, context.allocator)
    defer { delete(again); delete(again_indices) }
    testing.expect(t, again_ok)
    testing.expect_value(t, len(again_indices), len(indices))
    testing.expect_value(t, len(again), len(vertices))
}

@(test)
GlbRoundTripTest :: proc(t: ^testing.T) {
    vertices: [4]mo.Vertex = {
        {position = {0, 0, 0}, normal = {0, 0, 1}, uv = {0, 0}},
        {position = {1, 0, 0}, normal = {0, 0, 1}, uv = {1, 0}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 1}},
        {position = {0, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    glb := MeshSaveGlb(vertices[:], indices[:], context.allocator)
    defer delete(glb)
    loaded, loaded_indices, ok := MeshLoad(glb, .Glb, context.allocator)
    defer { delete(loaded); delete(loaded_indices) }
    testing.expect(t, ok)
    testing.expect_value(t, len(loaded), 4)
    testing.expect_value(t, len(loaded_indices), 6)
    testing.expect_value(t, loaded[2].position, [3]f32{1, 1, 0})
    testing.expect_value(t, loaded[2].uv, [2]f32{1, 1})
}

@(test)
LoadAdventurerTest :: proc(t: ^testing.T) {
    vertices, indices, ok := MeshLoadFile(#directory + "../../assets/gltf/Adventurer.glb", context.allocator)
    defer { delete(vertices); delete(indices) }
    testing.expect(t, ok)
    testing.expect(t, len(indices) > 3000 && len(indices) % 3 == 0)
}
