package ui_default

import "core:math"
import "core:unicode/utf8"
import ui ".."
import ui_timeline "../widgets/timeline"

TimelineStyleInstall :: proc(style: ^ui.Style) {
    style.procs[.TIMELINE] = DrawTimeline
    ui_timeline.TimelineStyleOf(style).draw_lane = DrawLane
    ui_timeline.TimelineStyleOf(style).draw_clip = DrawClip
    ui_timeline.TimelineStyleOf(style).draw_ruler = DrawRuler
    ui_timeline.TimelineStyleOf(style).draw_playhead = DrawPlayhead
    ui_timeline.TimelineStyleOf(style).draw_box = DrawTimelineBox
    ui_timeline.TimelineStyleOf(style).draw_marker = DrawMarker
    ui_timeline.TimelineStyleOf(style).draw_curve = DrawCurve
}

DrawTimeline :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    painter.fill_rect(painter, info.rect, painter.theme.track)
    ui_timeline.TimelineDraw(ctx, info)
}

DrawLane :: proc(ctx: ^ui.Context, lane: ^ui_timeline.LaneDraw) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    shade: ui.Color = ui.ColorLerp(theme.track, theme.control, 0.35 if lane.index % 2 == 0 else 0.12)
    if .HOVERED in lane.flags { shade = ui.ColorLerp(shade, theme.control_hover, 0.4) }
    if .DISABLED in lane.flags { shade = ui.ColorLerp(shade, theme.track, 0.6) }
    painter.fill_rect(painter, lane.rect, shade)
    painter.fill_rect(painter, {lane.rect.x, lane.rect.y + lane.rect.w - 1, lane.rect.z, 1}, theme.border)
    if lane.automation {
        // the middle of the range
        painter.fill_rect(painter, {lane.rect.x, lane.rect.y + lane.rect.w * 0.5, lane.rect.z, 1}, {theme.border.r, theme.border.g, theme.border.b, 90})
    }
    painter.draw_text(painter, lane.name, {lane.rect.x + 6, lane.rect.y + lane.rect.w - ctx.style.metrics.font_size - 4}, ctx.style.metrics.font_size * 0.85, ui.Color{theme.text_dim.r, theme.text_dim.g, theme.text_dim.b, 150})
}

DrawClip :: proc(ctx: ^ui.Context, clip: ^ui_timeline.ClipDraw) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    base: ui.Color = clip.color if clip.color.a > 0 else GraphTypeColor(u32(clip.track_index))
    if clip.locked {
        // most of the colour goes, a hint stays so the track is still told
        grey: u8 = u8((u32(base.r) * 77 + u32(base.g) * 150 + u32(base.b) * 29) >> 8)
        base = ui.ColorLerp(base, ui.Color{grey, grey, grey, base.a}, 0.85)
    }
    body: ui.Color = ui.ColorLerp(theme.track, base, 0.55)
    if .HOVERED in clip.flags || .PRESSED in clip.flags { body = ui.ColorLerp(body, ui.Color{255, 255, 255, 255}, 0.12) }
    if .DISABLED in clip.flags || clip.muted { body = ui.ColorLerp(body, theme.track, 0.6) }
    border: ui.Color = theme.accent if .SELECTED in clip.flags else ui.ColorLerp(body, ui.Color{0, 0, 0, 255}, 0.4)
    FillRoundedBorder(painter, clip.rect, 0.12, body, border, 2 if .SELECTED in clip.flags else 1, 5)
    size: f32 = ctx.style.metrics.font_size * 0.9
    text_x: f32 = max(clip.rect.x, clip.visible.x) + 6
    if clip.locked && clip.rect.x + clip.rect.z - text_x >= size + 2 {
        clipLock(painter, {text_x - 2, clip.rect.y + 3, size, size}, theme.text)
        text_x += size + 2
    }
    room: f32 = min(clip.rect.x + clip.rect.z, clip.visible.x + clip.visible.z) - text_x - 4
    if clip.header { room = min(room, clip.header_mute.x - text_x - 4) }
    shown: string = clip.name
    for len(shown) > 0 && painter.measure_text(painter, shown, size).x > room {
        _, width := utf8.decode_last_rune_in_string(shown)
        shown = shown[:len(shown) - width]
    }
    if len(shown) > 0 {
        painter.draw_text(painter, shown, {text_x, clip.rect.y + 3}, size, theme.text)
    }
    clipBody(ctx, painter, clip, base)
    if clip.fadeable { clipFades(painter, clip) }
    if clip.header { clipHeader(ctx, painter, clip, size) }
    if !clip.locked && (.HOVERED in clip.flags || .PRESSED in clip.flags) {
        grip: ui.Color = {255, 255, 255, 90}
        if clip.rect.z > 24 {
            painter.fill_rect(painter, {clip.rect.x + 2, clip.rect.y + clip.rect.w * 0.3, 2, clip.rect.w * 0.4}, grip)
            painter.fill_rect(painter, {clip.rect.x + clip.rect.z - 4, clip.rect.y + clip.rect.w * 0.3, 2, clip.rect.w * 0.4}, grip)
        }
    }
}

