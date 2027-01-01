package reference

// The reference tool: it loads the FastNoise2 library when it is built next to the checkout in `references/` (a local, git ignored build, see README) and uses it as a black box:
//   odin run tool/reference -- metadata   writes ../noise_metadata.odin (the nodes, their variables and sources, from the library itself)
//   odin run tool/reference -- compare    compares this library with the reference on every node type and some trees
// The reference is only ever called here, never from the library or its tests.

import "core:fmt"
import "core:os"
import "core:math"
import "core:strings"
import noise "../.."

when ODIN_OS == .Windows {
    foreign import fn "../../../references/FastNoise2/build_ref/Release/lib/FastNoise.lib"
} else {
    foreign import fn "system:FastNoise"        // an installed one (the local build is only made on Windows)
}

@(default_calling_convention = "c")
foreign fn {
    fnNewFromEncodedNodeTree :: proc(encoded: cstring, max_feature_set: u32) -> rawptr ---
    fnDeleteNodeRef :: proc(node: rawptr) ---
    fnGenUniformGrid2D :: proc(node: rawptr, out: [^]f32, x_offset, y_offset: f32, x_count, y_count: i32, x_step, y_step: f32, seed: i32, min_max: ^[2]f32) ---
    fnGenUniformGrid3D :: proc(node: rawptr, out: [^]f32, x_offset, y_offset, z_offset: f32, x_count, y_count, z_count: i32, x_step, y_step, z_step: f32, seed: i32, min_max: ^[2]f32) ---
    fnGenSingle2D :: proc(node: rawptr, x, y: f32, seed: i32) -> f32 ---
    fnGenSingle3D :: proc(node: rawptr, x, y, z: f32, seed: i32) -> f32 ---
    fnGenSingle4D :: proc(node: rawptr, x, y, z, w: f32, seed: i32) -> f32 ---
    fnGetMetadataCount :: proc() -> i32 ---
    fnGetMetadataName :: proc(id: i32) -> cstring ---
    fnNewFromMetadata :: proc(id: i32, max_feature_set: u32) -> rawptr ---
    fnGetMetadataVariableCount :: proc(id: i32) -> i32 ---
    fnGetMetadataVariableName :: proc(id: i32, index: i32) -> cstring ---
    fnGetMetadataVariableType :: proc(id: i32, index: i32) -> i32 ---
    fnGetMetadataVariableDimensionIdx :: proc(id: i32, index: i32) -> i32 ---
    fnGetMetadataEnumCount :: proc(id: i32, index: i32) -> i32 ---
    fnGetMetadataEnumName :: proc(id: i32, index: i32, enum_index: i32) -> cstring ---
    fnSetVariableFloat :: proc(node: rawptr, index: i32, value: f32) -> bool ---
    fnSetVariableIntEnum :: proc(node: rawptr, index: i32, value: i32) -> bool ---
    fnGetMetadataNodeLookupCount :: proc(id: i32) -> i32 ---
    fnGetMetadataNodeLookupName :: proc(id: i32, index: i32) -> cstring ---
    fnGetMetadataNodeLookupDimensionIdx :: proc(id: i32, index: i32) -> i32 ---
    fnSetNodeLookup :: proc(node: rawptr, index: i32, lookup: rawptr) -> bool ---
    fnGetMetadataHybridCount :: proc(id: i32) -> i32 ---
    fnGetMetadataHybridName :: proc(id: i32, index: i32) -> cstring ---
    fnGetMetadataHybridDimensionIdx :: proc(id: i32, index: i32) -> i32 ---
    fnSetHybridNodeLookup :: proc(node: rawptr, index: i32, lookup: rawptr) -> bool ---
    fnSetHybridFloat :: proc(node: rawptr, index: i32, value: f32) -> bool ---
    fnGetMetadataDescription :: proc(id: i32) -> cstring ---
    fnGetMetadataGroupCount :: proc(id: i32) -> i32 ---
    fnGetMetadataGroupName :: proc(id: i32, index: i32) -> cstring ---
    fnGetMetadataVariableDescription :: proc(id: i32, index: i32) -> cstring ---
    fnGetMetadataVariableDefaultFloat :: proc(id: i32, index: i32) -> f32 ---
    fnGetMetadataVariableDefaultIntEnum :: proc(id: i32, index: i32) -> i32 ---
    fnGetMetadataVariableMinFloat :: proc(id: i32, index: i32) -> f32 ---
    fnGetMetadataVariableMaxFloat :: proc(id: i32, index: i32) -> f32 ---
    fnGetMetadataVariableMinInt :: proc(id: i32, index: i32) -> i32 ---
    fnGetMetadataVariableMaxInt :: proc(id: i32, index: i32) -> i32 ---
    fnGetMetadataNodeLookupDescription :: proc(id: i32, index: i32) -> cstring ---
    fnGetMetadataHybridDescription :: proc(id: i32, index: i32) -> cstring ---
    fnGetMetadataHybridDefault :: proc(id: i32, index: i32) -> f32 ---
}

