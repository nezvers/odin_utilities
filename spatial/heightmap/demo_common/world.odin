package demo_common

// The world both demos show: a map made with the noise library (elevation, temperature, moisture), asked through the heightmap, with a biome and a lit colour for every sample. The
// demos only read it and change its numbers (`seed`, `sea`, `vscale`, `warmth`, `wetness`, then set `regenerate` or `classify` and call `WorldRefresh`).

import "core:math"
import kit "../../../demo_kit"
import noise "../../../noise"
import hm ".."

// An open world: 512 x 512 cells of 8 m, about 4 km a side. Odd sample count: 513 samples make 512 cells, which every level of detail of the fly demo divides.
N :: 513
CELL :: f32(8)
WORLD_SIZE :: f32(N - 1) * CELL
FEATURES :: f32(2.5)         // how much bigger the noise features are in samples than on the small map this started as

Biome :: enum u8 {
    DEEP_OCEAN, OCEAN, BEACH, DESERT, SAVANNA, GRASSLAND, FOREST, RAINFOREST, TAIGA, TUNDRA, MOUNTAIN, SNOW,
}
BIOME_NAMES: [Biome]string = {
    .DEEP_OCEAN = "deep ocean", .OCEAN = "ocean", .BEACH = "beach", .DESERT = "desert", .SAVANNA = "savanna", .GRASSLAND = "grassland",
    .FOREST = "forest", .RAINFOREST = "rainforest", .TAIGA = "taiga", .TUNDRA = "tundra", .MOUNTAIN = "mountain", .SNOW = "snow",
}
BIOME_COLORS: [Biome]kit.Color = {
    .DEEP_OCEAN = {30, 60, 120, 255}, .OCEAN = {50, 100, 170, 255}, .BEACH = {225, 210, 150, 255}, .DESERT = {222, 190, 110, 255},
    .SAVANNA = {190, 185, 90, 255}, .GRASSLAND = {120, 180, 80, 255}, .FOREST = {50, 130, 60, 255}, .RAINFOREST = {20, 100, 60, 255},
    .TAIGA = {70, 120, 100, 255}, .TUNDRA = {170, 185, 170, 255}, .MOUNTAIN = {130, 125, 120, 255}, .SNOW = {245, 248, 250, 255},
}

nodes: [32]noise.Node
tree: noise.Noise
// the map the heightmap answers for (water is flattened to the sea level), the raw heights 0 .. 1 before that, and the fields the biomes come from
store: [N * N]f32
unit: [N * N]f32
scratch: [N * N]f32
temperature: [N * N]f32
moisture: [N * N]f32
biome: [N * N]Biome
world_blocks: [2 * ((N - 1) / 8) * ((N - 1) / 8)]f32   // the coarse level of the heightmap: long sight lines skip what they pass over
cell_biome: [(N - 1) * (N - 1)]u8   // the biome of each cell (its first sample), the heightmap's material ids
terrain: hm.Heightmap
pixels: [N * N * 4]u8        // the map as a picture, lit from the north west
flow: [N * N]f32                  // the catchment of every sample (HeightmapFlow), rivers are where it is big
drain: [N * N]i32                 // the sample each one drains to
flow_ints: [2 * N * N]i32
flow_floats: [N * N]f32
RIVER_SAMPLES :: 60               // a river: the water of at least this many samples (60 of 263 000: a map of islands has short rivers)
layer_a, layer_b, layer_c: [N * N]f32   // the noise layers while a world is made (too big for the stack)
lit: [N * N][3]f32            // the colour of every sample with the same light (0 .. 255), for the views that draw triangles
shares: [Biome]int
steepest: f32


seed, sea, vscale, warmth, wetness: f32
regenerate, classify: bool
world_ready: bool
world_version: int            // counts the refreshes: a demo that keeps a texture of the map makes it again when this moves

