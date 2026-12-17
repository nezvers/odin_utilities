package gpu_check

// The CPU and the GPU on the same trees: renders each preset with the generated GLSL in a hidden window and compares it with the CPU grid. Exit 1 on a difference.
//     odin run tool/gpu_check                  every preset, the shader writes a 32 bit float
//     odin run tool/gpu_check -- <Kind>        one node kind in every configuration
//     odin run tool/gpu_check -- --es          the GLSL ES 3.00 shader (WebGL 2) for the same checks, where the driver accepts it
//     odin run tool/gpu_check -- --packed      the 24 bit packed output for an 8 bit target (values are limited to -8 .. 8)

import "core:fmt"
import "core:os"
import rl "vendor:raylib"
import noise "../.."
import noise_raylib "../../glue_raylib"
import demo_common "../../demo_common"

SIZE :: 64

packed: bool
es: bool

flavor :: proc() -> noise.GlslFlavor { return .PACKED if packed else .FLOAT_TARGET_ES if es else .FLOAT_TARGET }

render :: proc(shader: rl.Shader, out: []f32, offset, step: [2]f32, seed: i32, zw: [2]f32) {
    if packed { noise_raylib.NoiseGpuRender(shader, out, SIZE, SIZE, offset, step, seed, zw) } else { noise_raylib.NoiseGpuRenderFloat(shader, out, SIZE, SIZE, offset, step, seed, zw) }
}

main :: proc() {
    kind_argument: string
    for argument in os.args[1:] {
        if argument == "--packed" { packed = true } else if argument == "--es" { es = true } else { kind_argument = argument }
    }
    rl.SetTraceLogLevel(.WARNING)
    rl.SetConfigFlags({.WINDOW_HIDDEN})
    rl.InitWindow(64, 64, "noise gpu check")
    defer rl.CloseWindow()
    nodes: [64]noise.Node
    tree: noise.Noise
    noise.NoiseInit(&tree, nodes[:])
    source: [65536]u8
    cpu, gpu: [SIZE * SIZE]f32
    failures: int
    for preset in 0 ..< len(demo_common.PRESET_NAMES) {
        root: i32 = demo_common.PresetBuild(&tree, preset, demo_common.DEFAULT_OPTIONS)
        text, ok := noise.NoiseGlsl(&tree, root, 2, source[:], flavor())
        if !ok {
            fmt.printf("skipped %s: no GLSL yet\n", demo_common.PRESET_NAMES[preset])
            continue
        }
        source[len(text)] = 0
        shader: rl.Shader = noise_raylib.NoiseGpuLoad(text)
        if !rl.IsShaderValid(shader) {
            fmt.printf("FAIL %s: the shader did not compile\n", demo_common.PRESET_NAMES[preset])
            failures += 1
            continue
        }
        noise.NoiseGrid2D(&tree, root, cpu[:], 3.5, -2.25, SIZE, SIZE, 0.7, 0.7, 1337)
        render(shader, gpu[:], {3.5, -2.25}, {0.7, 0.7}, 1337, {})
        worst: f32
        for i in 0 ..< SIZE * SIZE { worst = max(worst, abs(cpu[i] - gpu[i]) / max(1, abs(cpu[i]))) }
        status: string = "ok" if worst < 2e-3 else "FAIL"
        if worst >= 2e-3 { failures += 1 }
        fmt.printf("%s %s: largest difference %g\n", status, demo_common.PRESET_NAMES[preset], worst)
        rl.UnloadShader(shader)
    }
    if kind_argument != "" { failures += kindCheck(kind_argument, &tree, source[:]) }
    if failures > 0 { os.exit(1) }
}