main :: proc() {
    if len(os.args) < 2 {
        fmt.println("usage: odin run tool/reference -- metadata | dump")
        os.exit(2)
    }
    switch os.args[1] {
    case "dump": dump()
    case "metadata": metadata()
    case "compare": compare()
    case "encoded": encoded()
    case "goldens": goldens()
    case:
        fmt.println("unknown command")
        os.exit(2)
    }
}

dump :: proc() {
    count: i32 = fnGetMetadataCount()
    for id in 0 ..< count {
        fmt.printf("[%d] %s: %s\n", id, fnGetMetadataName(id), fnGetMetadataDescription(id))
        for g in 0 ..< fnGetMetadataGroupCount(id) { fmt.printf("    group %s\n", fnGetMetadataGroupName(id, g)) }
        for v in 0 ..< fnGetMetadataVariableCount(id) {
            t: i32 = fnGetMetadataVariableType(id, v)
            fmt.printf("    var %d %s type %d dim %d", v, fnGetMetadataVariableName(id, v), t, fnGetMetadataVariableDimensionIdx(id, v))
            switch t {
            case 0: fmt.printf(" def %v min %v max %v", fnGetMetadataVariableDefaultFloat(id, v), fnGetMetadataVariableMinFloat(id, v), fnGetMetadataVariableMaxFloat(id, v))
            case 1: fmt.printf(" def %v min %v max %v", fnGetMetadataVariableDefaultIntEnum(id, v), fnGetMetadataVariableMinInt(id, v), fnGetMetadataVariableMaxInt(id, v))
            case 2:
                fmt.printf(" def %v enums", fnGetMetadataVariableDefaultIntEnum(id, v))
                for e in 0 ..< fnGetMetadataEnumCount(id, v) { fmt.printf(" %s", fnGetMetadataEnumName(id, v, e)) }
            }
            fmt.println()
        }
        for l in 0 ..< fnGetMetadataNodeLookupCount(id) { fmt.printf("    lookup %d %s dim %d\n", l, fnGetMetadataNodeLookupName(id, l), fnGetMetadataNodeLookupDimensionIdx(id, l)) }
        for h in 0 ..< fnGetMetadataHybridCount(id) { fmt.printf("    hybrid %d %s dim %d def %v\n", h, fnGetMetadataHybridName(id, h), fnGetMetadataHybridDimensionIdx(id, h), fnGetMetadataHybridDefault(id, h)) }
    }
}

TYPE_NAMES: [3]string = {"FLOAT", "INT", "ENUM"}

identifier :: proc(name: string) -> string {
    b: strings.Builder
    strings.builder_init(&b, context.temp_allocator)
    for c in name { if c != ' ' { strings.write_rune(&b, c) } }
    return strings.to_string(b)
}

