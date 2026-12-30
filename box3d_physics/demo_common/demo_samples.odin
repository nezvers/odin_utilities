#+private file
package demo_common

// The Box3D samples (box3d_physics/samples, ports of box3d/samples) in the sample browser of the library: its own small ui, camera and mouse grab.
// The library draws its panels through a Backend and its 3D through a draw list (software projected), both are made over the demo kit here.

import "base:runtime"
import "core:fmt"
import "core:strings"
import b3 "../box3d"
import b3_odin ".."
import b3_kit "../kit"
import rlight "../../rendering/lighting"
import _ "../samples/benchmark"
import _ "../samples/bodies"
import _ "../samples/character"
import _ "../samples/collision"
import _ "../samples/compound"
import _ "../samples/continuous"
import _ "../samples/determinism"
import _ "../samples/events"
import _ "../samples/geometry"
import _ "../samples/ghost"
import _ "../samples/issues"
import _ "../samples/joint"
import _ "../samples/manifold"
import _ "../samples/mesh"
import _ "../samples/ragdoll"
import _ "../samples/replay"
import _ "../samples/restitution"
import _ "../samples/robustness"
import _ "../samples/shapes"
import _ "../samples/stacking"
import _ "../samples/tree"
import _ "../samples/vehicle"
import _ "../samples/world"
import kit "../../demo_kit"

@(private="package")
demo_samples: kit.Demo = {
    name = "samples",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    // the pictures repeat pixel for pixel (a fixed step, no clock): 46 pixels catch a lost shadow, which 0.2 % (1 843) let pass
    capture_max_bad = 0.00005,
    script = nil,           // built by buildScript: a picture for the first sample of every category, a run of all the others
}

host: ^b3_odin.SampleHost
drawer_ready: bool          // the framework's GPU drawer started: solid shapes go to the GPU scene
scene_texture: kit.Texture  // this frame's wrap of the drawer's picture
BACKGROUND :: [4]u8{28, 30, 38, 255}
ctx_now: ^kit.Context       // the Backend procs have no context of their own

keys: [b3_odin.Key]kit.Key = #partial {
    .A = .A, .B = .B, .C = .C, .D = .D, .E = .E, .F = .F, .G = .G, .H = .H, .I = .I, .J = .J, .K = .K, .L = .L, .M = .M,
    .N = .N, .O = .O, .P = .P, .Q = .Q, .R = .R, .S = .S, .T = .T, .U = .U, .V = .V, .W = .W, .X = .X, .Y = .Y, .Z = .Z,
    .N0 = .N0, .N1 = .N1, .N2 = .N2, .N3 = .N3, .N4 = .N4, .N5 = .N5, .N6 = .N6, .N7 = .N7, .N8 = .N8, .N9 = .N9,
    .SPACE = .SPACE, .ENTER = .ENTER, .TAB = .TAB, .ESCAPE = .ESCAPE, .BACKSPACE = .BACKSPACE,
    .COMMA = .COMMA, .PERIOD = .PERIOD, .MINUS = .MINUS, .EQUAL = .EQUAL, .SLASH = .SLASH, .LEFT_BRACKET = .LEFT_BRACKET, .RIGHT_BRACKET = .RIGHT_BRACKET,
    .LEFT = .LEFT, .RIGHT = .RIGHT, .UP = .UP, .DOWN = .DOWN,
    .HOME = .HOME, .END = .END, .PAGE_UP = .PAGE_UP, .PAGE_DOWN = .PAGE_DOWN,
    .LEFT_SHIFT = .LEFT_SHIFT, .RIGHT_SHIFT = .RIGHT_SHIFT, .LEFT_CONTROL = .LEFT_CTRL, .RIGHT_CONTROL = .RIGHT_CTRL, .LEFT_ALT = .LEFT_ALT, .RIGHT_ALT = .RIGHT_ALT,
    .F1 = .F1, .F2 = .F2, .F3 = .F3, .F4 = .F4, .F5 = .F5, .F6 = .F6, .F7 = .F7, .F8 = .F8, .F9 = .F9, .F10 = .F10, .F11 = .F11, .F12 = .F12,
}

