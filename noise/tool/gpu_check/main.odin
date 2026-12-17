package gpu_check

// The CPU and the GPU on the same trees: renders each preset with the generated GLSL in a hidden window and compares it with the CPU grid. Exit 1 on a difference.
//     odin run tool/gpu_check

import "core:fmt"
import "core:os"
import rl "vendor:raylib"
import noise "../.."
import noise_raylib "../../glue_raylib"
import demo_common "../../demo_common"

SIZE :: 64

main :: proc() {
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
        text, ok := noise.NoiseGlsl(&tree, root, 2, source[:])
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
        noise_raylib.NoiseGpuRender(shader, gpu[:], SIZE, SIZE, {3.5, -2.25}, {0.7, 0.7}, 1337)
        worst: f32
        for i in 0 ..< SIZE * SIZE { worst = max(worst, abs(cpu[i] - gpu[i]) / max(1, abs(cpu[i]))) }
        status: string = "ok" if worst < 2e-3 else "FAIL"
        if worst >= 2e-3 { failures += 1 }
        fmt.printf("%s %s: largest difference %g\n", status, demo_common.PRESET_NAMES[preset], worst)
        rl.UnloadShader(shader)
    }
    if failures > 0 { os.exit(1) }
}