// Writes the node table of the library from the metadata of the reference: kinds in the reference's order (the encoded node trees of its Node Editor refer to that order), the variables, the
// node lookups (a source that must be a node) and the hybrids (a node or a constant) with names, defaults, ranges, enum names and descriptions.
metadata :: proc() {
    b: strings.Builder
    strings.builder_init(&b)
    w :: proc(b: ^strings.Builder, format: string, args: ..any) {
        // the braces of the format are taken for indexing by fmt: they travel as control characters and are put back at the end
        safe, _ := strings.replace_all(format, "{", "\x01", context.temp_allocator)
        safe, _ = strings.replace_all(safe, "}", "\x02", context.temp_allocator)
        if len(args) == 0 { strings.write_string(b, safe) } else { fmt.sbprintf(b, safe, ..args) }
    }
    w(&b, "// Generated by `odin run tool/reference -- metadata` from the metadata of FastNoise2 (MIT licence, Jordan Peck): the node kinds in the order of the reference, their variables,\n")
    w(&b, "// node lookups and hybrid sources with names, defaults and ranges. Do not edit by hand.\n")
    w(&b, "package noise\n\n")
    count: i32 = fnGetMetadataCount()
    w(&b, "NODE_COUNT :: %d\n\n", count)
    w(&b, "NodeKind :: enum u8 {\n")
    for id in 0 ..< count { w(&b, "    %s,\n", identifier(string(fnGetMetadataName(id)))) }
    w(&b, "}\n\n")
    w(&b, "NODE_INFO := [NodeKind]NodeInfo {\n")
    for id in 0 ..< count {
        name: string = identifier(string(fnGetMetadataName(id)))
        w(&b, "    .%s = {\n        name = %q,\n        description = %q,\n", name, string(fnGetMetadataName(id)), string(fnGetMetadataDescription(id)))
        w(&b, "        groups = {")
        for g in 0 ..< fnGetMetadataGroupCount(id) { w(&b, "%q, ", string(fnGetMetadataGroupName(id, g))) }
        w(&b, "},\n        vars = {\n")
        for v in 0 ..< fnGetMetadataVariableCount(id) {
            t: i32 = fnGetMetadataVariableType(id, v)
            w(&b, "            {name = %q, description = %q, type = .%s, dimension = %d", string(fnGetMetadataVariableName(id, v)), string(fnGetMetadataVariableDescription(id, v)), TYPE_NAMES[t], fnGetMetadataVariableDimensionIdx(id, v))
            switch t {
            case 0: w(&b, ", default_float = %v, min_float = %v, max_float = %v", fnGetMetadataVariableDefaultFloat(id, v), fnGetMetadataVariableMinFloat(id, v), fnGetMetadataVariableMaxFloat(id, v))
            case 1: w(&b, ", default_int = %d, min_int = %d, max_int = %d", fnGetMetadataVariableDefaultIntEnum(id, v), fnGetMetadataVariableMinInt(id, v), fnGetMetadataVariableMaxInt(id, v))
            case 2:
                w(&b, ", default_int = %d, enums = {", fnGetMetadataVariableDefaultIntEnum(id, v))
                for e in 0 ..< fnGetMetadataEnumCount(id, v) { w(&b, "%q, ", string(fnGetMetadataEnumName(id, v, e))) }
                w(&b, "}")
            }
            w(&b, "},\n")
        }
        w(&b, "        },\n        lookups = {\n")
        for l in 0 ..< fnGetMetadataNodeLookupCount(id) {
            w(&b, "            {name = %q, description = %q, dimension = %d},\n", string(fnGetMetadataNodeLookupName(id, l)), string(fnGetMetadataNodeLookupDescription(id, l)), fnGetMetadataNodeLookupDimensionIdx(id, l))
        }
        w(&b, "        },\n        hybrids = {\n")
        for h in 0 ..< fnGetMetadataHybridCount(id) {
            w(&b, "            {name = %q, description = %q, dimension = %d, default = %v},\n", string(fnGetMetadataHybridName(id, h)), string(fnGetMetadataHybridDescription(id, h)), fnGetMetadataHybridDimensionIdx(id, h), fnGetMetadataHybridDefault(id, h))
        }
        w(&b, "        },\n    },\n")
    }
    w(&b, "}\n")
    text, _ := strings.replace_all(strings.to_string(b), "\x01", "{", context.temp_allocator)
    text, _ = strings.replace_all(text, "\x02", "}", context.temp_allocator)
    err := os.write_entire_file("noise_metadata.odin", transmute([]byte)text)
    fmt.println("wrote noise_metadata.odin" if err == nil else "could not write noise_metadata.odin")
}


// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// compare: the same tree built in this library and in the reference, evaluated on the same grids

// A tree in both libraries
Pair :: struct {
    ours:      noise.Noise,
    buffer:    [32]noise.Node,
    reference: [32]rawptr,
    steps:     [dynamic]string,    // the calls made, as lines of a table for the golden test
}

pairNew :: proc(pair: ^Pair, kind: noise.NodeKind) -> i32 {
    id: i32 = noise.NoiseNew(&pair.ours, kind)
    pair.reference[id] = fnNewFromMetadata(i32(kind), ~u32(0))
    append(&pair.steps, fmt.aprintf("{{.NEW, 0, 0, %d}},", i32(kind)))
    return id
}

pairFloat :: proc(pair: ^Pair, node: i32, variable: int, value: f32) {
    noise.NoiseSetFloat(&pair.ours, node, variable, value)
    fnSetVariableFloat(pair.reference[node], i32(variable), value)
    append(&pair.steps, fmt.aprintf("{{.FLOAT, %d, %d, %d}},", node, variable, transmute(u32)value))
}

pairInt :: proc(pair: ^Pair, node: i32, variable: int, value: i32) {
    noise.NoiseSetInt(&pair.ours, node, variable, value)
    fnSetVariableIntEnum(pair.reference[node], i32(variable), value)
    append(&pair.steps, fmt.aprintf("{{.INT, %d, %d, %d}},", node, variable, value))
}

pairLookup :: proc(pair: ^Pair, node: i32, lookup: int, source: i32) {
    noise.NoiseSetLookup(&pair.ours, node, lookup, source)
    fnSetNodeLookup(pair.reference[node], i32(lookup), pair.reference[source])
    append(&pair.steps, fmt.aprintf("{{.LOOKUP, %d, %d, %d}},", node, lookup, source))
}

pairHybridNode :: proc(pair: ^Pair, node: i32, hybrid: int, source: i32) {
    noise.NoiseSetHybridNode(&pair.ours, node, hybrid, source)
    fnSetHybridNodeLookup(pair.reference[node], i32(hybrid), pair.reference[source])
    append(&pair.steps, fmt.aprintf("{{.HYBRID_NODE, %d, %d, %d}},", node, hybrid, source))
}

pairHybridValue :: proc(pair: ^Pair, node: i32, hybrid: int, value: f32) {
    noise.NoiseSetHybridValue(&pair.ours, node, hybrid, value)
    fnSetHybridFloat(pair.reference[node], i32(hybrid), value)
    append(&pair.steps, fmt.aprintf("{{.HYBRID_VALUE, %d, %d, %d}},", node, hybrid, transmute(u32)value))
}

pairInit :: proc(pair: ^Pair) {
    delete(pair.steps)
    pair^ = {}
    noise.NoiseInit(&pair.ours, pair.buffer[:])
}

pairFree :: proc(pair: ^Pair) {
    for i in 0 ..< pair.ours.count { fnDeleteNodeRef(pair.reference[i]) }
}

// A source for the lookups and hybrids of the node under test: a Perlin with a small scale
pairSource :: proc(pair: ^Pair, scale: f32) -> i32 {
    id: i32 = pairNew(pair, .Perlin)
    pairFloat(pair, id, 0, scale)
    return id
}

Config :: struct {
    label:   string,
    tweak:   bool,       // floats and ints away from their defaults
    hybrids: bool,       // hybrid sources are nodes
    enums:   [8]i32,     // the value of each enum variable
}