backend: b3_odin.Backend = {
    rect = proc(rect: b3_odin.Rect, color: b3_odin.Color) {
        kit.DrawRect(ctx_now, {rect.x, rect.y, rect.w, rect.h}, kit.Color(color))
    },
    rect_outline = proc(rect: b3_odin.Rect, color: b3_odin.Color) {
        kit.DrawRectOutline(ctx_now, {rect.x, rect.y, rect.w, rect.h}, 1, kit.Color(color))
    },
    text = proc(text: string, position: b3_odin.Vec2, size: f32, color: b3_odin.Color) {
        kit.DrawText(ctx_now, text, position, size, kit.Color(color))
    },
    text_width = proc(text: string, size: f32) -> f32 {
        return kit.MeasureText(ctx_now, text, size).x
    },
}

init :: proc(ctx: ^kit.Context) {
    ctx_now = ctx
    // the host is big (the draw list lives in the package): keep it off the stack
    host = new(b3_odin.SampleHost)
    b3_odin.HostInit(host, backend, ctx.screen)
    host.margin_top = 80
    b3_odin.HostSelect(host, host.selected)
    drawer_ready = scene_drawer.init != nil && scene_drawer.init()
    b3_odin.GpuSceneEnable(drawer_ready)
    when B3_MEASURE != "" { measure_host = host if drawer_ready && scene_drawer.wait != nil else nil }
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, scene_texture)
    scene_texture = kit.TEXTURE_NONE
    if drawer_ready { scene_drawer.unload() }
    drawer_ready = false
    b3_odin.GpuSceneEnable(false)
    b3_odin.HostShutdown(host)
    free(host)
    host = nil
}

update :: proc(ctx: ^kit.Context) {}

// the input of the frame for the library, from the kit
read_input :: proc(input: ^b3_odin.Input, from: ^kit.Input) {
    input.mouse = from.mouse_position
    input.mouse_delta = from.mouse_delta
    input.wheel = from.mouse_wheel
    buttons: [b3_odin.MouseButton]kit.MouseButton = {.LEFT = .LEFT, .RIGHT = .RIGHT, .MIDDLE = .MIDDLE}
    for button in b3_odin.MouseButton {
        input.mouse_down[button] = kit.MouseDown(from, buttons[button])
        input.mouse_pressed[button] = kit.MousePressed(from, buttons[button])
        input.mouse_released[button] = kit.MouseReleased(from, buttons[button])
    }
    for key in b3_odin.Key {
        if key == .NONE { continue }
        input.key_down[key] = kit.KeyDown(from, keys[key])
        input.key_pressed[key] = kit.KeyPressed(from, keys[key])
    }
}

draw :: proc(ctx: ^kit.Context) {
    ctx_now = ctx
    host.screen = ctx.screen
    read_input(&host.input, &ctx.input)
    b3_odin.HostFrame(host, ctx.delta_time)
    background: [4]u8 = BACKGROUND
    kit.DrawRect(ctx, {0, 0, ctx.screen.x, ctx.screen.y}, kit.Color(background))
    if drawer_ready {
        // the solid shapes with a depth buffer; the lines, points and labels of the software list over them
        when B3_MEASURE != "" { measureBegin() }
        native, flipped := scene_drawer.render(b3_odin.GpuFrameOf(&host.ctx.camera), int(ctx.screen.x), int(ctx.screen.y), background)
        when B3_MEASURE != "" { measureEnd(int(ctx.screen.x), int(ctx.screen.y)) }
        kit.TextureUnload(ctx, scene_texture)
        scene_texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, scene_texture, {0, 0, ctx.screen.x, ctx.screen.y})
    }
    b3_kit.Draw(ctx)
    b3_odin.HostPanels(host)
}

