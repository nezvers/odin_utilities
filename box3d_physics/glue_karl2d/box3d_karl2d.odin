package box3d_karl2d

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by the 3D layer of the Karl2D fork: rendering's `SceneDrawer`
// (rendering/glue_karl2d/scene_drawer.odin) fed with box3d's scene, sky, shadow mode, AO choice, overlays, edges and labels. What loaded
// tells the draw list how to send its lines, outline and labels (`gpu_overlays`, `gpu_outline`, `gpu_text`).

import k2 "../../karl2d"
import b3o ".."
import rk "../../rendering/glue_karl2d"
import rp "../../rendering/projected"

// The face of the labels: the font every demo_kit demo draws its text with
@(private = "file")
TEXT_FONT :: #load("../../assets/fonts/FiraCode-Regular.ttf")
// The layout of a frame's labels (1 MB, static: the Renderer may live anywhere)
@(private = "file")
text_glyphs: [b3o.GPU_TEXT_CAPACITY]rp.TextGlyph

Renderer :: rk.SceneDrawer

// After the window opened and the layer started (`r3d_init`). False when a shader did not compile.
RendererInit :: proc(r: ^Renderer) -> bool {
    config: rk.SceneConfig = {
        shape_capacity = b3o.GPU_SHAPE_CAPACITY, triangle_capacity = b3o.GPU_TRIANGLE_CAPACITY,
        highlight_capacity = b3o.GPU_HIGHLIGHT_CAPACITY, highlight_triangle_capacity = b3o.GPU_HIGHLIGHT_TRIANGLE_CAPACITY,
        overlay_capacity = b3o.GPU_OVERLAY_CAPACITY, edge_capacity = b3o.GPU_EDGE_CAPACITY, font = TEXT_FONT, glyphs = text_glyphs[:],
    }
    ok: bool = rk.SceneDrawerInit(r, config)
    b3o.gpu_overlays = ok && r.overlays_ok
    b3o.gpu_outline = ok && r.outline_ok
    b3o.gpu_text = ok && r.text_ok
    return ok
}

RendererUnload :: proc(r: ^Renderer) {
    rk.SceneDrawerUnload(r)
    b3o.gpu_overlays = false
    b3o.gpu_outline = false
    b3o.gpu_text = false
}

RendererWait :: rk.SceneDrawerWait
RendererOcclusion :: rk.SceneOcclusion
RendererOcclusionHalf :: rk.SceneOcclusionHalf
RendererToneMapped :: rk.SceneToneMapped
RendererMultisampled :: rk.SceneMultisampled
RendererPrepassed :: rk.ScenePrepassed

// Draws the recorded scene into the renderer's render texture of `width` x `height` over `background` (row 0 on top)
RendererDraw :: proc(r: ^Renderer, frame: b3o.GpuFrame, width, height: int, background: k2.Color) -> ^k2.Texture {
    inputs: rk.SceneInputs = {
        scene = &b3o.gpu_scene.scene, frame = frame, sky = b3o.GpuSky(), shadow = b3o.gpu_shadow_mode, ao_auto = &b3o.gpu_ao_auto,
        overlays = b3o.GpuOverlays(), edges = b3o.GpuEdges(), labels = b3o.GpuTextList() if b3o.gpu_text else nil, outline = b3o.gpu_outline,
    }
    return rk.SceneDraw(r, inputs, width, height, background)
}
