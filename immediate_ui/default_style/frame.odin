package ui_default

// Boxes whose sides and corners are not all the same, and what is drawn with an opacity.

import ui ".."
import icons "../../icon_font"

// ------------------------------------------------------------------------------------------------------------------------
// Frames

@(private)
cornersOf :: proc(radii: [4]f32) -> [4]ui.Vec2 {
    return {{radii[0], radii[0]}, {radii[1], radii[1]}, {radii[2], radii[2]}, {radii[3], radii[3]}}
}

@(private)
cornersBiggest :: proc(radii: [4]ui.Vec2) -> (biggest: f32) {
    for corner in radii { biggest = max(biggest, corner.x, corner.y) }
    return
}

// A filled rectangle with corners that are parts of ellipses
FillCorners :: proc(painter: ^Painter, rect: ui.Rect, radii: [4]ui.Vec2, color: ui.Color) {
    if color.a == 0 || rect.z <= 0 || rect.w <= 0 { return }
    biggest: f32 = cornersBiggest(radii)
    if biggest <= 0.5 || (painter.fill_polygon == nil && !SmoothReady(painter)) {
        painter.fill_rect(painter, rect, color)
        return
    }
    if SmoothReady(painter) {
        ui.AaCorners(smoothBegin(painter), rect, radii, ui.RoundedSegments(biggest / SmoothPixel(painter)), SmoothPixel(painter))
        smoothEnd(painter, color)
        return
    }
    buffer: ui.RoundedBuffer
    painter.fill_polygon(painter, ui.CornerPoints(rect, radii, ui.RoundedSegments(biggest), buffer[:]), color)
}

// What is between two rectangles, the inner one inside of the outer one: nothing is drawn twice, so the color may be one that lets through
FillFrame :: proc(painter: ^Painter, outer: ui.Rect, outer_radii: [4]f32, inner: ui.Rect, inner_radii: [4]ui.Vec2, color: ui.Color) {
    if color.a == 0 || outer.z <= 0 || outer.w <= 0 { return }
    radii: [4]ui.Vec2 = cornersOf(outer_radii)
    if inner.z <= 0 || inner.w <= 0 {
        FillCorners(painter, outer, radii, color)
        return
    }
    biggest: f32 = max(cornersBiggest(radii), cornersBiggest(inner_radii))
    if biggest <= 0.5 || (painter.fill_polygon == nil && !SmoothReady(painter)) {
        right, bottom: f32 = inner.x + inner.z, inner.y + inner.w
        bars: [4]ui.Rect = {
            {outer.x, outer.y, outer.z, inner.y - outer.y},
            {outer.x, bottom, outer.z, outer.y + outer.w - bottom},
            {outer.x, inner.y, inner.x - outer.x, inner.w},
            {right, inner.y, outer.x + outer.z - right, inner.w},
        }
        for bar in bars { if bar.z > 0 && bar.w > 0 { painter.fill_rect(painter, bar, color) } }
        return
    }
    if SmoothReady(painter) {
        ui.AaFrame(smoothBegin(painter), outer, radii, inner, inner_radii, ui.RoundedSegments(biggest / SmoothPixel(painter)), SmoothPixel(painter))
        smoothEnd(painter, color)
        return
    }
    outer_buffer, inner_buffer: ui.RoundedBuffer
    segments: int = ui.RoundedSegments(biggest)
    outside: []ui.Vec2 = ui.CornerPoints(outer, radii, segments, outer_buffer[:])
    inside: []ui.Vec2 = ui.CornerPoints(inner, inner_radii, segments, inner_buffer[:])
    for i in 0 ..< len(outside) {
        next: int = (i + 1) % len(outside)
        // a side without a border, or the steps around a sharp corner
        a, b: ui.Vec2 = inside[next] - outside[i], inside[i] - outside[next]
        if abs(a.x * b.y - a.y * b.x) < 0.001 { continue }
        quad: [4]ui.Vec2 = {outside[i], outside[next], inside[next], inside[i]}
        painter.fill_polygon(painter, quad[:], color)
    }
}

