#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:time"
import splats ".."
import kit "../../demo_kit"

@(private = "package")
demo_splats: kit.Demo = {
    name = "splats",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

// Gaussian splats drawn by the CPU reference: each frame the splats of the budget are projected to screen ellipses, sorted back to front
// by 1/z and blended into a 480 x 270 picture that the kit shows. Mouse: the camera around the middle, W/S: distance, R/F: more or fewer
// splats (they are ordered most important first, so the budget cuts the least visible ones), B: the count follows the frame time (splats.Budget), L: the plush capture of assets/gaussian_splats
// when it is there (it is not in the repository). The numbers say what each stage costs on the CPU.
VIEW_W :: 480
VIEW_H :: 270
SHOWN :: kit.Rect{128, 40, 1024, 576}
BACKGROUND :: [3]u8{30, 34, 40}
CAPTURE_PATH :: "../assets/gaussian_splats/plush.splat"

scene: [SPLATS_MAX]splats.Splat
scene_count: int
budget: int
governor: splats.Budget
auto_budget: bool
TARGET_MS :: 33.0         // the frame time the automatic budget aims for
projected: [SPLATS_MAX]splats.Projected
order: [SPLATS_MAX]u32
keys: [SPLATS_MAX]u16
counts: [splats.SORT_BUCKETS]u32
pixels: [VIEW_W * VIEW_H * 4]u8
view_texture: kit.Texture
distance: f32
visible: int
drawn_count: int           // the budget this frame was drawn with (the automatic budget changes `budget` after it)
blended: int
project_us, sort_us, draw_us: f32
using_capture: bool
gpu_mode: bool
gpu_ready: bool
compare_pending: bool
difference: f32 = -1      // mean absolute colour difference between the GPU picture and the CPU reference (0 .. 255), -1 before the first comparison
gpu_us: f32
cpu_pixels: [VIEW_W * VIEW_H * 4]u8

init :: proc(ctx: ^kit.Context) {
    ctx.background = {20, 22, 28, 255}
    scene_count = sceneProcedural(scene[:])
    budget = min(scene_count, 11000)
    governor = splats.BudgetMake(TARGET_MS, 200, scene_count, budget)
    auto_budget = false
    distance = 9
    using_capture = false
    gpu_mode = false
    gpu_ready = splats_drawer.init != nil && splats_drawer.init()
    difference = -1
}

finit :: proc(ctx: ^kit.Context) {
    if gpu_ready { splats_drawer.unload() }
    gpu_ready = false
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TEXTURE_NONE
}

// The capture is y down and not fitted: the same steps as tool/inspect (import, order, flip, level).
loadCapture :: proc() -> bool {
    bytes, ok := readFile(CAPTURE_PATH, context.allocator)
    if !ok { return false }
    defer delete(bytes)
    n: int = splats.SplatDecode(bytes, scene[:])
    scratch: []f32 = make([]f32, n)
    defer delete(scratch)
    n = splats.SplatsImport(scene[:n], scratch)
    splats.SplatsOrder(scene[:n])
    n = min(n, 16000)
    splats.SplatsFlipY(scene[:n])
    sample: [][3]f32 = make([][3]f32, min(n, 6000))
    distances: []f32 = make([]f32, len(sample))
    defer delete(sample)
    defer delete(distances)
    if rotation, found := splats.SplatsLevel(scene[:n], sample, distances, 7); found {
        splats.SplatsRotate(scene[:n], rotation)
    }
    lo, hi := splats.SplatsBounds(scene[:n])
    splats.SplatsTranslate(scene[:n], {0, -(lo.y + hi.y) / 2 + 1.5, 0})
    scene_count = n
    budget = min(n, 6000)
    governor = splats.BudgetMake(TARGET_MS, 200, n, budget)
    distance = 11
    return true
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = 1.0 / 60.0
    if kit.KeyDown(&ctx.input, .W) { distance = max(distance - 6 * dt, 3) }
    if kit.KeyDown(&ctx.input, .S) { distance = min(distance + 6 * dt, 30) }
    if kit.KeyPressed(&ctx.input, .R) { budget = min(int(f32(budget) * 1.25) + 1, scene_count); governor.count = budget }
    if kit.KeyPressed(&ctx.input, .F) { budget = max(int(f32(budget) / 1.25), 1); governor.count = max(budget, governor.minimum) }
    if kit.KeyPressed(&ctx.input, .B) { auto_budget = !auto_budget }
    if kit.KeyPressed(&ctx.input, .G) && gpu_ready { gpu_mode = !gpu_mode }
    if kit.KeyPressed(&ctx.input, .C) { compare_pending = true }
    if kit.KeyPressed(&ctx.input, .L) { using_capture = loadCapture() }
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawText(ctx, "splats: mouse = camera, W/S distance, R/F splats, B budget, G GPU, C compare, L capture", {20, 10}, 20, kit.WHITE)
    azimuth: f32 = (ctx.input.mouse_position.x / ctx.screen.x - 0.5) * 2 * math.PI
    elevation: f32 = math.clamp((1 - ctx.input.mouse_position.y / ctx.screen.y) * 1.4 - 0.1, 0.05, 1.3)
    target: [3]f32 = {0, 1.3, 0}
    eye: [3]f32 = target + {math.cos(elevation) * math.cos(azimuth), math.sin(elevation), math.cos(elevation) * math.sin(azimuth)} * distance
    view: splats.View = splats.ViewMake(eye, target, {0, 1, 0}, VIEW_W, VIEW_H, 47)

    for i in 0 ..< VIEW_W * VIEW_H {
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255
    }
    started: time.Tick = time.tick_now()
    drawn_count = budget
    visible = splats.SplatsProject(scene[:budget], view, projected[:])
    project_done: time.Tick = time.tick_now()
    splats.SplatsSort(projected[:visible], order[:], keys[:], &counts)
    sort_done: time.Tick = time.tick_now()
    if gpu_mode && gpu_ready {
        splats_drawer.pixels(scene[:], projected[:visible], order[:visible], view, VIEW_W, VIEW_H, BACKGROUND, pixels[:])
        blended = 0
    } else {
        blended = splats.SplatsDraw(projected[:visible], order[:visible], pixels[:], VIEW_W, VIEW_H)
    }
    project_us = f32(time.duration_microseconds(time.tick_diff(started, project_done)))
    sort_us = f32(time.duration_microseconds(time.tick_diff(project_done, sort_done)))
    draw_us = f32(time.duration_microseconds(time.tick_since(sort_done)))
    // C: the CPU reference of this very frame against the GPU picture
    if compare_pending && gpu_mode && gpu_ready {
        for i in 0 ..< VIEW_W * VIEW_H {
            cpu_pixels[i * 4], cpu_pixels[i * 4 + 1], cpu_pixels[i * 4 + 2], cpu_pixels[i * 4 + 3] = BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255
        }
        splats.SplatsDraw(projected[:visible], order[:visible], cpu_pixels[:], VIEW_W, VIEW_H)
        total: int = 0
        for i in 0 ..< VIEW_W * VIEW_H {
            for k in 0 ..< 3 {
                total += abs(int(pixels[i * 4 + k]) - int(cpu_pixels[i * 4 + k]))
            }
        }
        difference = f32(total) / f32(VIEW_W * VIEW_H * 3)
    }
    if gpu_mode { compare_pending = false }

    // The automatic budget takes the time of this frame (project, sort, draw) and sets the count of the next one.
    if auto_budget {
        budget = splats.BudgetUpdate(&governor, (project_us + sort_us + draw_us) / 1000)
    }
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TextureFromPixels(ctx, VIEW_W, VIEW_H, pixels[:])
    kit.DrawTexture(ctx, view_texture, SHOWN)
    kit.DrawRectOutline(ctx, SHOWN, 1, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("%s: %d of %d splats%s, %d in view, %s", "capture" if using_capture else "procedural", budget, scene_count, " (auto, aims at 33 ms)" if auto_budget else "", visible, fmt.tprintf("GPU draw (%s)", splats_drawer.name) if gpu_mode && gpu_ready else fmt.tprintf("%d pixels blended by the CPU reference", blended)), {128, 630}, 18, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("project %.2f ms   sort %.2f ms   draw %.1f ms%s", project_us / 1000, sort_us / 1000, draw_us / 1000, fmt.tprintf("   GPU against CPU reference: mean difference %.2f of 255", difference) if difference >= 0 else "   (G: GPU draw when the framework has one, C: compare it with the CPU reference)"), {128, 658}, 16, kit.LIGHT_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return visible <= drawn_count }, "no more splats are projected than the budget"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return blended >= 0 }, "the draw counts its pixels"),
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_count > 5000 }, "the scene was made"),
    kit.MoveTo({763, 514}),   // azimuth 0.6, elevation 0.3: the start camera of the dcsplat garden
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return visible > 1000 && blended > 20000 }, "the splats are in view and blended"),
    kit.Capture("splats_start"),
    kit.Tap(.F),
    kit.Tap(.F),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return budget < 9000 }, "fewer splats with F"),
    kit.Tap(.R),
    kit.Tap(.R),
    kit.Tap(.R),
    kit.Tap(.R),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return budget > 9000 }, "more splats with R"),
    kit.Tap(.B),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return auto_budget && budget >= governor.minimum && budget <= governor.maximum }, "the automatic budget stays inside its limits"),
    kit.Tap(.B),
    // the framework draw (raylib and Karl2D have one; the headless test has none): the same picture as the reference
    kit.Tap(.G),
    kit.Wait(3),
    kit.Tap(.C),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !gpu_ready || (difference >= 0 && difference < 3) }, "the GPU picture agrees with the CPU reference"),
    kit.Capture("splats_gpu"),
    kit.Wait(1),
    kit.Tap(.G),
    kit.MoveTo({900, 200}),
    kit.Hold(.W, 40),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return distance < 8 }, "W moves the camera closer"),
    kit.Capture("splats_end"),
    kit.Wait(1),
}
