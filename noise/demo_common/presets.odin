package demo_common

// Trees the demos start from. Written with the names of the metadata (as a tool that builds controls from it would), so the same lines read as the Node Editor's boxes.

import ".."

PRESET_NAMES: []string = {"Perlin", "Value", "Simplex", "SuperSimplex", "Cellular distance", "Cellular value", "Perlin fBm", "Simplex ridged", "Value ping pong", "Warped fBm", "Terraced"}

// Options of a preset: the feature scale of the base noise, octaves, gain and lacunarity of the fractal presets
Options :: struct {
    scale:      f32,
    octaves:    f32,
    gain:       f32,
    lacunarity: f32,
    warp:       f32,
}

DEFAULT_OPTIONS :: Options{scale = 60, octaves = 4, gain = 0.5, lacunarity = 2, warp = 0.5}

setFloat :: proc(tree: ^noise.Noise, node: i32, name: string, value: f32) {
    index: int = noise.NoiseVariableIndex(tree.nodes[node].kind, name)
    assert(index >= 0)
    noise.NoiseSetFloat(tree, node, index, value)
}

setInt :: proc(tree: ^noise.Noise, node: i32, name: string, value: i32) {
    index: int = noise.NoiseVariableIndex(tree.nodes[node].kind, name)
    assert(index >= 0)
    noise.NoiseSetInt(tree, node, index, value)
}

setLookup :: proc(tree: ^noise.Noise, node: i32, name: string, source: i32) {
    index: int = noise.NoiseLookupIndex(tree.nodes[node].kind, name)
    assert(index >= 0)
    noise.NoiseSetLookup(tree, node, index, source)
}

setHybrid :: proc(tree: ^noise.Noise, node: i32, name: string, value: f32) {
    index: int = noise.NoiseHybridIndex(tree.nodes[node].kind, name)
    assert(index >= 0)
    noise.NoiseSetHybridValue(tree, node, index, value)
}

base :: proc(tree: ^noise.Noise, kind: noise.NodeKind, scale: f32) -> i32 {
    node: i32 = noise.NoiseNew(tree, kind)
    setFloat(tree, node, "Feature Scale", scale)
    return node
}

fractal :: proc(tree: ^noise.Noise, kind: noise.NodeKind, source: i32, options: Options) -> i32 {
    node: i32 = noise.NoiseNew(tree, kind)
    setLookup(tree, node, "Source", source)
    setInt(tree, node, "Octaves", i32(options.octaves))
    setFloat(tree, node, "Lacunarity", options.lacunarity)
    setHybrid(tree, node, "Gain", options.gain)
    return node
}

// Builds the preset in a cleared tree and returns its root
PresetBuild :: proc(tree: ^noise.Noise, preset: int, options: Options) -> i32 {
    noise.NoiseClear(tree)
    switch preset {
    case 0: return base(tree, .Perlin, options.scale)
    case 1: return base(tree, .Value, options.scale)
    case 2: return base(tree, .Simplex, options.scale)
    case 3: return base(tree, .SuperSimplex, options.scale)
    case 4: return base(tree, .CellularDistance, options.scale)
    case 5: return base(tree, .CellularValue, options.scale)
    case 6: return fractal(tree, .FractalFBm, base(tree, .Perlin, options.scale), options)
    case 7: return fractal(tree, .FractalRidged, base(tree, .Simplex, options.scale), options)
    case 8:
        pingpong: i32 = noise.NoiseNew(tree, .PingPong)
        setLookup(tree, pingpong, "Source", fractal(tree, .FractalFBm, base(tree, .Value, options.scale), options))
        setHybrid(tree, pingpong, "Ping Pong Strength", 2)
        return pingpong
    case 9:
        // the position is pushed by a gradient noise before the fractal reads it
        warp: i32 = noise.NoiseNew(tree, .DomainWarpGradient)
        setLookup(tree, warp, "Source", fractal(tree, .FractalFBm, base(tree, .Simplex, options.scale), options))
        setFloat(tree, warp, "Feature Scale", options.scale * 2)
        setHybrid(tree, warp, "Warp Amplitude", options.warp)
        return warp
    }
    terrace: i32 = noise.NoiseNew(tree, .Terrace)
    setLookup(tree, terrace, "Source", fractal(tree, .FractalFBm, base(tree, .Perlin, options.scale), options))
    setFloat(tree, terrace, "Step Count", 6)
    setHybrid(tree, terrace, "Smoothness", 0.3)
    return terrace
}
