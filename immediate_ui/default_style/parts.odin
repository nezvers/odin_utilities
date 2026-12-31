package ui_default

// The parts of widgets and the elements of layout functions (part_style.odin of the core): one proc for a box, one for a text, one for an icon, whatever widget they belong to, and the
// shared styles of the widgets that are made of them.

import ui ".."

// The color a role has in a theme. NONE and INHERIT are nothing (alpha 0).
RoleColor :: proc(theme: ^Theme, role: ui.Role) -> ui.Color {
    switch role {
    case .INHERIT, .NONE: return {}
    case .BACKGROUND: return theme.background
    case .SURFACE: return theme.panel
    case .SURFACE_HIGH: return theme.surface_high
    case .CONTROL: return theme.control
    case .TRACK: return theme.track
    case .TRACK_STRONG: return theme.track_strong
    case .BORDER: return theme.border
    case .BORDER_SOFT: return theme.border_soft
    case .TEXT: return theme.text
    case .TEXT_DIM: return theme.text_dim
    case .ACCENT: return theme.accent
    case .ACCENT_TEXT: return theme.accent_text
    case .ACCENT_SOFT: return theme.accent_soft
    case .ACCENT_SOFT_TEXT: return theme.accent_soft_text
    case .FOCUS: return theme.focus
    case .DANGER: return theme.danger
    case .DANGER_TEXT: return theme.danger_text
    case .WARNING: return theme.warning
    case .SUCCESS: return theme.success
    }
    return {}
}

PaintColor :: proc(theme: ^Theme, paint: ui.Paint) -> ui.Color {
    return paint.color if paint.role == .INHERIT else RoleColor(theme, paint.role)
}

// The shared styles: the button in the looks its tags choose
@(private)
partStylesInstall :: proc(style: ^ui.Style) {
    style.procs[.PART_BOX] = DrawPartBox
    style.procs[.PART_TEXT] = DrawPartText
    style.procs[.PART_ICON] = DrawPartIcon
    style.parts.kinds = {.BUTTON}
    style.parts.button = {
        .PLAIN = buttonLook(.CONTROL, .NONE, .TEXT),
        .DANGER = buttonLook(.DANGER, .NONE, .DANGER_TEXT),
        .PRIMARY = buttonLook(.ACCENT, .NONE, .ACCENT_TEXT),
        .SECONDARY = buttonLook(.ACCENT_SOFT, .NONE, .ACCENT_SOFT_TEXT),
        .OUTLINE = buttonLook(.SURFACE, .BORDER, .TEXT),
        .GHOST = buttonLook(.NONE, .NONE, .ACCENT),
    }
}

@(private)
buttonLook :: proc(fill: ui.Role, border: ui.Role, ink: ui.Role) -> ui.ButtonStyle {
    return {
        box = {direction = .HORIZONTAL, align_x = .CENTER, align_y = .CENTER, gap = 6, fill = {role = fill}, border = {role = border}, wash = {role = ink}},
        icon = {ink = {role = ink}},
        label = {ink = {role = ink}, face = .STRONG},
    }
}

// A paint through the states of the widget: the paint the state has of its own, else what `automatic` made of the normal one
@(private)
stateMix :: proc(theme: ^Theme, normal: ui.Color, automatic: ui.Color, hover: ui.Paint, press: ui.Paint, info: ^ui.DrawInfo) -> ui.Color {
    if !ui.PaintIsSet(hover) && !ui.PaintIsSet(press) { return automatic }
    result: ui.Color = normal
    if ui.PaintIsSet(hover) { result = ui.ColorLerp(result, PaintColor(theme, hover), info.hover) }
    if ui.PaintIsSet(press) { result = ui.ColorLerp(result, PaintColor(theme, press), info.press) }
    return result
}

