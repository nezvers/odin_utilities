package demo_karl2d

import b3_odin ".."
import bk "../glue_karl2d"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// The GPU drawer on Karl2D: the glue's renderer in the fork's 3D layer, its render texture handed to the kit
renderer: bk.Renderer

sceneInstall :: proc() {
    demo_common.scene_drawer = {name = "Karl2D 3D layer", init = sceneInit, unload = sceneUnload, render = sceneRender, occlusion = sceneOcclusion, occlusion_half = sceneOcclusionHalf, tone_mapped = sceneToneMapped, multisampled = sceneMultisampled, prepassed = scenePrepassed, wait = sceneWait}
}

sceneInit :: proc() -> bool {
    return kit_karl2d.R3dStart() && bk.RendererInit(&renderer)
}

sceneOcclusion :: proc() -> bool {
    return bk.RendererOcclusion(&renderer)
}

sceneOcclusionHalf :: proc() -> bool {
    return bk.RendererOcclusionHalf(&renderer)
}

sceneToneMapped :: proc() -> bool {
    return bk.RendererToneMapped(&renderer)
}

sceneMultisampled :: proc() -> bool {
    return bk.RendererMultisampled(&renderer)
}

scenePrepassed :: proc() -> bool {
    return bk.RendererPrepassed(&renderer)
}

sceneWait :: proc() {
    bk.RendererWait(&renderer)
}

sceneUnload :: proc() {
    bk.RendererUnload(&renderer)
}

sceneRender :: proc(frame: b3_odin.GpuFrame, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    return bk.RendererDraw(&renderer, frame, width, height, {background.r, background.g, background.b, background.a}), false
}