// `odin run tool/gpu_check -- <Kind>`: one node kind in the configurations of the reference tool (defaults, changed numbers, every enum value) for 2, 3 and 4 axes, CPU against GPU
kindCheck :: proc(kind_name: string, tree: ^noise.Noise, source: []u8) -> (failures: int) {
    kind: noise.NodeKind
    found: bool
    for k in noise.NodeKind { if noise.NODE_INFO[k].name == kind_name { kind, found = k, true } }
    if !found {
        fmt.printf("no node kind %s\n", kind_name)
        return 1
    }
    info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
    // their values are the bits of the position (White) or of a colour (ConvertRGBA8): a position one ulp apart, or the packing of the shader's output, is no comparison
    if kind == .White || kind == .ConvertRGBA8 {
        fmt.printf("%s: skipped, the value is made of bits\n", kind_name)
        return 0
    }
    // a configuration: tweak the numbers, and the value of each enum
    Config :: struct {
        label: string,
        tweak: bool,
        enums: [noise.MAX_VARS]i32,
    }
    configs: [dynamic]Config
    defer delete(configs)
    append(&configs, Config{label = "defaults"}, Config{label = "tweaked", tweak = true})
    for v, i in info.vars {
        if v.type != .ENUM { continue }
        for e in 0 ..< len(v.enums) {
            config: Config = {label = fmt.tprintf("%s = %s", v.name, v.enums[e]), tweak = e % 2 == 0}
            for j in 0 ..< len(info.vars) { if info.vars[j].type == .ENUM { config.enums[j] = info.vars[j].default_int } }
            config.enums[i] = i32(e)
            append(&configs, config)
        }
    }
    cpu, gpu: [SIZE * SIZE]f32
    for config in configs {
        for dims in 2 ..= 4 {
            noise.NoiseClear(tree)
            id: i32 = noise.NoiseNew(tree, kind)
            for v, i in info.vars {
                switch v.type {
                case .FLOAT:
                    value: f32 = v.default_float
                    if v.name == "Feature Scale" { value = 9.5 if config.tweak else 7 } else if config.tweak { value = value * 1.37 + 0.21 }
                    noise.NoiseSetFloat(tree, id, i, value)
                case .INT:
                    value: i32 = v.default_int
                    if config.tweak { value = value + 2 if v.max_int == 0 || value + 2 <= v.max_int else value }
                    noise.NoiseSetInt(tree, id, i, value)
                case .ENUM: noise.NoiseSetInt(tree, id, i, config.enums[i])
                }
            }
            for l in 0 ..< len(info.lookups) {
                // fractal warps need a warp as source
                source_kind: noise.NodeKind = .DomainWarpGradient if kind == .DomainWarpFractalProgressive || kind == .DomainWarpFractalIndependent else .Perlin
                node: i32 = noise.NoiseNew(tree, source_kind)
                if source_kind == .Perlin { noise.NoiseSetFloat(tree, node, 0, 6 + f32(l) * 3.5) }
                noise.NoiseSetLookup(tree, id, l, node)
            }
            for h in 0 ..< len(info.hybrids) {
                if config.tweak { noise.NoiseSetHybridValue(tree, id, h, info.hybrids[h].default * 0.8 + 0.3) }
            }
            text, ok := noise.NoiseGlsl(tree, id, dims, source, flavor())
            if !ok {
                fmt.printf("FAIL %s (%s) %dD: no GLSL\n", kind_name, config.label, dims)
                failures += 1
                continue
            }
            source[len(text)] = 0
            shader: rl.Shader = noise_raylib.NoiseGpuLoad(text)
            if !rl.IsShaderValid(shader) {
                fmt.printf("FAIL %s (%s) %dD: the shader did not compile\n", kind_name, config.label, dims)
                failures += 1
                continue
            }
            zw: [2]f32 = {1.3, -0.9}
            if dims == 2 { noise.NoiseGrid2D(tree, id, cpu[:], 3.5, -2.25, SIZE, SIZE, 0.7, 0.7, 1337) }
            if dims == 3 { for y in 0 ..< SIZE { for x in 0 ..< SIZE { cpu[y * SIZE + x] = noise.NoiseSingle3D(tree, id, 3.5 + f32(x) * 0.7, -2.25 + f32(y) * 0.7, zw[0], 1337) } } }
            if dims == 4 { for y in 0 ..< SIZE { for x in 0 ..< SIZE { cpu[y * SIZE + x] = noise.NoiseSingle4D(tree, id, 3.5 + f32(x) * 0.7, -2.25 + f32(y) * 0.7, zw[0], zw[1], 1337) } } }
            render(shader, gpu[:], {3.5, -2.25}, {0.7, 0.7}, 1337, zw)
            rl.UnloadShader(shader)
            // a position one ulp apart (the GPU adds offset and step its own way) moves a sharp noise by a few thousandths on a few samples: a few are allowed
            worst: f32
            off: int
            for i in 0 ..< SIZE * SIZE {
                // the packed picture holds values up to PACK_MIN .. PACK_MAX; NaN has no comparison
                if cpu[i] != cpu[i] { continue }
                if packed { cpu[i] = clamp(cpu[i], noise.PACK_MIN, noise.PACK_MAX) }
                difference: f32 = abs(cpu[i] - gpu[i]) / max(1, abs(cpu[i]))
                if (cpu[i] != cpu[i] && gpu[i] != gpu[i]) || cpu[i] == gpu[i] { difference = 0 }
                worst = max(worst, difference)
                if !(difference < 2e-3) { off += 1; if off == 1 { fmt.printf("  first: sample %d cpu %g gpu %g\n", i, cpu[i], gpu[i]) } }
            }
            if off > SIZE * SIZE / 200 {
                fmt.printf("FAIL %s (%s) %dD: largest difference %g\n", kind_name, config.label, dims, worst)
                failures += 1
            }
        }
    }
    fmt.printf("%s: %d configurations, %d failures\n", kind_name, len(configs) * 3, failures)
    return
}
