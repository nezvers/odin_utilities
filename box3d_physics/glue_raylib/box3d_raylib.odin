package box3d_raylib

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by raylib: rendering's `SceneDrawer` (rendering/glue_raylib/scene_drawer.odin) fed
// with box3d's scene, sky, shadow mode, AO choice, overlays, edges and labels. What loaded tells the draw list how to send its lines,
// outline and labels (`gpu_overlays`, `gpu_outline`, `gpu_text`).

import rl "vendor:raylib"
import b3o ".."
import rr "../../rendering/glue_raylib"
import rp "../../rendering/projected"

// The face of the labels: the font every demo_kit demo draws its text with
@(private = "file")
TEXT_FONT :: #load("../../assets/fonts/FiraCode-Regular.ttf")
// The layout of a frame's labels (1 MB, static: the Renderer may live anywhere)
@(private = "file")
text_glyphs: [b3o.GPU_TEXT_CAPACITY]rp.TextGlyph

Renderer :: rr.SceneDrawer

// After InitWindow. False when a shader did not compile.
RendererInit :: proc(r: ^Renderer) -> bool {
    ok: bool = rr.SceneDrawerInit(r, {instance_capacity = b3o.GPU_TRIANGLE_CAPACITY, overlay_capacity = b3o.GPU_OVERLAY_CAPACITY, font = TEXT_FONT, glyphs = text_glyphs[:]})
    b3o.gpu_overlays = ok && r.overlays_ok
    b3o.gpu_outline = ok && r.outline_ok
    b3o.gpu_text = ok && r.text_ok
    return ok
}

RendererUnload :: proc(r: ^Renderer) {
    rr.SceneDrawerUnload(r)
    b3o.gpu_overlays = false
    b3o.gpu_outline = false
    b3o.gpu_text = false
}

RendererWait :: rr.SceneDrawerWait
RendererOcclusion :: rr.SceneOcclusion
RendererOcclusionHalf :: rr.SceneOcclusionHalf
RendererToneMapped :: rr.SceneToneMapped
RendererMultisampled :: rr.SceneMultisampled
RendererPrepassed :: rr.ScenePrepassed

// Draws the recorded scene into the renderer's render texture of `width` x `height` over `background`; upside down as OpenGL render
// textures are
RendererDraw :: proc(r: ^Renderer, frame: b3o.GpuFrame, width, height: int, background: rl.Color) -> ^rl.Texture2D {
    inputs: rr.SceneInputs = {
        scene = &b3o.gpu_scene.scene, frame = frame, sky = b3o.GpuSky(), shadow = b3o.gpu_shadow_mode, ao_auto = &b3o.gpu_ao_auto,
        overlays = b3o.GpuOverlays(), edges = b3o.GpuEdges(), labels = b3o.GpuTextList() if b3o.gpu_text else nil, outline = b3o.gpu_outline,
    }
    return rr.SceneDraw(r, inputs, width, height, background)
}
