package demo_karl2d

import "core:math"
import "../../karl2d"
import m3d "../../rendering/gltf"
import glue "../glue_karl2d"
import rcam "../../rendering/camera"
import kit_karl2d "../../demo_kit/glue_karl2d"
import kit "../../demo_kit"
import demo_common "../demo_common"

// The model on rendering's GPU renderer (gltf_models/glue_karl2d): uploaded at the first draw, posed every frame
drawer: glue.Drawer
ready: bool

draw_model :: proc(ctx: ^kit.Context, model: ^m3d.Model, view: demo_common.OrbitView) {
    if !ready {
        // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
        ensure(kit_karl2d.R3dStart())
        ready = true
    }
    if !glue.DrawerSet(&drawer, model) { return }
    glue.DrawerDraw(&drawer, rcam.Camera{target = view.target, yaw = view.yaw, pitch = view.pitch, distance = view.distance, fov = 45 * math.PI / 180})
    // the 2D that follows (the HUD and the menu of the kit) is in front of the 3D depth values
    karl2d.set_z(1)
}
