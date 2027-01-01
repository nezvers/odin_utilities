package ui

// Drawing: the commands of the last UiEnd go through the style procs, in order. Nothing here opens a render pass, a batch or a texture:
// call UiRender at the point of the frame where the ui belongs (after the game, before the cursor...) and what the style procs draw lands
// in whatever is open there, so the ui shares the batch of the frame.

// Calls the style for everything the last frame declared. A kind without a proc in the style is skipped.
UiRender :: proc(ctx: ^Context) {
    UiRenderRange(ctx, 0, ctx.command_count)
}

// A part of the commands by index (see UiCommands), for a frame that wants to draw something of its own in the middle of the ui
UiRenderRange :: proc(ctx: ^Context, from: int, to: int) {
    style: ^Style = ctx.style
    assert(style != nil, "UiRender before UiBegin")
    // clips nest (a scrolling list inside of a scrolling window): the style is told the area that is left, so it needs no stack of its own
    clips: [UI_MAX_DEPTH * 2]Rect
    clip_count: int = 0
    zoom_origin: Vec2
    zoom_factor: f32 = 1
    zoom_pushed: bool
    fades: [UI_MAX_DEPTH]f32            // the opacity around each container that fades
    grouped: [UI_MAX_DEPTH]f32          // and its own when it is one picture, else 0
    fade_count: int
    opacity: f32 = 1
    defer {
        // the end of one is missing when the commands were full
        #reverse for own in grouped[:min(fade_count, len(grouped))] { if own > 0 { style.group(ctx, {}, own, false) } }
        if opacity != 1 && style.fade != nil { style.fade(ctx, 1) }
        if style.render_end != nil { style.render_end(ctx) }
    }
    for i in from ..< min(to, ctx.command_count) {
        command: ^Command = &ctx.commands[i]
        switch command.kind {
        case .DRAW:
            if style.before_draw != nil { style.before_draw(ctx, &command.info) }
            if command.info.kind == .CUSTOM {
                if command.info.custom != nil {
                    command.info.custom(ctx, &command.info)
                }
            } else if style.procs[command.info.kind] != nil {
                style.procs[command.info.kind](ctx, &command.info)
            }
        case .CLIP_BEGIN:
            area: Rect = command.info.rect
            if clip_count > 0 { area = RectIntersect(clips[clip_count - 1], area) }
            if clip_count < len(clips) {
                clips[clip_count] = area
                clip_count += 1
            }
            if style.clip != nil { style.clip(ctx, area, true) }
        case .ZOOM_BEGIN:
            zoom_origin, zoom_factor = {command.info.rect.x, command.info.rect.y}, command.info.rect.z
            if style.zoom != nil { style.zoom(ctx, zoom_origin, zoom_factor, true) }
            // the clip that was in force is in screen space: inside of the zoom it is the same area in logical units
            zoom_pushed = false
            if clip_count > 0 && clip_count < len(clips) {
                outer: Rect = clips[clip_count - 1]
                inner: Rect = {zoom_origin.x + (outer.x - zoom_origin.x) / zoom_factor, zoom_origin.y + (outer.y - zoom_origin.y) / zoom_factor, outer.z / zoom_factor, outer.w / zoom_factor}
                clips[clip_count] = inner
                clip_count += 1
                zoom_pushed = true
                if style.clip != nil { style.clip(ctx, inner, true) }
            }
        case .ZOOM_END:
            if zoom_pushed && clip_count > 0 { clip_count -= 1 }
            if style.zoom != nil { style.zoom(ctx, zoom_origin, zoom_factor, false) }
            if zoom_pushed && style.clip != nil {
                if clip_count > 0 {
                    style.clip(ctx, clips[clip_count - 1], true)
                } else {
                    style.clip(ctx, {}, false)
                }
            }
            zoom_pushed = false
        case .FADE_BEGIN:
            if fade_count < len(fades) {
                fades[fade_count], grouped[fade_count] = opacity, 0
                // (one that is not seen needs no picture: its drawings are left out)
                if own: f32 = command.info.value; own > 0 && own < 1 && style.group != nil {
                    rect, several := groupBounds(ctx, i + 1, min(to, ctx.command_count))
                    if clip_count > 0 { rect = RectIntersect(rect, clips[clip_count - 1]) }
                    if several && style.group(ctx, rect, own, true) {
                        grouped[fade_count] = own
                        fade_count += 1
                        continue
                    }
                }
            }
            fade_count += 1
            opacity *= command.info.value
            if style.fade != nil { style.fade(ctx, opacity) }
        case .FADE_END:
            if fade_count == 0 { continue }
            fade_count -= 1
            if fade_count < len(fades) {
                if grouped[fade_count] > 0 {
                    style.group(ctx, {}, grouped[fade_count], false)
                    continue
                }
                opacity = fades[fade_count]
            }
            if style.fade != nil { style.fade(ctx, opacity) }
        case .CLIP_END:
            if clip_count > 0 { clip_count -= 1 }
            if style.clip != nil {
                if clip_count > 0 {
                    style.clip(ctx, clips[clip_count - 1], true)
                } else {
                    style.clip(ctx, {}, false)
                }
            }
        }
    }
}

// How far a style draws out of the rectangle of a command: the shadow and the ring of the focus
@(private)
GROUP_MARGIN :: 16

// A box that only places its children
@(private)
boxUnpainted :: proc(style: ^BoxStyle) -> bool {
    return style == nil || (style.paint == {} && style.border_colors == {} && style.shadow == 0 && style.states == {})
}

// What holds all drawings of a container that fades, from its first command on. `several`: one text alone fades by itself as well.
@(private)
groupBounds :: proc(ctx: ^Context, from: int, to: int) -> (rect: Rect, several: bool) {
    low, high: Vec2 = max(f32), min(f32)
    depth: int = 1
    count: int
    only_text: bool = true
    origin: Vec2
    factor: f32 = 1
    for i in from ..< to {
        command: ^Command = &ctx.commands[i]
        switch command.kind {
        case .FADE_BEGIN: depth += 1
        case .FADE_END: depth -= 1
        case .ZOOM_BEGIN: origin, factor = {command.info.rect.x, command.info.rect.y}, command.info.rect.z
        case .ZOOM_END: origin, factor = {}, 1
        case .CLIP_BEGIN, .CLIP_END:
        case .DRAW:
            if command.info.kind == .PART_BOX && boxUnpainted((^BoxStyle)(command.info.part.own)) && boxUnpainted((^BoxStyle)(command.info.part.base)) { continue }
            area: Rect = command.info.rect
            corner: Vec2 = origin + (Vec2{area.x, area.y} - origin) * factor
            low = {min(low.x, corner.x), min(low.y, corner.y)}
            high = {max(high.x, corner.x + area.z * factor), max(high.y, corner.y + area.w * factor)}
            count += 1
            if command.info.kind != .LABEL && command.info.kind != .PART_TEXT { only_text = false }
        }
        if depth == 0 { break }
    }
    if count == 0 { return {}, false }
    return {low.x - GROUP_MARGIN, low.y - GROUP_MARGIN, high.x - low.x + 2 * GROUP_MARGIN, high.y - low.y + 2 * GROUP_MARGIN}, count > 1 || !only_text
}