// The map as it starts: every number back at its default, new noise
WorldReset :: proc() {
    noise.NoiseInit(&tree, nodes[:])
    hm.HeightmapInit(&terrain, store[:], N, N, CELL)
    hm.HeightmapSetMaterials(&terrain, cell_biome[:])
    hm.HeightmapSetBlocks(&terrain, world_blocks[:], 8)
    seed, sea, vscale, warmth, wetness = 7, 0.27, 500, 0, 0
    regenerate = true
    world_ready = true
    WorldRefresh()
}

// The map as it is, made when there is none yet
WorldEnsure :: proc() {
    if !world_ready { WorldReset() }
}

// Makes what changed again: the noise fields, the heightmap, the biomes, the picture
WorldRefresh :: proc() {
    if regenerate { generate() }
    rebuild()
    classifyBiomes()
    paint()
    classify, regenerate = false, false
    world_version += 1
}

groundUnder :: proc(point: [3]f32) -> f32 {
    h, _ := hm.HeightmapHeight(&terrain, point.x, point.z)
    return h
}

setFloat :: proc(node: i32, name: string, value: f32) {
    index: int = noise.NoiseVariableIndex(tree.nodes[node].kind, name)
    assert(index >= 0)
    noise.NoiseSetFloat(&tree, node, index, value)
}

// A fractal of `kind` over a base noise of `scale` samples per feature
fractal :: proc(kind: noise.NodeKind, base_kind: noise.NodeKind, scale: f32, octaves: i32) -> i32 {
    base: i32 = noise.NoiseNew(&tree, base_kind)
    setFloat(base, "Feature Scale", scale)
    node: i32 = noise.NoiseNew(&tree, kind)
    noise.NoiseSetLookup(&tree, node, noise.NoiseLookupIndex(kind, "Source"), base)
    noise.NoiseSetInt(&tree, node, noise.NoiseVariableIndex(kind, "Octaves"), octaves)
    return node
}

// A noise field scaled to 0 .. 1 (the range of the grid it came from)
field :: proc(root: i32, out: []f32, offset: f32, field_seed: i32) {
    range: noise.MinMax = noise.NoiseGrid2D(&tree, root, out, offset, offset, N, N, 1, 1, field_seed)
    span: f32 = max(range.max - range.min, 1e-6)
    for &v in out { v = (v - range.min) / span }
}

generate :: proc() {
    noise.NoiseClear(&tree)
    mountains, continent, rolling := &layer_a, &layer_b, &layer_c
    s: i32 = i32(seed)
    field(fractal(.FractalFBm, .Simplex, FEATURES * 45, 5), rolling[:], 0, s)
    field(fractal(.FractalRidged, .Simplex, FEATURES * 32, 4), mountains[:], 0, s + 100)
    field(fractal(.FractalFBm, .Simplex, FEATURES * 110, 2), continent[:], 0, s + 200)
    field(fractal(.FractalFBm, .Perlin, FEATURES * 140, 2), temperature[:], 0, s + 300)
    field(fractal(.FractalFBm, .Simplex, FEATURES * 80, 3), moisture[:], 0, s + 400)
    low, high: f32 = math.F32_MAX, -math.F32_MAX
    for i in 0 ..< N * N {
        // ridges only where the continent is high, so mountain chains stand on land
        ridge: f32 = mountains[i] * mountains[i] * continent[i] * continent[i]
        unit[i] = rolling[i] * 0.5 + continent[i] * 0.3 + ridge * 0.5
        low, high = min(low, unit[i]), max(high, unit[i])
        // a little contrast: the noise sits near the middle
        temperature[i] = clamp((temperature[i] - 0.5) * 1.5 + 0.5, 0, 1)
        moisture[i] = clamp((moisture[i] - 0.5) * 1.5 + 0.5, 0, 1)
    }
    for &h in unit { h = (h - low) / max(high - low, 1e-6) }
}

