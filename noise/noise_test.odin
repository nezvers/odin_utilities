#+build !js
package noise

import "core:math"
import "core:strings"
import "core:testing"

// What the generated table (noise_golden_test.odin, values of the reference) is made of
StepOp :: enum {NEW, FLOAT, INT, LOOKUP, HYBRID_NODE, HYBRID_VALUE}

GoldenStep :: struct {
    op:    StepOp,
    node:  i32,
    index: i32,
    bits:  u32,
}

GoldenCase :: struct {
    name:   string,
    root:   i32,
    steps:  []GoldenStep,
    values: [3][4]u32,       // the values for 2, 3 and 4 axes, as float bits, at the points of GOLDEN_POINTS
}

GOLDEN_POINTS :: [4][4]f32{{3.7, -5.1, 0.9, -1.3}, {-3.7, 5.1, -2.2, 0.7}, {11.31, 7.77, 4.04, 2.5}, {-0.45, 0.15, 33.3, -8.8}}

@(private="file")
close :: proc(a, b: f32, limit: f32 = 2e-4) -> bool {
    if math.is_nan(a) && math.is_nan(b) { return true }
    if transmute(u32)a == transmute(u32)b { return true }
    return abs(a - b) / max(1, abs(b)) <= limit
}

// Every node kind in every configuration the reference was asked for gives its values
@(test)
test_device_the_values_of_the_reference :: proc(t: ^testing.T) {
    nodes: [32]Node
    tree: Noise
    for c in GOLDEN_CASES {
        NoiseInit(&tree, nodes[:])
        for s in c.steps {
            switch s.op {
            case .NEW: NoiseNew(&tree, NodeKind(s.bits))
            case .FLOAT: NoiseSetFloat(&tree, s.node, int(s.index), transmute(f32)s.bits)
            case .INT: NoiseSetInt(&tree, s.node, int(s.index), i32(s.bits))
            case .LOOKUP: NoiseSetLookup(&tree, s.node, int(s.index), i32(s.bits))
            case .HYBRID_NODE: NoiseSetHybridNode(&tree, s.node, int(s.index), i32(s.bits))
            case .HYBRID_VALUE: NoiseSetHybridValue(&tree, s.node, int(s.index), transmute(f32)s.bits)
            }
        }
        for point, i in GOLDEN_POINTS {
            ours: [3]f32 = {NoiseSingle2D(&tree, c.root, point[0], point[1], 1337), NoiseSingle3D(&tree, c.root, point[0], point[1], point[2], 1337), NoiseSingle4D(&tree, c.root, point[0], point[1], point[2], point[3], 1337)}
            for dims in 0 ..< 3 {
                expected: f32 = transmute(f32)c.values[dims][i]
                testing.expectf(t, close(ours[dims], expected, 3e-2 if strings.has_prefix(c.name, "DomainWarpFractal") else 2e-4), "%s, %dD point %d: %g, the reference %g", c.name, dims + 2, i, ours[dims], expected)
            }
        }
    }
}

// A grid is the single values at its positions, whatever the lane count and the block the sample falls into
@(test)
test_a_grid_equals_single_values :: proc(t: ^testing.T) {
    nodes: [8]Node
    tree: Noise
    NoiseInit(&tree, nodes[:])
    perlin: i32 = NoiseNew(&tree, .Perlin)
    fbm: i32 = NoiseNew(&tree, .FractalFBm)
    NoiseSetLookup(&tree, fbm, 0, perlin)
    grid: [7 * 5]f32
    range: MinMax = NoiseGrid2D(&tree, fbm, grid[:], 1.5, -2, 7, 5, 0.31, 0.47, 9)
    low, high: f32 = math.INF_F32, -math.INF_F32
    for y in 0 ..< 5 {
        for x in 0 ..< 7 {
            single: f32 = NoiseSingle2D(&tree, fbm, 1.5 + f32(x) * 0.31, -2 + f32(y) * 0.47, 9)
            testing.expectf(t, close(grid[y * 7 + x], single), "sample %d, %d: %g against %g", x, y, grid[y * 7 + x], single)
            low, high = min(low, single), max(high, single)
        }
    }
    testing.expect(t, close(range.min, low) && close(range.max, high))
}

