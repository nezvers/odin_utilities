package render_projected_kit

// The draw list of `rendering/projected` drawn through the demo kit, so the same code shows it on raylib, on Karl2D and headless. Call `Draw` once per
// frame after `Sort`.

import rp ".."
import kit "../../../demo_kit"

BATCH :: 3 * 4096

@(private)
batch: [BATCH]kit.Vertex

// Triangles far to near, then lines, points and labels over them
Draw :: proc(ctx: ^kit.Context, list: ^rp.List, font_size: f32 = 14) {
    batched: bool = kit.CanDrawTriangles(ctx)
    count: int
    for i in 0 ..< list.tri_count {
        tri: ^rp.Tri = &list.tris[list.order[i]]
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
        line: ^rp.Segment = &list.lines[i]
        kit.DrawLine(ctx, line.a, line.b, line.thickness, line.color)
    }
    for i in 0 ..< list.dot_count {
        dot: ^rp.Dot = &list.dots[i]
        kit.DrawCircle(ctx, dot.position, dot.size * 0.5, dot.color)
    }
    for i in 0 ..< (0 if list.text_gpu else list.label_count) {
        label: ^rp.Label = &list.labels[i]
        kit.DrawText(ctx, string(label.text[:label.length]), label.position, font_size, label.color)
    }
}
