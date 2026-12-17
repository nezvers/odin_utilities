#+private file
package demo_common

// The node editor of FastNoise2 reduced to a chain: a generator and up to three nodes that wrap it, every one with the variables its metadata lists as sliders. What a node is, its numbers and
// their ranges all come from `NODE_INFO`, nothing here is written per kind.

import "core:fmt"
import "core:math"
import kit "../../demo_kit"
import ".."

@(private="package")
demo_editor: kit.Demo = {
    name = "node chain",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

SIZE :: 128
VIEW :: kit.Rect{20, 20, 512, 512}
STAGES :: 4

nodes: [16]noise.Node
tree: noise.Noise
root: i32
image: [SIZE * SIZE]f32
pixels: [SIZE * SIZE * 4]u8
texture: kit.Texture
range: noise.MinMax
dirty: bool
seed: f32

// The kinds a stage can hold: generators (no source) for the first stage, nodes with a source for the others (index 0 of the stage list: none)
generator_kinds: [noise.NODE_COUNT]noise.NodeKind
generator_names: [noise.NODE_COUNT]string
generator_count: int
wrapper_kinds: [noise.NODE_COUNT + 1]noise.NodeKind
wrapper_names: [noise.NODE_COUNT + 1]string
wrapper_count: int

// What a stage holds: the position in its list, and the values of its variables and hybrid constants
Stage :: struct {
    choice: int,
    vars:   [noise.MAX_VARS]f32,
    hybrids: [noise.MAX_HYBRIDS]f32,
}
stages: [STAGES]Stage
selected: int
dropdown_open: bool
placed_nodes: int

stageKind :: proc(stage: int) -> (kind: noise.NodeKind, present: bool) {
    if stage == 0 { return generator_kinds[stages[0].choice], true }
    if stages[stage].choice == 0 { return {}, false }
    return wrapper_kinds[stages[stage].choice], true
}

// The numbers a node starts with
resetStage :: proc(stage: int) {
    kind, present := stageKind(stage)
    if !present { return }
    info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
    for v, i in info.vars {
        switch v.type {
        case .FLOAT: stages[stage].vars[i] = v.default_float
        case .INT, .ENUM: stages[stage].vars[i] = f32(v.default_int)
        }
    }
    for h, i in info.hybrids { stages[stage].hybrids[i] = h.default }
}

init :: proc(ctx: ^kit.Context) {
    generator_count, wrapper_count = 0, 1
    wrapper_names[0] = "(none)"
    for kind in noise.NodeKind {
        info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
        if len(info.lookups) == 0 {
            generator_kinds[generator_count], generator_names[generator_count] = kind, info.name
            generator_count += 1
        } else {
            wrapper_kinds[wrapper_count], wrapper_names[wrapper_count] = kind, info.name
            wrapper_count += 1
        }
    }
    noise.NoiseInit(&tree, nodes[:])
    stages = {}
    // Perlin, wrapped in a fractal
    for i in 0 ..< generator_count { if generator_kinds[i] == .Perlin { stages[0].choice = i } }
    for i in 0 ..< wrapper_count { if wrapper_kinds[i] == .FractalFBm { stages[1].choice = i } }
    for stage in 0 ..< STAGES { resetStage(stage) }
    selected = 0
    seed = 1337
    dirty = true
    dropdown_open = false
    texture = {}
    range = {}
}

finit :: proc(ctx: ^kit.Context) {
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = {}
}

build :: proc() {
    noise.NoiseClear(&tree)
    previous: i32 = noise.NONE
    for stage in 0 ..< STAGES {
        kind, present := stageKind(stage)
        if !present { continue }
        node: i32 = noise.NoiseNew(&tree, kind)
        info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
        for v, i in info.vars {
            switch v.type {
            case .FLOAT: noise.NoiseSetFloat(&tree, node, i, stages[stage].vars[i])
            case .INT, .ENUM: noise.NoiseSetInt(&tree, node, i, i32(math.round(stages[stage].vars[i])))
            }
        }
        for _, i in info.hybrids { noise.NoiseSetHybridValue(&tree, node, i, stages[stage].hybrids[i]) }
        if previous != noise.NONE && len(info.lookups) > 0 { noise.NoiseSetLookup(&tree, node, 0, previous) }
        previous = node
    }
    root = previous
    placed_nodes = tree.count
}

render :: proc(ctx: ^kit.Context) {
    build()
    range = noise.NoiseGrid2D(&tree, root, image[:], 0, 0, SIZE, SIZE, 0.5, 0.5, i32(seed))
    // a tree can make NaN or infinity (a division by 0): those pixels are black and do not set the scale
    low, high: f32 = math.INF_F32, -math.INF_F32
    for v in image {
        if math.is_nan(v) || math.is_inf(v) { continue }
        low, high = min(low, v), max(high, v)
    }
    if low > high { low, high = 0, 1 }
    span: f32 = max(high - low, 0.000001)
    for i in 0 ..< SIZE * SIZE {
        v: f32 = image[i]
        shade: u8 = 0 if math.is_nan(v) || math.is_inf(v) else u8(clamp((v - low) / span, 0, 1) * 255)
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = shade, shade, shade, 255
    }
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = kit.TextureFromPixels(ctx, SIZE, SIZE, pixels[:])
    dirty = false
}

update :: proc(ctx: ^kit.Context) {
    if dirty { render(ctx) }
}

// The range of a slider for a variable: the metadata's when it has one, else wide around the default
floatRange :: proc(v: noise.VarInfo) -> (low, high: f32) {
    if v.max_float > v.min_float { return v.min_float, v.max_float }
    magnitude: f32 = max(abs(v.default_float) * 4, 10)
    return -magnitude, magnitude
}

intRange :: proc(v: noise.VarInfo) -> (low, high: f32) {
    if v.type == .ENUM { return 0, f32(len(v.enums) - 1) }
    if v.max_int > v.min_int { return f32(v.min_int), f32(min(v.max_int, v.min_int + 16)) }
    return 0, 16
}

draw :: proc(ctx: ^kit.Context) {
    if texture != {} { kit.DrawTexture(ctx, texture, VIEW) }
    kit.DrawRectOutline(ctx, VIEW, 1, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("%d nodes, values %.3f .. %.3f", placed_nodes, range.min, range.max), {20, 544}, 18, kit.BLACK)
    x: f32 = 560
    changed: bool
    for stage in 0 ..< STAGES {
        label: string = "generator" if stage == 0 else fmt.tprintf("wrapper %d", stage)
        if kit.Button(ctx, {x + f32(stage) * 170, 20, 160, 28}, fmt.tprintf("%s%s", "> " if stage == selected else "", label)) { selected = stage }
    }
    kind, present := stageKind(selected)
    y: f32 = 112
    if present {
        info: ^noise.NodeInfo = &noise.NODE_INFO[kind]
        stage: ^Stage = &stages[selected]
        kit.DrawText(ctx, info.description, {x, 84}, 14, kit.DARK_GRAY)
        for v, i in info.vars {
            text: string = v.name if v.dimension < 0 else fmt.tprintf("%s %d", v.name, v.dimension)
            switch v.type {
            case .FLOAT:
                low, high := floatRange(v)
                changed |= kit.Slider(ctx, {x, y, 660, 24}, text, &stage.vars[i], low, high)
            case .INT, .ENUM:
                low, high := intRange(v)
                if kit.Slider(ctx, {x, y, 660, 24}, text, &stage.vars[i], low, high) { stage.vars[i] = math.round(stage.vars[i]); changed = true }
                if v.type == .ENUM { kit.DrawText(ctx, v.enums[clamp(int(stage.vars[i]), 0, len(v.enums) - 1)], {x + 500, y + 3}, 16, kit.DARK_BLUE) }
            }
            y += 28
        }
        for h, i in info.hybrids {
            text: string = h.name if h.dimension < 0 else fmt.tprintf("%s %d", h.name, h.dimension)
            changed |= kit.Slider(ctx, {x, y, 660, 24}, text, &stage.hybrids[i], -10, 10)
            y += 28
        }
    }
    changed |= kit.Slider(ctx, {x, 660, 660, 24}, "seed", &seed, 0, 9999)
    // the list of kinds opens over the sliders: drawn last
    list: []string = generator_names[:generator_count] if selected == 0 else wrapper_names[:wrapper_count]
    if kit.Dropdown(ctx, {20, 580, 400, 28}, list, &stages[selected].choice, &dropdown_open) {
        resetStage(selected)
        changed = true
    }
    if changed { dirty = true }
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return placed_nodes <= len(nodes) }, "the tree fits the buffer"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return selected >= 0 && selected < STAGES }, "a stage is selected"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_nodes == 2 && range.max > range.min }, "Perlin wrapped in a fractal makes an image"),
    kit.Click({800, 34}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected == 1 }, "a stage button selects it"),
}