@(test)
test_a_full_buffer_gives_none :: proc(t: ^testing.T) {
    nodes: [2]Node
    tree: Noise
    NoiseInit(&tree, nodes[:])
    testing.expect(t, NoiseNew(&tree, .Perlin) == 0)
    testing.expect(t, NoiseNew(&tree, .Value) == 1)
    testing.expect(t, NoiseNew(&tree, .Value) == NONE)
}

@(test)
test_a_tree_string_of_the_node_editor_decodes :: proc(t: ^testing.T) {
    nodes: [64]Node
    references: [64]i32
    bytes: [1024]u8
    tree: Noise
    NoiseInit(&tree, nodes[:])
    // a preset of the editor
    root: i32 = NoiseFromEncoded(&tree, "E@BBZEG@BD8JFgIECArXIzwECiQIw/UoPwkuAAE@BJDQAH@BC@AIEAJBw@ABZEED0KV78YZmZmPwQDmpkZPwsAAIA/HAMAAHBCBA==", bytes[:], references[:])
    testing.expect(t, root != NONE)
    testing.expect(t, NoiseFromEncoded(&tree, "not a tree", bytes[:], references[:]) == NONE)
}

@(test)
test_glsl_of_a_tree_names_every_node :: proc(t: ^testing.T) {
    nodes: [8]Node
    tree: Noise
    NoiseInit(&tree, nodes[:])
    perlin: i32 = NoiseNew(&tree, .Perlin)
    fbm: i32 = NoiseNew(&tree, .FractalFBm)
    NoiseSetLookup(&tree, fbm, 0, perlin)
    source: [65536]u8
    text, ok := NoiseGlsl(&tree, fbm, 2, source[:])
    testing.expect(t, ok && len(text) > 0)
    small: [16]u8
    _, fits := NoiseGlsl(&tree, fbm, 2, small[:])
    testing.expect(t, !fits)
}

// Every kind has GLSL: a node of it with sources made of Perlin gives a shader, for 2, 3 and 4 axes
@(test)
test_every_kind_has_glsl :: proc(t: ^testing.T) {
    nodes: [16]Node
    tree: Noise
    source: [65536]u8
    for kind in NodeKind {
        for dims in 2 ..= 4 {
            NoiseInit(&tree, nodes[:])
            id: i32 = NoiseNew(&tree, kind)
            for l in 0 ..< len(NODE_INFO[kind].lookups) {
                source_kind: NodeKind = .DomainWarpGradient if kind == .DomainWarpFractalProgressive || kind == .DomainWarpFractalIndependent else .Perlin
                NoiseSetLookup(&tree, id, l, NoiseNew(&tree, source_kind))
            }
            _, ok := NoiseGlsl(&tree, id, dims, source[:])
            testing.expectf(t, ok, "%s, %d axes: no GLSL", NODE_INFO[kind].name, dims)
        }
    }
}

// The Karl2D flavour is a picture shader without the bit casts its compiler lacks
@(test)
test_the_karl2d_shader_has_no_float_bit_casts :: proc(t: ^testing.T) {
    nodes: [8]Node
    tree: Noise
    source: [65536]u8
    NoiseInit(&tree, nodes[:])
    perlin: i32 = NoiseNew(&tree, .Perlin)
    text, ok := NoiseGlsl(&tree, perlin, 2, source[:], .IMAGE_KARL2D)
    testing.expect(t, ok)
    testing.expect(t, !strings.contains(text, "floatBitsToUint") && !strings.contains(text, "uintBitsToFloat"))
    white: i32 = NoiseNew(&tree, .White)
    _, white_ok := NoiseGlsl(&tree, white, 2, source[:], .IMAGE_KARL2D)
    testing.expect(t, !white_ok)
}