// Builds the node `kind` under test in a pair (with sources for its lookups) and returns its id
buildCase :: proc(pair: ^Pair, kind: noise.NodeKind, config: Config) -> i32 {
    pairInit(pair)
    id: i32 = pairNew(pair, kind)
    info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
    for v, i in info.vars {
        switch v.type {
        case .FLOAT:
            value: f32 = v.default_float
            if v.name == "Feature Scale" { value = 9.5 if config.tweak else 7 }
            else if config.tweak { value = value * 1.37 + 0.21 }
            pairFloat(pair, id, i, value)
        case .INT:
            value: i32 = v.default_int
            if config.tweak { value = value + 2 if v.max_int == 0 || value + 2 <= v.max_int else value }
            pairInt(pair, id, i, value)
        case .ENUM: pairInt(pair, id, i, config.enums[i])
        }
    }
    for l in 0 ..< len(info.lookups) {
        // a domain warp fractal needs a domain warp node as its source
        if kind == .DomainWarpFractalProgressive || kind == .DomainWarpFractalIndependent {
            warp: i32 = pairNew(pair, .DomainWarpGradient)
            pairFloat(pair, warp, 0, 11)
            pairLookup(pair, warp, 0, pairSource(pair, 6))
            pairLookup(pair, id, l, warp)
            continue
        }
        pairLookup(pair, id, l, pairSource(pair, 6 + f32(l) * 3.5))
    }
    for h in 0 ..< len(info.hybrids) {
        if config.hybrids { pairHybridNode(pair, id, h, pairSource(pair, 4.5 + f32(h) * 2.25)) } else if config.tweak { pairHybridValue(pair, id, h, info.hybrids[h].default * 0.8 + 0.3) }
    }
    return id
}

// How far apart the two libraries are on a grid: the largest difference, relative to the value when that is above one
gridDifference :: proc(pair: ^Pair, id: i32, dims: int, seed: i32) -> (worst: f32, at: int) {
    ours, theirs: [dynamic]f32
    defer delete(ours)
    defer delete(theirs)
    count: int
    switch dims {
    case 2:
        count = 37 * 29
        resize(&ours, count)
        resize(&theirs, count)
        noise.NoiseGrid2D(&pair.ours, id, ours[:], -3.7, 5.1, 37, 29, 0.41, 0.37, seed)
        fnGenUniformGrid2D(pair.reference[id], raw_data(theirs), -3.7, 5.1, 37, 29, 0.41, 0.37, seed, nil)
    case 3:
        count = 11 * 9 * 7
        resize(&ours, count)
        resize(&theirs, count)
        noise.NoiseGrid3D(&pair.ours, id, ours[:], -3.7, 5.1, 0.9, 11, 9, 7, 0.83, 0.77, 0.69, seed)
        fnGenUniformGrid3D(pair.reference[id], raw_data(theirs), -3.7, 5.1, 0.9, 11, 9, 7, 0.83, 0.77, 0.69, seed, nil)
    case:
        count = 7 * 6 * 5 * 4
        // the reference has no 4D grid in the symbols used here: single positions
        resize(&ours, count)
        resize(&theirs, count)
        k: int
        for w in 0 ..< 4 { for z in 0 ..< 5 { for y in 0 ..< 6 { for x in 0 ..< 7 {
            px, py, pz, pw: f32 = -3.7 + f32(x) * 0.9, 5.1 + f32(y) * 0.8, 0.9 + f32(z) * 0.7, -1.3 + f32(w) * 0.6
            ours[k] = noise.NoiseSingle4D(&pair.ours, id, px, py, pz, pw, seed)
            theirs[k] = fnGenSingle4D(pair.reference[id], px, py, pz, pw, seed)
            k += 1
        } } } }
    }
    for i in 0 ..< count {
        a, b: f32 = ours[i], theirs[i]
        if math.is_nan(a) && math.is_nan(b) { continue }
        if transmute(u32)a == transmute(u32)b { continue }
        error: f32 = abs(a - b) / max(1, abs(b))
        if !(error <= worst) { worst, at = error, i }    // also catches NaN
    }
    return
}

ported :: proc(kind: noise.NodeKind) -> bool {
    return true
}