// FillFrame with a color for each side
FillFrameSides :: proc(painter: ^Painter, outer: ui.Rect, outer_radii: [4]f32, inner: ui.Rect, inner_radii: [4]ui.Vec2, colors: [ui.PartEdge]ui.Color) {
    if outer.z <= 0 || outer.w <= 0 { return }
    right, bottom: f32 = inner.x + inner.z, inner.y + inner.w
    widths: [ui.PartEdge]f32 = {.LEFT = inner.x - outer.x, .RIGHT = outer.x + outer.z - right, .TOP = inner.y - outer.y, .BOTTOM = outer.y + outer.w - bottom}
    radii: [4]ui.Vec2 = cornersOf(outer_radii)
    biggest: f32 = max(cornersBiggest(radii), cornersBiggest(inner_radii))
    // two sides of different colors meet: on a slanted line
    meets :: proc(widths: [ui.PartEdge]f32, colors: [ui.PartEdge]ui.Color, a: ui.PartEdge, b: ui.PartEdge) -> bool { return widths[a] > 0 && widths[b] > 0 && colors[a] != colors[b] }
    left_top, top_right, right_bottom, bottom_left: bool = meets(widths, colors, .LEFT, .TOP), meets(widths, colors, .TOP, .RIGHT), meets(widths, colors, .RIGHT, .BOTTOM), meets(widths, colors, .BOTTOM, .LEFT)
    smooth: bool = SmoothReady(painter)
    if (biggest <= 0.5 && !left_top && !top_right && !right_bottom && !bottom_left) || (painter.fill_polygon == nil && !smooth) {
        bars: [ui.PartEdge]ui.Rect = {
            .TOP = {outer.x, outer.y, outer.z, widths[.TOP]},
            .BOTTOM = {outer.x, bottom, outer.z, widths[.BOTTOM]},
            .LEFT = {outer.x, inner.y, widths[.LEFT], inner.w},
            .RIGHT = {right, inner.y, widths[.RIGHT], inner.w},
        }
        for bar, side in bars { if bar.z > 0 && bar.w > 0 && colors[side].a > 0 { painter.fill_rect(painter, bar, colors[side]) } }
        return
    }
    steps: [ui.FRAME_SIDE_STEPS]ui.FrameStep
    for side in ([4]ui.PartEdge{.LEFT, .TOP, .RIGHT, .BOTTOM}) {
        if widths[side] <= 0 || colors[side].a == 0 { continue }
        if smooth {
            pixel: f32 = SmoothPixel(painter)
            edge: []ui.FrameStep = ui.FrameSide(outer, radii, inner, inner_radii, side, ui.RoundedSegments(biggest / pixel), steps[:])
            // a side goes over the ones that were drawn before it
            over_start: bool = (side == .TOP && left_top) || (side == .RIGHT && top_right) || (side == .BOTTOM && right_bottom)
            ui.AaFrameSide(smoothBegin(painter), edge, over_start, side == .BOTTOM && bottom_left, pixel)
            smoothEnd(painter, colors[side])
            continue
        }
        edge: []ui.FrameStep = ui.FrameSide(outer, radii, inner, inner_radii, side, ui.RoundedSegments(biggest), steps[:])
        for i in 0 ..< len(edge) - 1 {
            a, b: ^ui.FrameStep = &edge[i], &edge[i + 1]
            across, back: ui.Vec2 = b.inside - a.outside, a.inside - b.outside
            if abs(across.x * back.y - across.y * back.x) < 0.001 { continue }
            quad: [4]ui.Vec2 = {a.outside, b.outside, b.inside, a.inside}
            painter.fill_polygon(painter, quad[:], colors[side])
        }
    }
}

// A box with a radius for each corner (they fit: ui.CornersFit) and a border with a width for each side. `colors`: one for each side, in place of `border`
BorderFrame :: proc(painter: ^Painter, rect: ui.Rect, radii: [4]f32, widths: ui.Padding, fill: ui.Color, border: ui.Color, colors: ^[ui.PartEdge]ui.Color = nil) {
    // a border is never thinner than a pixel of the screen, as in a browser: in a view that is zoomed out it would fall between two of them
    pixel: f32 = SmoothPixel(painter)
    sides: ui.Padding
    for width, i in ([4]f32{widths.left, widths.right, widths.top, widths.bottom}) {
        if width > 0 { (cast(^[4]f32)&sides)[i] = max(width, pixel) }
    }
    if (border.a == 0 && colors == nil) || sides == {} {
        FillCorners(painter, rect, cornersOf(radii), fill)
        return
    }
    inner, corners := ui.CornersInside(rect, radii, sides)
    // the fill goes on under the border, as in CSS. What fades is one picture there: the fill must not be seen through the border
    if painter.fade == 0 { FillCorners(painter, rect, cornersOf(radii), fill) } else { FillCorners(painter, inner, corners, fill) }
    if colors != nil { FillFrameSides(painter, rect, radii, inner, corners, colors^) } else { FillFrame(painter, rect, radii, inner, corners, border) }
}