// A box: shadow, focus ring (the outer box of a widget only), fill and border
DrawPartBox :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    style: ui.BoxStyle = ui.BoxResolve({cast(^ui.BoxStyle)info.part.own, cast(^ui.BoxStyle)info.part.base}, {})
    set: ui.PartFields
    if info.part.own != nil { set += (cast(^ui.BoxStyle)info.part.own).zero }
    if info.part.base != nil { set += (cast(^ui.BoxStyle)info.part.base).zero }
    radius: f32 = style.radius
    if radius == 0 && .RADIUS not_in set { radius = ui.RoundedRadius(info.rect, theme.rounding, theme.max_radius) }
    border_width: f32 = style.border_width
    if border_width == 0 && .BORDER_WIDTH not_in set { border_width = theme.border_width }

    fill: ui.Color = PaintColor(theme, style.fill)
    border: ui.Color = PaintColor(theme, style.border)
    wash: ui.Color = PaintColor(theme, style.wash)
    if .ON in info.flags || .SELECTED in info.flags {
        if ui.PaintIsSet(style.states[.ON].fill) { fill = PaintColor(theme, style.states[.ON].fill) }
        if ui.PaintIsSet(style.states[.ON].border) { border = PaintColor(theme, style.states[.ON].border) }
    }
    if .DISABLED in info.flags {
        disabled: ui.BoxPaint = style.states[.DISABLED]
        fill = PaintColor(theme, disabled.fill) if ui.PaintIsSet(disabled.fill) else Faded(theme, fill)
        border = PaintColor(theme, disabled.border) if ui.PaintIsSet(disabled.border) else Faded(theme, border)
    } else {
        automatic: ui.Color = fill
        if wash.a > 0 { automatic = StateColor(theme, fill, wash, info) if fill.a > 0 else StateWash(theme, wash, info) }
        fill = stateMix(theme, fill, automatic, style.states[.HOVER].fill, style.states[.PRESS].fill, info)
        border = stateMix(theme, border, border, style.states[.HOVER].border, style.states[.PRESS].border, info)
    }

    if style.shadow > 0 { Shadow(painter, info.rect, radius, style.shadow) }
    if .FOCUSED in info.flags && info.kind != .PART_BOX {
        ring: ui.Rect = ui.RectShrink(info.rect, -2)
        focus: ui.Paint = ui.PaintFirst(style.states[.FOCUS].border, {role = .FOCUS})
        RingRounded(painter, ring, min(radius + 2, min(ring.z, ring.w) * 0.5), 2, PaintColor(theme, focus))
    }
    half: f32 = max(min(info.rect.z, info.rect.w) * 0.5, 0.001)
    FillRoundedBorder(painter, info.rect, min(radius / half, 1), fill, border, border_width if border.a > 0 else 0)
}

@(private)
inkOf :: proc(theme: ^Theme, ink: ui.Paint, states: ^[ui.PartState]ui.Paint, info: ^ui.DrawInfo) -> ui.Color {
    color: ui.Color = PaintColor(theme, ink)
    if (.ON in info.flags || .SELECTED in info.flags) && ui.PaintIsSet(states[.ON]) { color = PaintColor(theme, states[.ON]) }
    if .DISABLED in info.flags {
        return PaintColor(theme, states[.DISABLED]) if ui.PaintIsSet(states[.DISABLED]) else Faded(theme, color)
    }
    return stateMix(theme, color, color, states[.HOVER], states[.PRESS], info)
}

DrawPartText :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    style: ui.TextStyle = ui.TextResolve({cast(^ui.TextStyle)info.part.own, cast(^ui.TextStyle)info.part.base}, {face = .REGULAR, ink = {role = .TEXT}})
    switch style.face {
    case .INHERIT, .REGULAR: painter.face = .REGULAR
    case .STRONG: painter.face = .STRONG
    case .ITALIC: painter.face = .ITALIC
    case .MONO: painter.face = .MONO
    case .MONO_STRONG: painter.face = .MONO_STRONG
    }
    painter.draw_text(painter, info.text, {info.rect.x, info.rect.y}, info.font_size, inkOf(&painter.theme, style.ink, &style.states, info))
    painter.face = .REGULAR
}

DrawPartIcon :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    if painter.draw_icon == nil { return }
    style: ui.IconStyle = ui.IconResolve({cast(^ui.IconStyle)info.part.own, cast(^ui.IconStyle)info.part.base}, {ink = {role = .TEXT}})
    IconAt(painter, IconToLucide(info.icon), ui.RectCenter(info.rect), info.rect.z, inkOf(&painter.theme, style.ink, &style.states, info))
}