compare :: proc() {
    failures: int
    cases: int
    only: string = os.args[2] if len(os.args) > 2 else ""
    for kind in noise.NodeKind {
        info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
        if (only == "" && !ported(kind)) || (only != "" && info.name != only) { continue }
        // the configurations: defaults, tweaked, hybrid nodes, and every value of every enum variable
        configs: [dynamic]Config
        defer delete(configs)
        append(&configs, Config{label = "defaults"})
        append(&configs, Config{label = "tweaked", tweak = true})
        append(&configs, Config{label = "hybrid nodes", hybrids = true, tweak = true})
        for v, i in info.vars {
            if v.type != .ENUM { continue }
            for e in 0 ..< len(v.enums) {
                config: Config = {label = fmt.tprintf("%s = %s", v.name, v.enums[e]), tweak = e % 2 == 0, hybrids = e % 3 == 1}
                for j in 0 ..< len(info.vars) { if info.vars[j].type == .ENUM { config.enums[j] = info.vars[j].default_int } }
                config.enums[i] = i32(e)
                append(&configs, config)
            }
        }
        if len(info.vars) > 0 && len(configs) == 3 { for v, i in info.vars { if v.type == .ENUM { _ = i } } }
        for config in configs {
            for dims in 2 ..= 4 {
                pair: Pair
                id: i32 = buildCase(&pair, kind, config)
                // the case, with its enum variables at their defaults when the config does not name them
                worst, at := gridDifference(&pair, id, dims, 1337)
                cases += 1
                limit: f32 = 2e-4
                // the warps of the fractal repeat a warp on its own output: a rounding difference (the reference runs fused multiply adds) grows with the octaves
                if kind == .DomainWarpFractalProgressive || kind == .DomainWarpFractalIndependent { limit = 3e-2 }
                if worst > limit || math.is_nan(worst) {
                    failures += 1
                    fmt.printf("FAIL %s (%s) %dD: difference %g at sample %d\n", info.name, config.label, dims, worst, at)
                }
                pairFree(&pair)
            }
        }
    }
    fmt.printf("%d cases, %d failures\n", cases, failures)
    if failures > 0 { os.exit(1) }
}


// The strings of the reference's own node editor presets and a tree of every kind of source: decoded here and in the reference, then compared
ENCODED_STRINGS :: [?]cstring{
    "E@BBZEG@BD8JFgIECArXIzwECiQIw/UoPwkuAAE@BJDQAH@BC@AIEAJBw@ABZEED0KV78YZmZmPwQDmpkZPwsAAIA/HAMAAHBCBA==",
    "FgIcCS4AAQ@BklCQs@BlRBDNzMw9G@AIMAgAw@ADgC@BCiQIzczMPgkJ@BPkIQH4XrPhjNzEw/DBIkCM3MzD4JCQ@ADBCCAE@BQzczMvhg@B/JAL/BAAL7FE4PgQKFwkNCQg@CQQQDuB4FPwt7FC4/BAOPwnU8DA==",
}

encoded :: proc() {
    failures: int
    for text, n in ENCODED_STRINGS {
        nodes: [256]noise.Node
        references: [256]i32
        bytes: [4096]u8
        tree: noise.Noise
        noise.NoiseInit(&tree, nodes[:])
        root: i32 = noise.NoiseFromEncoded(&tree, string(text), bytes[:], references[:])
        theirs: rawptr = fnNewFromEncodedNodeTree(text, ~u32(0))
        if root == noise.NONE || theirs == nil {
            fmt.printf("FAIL string %d: decode ours %d reference %v\n", n, root, theirs != nil)
            failures += 1
            continue
        }
        for dims in 2 ..= 3 {
            count: int = 41 * 31
            a, b: [dynamic]f32
            resize(&a, count)
            resize(&b, count)
            if dims == 2 {
                noise.NoiseGrid2D(&tree, root, a[:], -5, 7, 41, 31, 0.37, 0.43, 1337)
                fnGenUniformGrid2D(theirs, raw_data(b), -5, 7, 41, 31, 0.37, 0.43, 1337, nil)
            } else {
                count = 13 * 11 * 9
                resize(&a, count)
                resize(&b, count)
                noise.NoiseGrid3D(&tree, root, a[:], -5, 7, 1, 13, 11, 9, 0.9, 0.8, 0.7, 1337)
                fnGenUniformGrid3D(theirs, raw_data(b), -5, 7, 1, 13, 11, 9, 0.9, 0.8, 0.7, 1337, nil)
            }
            worst: f32
            for i in 0 ..< count {
                error: f32 = abs(a[i] - b[i]) / max(1, abs(b[i]))
                if !(error <= worst) { worst = error }
            }
            if worst > 2e-4 {
                fmt.printf("FAIL string %d %dD: difference %g\n", n, dims, worst)
                failures += 1
            }
            delete(a)
            delete(b)
        }
    }
    fmt.printf("%d strings, %d failures\n", len(ENCODED_STRINGS), failures)
    if failures > 0 { os.exit(1) }
}


