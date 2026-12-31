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

// The shared styles of the widgets that are made of parts
@(private)
partStylesInstall :: proc(style: ^ui.Style) {
    style.procs[.PART_BOX] = DrawPartBox
    style.procs[.PART_TEXT] = DrawPartText
    style.procs[.PART_ICON] = DrawPartIcon
    style.parts.kinds = {.BUTTON, .TOGGLE, .RADIO, .SLIDER, .PROGRESS}
    style.parts.toggle = toggleLook()
    style.parts.radio = radioLook()
    style.parts.slider = sliderLook()
    style.parts.progress = progressLook()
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

// The element of a widget that is made of parts is its outer box: drawn here, and the proc of the whole widget has nothing left to do
@(private)
DrawnAsParts :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) -> bool {
    if info.part.base == nil { return false }
    DrawPartBox(ctx, info)
    return true
}

// A label that is dim, not faded, while the widget is disabled
@(private)
labelLook :: proc(face: ui.PartFace) -> ui.TextStyle {
    return {face = face, ink = {role = .TEXT}, states = #partial {.DISABLED = {role = .TEXT_DIM}}}
}

// The check box and the radio button: a mark, then the name. The mark has the focus ring, not the row.
@(private)
choiceRow :: proc() -> ui.BoxStyle {
    return {
        direction = .HORIZONTAL, align_x = .LEFT, align_y = .CENTER, padding = {left = 1, right = 6}, gap = 13,
        states = #partial {.FOCUS = {border = {role = .NONE}}},
    }
}

@(private)
toggleLook :: proc() -> ui.ToggleStyle {
    return {
        box = choiceRow(),
        mark = {
            direction = .HORIZONTAL, align_x = .CENTER, align_y = .CENTER, width = ui.Fixed(18), height = ui.Fixed(18), radius = 4, border_width = 1.5,
            fill = {role = .TRACK}, border = {role = .BORDER}, wash = {role = .TEXT},
            states = #partial {.ON = {fill = {role = .ACCENT}, border = {role = .ACCENT}, wash = {role = .NONE}}, .FOCUS = {border = {role = .FOCUS}}},
        },
        check = {size = 14, ink = {role = .ACCENT_TEXT}, states = #partial {.DISABLED = {role = .ACCENT_TEXT}}},
        label = labelLook(.REGULAR),
    }
}

@(private)
radioLook :: proc() -> ui.RadioStyle {
    return {
        box = choiceRow(),
        mark = {
            direction = .HORIZONTAL, align_x = .CENTER, align_y = .CENTER, width = ui.Fixed(18), height = ui.Fixed(18), radius = ROUND, border_width = 1.5,
            fill = {role = .TRACK}, border = {role = .BORDER}, wash = {role = .TEXT},
            states = #partial {.ON = {border = {role = .ACCENT}}, .FOCUS = {border = {role = .FOCUS}}},
        },
        dot = {width = ui.Fixed(7.92), height = ui.Fixed(7.92), radius = ROUND, fill = {role = .ACCENT}},
        label = labelLook(.REGULAR),
    }
}

// A radius no box is too big for: round ends, a round knob
@(private)
ROUND :: f32(999)

@(private)
sliderLook :: proc() -> (look: [ui.BarVariant]ui.SliderStyle) {
    grip: ui.BoxStyle = {direction = .VERTICAL, align_x = .CENTER, align_y = .CENTER, width = ui.Fixed(0), height = ui.Grow()}
    look[.PLAIN] = {
        box = {
            direction = .HORIZONTAL, align_x = .LEFT, align_y = .CENTER, padding = {left = 10, right = 10}, fill = {role = .TRACK}, border = {role = .BORDER},
            states = #partial {.DISABLED = {fill = {role = .TRACK}, border = {role = .BORDER}}},
        },
        room = {place = .OVER, direction = .HORIZONTAL, width = ui.Grow(), height = ui.Grow(), padding = {1, 1, 1, 1}},
        fill = {height = ui.Grow(), radius = -1, fill = {role = .ACCENT_SOFT}, states = #partial {.DISABLED = {fill = {role = .ACCENT_SOFT}}}},
        grip = grip,
        // a ring in the accent with a tinted middle, not a disc in the text color: the name is drawn over it, and letters on a disc of their own color vanish
        knob = {
            width = ui.Fixed(18), height = ui.Fixed(18), radius = ROUND, border_width = 2, fill = {role = .ACCENT_SOFT}, border = {role = .ACCENT}, wash = {role = .ACCENT},
            states = #partial {.DISABLED = {fill = {role = .ACCENT_SOFT}, border = {role = .ACCENT}}},
        },
        label = labelLook(.STRONG),
        end = {place = .OVER, direction = .HORIZONTAL, align_x = .RIGHT, align_y = .CENTER, width = ui.Grow(), height = ui.Grow(), padding = {right = 10}},
        value = labelLook(.MONO),
    }
    // a line with a round handle, no texts
    look[.THIN] = {
        box = {direction = .HORIZONTAL, align_y = .CENTER, zero = {.PADDING}, states = #partial {.FOCUS = {border = {role = .NONE}}}},
        room = {direction = .HORIZONTAL, align_y = .CENTER, width = ui.Grow(), height = ui.Fixed(4), radius = ROUND, fill = {role = .TRACK_STRONG}, states = #partial {.DISABLED = {fill = {role = .TRACK_STRONG}}}},
        fill = {height = ui.Grow(), radius = ROUND, fill = {role = .ACCENT}, states = #partial {.DISABLED = {fill = {role = .ACCENT}}}},
        grip = grip,
        knob = {
            width = ui.Fixed(16), height = ui.Fixed(16), radius = ROUND, border_width = 2, fill = {role = .ACCENT}, border = {role = .SURFACE},
            states = #partial {.FOCUS = {border = {role = .FOCUS}}, .DISABLED = {fill = {role = .ACCENT}, border = {role = .SURFACE}}},
        },
        label = labelLook(.STRONG),
        value = labelLook(.MONO),
    }
    return
}

@(private)
progressLook :: proc() -> (look: [ui.BarVariant]ui.ProgressStyle) {
    look[.PLAIN] = {
        box = {direction = .HORIZONTAL, align_x = .CENTER, align_y = .CENTER, zero = {.PADDING}},
        track = {place = .OVER, direction = .HORIZONTAL, width = ui.Grow(), height = ui.Grow(), fill = {role = .TRACK}},
        fill = {height = ui.Grow(), fill = {role = .ACCENT}},
        label = {face = .STRONG, ink = {role = .TEXT}},
        label_over = {face = .STRONG, ink = {role = .ACCENT_TEXT}},
    }
    look[.THIN] = look[.PLAIN]
    look[.THIN].track.place = .FLOW
    look[.THIN].track.height = ui.Fixed(6)
    look[.THIN].track.radius = ROUND
    look[.THIN].fill.radius = ROUND
    return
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
    if radius < 0 || (radius == 0 && .RADIUS not_in set) { radius = ui.RoundedRadius(info.rect, theme.rounding, max(theme.max_radius + radius, 0.01)) }
    border_width: f32 = style.border_width
    if border_width == 0 && .BORDER_WIDTH not_in set { border_width = theme.border_width }

    fill: ui.Color = PaintColor(theme, style.fill)
    border: ui.Color = PaintColor(theme, style.border)
    wash: ui.Color = PaintColor(theme, style.wash)
    if .ON in info.flags || .SELECTED in info.flags {
        if ui.PaintIsSet(style.states[.ON].fill) { fill = PaintColor(theme, style.states[.ON].fill) }
        if ui.PaintIsSet(style.states[.ON].border) { border = PaintColor(theme, style.states[.ON].border) }
        if ui.PaintIsSet(style.states[.ON].wash) { wash = PaintColor(theme, style.states[.ON].wash) }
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
    if .FOCUSED in info.flags && (info.kind != .PART_BOX || ui.PaintIsSet(style.states[.FOCUS].border)) {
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
    case .MONO, .MONO_STRONG:
        // a painter without a code face draws numbers in the regular one
        if painter.glue_fonts[.MONO] != 0 { painter.face = .MONO if style.face == .MONO else .MONO_STRONG } else { painter.face = .REGULAR }
    }
    painter.draw_text(painter, info.text, {info.rect.x, info.rect.y}, info.font_size, inkOf(&painter.theme, style.ink, &style.states, info))
    painter.face = .REGULAR
}

DrawPartIcon :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    style: ui.IconStyle = ui.IconResolve({cast(^ui.IconStyle)info.part.own, cast(^ui.IconStyle)info.part.base}, {ink = {role = .TEXT}})
    ink: ui.Color = inkOf(&painter.theme, style.ink, &style.states, info)
    center: ui.Vec2 = ui.RectCenter(info.rect)
    if painter.draw_icon != nil {
        IconAt(painter, IconToLucide(info.icon), center, info.rect.z, ink)
        return
    }
    // a painter without icons: the marks a widget cannot do without are drawn
    #partial switch info.icon {
    case .CHECK:
        Line(painter, center + {-4, 0}, center + {-1, 3.5}, 2, ink)
        Line(painter, center + {-1, 3.5}, center + {4.5, -3.5}, 2, ink)
    case .CHEVRON_UP: Chevron(painter, center, info.rect.z, 0, ink)
    case .CHEVRON_DOWN: Chevron(painter, center, info.rect.z, 1, ink)
    case .CHEVRON_LEFT: Chevron(painter, center, info.rect.z, 2, ink)
    case .CHEVRON_RIGHT: Chevron(painter, center, info.rect.z, 3, ink)
    }
}