script_head: []kit.Step = {
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return b3.World_IsValid(host.ctx.world) && b3_odin.SampleCount() > 1 }, "a sample world is running and the library has samples"),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return host.ctx.step_count > 30 }, "the world is stepped every frame"),
    // a shader that does not compile would fall back to the software list unseen
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_drawer.init == nil || drawer_ready }, "an installed GPU drawer started (its shaders compiled)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return b3_odin.draw_list.tri_count + b3_odin.GpuSceneCount() > 0 }, "the world is drawn (software triangles, or GPU instances with a drawer)"),
    kit.Tap(.RIGHT_BRACKET),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return host.selected == 1 && b3.World_IsValid(host.ctx.world) }, "the right bracket selects the next sample and makes its world"),
    kit.Tap(.LEFT_BRACKET),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return host.selected == 0 }, "the left bracket goes back"),
    kit.Tap(.P),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return host.ctx.pause }, "P pauses"),
    kit.Tap(.P),
    kit.Wait(1),
    kit.Tap(.R),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return host.ctx.step_count < 10 }, "R restarts the sample: the step counter starts over"),
    kit.Wait(2),
    kit.Tap(.I),
    kit.Wait(20),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return host.ctx.show_profile && host.ctx.profile.count > 5 }, "I shows the profile panel and the world steps are recorded"),
    kit.Tap(.I),
    kit.Wait(1),
    // the pictures are made at full resolution: Auto chooses by the time the GPU takes, which depends on what else runs on the machine
    // (on a busy GPU some stored pictures came out at half resolution and differed at every depth edge); the AO steps below test Auto.
    // They are not dithered either: a dithered PNG is about four times larger, and every look change stores them all again
    kit.Check(proc(ctx: ^kit.Context) -> bool { return b3_odin.gpu_render.dither }, "the tone map pass dithers by default"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        b3_odin.gpu_render.ao_resolution = .FULL
        b3_odin.gpu_render.dither = false
        return true
    }, "the ambient occlusion of the pictures is at full resolution, the pictures are not dithered"),
    // select what is in the middle of the view the way a click does, the outline is in the picture of this step
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        origin, direction := b3_odin.CameraPickRay(&host.ctx.camera, {640, 360})
        result: b3.RayResult = b3.World_CastRayClosest(host.ctx.world, origin, direction * 2000, b3.DefaultQueryFilter())
        if result.hit { host.ctx.selected_body = b3.Shape_GetBody(result.shapeId) }
        return result.hit
    }, "a ray through the middle of the view hits a body, which is selected"),
    kit.Wait(2),
    // where the drawer has the occlusion it rings the selection on the GPU (the official highlight outline), else the bounds are boxed
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion == nil || (b3_odin.gpu_outline && b3_odin.GpuHighlightAny())
    }, "the selected body's shapes are ringed by the GPU outline"),
    kit.Capture("box3d_physics_selected_body"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { host.ctx.selected_body = {}; return true }, "the selection is cleared"),
    // the Render settings: open, flat ambient, simple shadows, a low sun (a bake) and less exposure, in one picture, then back to the defaults
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        host.render.open = true
        host.render.shadow = i32(b3_odin.GpuShadowMode.SIMPLE)
        b3_odin.gpu_shadow_mode = .SIMPLE
        b3_odin.gpu_render.ibl = false
        b3_odin.gpu_render.exposure = -3
        host.render.sun_elevation = 25
        b3_odin.gpu_render.sun_dir = b3_odin.GpuSunDirection(host.render.sun_azimuth, host.render.sun_elevation)
        return true
    }, "the render settings open and change"),
    kit.Wait(3),
    kit.Capture("box3d_physics_render_settings"),
    kit.Wait(1),
    // the same low sun with the official cascades: the reference for SIMPLE on both frameworks
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        host.render.shadow = i32(b3_odin.GpuShadowMode.CASCADED)
        b3_odin.gpu_shadow_mode = .CASCADED
        return true
    }, "the shadow mode changes to cascaded"),
    kit.Wait(2),
    kit.Capture("box3d_physics_render_cascaded"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || b3_odin.gpu_sky.environment.version > 1 }, "a new sun bakes the IBL again"),
    // ambient occlusion: on by default as in the official samples (where the drawer has it), off with its checkbox
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion == nil || !b3_odin.GPU_RENDER_DEFAULT.ao || scene_drawer.occlusion()
    }, "the ambient occlusion is made by default"),
    // the official order on the desktop: the scene into a float target, the transparent shapes blended in linear light, one tone map pass
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || scene_drawer.tone_mapped == nil || scene_drawer.tone_mapped() }, "the scene is tone mapped once from a float target"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || scene_drawer.multisampled == nil || scene_drawer.multisampled() }, "the float target is multisampled (4 samples, resolved before the tone map)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || scene_drawer.prepassed == nil || scene_drawer.prepassed() }, "the opaque shapes go depth only into the samples before they are shaded"),
    // depth aware lines and points: where the drawer has the occlusion it has the overlays (they read its prepass); this sample draws lines
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion == nil || (b3_odin.gpu_overlays && len(b3_odin.GpuOverlays()) > 0)
    }, "the lines and points are drawn by the GPU against the scene's depth"),
    // the edge overlay goes with the overlays: the ground box of the sample is a hull
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion == nil || !b3_odin.gpu_overlays || b3_odin.DrawEdgeCount() > 0
    }, "the edges of the hulls are drawn"),
    // labels: every drawer with a scene has the world text (it needs no prepass), and the list hands its labels to it, not to the kit
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion == nil || (b3_odin.gpu_text && b3_odin.GpuTextList().text_gpu)
    }, "the labels are drawn by the GPU with a halo, anchored in the world"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        b3_odin.gpu_render.ao_resolution = .AUTO
        return true
    }, "the automatic AO resolution is chosen"),
    kit.Wait(rlight.GTAO_AUTO_WARM + rlight.GTAO_AUTO_SAMPLES + 5),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion == nil || b3_odin.gpu_ao_auto.decided
    }, "the automatic AO resolution has measured the passes and decided"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        b3_odin.gpu_render.ao_resolution = .FULL
        return true
    }, "full resolution ambient occlusion is chosen"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion_half == nil || (scene_drawer.occlusion() && !scene_drawer.occlusion_half())
    }, "the ambient occlusion is made at full resolution"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        b3_odin.gpu_render.ao_resolution = .HALF
        return true
    }, "half resolution ambient occlusion is chosen"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !drawer_ready || scene_drawer.occlusion_half == nil || scene_drawer.occlusion_half()
    }, "the ambient occlusion is made at half resolution"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        b3_odin.gpu_render.ao = false
        return true
    }, "the ambient occlusion is switched off"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || scene_drawer.occlusion == nil || !scene_drawer.occlusion() }, "no ambient occlusion is made when it is off"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        b3_odin.HostRenderReset(host)
        return true
    }, "the render settings go back to the defaults"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        b3_odin.gpu_render.ao_resolution = .FULL
        b3_odin.gpu_render.dither = false
        return true
    }, "the pictures of the samples keep full resolution ambient occlusion and no dither"),
    kit.Wait(2),
}

