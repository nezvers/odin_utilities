package demo_raylib

import "core:math"
import m3d "../../rendering/gltf"
import glue "../glue_raylib"
import rcam "../../rendering/camera"
import kit "../../demo_kit"
import demo_common "../demo_common"

// The model on rendering's GPU renderer (gltf_models/glue_raylib): uploaded at the first draw, posed every frame
drawer: glue.Drawer

draw_model :: proc(ctx: ^kit.Context, model: ^m3d.Model, view: demo_common.OrbitView) {
    if !glue.DrawerSet(&drawer, model) { return }
    glue.DrawerDraw(&drawer, rcam.Camera{target = view.target, yaw = view.yaw, pitch = view.pitch, distance = view.distance, fov = 45 * math.PI / 180})
}