// Shadow with a radius for each corner, and only around the box: one that lets through does not show it
ShadowAround :: proc(painter: ^Painter, rect: ui.Rect, radii: [4]f32, strength: f32 = 1) {
    shadow: ui.Color = painter.theme.shadow
    if shadow.a == 0 || strength <= 0 { return }
    fitting: [4]f32 = ui.CornersFit(rect, radii)
    for layer := SHADOW_LAYERS; layer >= 1; layer -= 1 {
        box, grow, color := shadowLayer(rect, shadow, strength, layer)
        FillFrame(painter, box, fitting + grow, rect, cornersOf(fitting), color)
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// Opacity

// The draw procs of the glue while the ones below stand in for them
SolidProcs :: struct {
    fill_rect: proc(painter: ^Painter, rect: ui.Rect, color: ui.Color),
    fill_polygon: proc(painter: ^Painter, points: []ui.Vec2, color: ui.Color),
    fill_rounded: proc(painter: ^Painter, rect: ui.Rect, radius: f32, color: ui.Color),
    fill_mesh: proc(painter: ^Painter, triangles: []ui.AaVertex, color: ui.Color),
    draw_text: proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color),
    draw_icon: proc(painter: ^Painter, icon: icons.Icon, rect: ui.Rect, color: ui.Color),
    draw_texture: proc(painter: ^Painter, texture: u32, source: ui.Rect, destination: ui.Rect, tint: ui.Color),
}

// A color as it is drawn now. The procs of the painter do this themselves: it is for a CUSTOM element that draws without them.
PaintFaded :: proc(painter: ^Painter, color: ui.Color) -> ui.Color {
    return {color.r, color.g, color.b, u8(f32(color.a) * (1 - painter.fade) + 0.5)}
}

// Style.group: the glue blends the container as one picture, when it can
Group :: proc(ctx: ^ui.Context, rect: ui.Rect, opacity: f32, begin: bool) -> bool {
    painter: ^Painter = painterOf(ctx)
    if painter == nil || painter.group_begin == nil { return false }
    // what was collected is under the group, or a part of it
    PainterFlush(painter)
    if begin { return painter.group_begin(painter, rect) }
    painter.group_end(painter, opacity)
    return true
}

// Style.fade: the draw procs of the painter are changed for ones that make the color fainter, so no style and no glue has to know, and without a container that fades nothing is slower
Fade :: proc(ctx: ^ui.Context, opacity: f32) {
    painter: ^Painter = painterOf(ctx)
    if painter == nil { return }
    if opacity >= 1 {
        if painter.fade == 0 { return }
        painter.fade = 0
        solid: ^SolidProcs = &painter.solid
        painter.fill_rect, painter.fill_polygon, painter.fill_rounded, painter.fill_mesh = solid.fill_rect, solid.fill_polygon, solid.fill_rounded, solid.fill_mesh
        painter.draw_text, painter.draw_icon, painter.draw_texture = solid.draw_text, solid.draw_icon, solid.draw_texture
        return
    }
    if painter.fade == 0 {
        painter.solid = {painter.fill_rect, painter.fill_polygon, painter.fill_rounded, painter.fill_mesh, painter.draw_text, painter.draw_icon, painter.draw_texture}
        // a proc the glue does not have stays nil: the styles ask for it
        painter.fill_rect = proc(painter: ^Painter, rect: ui.Rect, color: ui.Color) {
            if faded: ui.Color = PaintFaded(painter, color); faded.a > 0 { painter.solid.fill_rect(painter, rect, faded) }
        }
        if painter.fill_polygon != nil {
            painter.fill_polygon = proc(painter: ^Painter, points: []ui.Vec2, color: ui.Color) {
                if faded: ui.Color = PaintFaded(painter, color); faded.a > 0 { painter.solid.fill_polygon(painter, points, faded) }
            }
        }
        if painter.fill_rounded != nil {
            painter.fill_rounded = proc(painter: ^Painter, rect: ui.Rect, radius: f32, color: ui.Color) {
                if faded: ui.Color = PaintFaded(painter, color); faded.a > 0 { painter.solid.fill_rounded(painter, rect, radius, faded) }
            }
        }
        if painter.fill_mesh != nil {
            painter.fill_mesh = proc(painter: ^Painter, triangles: []ui.AaVertex, color: ui.Color) {
                if faded: ui.Color = PaintFaded(painter, color); faded.a > 0 { painter.solid.fill_mesh(painter, triangles, faded) }
            }
        }
        painter.draw_text = proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
            if faded: ui.Color = PaintFaded(painter, color); faded.a > 0 { painter.solid.draw_text(painter, text, position, size, faded) }
        }
        if painter.draw_icon != nil {
            painter.draw_icon = proc(painter: ^Painter, icon: icons.Icon, rect: ui.Rect, color: ui.Color) {
                if faded: ui.Color = PaintFaded(painter, color); faded.a > 0 { painter.solid.draw_icon(painter, icon, rect, faded) }
            }
        }
        if painter.draw_texture != nil {
            painter.draw_texture = proc(painter: ^Painter, texture: u32, source: ui.Rect, destination: ui.Rect, tint: ui.Color) {
                if faded: ui.Color = PaintFaded(painter, tint); faded.a > 0 { painter.solid.draw_texture(painter, texture, source, destination, faded) }
            }
        }
    }
    painter.fade = 1 - max(opacity, 0)
}
