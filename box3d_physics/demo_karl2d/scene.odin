package demo_karl2d

import b3_odin ".."
import bk "../glue_karl2d"
import rk "../../rendering/glue_karl2d"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// The GPU drawer on Karl2D: the glue's renderer in the fork's 3D layer, its render texture handed to the kit
renderer: bk.Renderer

sceneInstall :: proc() {
    demo_common.scene_drawer = {name = "Karl2D 3D layer", init = sceneInit, unload = sceneUnload, render = sceneRender, occlusion = sceneOcclusion, occlusion_half = sceneOcclusionHalf, tone_mapped = sceneToneMapped, wait = sceneWait}
    // in a browser the glue tone maps per fragment (no float blending in WebGL 2 without an extension)
    when !rk.TONE_MAP_AVAILABLE { demo_common.scene_drawer.tone_mapped = nil }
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

sceneWait :: proc() {
    bk.RendererWait(&renderer)
}

sceneUnload :: proc() {
    bk.RendererUnload(&renderer)
}

sceneRender :: proc(frame: b3_odin.GpuFrame, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    return bk.RendererDraw(&renderer, frame, width, height, {background.r, background.g, background.b, background.a}), false
}
