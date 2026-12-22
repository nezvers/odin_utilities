package render_mesh

// The mesh types that renderers and mesh tools share: a vertex, and a part (a range of the index buffer with one material). Nothing here allocates or depends on a framework.

// A vertex: the attributes a viewer needs (the simplifier of meshoptimizer keeps normals and uvs in its error metric).
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    uv:       [2]f32,
}

// A range of the index buffer that is drawn with one material: a mesh made of several parts keeps its materials through a tool chain
Part :: struct {
    index_offset: int,
    index_count:  int,
    color:        [4]f32,     // the base color factor (linear), what a viewer paints the part with
    image:        int,        // the base color texture: 1 + the index of an image the loader returned next to the parts, 0 for none (so a zero Part has no texture)
    // the rest of the glTF material that a viewer does not need but a saved file should keep (zero values: a dull black, opaque, one sided material)
    metallic:     f32,
    roughness:    f32,
    emissive:     [3]f32,
    alpha_mode:   PartAlpha,
    alpha_cutoff: f32,        // for .Mask
    double_sided: bool,
    // the other textures of the material: 1 + an image index like `image`, 0 for none; the scales are 0 for "the glTF default of 1"
    maps:               [PartMap]int,
    normal_scale:       f32,
    occlusion_strength: f32,
}

PartMap :: enum {
    Normal,
    MetallicRoughness,
    Emissive,
    Occlusion,
}

PartAlpha :: enum {
    Opaque,
    Mask,
    Blend,
}