// The heightmap's heights from the raw ones: the sea is a flat surface at its level
rebuild :: proc() {
    for i in 0 ..< N * N { store[i] = max(unit[i], sea) * vscale }
    hm.HeightmapRefresh(&terrain)
    hm.HeightmapFlow(&terrain, flow[:], drain[:], flow_ints[:], flow_floats[:], sea * vscale)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// biomes and the picture

sample :: proc(ix, iz: int) -> int {
    return clamp(iz, 0, N - 1) * N + clamp(ix, 0, N - 1)
}

classifyBiomes :: proc() {
    shares = {}
    steepest = 0
    for iz in 0 ..< N {
        for ix in 0 ..< N {
            i: int = iz * N + ix
            h: f32 = unit[i]
            result: Biome
            if h < sea - 0.10 {
                result = .DEEP_OCEAN
            } else if h < sea {
                result = .OCEAN
            } else if h < sea + 0.025 {
                result = .BEACH
            } else {
                height_above: f32 = (h - sea) / max(1 - sea, 1e-6)
                t: f32 = clamp(temperature[i] + warmth - 0.5 * height_above, 0, 1)
                m: f32 = clamp(moisture[i] + wetness, 0, 1)
                slope: f32 = hm.HeightmapSlope(&terrain, f32(ix) * CELL, f32(iz) * CELL)
                steepest = max(steepest, slope)
                switch {
                case height_above > 0.85: result = .SNOW
                case height_above > 0.65 || slope > 1.0: result = .MOUNTAIN
                case t < 0.25: result = .TUNDRA if m < 0.45 else .TAIGA
                case t < 0.6: result = .GRASSLAND if m < 0.5 else .FOREST
                case m < 0.3: result = .DESERT
                case m < 0.55: result = .SAVANNA
                case m < 0.75: result = .FOREST
                case: result = .RAINFOREST
                }
            }
            biome[i] = result
            if ix < N - 1 && iz < N - 1 { cell_biome[iz * (N - 1) + ix] = u8(result) }
            shares[result] += 1
        }
    }
}

// The colour of a biome lit from the north west by the surface normal; the sea is darker where it is deeper
paint :: proc() {
    light: [3]f32 = {-0.5, 0.8, -0.4}
    light /= math.sqrt(light.x * light.x + light.y * light.y + light.z * light.z)
    for iz in 0 ..< N {
        for ix in 0 ..< N {
            i: int = iz * N + ix
            color: kit.Color = BIOME_COLORS[biome[i]]
            shade: f32 = 1
            if biome[i] == .DEEP_OCEAN || biome[i] == .OCEAN {
                shade = 0.7 + 0.5 * clamp((unit[i] - (sea - 0.2)) / 0.2, 0, 1)
            } else {
                n: [3]f32 = hm.HeightmapNormal(&terrain, f32(ix) * CELL, f32(iz) * CELL)
                shade = clamp(0.55 + 0.75 * (n.x * light.x + n.y * light.y + n.z * light.z) - 0.2, 0.4, 1.25)
            }
            // a river over land: bluer the more water gathers there
            if river := flow[i] / (CELL * CELL); river >= RIVER_SAMPLES && biome[i] != .DEEP_OCEAN && biome[i] != .OCEAN {
                t: f32 = 0.7 + 0.3 * clamp((river - RIVER_SAMPLES) / (RIVER_SAMPLES * 10), 0, 1)
                color = {u8(f32(color.r) * (1 - t) + 40 * t), u8(f32(color.g) * (1 - t) + 100 * t), u8(f32(color.b) * (1 - t) + 210 * t), 255}
            }
            lit[i] = {clamp(f32(color.r) * shade, 0, 255), clamp(f32(color.g) * shade, 0, 255), clamp(f32(color.b) * shade, 0, 255)}
            pixels[i * 4 + 0], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = u8(lit[i].r), u8(lit[i].g), u8(lit[i].b), 255
        }
    }
}