DrawRuler :: proc(ctx: ^ui.Context, ruler: ^ui_timeline.RulerDraw) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    painter.fill_rect(painter, ruler.rect, ui.ColorLerp(theme.panel, theme.control, 0.5))
    painter.fill_rect(painter, {ruler.rect.x, ruler.rect.y + ruler.rect.w - 1, ruler.rect.z, 1}, theme.border)
    if ruler.loop_enabled {
        left: f32 = max(ruler.loop_x, ruler.rect.x)
        right: f32 = min(ruler.loop_end_x, ruler.rect.x + ruler.rect.z)
        if right > left {
            accent: ui.Color = theme.accent
            painter.fill_rect(painter, {left, ruler.rect.y, right - left, ruler.rect.w - 1}, {accent.r, accent.g, accent.b, 90})
            if ruler.loop_x >= ruler.rect.x { painter.fill_rect(painter, {ruler.loop_x, ruler.rect.y, 2, ruler.rect.w - 1}, accent) }
            if ruler.loop_end_x <= ruler.rect.x + ruler.rect.z { painter.fill_rect(painter, {ruler.loop_end_x - 2, ruler.rect.y, 2, ruler.rect.w - 1}, accent) }
        }
    }
    for span in ruler.spans {
        left: f32 = max(ruler.rect.x + f32((span.start - ruler.origin) * f64(ruler.zoom)), ruler.rect.x)
        right: f32 = min(ruler.rect.x + f32((span.end - ruler.origin) * f64(ruler.zoom)), ruler.rect.x + ruler.rect.z)
        if right > left { painter.fill_rect(painter, {left, ruler.rect.y + ruler.rect.w * 0.55, right - left, ruler.rect.w * 0.45 - 1}, span.color) }
    }
    size: f32 = ctx.style.metrics.font_size * 0.8
    if ruler.beat_seconds > 0 {
        barsRuler(ctx, painter, ruler, size)
        return
    }
    first: f64 = math.ceil(ruler.origin / ruler.step) * ruler.step
    last: f64 = ruler.origin + f64(ruler.rect.z / ruler.zoom)
    for time := first; time <= last; time += ruler.step {
        x: f32 = ruler.rect.x + f32((time - ruler.origin) * f64(ruler.zoom))
        painter.fill_rect(painter, {x, ruler.rect.y + ruler.rect.w * 0.45, 1, ruler.rect.w * 0.55}, theme.text_dim)
        painter.draw_text(painter, ui.UiFormat(ctx, "%g", time), {x + 3, ruler.rect.y + 2}, size, theme.text_dim)
        for part in 1 ..< 5 {
            minor: f32 = x + f32(f64(part) * ruler.step / 5 * f64(ruler.zoom))
            if minor < ruler.rect.x + ruler.rect.z { painter.fill_rect(painter, {minor, ruler.rect.y + ruler.rect.w * 0.75, 1, ruler.rect.w * 0.25}, theme.border) }
        }
    }
}

DrawPlayhead :: proc(ctx: ^ui.Context, head: ^ui_timeline.PlayheadDraw) {
    painter: ^Painter = painterOf(ctx)
    color: ui.Color = {240, 90, 80, 255}
    painter.fill_rect(painter, {head.x - 0.5, head.rect.y + head.ruler_height * 0.5, 2, head.rect.w - head.ruler_height * 0.5}, color)
    if painter.fill_polygon != nil {
        points: [3]ui.Vec2 = {{head.x - 6, head.rect.y + head.ruler_height * 0.35}, {head.x + 6, head.rect.y + head.ruler_height * 0.35}, {head.x, head.rect.y + head.ruler_height - 1}}
        painter.fill_polygon(painter, points[:], color)
    }
}