// goldens: the values of the reference at a few points for every case of `compare`, written as a table `noise_golden_test.odin` (the committed tests use it, the reference is not needed to run them)
GOLDEN_POINTS :: [4][4]f32{{3.7, -5.1, 0.9, -1.3}, {-3.7, 5.1, -2.2, 0.7}, {11.31, 7.77, 4.04, 2.5}, {-0.45, 0.15, 33.3, -8.8}}

goldens :: proc() {
    out: strings.Builder
    fmt.sbprintf(&out, "#+build !js\npackage noise\n\n// Generated by `odin run tool/reference -- goldens`: the reference's values at GOLDEN_POINTS for the cases of `compare`. Do not edit.\n\n")
    fmt.sbprintf(&out, "GOLDEN_CASES :: []GoldenCase{{\n")
    count: int
    for kind in noise.NodeKind {
        info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
        if !ported(kind) { continue }
        configs: [dynamic]Config
        defer delete(configs)
        append(&configs, Config{label = "defaults"})
        append(&configs, Config{label = "tweaked", tweak = true})
        append(&configs, Config{label = "hybrid nodes", hybrids = true, tweak = true})
        for v, i in info.vars {
            if v.type != .ENUM { continue }
            for e in 0 ..< len(v.enums) {
                config: Config = {label = fmt.tprintf("%s = %s", v.name, v.enums[e]), tweak = e % 2 == 0, hybrids = e % 3 == 1}
                for j in 0 ..< len(info.vars) { if info.vars[j].type == .ENUM { config.enums[j] = info.vars[j].default_int } }
                config.enums[i] = i32(e)
                append(&configs, config)
            }
        }
        for config in configs {
            pair: Pair
            id: i32 = buildCase(&pair, kind, config)
            fmt.sbprintf(&out, "    {{name = \"%s %s\", root = %d, steps = {{\n", info.name, config.label, id)
            for step in pair.steps { fmt.sbprintf(&out, "        %s\n", step) }
            fmt.sbprintf(&out, "    }}, values = {{\n")
            for dims in 2 ..= 4 {
                fmt.sbprintf(&out, "        {{")
                for point in GOLDEN_POINTS {
                    value: f32
                    switch dims {
                    case 2: value = fnGenSingle2D(pair.reference[id], point[0], point[1], 1337)
                    case 3: value = fnGenSingle3D(pair.reference[id], point[0], point[1], point[2], 1337)
                    case: value = fnGenSingle4D(pair.reference[id], point[0], point[1], point[2], point[3], 1337)
                    }
                    fmt.sbprintf(&out, "%d, ", transmute(u32)value)
                }
                fmt.sbprintf(&out, "}},\n")
            }
            fmt.sbprintf(&out, "    }}}},\n")
            count += 1
            pairFree(&pair)
        }
    }
    fmt.sbprintf(&out, "}}\n")
    err := os.write_entire_file("noise_golden_test.odin", out.buf[:])
    assert(err == nil)
    fmt.printf("wrote noise_golden_test.odin: %d cases\n", count)
}
