package box3d_odin_kit

// The draw list of box3d_odin (draw.odin: software projected, sorted far to near) drawn through the demo kit, so the same code shows the
// physics on raylib, on Karl2D and headless. Call `Draw` once per frame after `HostFrame`; the panels and text lines of the host are drawn
// by the Backend of the host, not here.

import b3 "../"
import kit "../../demo_kit"
import pk "../../rendering/projected/kit"

Draw :: proc(ctx: ^kit.Context) {
    pk.Draw(ctx, &b3.draw_list)
}
