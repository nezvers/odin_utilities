// Node based noise, a port of FastNoise2 (Jordan Peck, MIT licence) to Odin: a tree of nodes (noise, fractals, blends, modifiers, domain warps) evaluated over many positions at once, the values of
// the whole tree staying in SIMD registers. Nothing is allocated: the nodes live in a buffer the caller gives (`NoiseInit`), a full buffer fails (`NONE`) instead of growing.
//
//     nodes: [8]noise.Node
//     tree: noise.Noise
//     noise.NoiseInit(&tree, nodes[:])
//     perlin: i32 = noise.NoiseNew(&tree, .Perlin)
//     noise.NoiseSetFloat(&tree, perlin, 0, 50)             // variable 0 of Perlin: Feature Scale
//     fbm: i32 = noise.NoiseNew(&tree, .FractalFBm)
//     noise.NoiseSetLookup(&tree, fbm, 0, perlin)            // lookup 0 of FractalFBm: Source
//     image: [256 * 256]f32
//     noise.NoiseGrid2D(&tree, fbm, image[:], 0, 0, 256, 256, 1, 1, seed = 1337)
//
// The kinds, their variables, lookups and hybrid sources, defaults and ranges are the table in noise_metadata.odin (generated from the reference), so a tool can build its controls from it.
package noise

LANES :: #config(NOISE_LANES, 4)

NONE :: i32(-1)

// The most variables, node lookups and hybrid sources any kind has
MAX_VARS :: 8
MAX_LOOKUPS :: 2
MAX_HYBRIDS :: 5

VarType :: enum u8 {FLOAT, INT, ENUM}

VarInfo :: struct {
    name, description: string,
    type:              VarType,
    dimension:         i32,          // -1, or the axis (0 x .. 3 w) of a per axis variable
    default_float:     f32,
    min_float:         f32,
    max_float:         f32,          // 0 and 0: no limit
    default_int:       i32,
    min_int:           i32,
    max_int:           i32,
    enums:             []string,
}

LookupInfo :: struct {
    name, description: string,
    dimension:         i32,
}

HybridInfo :: struct {
    name, description: string,
    dimension:         i32,
    default:           f32,
}

NodeInfo :: struct {
    name, description: string,
    groups:            []string,
    vars:              []VarInfo,
    lookups:           []LookupInfo,    // sources that have to be a node
    hybrids:           []HybridInfo,    // sources that are a node or a constant
}

// Names of the enum variables, in the order of the metadata
DistanceFunction :: enum i32 {EUCLIDEAN, EUCLIDEAN_SQUARED, MANHATTAN, HYBRID, MAX_AXIS, MINKOWSKI}
CellularReturnType :: enum i32 {INDEX0, INDEX0_ADD1, INDEX0_SUB1, INDEX0_MUL1, INDEX0_DIV1}
Interpolation :: enum i32 {LINEAR, HERMITE, QUINTIC}
VectorizationScheme :: enum i32 {ORTHOGONAL, GRADIENT_MATRIX, GRADIENT_OUTER_PRODUCT}
PlaneRotationType :: enum i32 {IMPROVE_XY, IMPROVE_XZ}
Axis :: enum i32 {X, Y, Z, W}

// A variable: a float, or an int (an enum is an int)
Var :: struct #raw_union {
    f: f32,
    i: i32,
}

// A hybrid source: the node when `node` is not NONE, else the constant
Hybrid :: struct {
    node:  i32,
    value: f32,
}

Node :: struct {
    kind:    NodeKind,
    vars:    [MAX_VARS]Var,
    lookups: [MAX_LOOKUPS]i32,
    hybrids: [MAX_HYBRIDS]Hybrid,
    // values worked out from the variables when they are set (1 / scale, the output range, the rotation matrix ...), so the evaluation does no setup
    derived: [12]f32,
}

// A tree in a caller's buffer. Make nodes with `NoiseNew`; a node can be the source of one parent only (a tree has no sharing)
Noise :: struct {
    nodes: []Node,
    count: int,
}

NoiseInit :: proc(noise: ^Noise, buffer: []Node) {
    noise^ = {nodes = buffer}
}

NoiseClear :: proc(noise: ^Noise) {
    noise.count = 0
}

NoiseCount :: proc(noise: ^Noise) -> int {
    return noise.count
}

// A new node of a kind with the defaults of the metadata; NONE when the buffer is full
NoiseNew :: proc(noise: ^Noise, kind: NodeKind) -> i32 {
    if noise.count >= len(noise.nodes) { return NONE }
    node: ^Node = &noise.nodes[noise.count]
    node^ = {kind = kind}
    info: ^NodeInfo = &NODE_INFO[kind]
    for v, i in info.vars {
        switch v.type {
        case .FLOAT: node.vars[i].f = v.default_float
        case .INT, .ENUM: node.vars[i].i = v.default_int
        }
    }
    for i in 0 ..< MAX_LOOKUPS { node.lookups[i] = NONE }
    for h, i in info.hybrids { node.hybrids[i] = {NONE, h.default} }
    noiseDerive(node)
    noise.count += 1
    return i32(noise.count - 1)
}

NoiseSetFloat :: proc(noise: ^Noise, node: i32, variable: int, value: f32) {
    assert(node >= 0 && int(node) < noise.count && variable < len(NODE_INFO[noise.nodes[node].kind].vars))
    noise.nodes[node].vars[variable].f = value
    noiseDerive(&noise.nodes[node])
}

// An int or enum variable
NoiseSetInt :: proc(noise: ^Noise, node: i32, variable: int, value: i32) {
    assert(node >= 0 && int(node) < noise.count && variable < len(NODE_INFO[noise.nodes[node].kind].vars))
    noise.nodes[node].vars[variable].i = value
    noiseDerive(&noise.nodes[node])
}

NoiseSetLookup :: proc(noise: ^Noise, node: i32, lookup: int, source: i32) {
    assert(node >= 0 && int(node) < noise.count && lookup < len(NODE_INFO[noise.nodes[node].kind].lookups))
    noise.nodes[node].lookups[lookup] = source
}

NoiseSetHybridNode :: proc(noise: ^Noise, node: i32, hybrid: int, source: i32) {
    assert(node >= 0 && int(node) < noise.count && hybrid < len(NODE_INFO[noise.nodes[node].kind].hybrids))
    noise.nodes[node].hybrids[hybrid].node = source
    noiseDerive(&noise.nodes[node])
}

NoiseSetHybridValue :: proc(noise: ^Noise, node: i32, hybrid: int, value: f32) {
    assert(node >= 0 && int(node) < noise.count && hybrid < len(NODE_INFO[noise.nodes[node].kind].hybrids))
    noise.nodes[node].hybrids[hybrid] = {NONE, value}
    noiseDerive(&noise.nodes[node])
}

// The index of a variable, lookup or hybrid by name (and axis for the per axis ones), -1 when the kind has none
NoiseVariableIndex :: proc(kind: NodeKind, name: string, dimension: i32 = -1) -> int {
    for v, i in NODE_INFO[kind].vars { if v.name == name && v.dimension == dimension { return i } }
    return -1
}

NoiseLookupIndex :: proc(kind: NodeKind, name: string) -> int {
    for l, i in NODE_INFO[kind].lookups { if l.name == name { return i } }
    return -1
}

NoiseHybridIndex :: proc(kind: NodeKind, name: string, dimension: i32 = -1) -> int {
    for h, i in NODE_INFO[kind].hybrids { if h.name == name && h.dimension == dimension { return i } }
    return -1
}
