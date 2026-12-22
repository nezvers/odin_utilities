package render_samples

// Test meshes for the renderers and the mesh tools: a torus with a few materials, each made in code (the textures are PNG files written here), so a test or a demo does not depend on
// downloaded assets. The mesh tools save them as .glb files for their scripts, the renderers draw them and check what a material does. Nothing here depends on a framework; the
// caller gives the allocator, `SampleDestroy` gives the memory back.

import "base:runtime"
import "core:image"
import "core:image/png"
import "core:math"
import rmesh "../mesh"

SampleKind :: enum {
    Torus,      // no material: the default color
    Checker,    // a base color texture
    Bumpy,      // the checker with a normal map of stripes that tilt the normal to the two sides
    Leafy,      // a texture whose cells are opaque or clear, alpha mode Mask
    Glassy,     // no texture, a blue color with alpha 0.5 and alpha mode Blend
    Metal,      // a gold part with a metallic factor of 1 and a medium rough surface (the factors only, the map is tested with a model)
    Glowing,    // a dark part whose stripes glow (emissive map and factor) and whose other stripes are darker in the ambient light (occlusion map)
}

SAMPLE_NAMES: [SampleKind]string = {.Torus = "Torus", .Checker = "Checker", .Bumpy = "Bumpy", .Leafy = "Leafy", .Glassy = "Glassy", .Glowing = "Glowing", .Metal = "Metal"}

// The images are PNG files; `Part.image` and `Part.maps` count into them the way the mesh tools do (1 + the index, 0 for none)
Sample :: struct {
    vertices: []rmesh.Vertex,
    indices:  []u32,
    parts:    []rmesh.Part,
    images:   [][]u8,
    allocator: runtime.Allocator,
}

TORUS_MAJOR :: 200
TORUS_MINOR :: 100
CELLS :: 16                     // the textures are 16 x 16 pixels

SampleMake :: proc(kind: SampleKind, allocator: runtime.Allocator) -> (sample: Sample) {
    sample.allocator = allocator
    sample.vertices, sample.indices = TorusMake(TORUS_MAJOR, TORUS_MINOR, allocator)
    if kind == .Torus { return }
    // the stripes and cells repeat around the torus
    for &v in sample.vertices { v.uv *= {12, 6} }
    parts: [1]rmesh.Part = {{index_offset = 0, index_count = len(sample.indices), color = {1, 1, 1, 1}}}
    images: [2][]u8
    count: int
    switch kind {
    case .Torus:
    case .Checker:
        images[0] = png16(allocator, proc(x, y: int) -> [4]u8 { return {230, 140, 40, 255} if (x / 2 + y / 2) % 2 == 0 else {40, 90, 200, 255} })
        count = 1
        parts[0].image = 1
    case .Bumpy:
        images[0] = png16(allocator, proc(x, y: int) -> [4]u8 { return {230, 140, 40, 255} if (x / 2 + y / 2) % 2 == 0 else {40, 90, 200, 255} })
        images[1] = png16(allocator, proc(x, y: int) -> [4]u8 { return {217, 128, 180, 255} if (x / 2) % 2 == 0 else {38, 128, 180, 255} })
        count = 2
        parts[0].image = 1
        parts[0].maps[.Normal] = 2
    case .Leafy:
        images[0] = png16(allocator, proc(x, y: int) -> [4]u8 { return {60, 180, 70, 255} if (x / 4 + y / 4) % 2 == 0 else {60, 180, 70, 0} })
        count = 1
        parts[0].image = 1
        parts[0].alpha_mode = .Mask
        parts[0].alpha_cutoff = 0.5
    case .Glassy:
        parts[0].color = {0.2, 0.5, 0.9, 0.5}
        parts[0].alpha_mode = .Blend
    case .Metal:
        parts[0].color = {1, 0.78, 0.34, 1}
        parts[0].metallic = 1
        parts[0].roughness = 0.3
    case .Glowing:
        images[0] = png16(allocator, proc(x, y: int) -> [4]u8 { return {0, 255, 120, 255} if (x / 4) % 2 == 0 else {0, 0, 0, 255} })
        images[1] = png16(allocator, proc(x, y: int) -> [4]u8 { return {255, 255, 255, 255} if (y / 4) % 2 == 0 else {30, 30, 30, 255} })
        count = 2
        parts[0].color = {0.3, 0.3, 0.3, 1}
        parts[0].emissive = {1, 1, 1}
        parts[0].occlusion_strength = 1
        parts[0].maps[.Emissive] = 1
        parts[0].maps[.Occlusion] = 2
    }
    sample.parts = make([]rmesh.Part, 1, allocator)
    sample.parts[0] = parts[0]
    sample.images = make([][]u8, count, allocator)
    for i in 0 ..< count { sample.images[i] = images[i] }
    return
}

SampleDestroy :: proc(sample: ^Sample) {
    delete(sample.vertices, sample.allocator)
    delete(sample.indices, sample.allocator)
    delete(sample.parts, sample.allocator)
    for data in sample.images { delete(data, sample.allocator) }
    delete(sample.images, sample.allocator)
    sample^ = {}
}

// A torus of `major` x `minor` quads (two triangles each, every vertex shared): the ring around the hole has radius 1 and the tube 0.35, uvs 0..1 around each
TorusMake :: proc(major, minor: int, allocator: runtime.Allocator) -> (vertices: []rmesh.Vertex, indices: []u32) {
    vertices = make([]rmesh.Vertex, major * minor, allocator)
    indices = make([]u32, major * minor * 6, allocator)
    for i in 0 ..< major {
        a: f32 = f32(i) / f32(major) * 2 * math.PI
        for j in 0 ..< minor {
            b: f32 = f32(j) / f32(minor) * 2 * math.PI
            ring: f32 = 1 + 0.35 * math.cos(b)
            vertices[i * minor + j] = {
                position = {ring * math.cos(a), 0.35 * math.sin(b), ring * math.sin(a)},
                normal = {math.cos(b) * math.cos(a), math.sin(b), math.cos(b) * math.sin(a)},
                uv = {f32(i) / f32(major), f32(j) / f32(minor)},
            }
        }
    }
    at: int
    for i in 0 ..< major {
        for j in 0 ..< minor {
            i1, j1: int = (i + 1) % major, (j + 1) % minor
            v00, v01, v10, v11: u32 = u32(i * minor + j), u32(i * minor + j1), u32(i1 * minor + j), u32(i1 * minor + j1)
            indices[at], indices[at + 1], indices[at + 2], indices[at + 3], indices[at + 4], indices[at + 5] = v00, v10, v01, v01, v10, v11
            at += 6
        }
    }
    return
}

// A 16 x 16 PNG whose pixels come from `cell`
@(private)
png16 :: proc(allocator: runtime.Allocator, cell: proc(x, y: int) -> [4]u8) -> []u8 {
    pixels: [CELLS * CELLS][4]u8
    for y in 0 ..< CELLS {
        for x in 0 ..< CELLS { pixels[y * CELLS + x] = cell(x, y) }
    }
    encoded: [dynamic]u8
    defer delete(encoded)
    picture, ok := image.pixels_to_image(pixels[:], CELLS, CELLS)
    assert(ok)
    assert(png.save_to_buffer(&encoded, &picture) == nil)
    result, err := make([]u8, len(encoded), allocator)
    assert(err == nil)
    copy(result, encoded[:])
    return result
}
