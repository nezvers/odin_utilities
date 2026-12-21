package box3d_odin_kit

// The draw list of box3d_odin (draw.odin: software projected, sorted far to near) drawn through the demo kit, so the same code shows the
// physics on raylib, on Karl2D and headless. Call `Draw` once per frame after `HostFrame`; the panels and text lines of the host are drawn
// by the Backend of the host, not here.

import b3 "../"
import kit "../../demo_kit"

BATCH :: 3 * 4096

@(private)
batch: [BATCH]kit.Vertex

// Triangles far to near, then lines, points and labels over them
Draw :: proc(ctx: ^kit.Context) {
    list: ^b3.DrawList = &b3.draw_list
    batched: bool = kit.CanDrawTriangles(ctx)
    count: int
    for i in 0 ..< list.tri_count {
        tri: ^b3.DrawTri = &list.tris[list.order[i]]
        if batched {
            batch[count] = {tri.a, tri.color}
            batch[count + 1] = {tri.b, tri.color}
            batch[count + 2] = {tri.c, tri.color}
            count += 3
            if count == BATCH {
                kit.DrawTriangles(ctx, batch[:count])
                count = 0
            }
        } else {
            kit.DrawTriangle(ctx, tri.a, tri.b, tri.c, tri.color)
        }
    }
    if count > 0 { kit.DrawTriangles(ctx, batch[:count]) }

    for i in 0 ..< list.line_count {
        line: ^b3.DrawSegment = &list.lines[i]
        kit.DrawLine(ctx, line.a, line.b, line.thickness, line.color)
    }
    for i in 0 ..< list.dot_count {
        dot: ^b3.DrawDot = &list.dots[i]
        kit.DrawCircle(ctx, dot.position, dot.size * 0.5, dot.color)
    }
    for i in 0 ..< list.label_count {
        label: ^b3.DrawLabel = &list.labels[i]
        kit.DrawText(ctx, string(label.text[:label.length]), label.position, 14, label.color)
    }
}