DrawTimelineBox :: proc(ctx: ^ui.Context, box: ^ui_timeline.BoxDraw) {
    painter: ^Painter = painterOf(ctx)
    accent: ui.Color = painter.theme.accent
    rect: ui.Rect = box.rect
    painter.fill_rect(painter, rect, {accent.r, accent.g, accent.b, 45})
    painter.fill_rect(painter, {rect.x, rect.y, rect.z, 1}, accent)
    painter.fill_rect(painter, {rect.x, rect.y + rect.w - 1, rect.z, 1}, accent)
    painter.fill_rect(painter, {rect.x, rect.y, 1, rect.w}, accent)
    painter.fill_rect(painter, {rect.x + rect.z - 1, rect.y, 1, rect.w}, accent)
}

DrawMarker :: proc(ctx: ^ui.Context, marker: ^ui_timeline.MarkerDraw) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    color: ui.Color = marker.color if marker.color.a > 0 else ui.Color{250, 200, 80, 255}
    if .SELECTED in marker.flags { color = theme.accent }
    painter.fill_rect(painter, {marker.x, marker.ruler.y + marker.ruler.w, 1, marker.area.w - marker.ruler.w}, {color.r, color.g, color.b, 110})
    size: f32 = ctx.style.metrics.font_size * 0.8
    flag: ui.Rect = {marker.x, marker.ruler.y, min(painter.measure_text(painter, marker.name, size).x + 12, marker.width), marker.ruler.w * 0.5}
    body: ui.Color = ui.ColorLerp(theme.panel, color, 0.6 if .HOVERED in marker.flags || .PRESSED in marker.flags else 0.45)
    painter.fill_rect(painter, flag, body)
    painter.fill_rect(painter, {marker.x, marker.ruler.y, 2, marker.ruler.w}, color)
    painter.draw_text(painter, marker.name, {marker.x + 6, marker.ruler.y + 1}, size, theme.text)
}

DrawCurve :: proc(ctx: ^ui.Context, curve: ^ui_timeline.CurveDraw) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    color: ui.Color = curve.color if curve.color.a > 0 else GraphTypeColor(5)
    pieces: [64]ui.Vec2
    for i in 1 ..< len(curve.points) {
        a, b: ui_timeline.CurvePoint = curve.points[i - 1], curve.points[i]
        previous: ui.Vec2 = {a.x, a.y}
        for next in ui_timeline.CurveSegmentPoints(a.shape, a.curve, {a.x, a.y}, {b.x, b.y}, pieces[:], {a.tangent_out, b.tangent_in}) {
            Line(painter, previous, next, 2, color)
            previous = next
        }
        // the handles that shape the segment (a held one has none; a HERMITE one has two, joined to its points by a thin line)
        if ui_timeline.CurveHasHandle(a.shape) && b.x >= curve.rect.x && a.x <= curve.rect.x + curve.rect.z {
            positions, handles := ui_timeline.CurveHandles(a.shape, a.curve, {a.tangent_out, b.tangent_in}, {a.x, a.y}, {b.x, b.y})
            for h in 0 ..< handles {
                center: ui.Vec2 = positions[h]
                flags: ui.Flags = a.handle_flags_end if h == 1 else a.handle_flags
                active: bool = .HOVERED in flags || .PRESSED in flags
                if a.shape == .HERMITE { Line(painter, {a.x, a.y} if h == 0 else {b.x, b.y}, center, 1, ui.ColorLerp(color, theme.track, 0.5)) }
                size: f32 = 4 if active else 3
                outline: ui.Color = ui.ColorLerp(color, ui.Color{255, 255, 255, 255}, 0.6 if active else 0.2)
                painter.fill_rect(painter, {center.x - size, center.y - size, size * 2, size * 2}, outline)
                painter.fill_rect(painter, {center.x - size + 1.5, center.y - size + 1.5, size * 2 - 3, size * 2 - 3}, ui.ColorLerp(theme.track, color, 0.3 if active else 0))
            }
        }
    }
    // the control of the bend macro: two bars, the segments that rise and the ones that fall; shown while the lane is hovered or bent
    if curve.bend_rise != 0 || curve.bend_fall != 0 || curve.lane_hovered || curve.bend_pressed {
        box: ui.Rect = curve.bend_rect
        painter.fill_rect(painter, box, ui.ColorLerp(theme.track, ui.Color{255, 255, 255, 255}, 0.1))
        middle: f32 = box.y + box.w * 0.5
        for half in 0 ..< 2 {
            value: f32 = curve.bend_fall if half == 1 else curve.bend_rise
            active: bool = int(curve.bend_hover) == half + 1 || curve.bend_pressed && int(curve.bend_hover) == half + 1
            x: f32 = box.x + 3 + f32(half) * (box.z * 0.5)
            width: f32 = box.z * 0.5 - 6
            bar: ui.Color = ui.ColorLerp(color, ui.Color{255, 255, 255, 255}, 0.5 if active else 0)
            // up is a bend above 0: the segments go fast first
            height: f32 = value * (box.w * 0.5 - 2)
            painter.fill_rect(painter, {x, middle - max(height, 0), width, max(abs(height), 1)}, bar)
        }
        painter.fill_rect(painter, {box.x + 1, middle, box.z - 2, 1}, ui.ColorLerp(color, theme.track, 0.5))
    }
    for point in curve.points {
        if point.x < curve.rect.x - 4 || point.x > curve.rect.x + curve.rect.z + 4 { continue }
        size: f32 = 4
        fill: ui.Color = theme.accent if .SELECTED in point.flags else ui.ColorLerp(color, ui.Color{255, 255, 255, 255}, 0.5 if .HOVERED in point.flags else 0)
        painter.fill_rect(painter, {point.x - size, point.y - size, size * 2, size * 2}, ui.ColorLerp(fill, ui.Color{0, 0, 0, 255}, 0.55))
        painter.fill_rect(painter, {point.x - size + 1.5, point.y - size + 1.5, size * 2 - 3, size * 2 - 3}, fill)
    }
}

