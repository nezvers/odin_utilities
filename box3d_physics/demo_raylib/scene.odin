package demo_raylib

import b3_odin ".."
import br "../glue_raylib"
import demo_common "../demo_common"

// The GPU drawer on raylib: the glue's renderer, its render texture handed to the kit
renderer: br.Renderer

sceneInstall :: proc() {
    demo_common.scene_drawer = {name = "raylib", init = sceneInit, unload = sceneUnload, render = sceneRender, occlusion = sceneOcclusion, occlusion_half = sceneOcclusionHalf, tone_mapped = sceneToneMapped, multisampled = sceneMultisampled, prepassed = scenePrepassed, wait = sceneWait}
    // the web build of the glue has no float target (its stub fails the load) and tone maps per fragment
    when ODIN_OS == .JS { demo_common.scene_drawer.tone_mapped = nil; demo_common.scene_drawer.multisampled = nil; demo_common.scene_drawer.prepassed = nil }
}

sceneInit :: proc() -> bool {
    return br.RendererInit(&renderer)
}

sceneOcclusion :: proc() -> bool {
    return br.RendererOcclusion(&renderer)
}

sceneOcclusionHalf :: proc() -> bool {
    return br.RendererOcclusionHalf(&renderer)
}

sceneToneMapped :: proc() -> bool {
    return br.RendererToneMapped(&renderer)
}

sceneMultisampled :: proc() -> bool {
    return br.RendererMultisampled(&renderer)
}

scenePrepassed :: proc() -> bool {
    return br.RendererPrepassed(&renderer)
}

sceneWait :: proc() {
    br.RendererWait(&renderer)
}

sceneUnload :: proc() {
    br.RendererUnload(&renderer)
}

sceneRender :: proc(frame: b3_odin.GpuFrame, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    return br.RendererDraw(&renderer, frame, width, height, {background.r, background.g, background.b, background.a}), true
}