// After the head the script visits every sample of the library: the next one and a run of simulation (a bug that only shows while a sample runs). The first sample of
// every category also gets a picture named after it (a new sample in a category adds none, a reordering of categories renames).
SAMPLE_FRAMES :: 40
STEPS_PER_SAMPLE :: 5
script_buffer: [64 + STEPS_PER_SAMPLE * b3_odin.MAX_SAMPLES]kit.Step

// In a browser the script tests only what the web can break: the physics is the same code as on the desktop, where every sample runs and
// every picture is compared, but the page runs WebGL on the CPU (about 0.13 s a frame). So it makes the first sample of every category
// (each category's world creation in wasm, no pictures to compare there), runs it a few frames and checks at the end that the GPU shapes
// were drawn, which is what proves the web shaders: 9 565 frames took about 1 200 s, this is 358 frames and about 30 s. Cubes are not asked for: Box3D draws a
// box as a hull (triangles) and no sample of the script reaches DrawCube; their shader is proven by the compile check of the head.
WEB :: ODIN_OS == .JS || #config(B3_WEB_SCRIPT, false)    // -define:B3_WEB_SCRIPT=true plays it on the desktop
WEB_SAMPLE_FRAMES :: 10
web_samples: [b3_odin.MAX_SAMPLES]int  // the index of the first sample of every category, in browser order
web_sample_count, web_cursor: int
web_kinds_drawn: bit_set[b3_odin.GpuKind]

webNoteKinds :: proc() {
    for kind in b3_odin.GpuKind {
        opaque, transparent := b3_odin.GpuSceneInstances(kind)
        if len(opaque) + len(transparent) > 0 { web_kinds_drawn += {kind} }
    }
}