// The ruler in bars and beats: a tall line and the number at every bar (every 2, 4, 8 .. bars when they are close), a line and "bar.beat" at the beats when there is room, and sixteenths
// when there is more. All lines are at multiples of the beat, so they sit where the grid snap puts a clip.
@(private)
barsRuler :: proc(ctx: ^ui.Context, painter: ^Painter, ruler: ^ui_timeline.RulerDraw, size: f32) {
    theme: ^Theme = &painter.theme
    area: ui.Rect = ruler.rect
    if len(ruler.bar_segments) > 0 {
        segmentsRuler(ctx, painter, ruler, size)
        return
    }
    per_bar: int = max(ruler.beats_per_bar, 1)
    beat_pixels: f32 = f32(ruler.beat_seconds) * ruler.zoom
    bar_pixels: f32 = beat_pixels * f32(per_bar)
    label_every: int = 1
    for bar_pixels * f32(label_every) < 44 { label_every *= 2 }
    first: int = int(math.floor(ruler.origin / ruler.beat_seconds))
    last: int = int(math.ceil((ruler.origin + f64(area.z / ruler.zoom)) / ruler.beat_seconds))
    for beat in max(first, 0) ..= last {
        x: f32 = area.x + f32((f64(beat) * ruler.beat_seconds - ruler.origin) * f64(ruler.zoom))
        if x < area.x - 1 || x > area.x + area.z { continue }
        bar: int = beat / per_bar
        if beat % per_bar == 0 {
            painter.fill_rect(painter, {x, area.y + area.w * 0.3, 1, area.w * 0.7}, theme.text_dim)
            if bar % label_every == 0 { painter.draw_text(painter, ui.UiFormat(ctx, "%d", bar + 1), {x + 3, area.y + 2}, size, theme.text) }
        } else if beat_pixels >= 6 {
            painter.fill_rect(painter, {x, area.y + area.w * 0.55, 1, area.w * 0.45}, theme.text_dim)
            if beat_pixels >= 40 { painter.draw_text(painter, ui.UiFormat(ctx, "%d.%d", bar + 1, beat % per_bar + 1), {x + 3, area.y + 2}, size, theme.text_dim) }
        }
        if beat_pixels >= 64 {
            for part in 1 ..< 4 {
                minor: f32 = x + beat_pixels * f32(part) / 4
                if minor < area.x + area.z { painter.fill_rect(painter, {minor, area.y + area.w * 0.78, 1, area.w * 0.22}, theme.border) }
            }
        }
    }
}