// Writing a tree the way the editor does gives the strings of the editor back
@(test)
test_encoding_gives_the_editor_strings_back :: proc(t: ^testing.T) {
    strings_to_try: []string = {
        "E@BBZEG@BD8JFgIECArXIzwECiQIw/UoPwkuAAE@BJDQAH@BC@AIEAJBw@ABZEED0KV78YZmZmPwQDmpkZPwsAAIA/HAMAAHBCBA==",
        "FgIcCS4AAQ@BklCQs@BlRBDNzMw9G@AIMAgAw@ADgC@BCiQIzczMPgkJ@BPkIQH4XrPhjNzEw/DBIkCM3MzD4JCQ@ADBCCAE@BQzczMvhg@B/JAL/BAAL7FE4PgQKFwkNCQg@CQQQDuB4FPwt7FC4/BAOPwnU8DA==",
    }
    for text in strings_to_try {
        nodes: [64]Node
        references: [64]i32
        bytes: [2048]u8
        out: [4096]u8
        tree: Noise
        NoiseInit(&tree, nodes[:])
        root: i32 = NoiseFromEncoded(&tree, text, bytes[:], references[:])
        testing.expect(t, root != NONE)
        again, ok := NoiseToEncoded(&tree, root, bytes[:], references[:], out[:])
        testing.expect(t, ok)
        testing.expectf(t, again == text, "written again: %s", again)
    }
}

@(test)
test_removing_a_node_renumbers_the_sources :: proc(t: ^testing.T) {
    nodes: [8]Node
    tree: Noise
    NoiseInit(&tree, nodes[:])
    a: i32 = NoiseNew(&tree, .Perlin)
    b: i32 = NoiseNew(&tree, .Value)
    c: i32 = NoiseNew(&tree, .FractalFBm)
    NoiseSetLookup(&tree, c, 0, b)
    testing.expect(t, !NoiseConnectLookup(&tree, b, 0, c))
    NoiseRemove(&tree, a)
    testing.expect(t, tree.count == 2 && tree.nodes[1].lookups[0] == 0)
    NoiseRemove(&tree, 0)
    testing.expect(t, tree.count == 1 && tree.nodes[0].lookups[0] == NONE)
}

@(test)
test_a_loop_is_refused :: proc(t: ^testing.T) {
    nodes: [8]Node
    tree: Noise
    NoiseInit(&tree, nodes[:])
    p: i32 = NoiseNew(&tree, .Perlin)
    a: i32 = NoiseNew(&tree, .FractalFBm)
    b: i32 = NoiseNew(&tree, .Abs)
    testing.expect(t, NoiseConnectLookup(&tree, a, 0, p))
    testing.expect(t, NoiseConnectLookup(&tree, b, 0, a))
    testing.expect(t, !NoiseConnectLookup(&tree, a, 0, b))
    testing.expect(t, !NoiseConnectLookup(&tree, a, 0, a))
}

// The float target writes the value as it is: no clamping and no packing in the shader
@(test)
test_the_float_target_shader_writes_the_value_unpacked :: proc(t: ^testing.T) {
    nodes: [8]Node
    tree: Noise
    source: [65536]u8
    NoiseInit(&tree, nodes[:])
    perlin: i32 = NoiseNew(&tree, .Perlin)
    text, ok := NoiseGlsl(&tree, perlin, 2, source[:], .FLOAT_TARGET)
    testing.expect(t, ok)
    testing.expect(t, strings.contains(text, "finalColor = vec4(n0_2(p, uint(u_seed)), 0.0, 0.0, 1.0)"))
    testing.expect(t, !strings.contains(text, "16777215"))
}

@(test)
test_the_es_shader_has_the_es_version_line :: proc(t: ^testing.T) {
    nodes: [8]Node
    tree: Noise
    source: [65536]u8
    NoiseInit(&tree, nodes[:])
    simplex: i32 = NoiseNew(&tree, .Simplex)
    text, ok := NoiseGlsl(&tree, simplex, 3, source[:], .FLOAT_TARGET_ES)
    testing.expect(t, ok)
    testing.expect(t, strings.has_prefix(text, "#version 300 es\n"))
    testing.expect(t, strings.contains(text, "finalColor = vec4("))
}