@(init)
buildScript :: proc "contextless" () {
    context = runtime.default_context()
    count: int
    for step in script_head {
        script_buffer[count] = step
        count += 1
    }
    when B3_MEASURE != "" {
        demo_samples.script = script_buffer[:measureScript(script_buffer[:])]
        demos = {demo_samples}
        return
    }
    last_category: string
    when WEB {
        for index in 0 ..< b3_odin.SampleCount() {
            sample: ^b3_odin.Sample = b3_odin.GetSample(index)
            if index > 0 && sample.category == last_category { continue }
            last_category = sample.category
            web_samples[web_sample_count] = index
            web_sample_count += 1
        }
        for _ in 0 ..< web_sample_count {
            script_buffer[count] = kit.Check(proc(ctx: ^kit.Context) -> bool {
                webNoteKinds()
                b3_odin.HostSelect(host, web_samples[web_cursor])
                web_cursor += 1
                return b3.World_IsValid(host.ctx.world)
            }, "the first sample of the next category makes its world")
            script_buffer[count + 1] = kit.Wait(WEB_SAMPLE_FRAMES)
            script_buffer[count + 2] = kit.Check(proc(ctx: ^kit.Context) -> bool { return host.ctx.step_count > WEB_SAMPLE_FRAMES / 2 }, "the sample runs")
            count += 3
        }
        script_buffer[count] = kit.Check(proc(ctx: ^kit.Context) -> bool {
            webNoteKinds()
            return !drawer_ready || web_kinds_drawn >= {.SPHERE, .CAPSULE, .TRIANGLE}
        }, "spheres, capsules and triangles were drawn on the GPU (their shaders ran in the browser)")
        script_buffer[count + 1] = kit.Check(proc(ctx: ^kit.Context) -> bool {
            return !drawer_ready || scene_drawer.occlusion == nil || !b3_odin.GPU_RENDER_DEFAULT.ao || scene_drawer.occlusion()
        }, "the ambient occlusion is made in the browser (its passes compiled)")
        script_buffer[count + 2] = kit.Check(proc(ctx: ^kit.Context) -> bool {
            return !drawer_ready || scene_drawer.occlusion == nil || b3_odin.gpu_overlays
        }, "the depth aware lines and points are drawn in the browser (their program compiled)")
        script_buffer[count + 3] = kit.Check(proc(ctx: ^kit.Context) -> bool {
            return !drawer_ready || scene_drawer.occlusion == nil || (b3_odin.gpu_text && b3_odin.GpuTextList().text_gpu)
        }, "the labels are drawn in the browser (the text program compiled, the atlas baked)")
        // Karl2D's half float scene target needs only EXT_color_buffer_float, which the test browsers have
        script_buffer[count + 4] = kit.Check(proc(ctx: ^kit.Context) -> bool {
            return !drawer_ready || scene_drawer.tone_mapped == nil || scene_drawer.tone_mapped()
        }, "the scene is tone mapped once from a float target in the browser")
        // WebGL 2 multisamples a half float renderbuffer with the same extension
        script_buffer[count + 5] = kit.Check(proc(ctx: ^kit.Context) -> bool {
            return !drawer_ready || scene_drawer.multisampled == nil || scene_drawer.multisampled()
        }, "the float target is multisampled in the browser")
        count += 6
        demo_samples.script = script_buffer[:count]
        demos = {demo_samples}
        return
    }
    for index in 1 ..< b3_odin.SampleCount() {
        sample: ^b3_odin.Sample = b3_odin.GetSample(index)
        script_buffer[count] = kit.Tap(.RIGHT_BRACKET)
        script_buffer[count + 1] = kit.Wait(SAMPLE_FRAMES)
        // the Tree samples print times they measure with the clock: their text is off for the picture (a capture in the frame of this check)
        script_buffer[count + 2] = kit.Check(proc(ctx: ^kit.Context) -> bool {
            host.show_text = b3_odin.GetSample(host.selected).category != "Tree"
            return host.ctx.step_count > SAMPLE_FRAMES / 2
        }, "the next sample runs")
        if sample.category != last_category {
            last_category = sample.category
            name: string = fmt.aprintf("box3d_physics_%s_%s", pictureName(sample.category), pictureName(sample.name))
            script_buffer[count + 3] = kit.Capture(name)
        } else {
            script_buffer[count + 3] = kit.Wait(1)
        }
        script_buffer[count + 4] = kit.Wait(1)
        count += STEPS_PER_SAMPLE
    }
    demo_samples.script = script_buffer[:count]
    demos = {demo_samples}
}

// "Single Circle Restitution" -> "single_circle_restitution": a file name
pictureName :: proc(text: string) -> string {
    builder: strings.Builder
    for character in text {
        switch {
        case character >= 'a' && character <= 'z', character >= '0' && character <= '9': strings.write_rune(&builder, character)
        case character >= 'A' && character <= 'Z': strings.write_rune(&builder, character + 32)
        case: if strings.builder_len(builder) > 0 && builder.buf[len(builder.buf) - 1] != '_' { strings.write_byte(&builder, '_') }
        }
    }
    return strings.to_string(builder)
}