// The same ruler for a song with several time signatures: every segment counts its own bars and beats; a new signature is named at its bar line ("6/8" style: beats per bar)
@(private)
segmentsRuler :: proc(ctx: ^ui.Context, painter: ^Painter, ruler: ^ui_timeline.RulerDraw, size: f32) {
    theme: ^Theme = &painter.theme
    area: ui.Rect = ruler.rect
    left, right: f64 = ruler.origin, ruler.origin + f64(area.z / ruler.zoom)
    for segment, index in ruler.bar_segments {
        end: f64 = ruler.bar_segments[index + 1].start if index + 1 < len(ruler.bar_segments) else max(right, segment.start) + 1
        if end < left || segment.start > right || segment.beat_length <= 0 { continue }
        per_bar: int = max(segment.beats_per_bar, 1)
        bar_length: f64 = segment.beat_length * f64(per_bar)
        beat_pixels: f32 = f32(segment.beat_length) * ruler.zoom
        label_every: int = 1
        for beat_pixels * f32(per_bar) * f32(label_every) < 44 { label_every *= 2 }
        first_bar: int = max(0, int(math.floor((left - segment.start) / bar_length)))
        last_bar: int = int(math.ceil((min(right, end) - segment.start) / bar_length))
        for bar in first_bar ..= last_bar {
            bar_start: f64 = segment.start + f64(bar) * bar_length
            if bar_start >= end - 1e-9 { break }
            number: int = segment.first_bar + bar
            x: f32 = area.x + f32((bar_start - ruler.origin) * f64(ruler.zoom))
            if x >= area.x - 1 && x <= area.x + area.z {
                painter.fill_rect(painter, {x, area.y + area.w * 0.3, 1, area.w * 0.7}, theme.text_dim)
                if number % label_every == 0 || bar == 0 { painter.draw_text(painter, ui.UiFormat(ctx, "%d", number + 1), {x + 3, area.y + 2}, size, theme.text) }
            }
            if beat_pixels < 6 { continue }
            for beat in 1 ..< per_bar {
                beat_x: f32 = x + f32(f64(beat) * segment.beat_length * f64(ruler.zoom))
                if beat_x < area.x - 1 || beat_x > area.x + area.z || bar_start + f64(beat) * segment.beat_length >= end - 1e-9 { continue }
                painter.fill_rect(painter, {beat_x, area.y + area.w * 0.55, 1, area.w * 0.45}, theme.text_dim)
                if beat_pixels >= 40 { painter.draw_text(painter, ui.UiFormat(ctx, "%d.%d", number + 1, beat + 1), {beat_x + 3, area.y + 2}, size, theme.text_dim) }
            }
        }
    }
}

// The padlock of a locked clip: the Lucide picture, or two rectangles and a shackle where a painter has no icons
clipLock :: proc(painter: ^Painter, area: ui.Rect, color: ui.Color) {
    if painter.draw_icon != nil {
        IconAt(painter, .LOCK, {area.x + area.z * 0.5, area.y + area.w * 0.5}, area.z, color)
        return
    }
    unit: f32 = area.z / 12
    painter.fill_rect(painter, {area.x + 2 * unit, area.y + 5 * unit, 8 * unit, 6 * unit}, color)
    painter.fill_rect(painter, {area.x + 3 * unit, area.y + unit, unit, 4 * unit}, color)
    painter.fill_rect(painter, {area.x + 8 * unit, area.y + unit, unit, 4 * unit}, color)
    painter.fill_rect(painter, {area.x + 3 * unit, area.y + unit, 6 * unit, unit}, color)
}

