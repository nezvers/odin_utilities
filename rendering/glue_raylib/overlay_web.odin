#+build js
package render_raylib

// No overlays on the web (WebGL 1 has no depth prepass to test them against, as no ambient occlusion): the load fails, so the caller keeps its
// lines and points on the screen list.

import rl "vendor:raylib"
import rp "../projected"

Overlays :: struct {}

OverlaysLoad :: proc(o: ^Overlays, capacity: int) -> bool { return false }
OverlaysUnload :: proc(o: ^Overlays) {}
OverlaysDraw :: proc(o: ^Overlays, items: []rp.Overlay, view_proj, view: rl.Matrix, fov_y_degrees: f32, width, height: int, depth: u32) {}