// The buttons of a clip header: "M" (lit while the clip is muted) and the volume knob, from silence at the lower left to the boost at the lower right
clipHeader :: proc(ctx: ^ui.Context, painter: ^Painter, clip: ^ui_timeline.ClipDraw, size: f32) {
    theme: ^Theme = &painter.theme
    mute: ui.Rect = clip.header_mute
    lit: ui.Color = theme.warning if clip.muted else ui.ColorLerp(theme.control, theme.track, 0.3)
    if clip.hover_zone == .MUTE && .HOVERED in clip.flags { lit = ui.ColorLerp(lit, ui.Color{255, 255, 255, 255}, 0.2) }
    FillRoundedBorder(painter, mute, 0.2, lit, theme.border, 1, 3)
    glyph: ui.Color = theme.background if clip.muted else theme.text
    width: f32 = painter.measure_text(painter, "M", size * 0.9).x
    painter.draw_text(painter, "M", {mute.x + (mute.z - width) * 0.5, mute.y + 1}, size * 0.9, glyph)

    knob: ui.Rect = clip.header_knob
    face: ui.Color = ui.ColorLerp(theme.control, theme.track, 0.3)
    if clip.hover_zone == .GAIN && .HOVERED in clip.flags { face = ui.ColorLerp(face, ui.Color{255, 255, 255, 255}, 0.2) }
    FillRoundedBorder(painter, knob, 0.5, face, theme.border, 1, knob.z)
    fraction: f32 = clamp((clip.gain_db - ui_timeline.CLIP_GAIN_MIN_DB) / (ui_timeline.CLIP_GAIN_MAX_DB - ui_timeline.CLIP_GAIN_MIN_DB), 0, 1)
    angle: f32 = (-0.75 + 1.5 * fraction) * math.PI              // 0 points up
    center: ui.Vec2 = {knob.x + knob.z * 0.5, knob.y + knob.w * 0.5}
    reach: f32 = knob.z * 0.38
    Line(painter, center, center + ui.Vec2{math.sin(angle), -math.cos(angle)} * reach, 1.5, theme.accent if clip.gain_db > ui_timeline.CLIP_GAIN_MIN_DB else theme.text_dim)
}

// The fades of an audio clip: the part of the wave that is faded is dimmed (a triangle above the line of the fade), and while the clip is hovered or selected the handles show at the top corners
clipFades :: proc(painter: ^Painter, clip: ^ui_timeline.ClipDraw) {
    theme: ^Theme = &painter.theme
    if !clip.fade_handles { return }
    rect: ui.Rect = clip.rect
    fade_in: f32 = clip.fade_in_handle.x - rect.x
    fade_out: f32 = rect.x + rect.z - (clip.fade_out_handle.x + clip.fade_out_handle.z)
    shade: ui.Color = {theme.track.r, theme.track.g, theme.track.b, 150}
    bottom: f32 = rect.y + rect.w
    if painter.fill_polygon != nil {
        // the dimmed part is the area above the curve of the fade, drawn as trapezoids so every polygon is convex
        STEPS :: 12
        end: f32 = rect.x + rect.z
        for side in 0 ..< 2 {
            width: f32 = fade_in if side == 0 else fade_out
            if width < 1 { continue }
            shape: ui_timeline.TimelineFadeShape = clip.fade_in_shape if side == 0 else clip.fade_out_shape
            previous: ui.Vec2
            for i in 0 ..= STEPS {
                t: f32 = f32(i) / STEPS                  // along the fade, from its start (where it is silent) to its end
                gain: f32 = ui_timeline.TimelineFadeGain(shape, t)
                point: ui.Vec2 = {rect.x + t * width, bottom - gain * rect.w} if side == 0 else {end - t * width, bottom - gain * rect.w}
                if i > 0 {
                    quad: [4]ui.Vec2 = {{previous.x, rect.y}, {point.x, rect.y}, point, previous}
                    if side == 1 { quad = {{point.x, rect.y}, {previous.x, rect.y}, previous, point} }
                    painter.fill_polygon(painter, quad[:], shade)
                    Line(painter, previous, point, 1, theme.text_dim)
                }
                previous = point
            }
        }
    }
    if .HOVERED in clip.flags || .SELECTED in clip.flags {
        for handle, i in ([2]ui.Rect{clip.fade_in_handle, clip.fade_out_handle}) {
            lit: bool = clip.hover_zone == (ui_timeline.TimelineZone.FADE_IN if i == 0 else ui_timeline.TimelineZone.FADE_OUT) && .HOVERED in clip.flags
            FillRoundedBorder(painter, handle, 0.2, theme.accent if lit else theme.text, theme.border, 1, 2)
        }
    }
}
