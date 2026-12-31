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
    style.parts.kinds = {
        .BUTTON, .TOGGLE, .RADIO, .SLIDER, .PROGRESS, .SELECTABLE, .DROPDOWN, .DROPDOWN_ITEM, .TAB, .COLLAPSING, .MENU, .MENU_ITEM, .MENU_BAR, .WINDOW_TITLE,
        .PANEL, .SEPARATOR, .TEXT_FIELD,
    }
    style.parts.row = rowLook(8)
    style.parts.option = rowLook(style.metrics.padding.x)
    style.parts.dropdown = dropdownLook(style.metrics.padding.x)
    style.parts.tab = tabLook()
    style.parts.collapsing = collapsingLook(false)
    style.parts.tree_node = collapsingLook(true)
    style.parts.menu = menuLook(true)
    style.parts.submenu = menuLook(false)
    style.parts.menu_item = menuItemLook()
    style.parts.window_title = {
        box = {direction = .HORIZONTAL, align_y = .CENTER, padding = {left = 10, right = 10}, fill = {role = .TRACK}},
        label = {face = .STRONG, ink = {role = .TEXT_DIM}, states = #partial {.FOCUS = {role = .TEXT}}},
    }
    style.parts.panel = {
        .CARD = {corner = .PANEL, shadow = 1, fill = {role = .SURFACE}, border = {role = .BORDER_SOFT}},
        .RAISED = {shadow = 1.4, fill = {role = .SURFACE_HIGH}, border = {role = .BORDER}},
        .BUBBLE = {corner = .PANEL, fill = {role = .SURFACE_HIGH}},
        .BUBBLE_MINE = {corner = .PANEL, fill = {role = .ACCENT_SOFT}},
        .CODE = {fill = {role = .TRACK}, border = {role = .BORDER_SOFT}},
    }
    style.parts.separator = {fill = {role = .BORDER_SOFT}, zero = {.RADIUS}}
    style.parts.menu_bar = {fill = {role = .TRACK}, border = {role = .BORDER_SOFT}, border_width = 1, edges = {.BOTTOM}, zero = {.RADIUS}}
    style.parts.field = {
        ring = .INSIDE, fill = {role = .TRACK}, border = {role = .BORDER},
        states = #partial {.FOCUS = {border = {role = .ACCENT}}, .DISABLED = {border = {role = .BORDER}}},
    }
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
        box = {direction = .HORIZONTAL, align_x = .CENTER, align_y = .CENTER, gap = 6, fill = {role = fill}, border = {role = border}, wash = {role = ink}, states = #partial {.OPEN = {wash = {role = ink}}}},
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

// Rows touch each other: their focus ring is inside
@(private)
rowBox :: proc() -> ui.BoxStyle {
    return {
        direction = .HORIZONTAL, align_x = .LEFT, align_y = .CENTER, radius = -2, ring = .INSIDE, wash = {role = .TEXT},
        states = #partial {.ON = {fill = {role = .ACCENT_SOFT}, wash = {role = .ACCENT_SOFT_TEXT}}},
    }
}

@(private)
rowLook :: proc(padding: f32) -> ui.RowStyle {
    look: ui.RowStyle = {box = rowBox(), label = labelLook(.REGULAR)}
    look.box.padding = {left = padding, right = padding}
    look.label.states[.ON] = {role = .ACCENT_SOFT_TEXT}
    return look
}

// The right end of a control, over it: what is there does not push the name
@(private)
endBox :: proc(right: f32) -> ui.BoxStyle {
    return {place = .OVER, direction = .HORIZONTAL, align_x = .RIGHT, align_y = .CENTER, width = ui.Grow(), height = ui.Grow(), padding = {right = right}}
}

@(private)
ARROW :: ui.IconStyle{ink = {role = .TEXT_DIM}, states = #partial {.DISABLED = {role = .TEXT_DIM}}}

@(private)
dropdownLook :: proc(padding: f32) -> ui.DropdownStyle {
    return {
        box = {
            direction = .HORIZONTAL, align_x = .LEFT, align_y = .CENTER, padding = {left = padding, right = padding}, fill = {role = .SURFACE}, border = {role = .BORDER}, wash = {role = .TEXT},
            states = #partial {.OPEN = {border = {role = .ACCENT}}, .DISABLED = {border = {role = .BORDER}}},
        },
        label = labelLook(.REGULAR),
        end = endBox(6),
        arrow = ARROW,
    }
}

@(private)
tabLook :: proc() -> ui.TabStyle {
    return {
        box = {direction = .HORIZONTAL, align_x = .CENTER, align_y = .CENTER, radius = -2, wash = {role = .TEXT}, states = #partial {.ON = {wash = {role = .NONE}}}},
        label = {face = .STRONG, ink = {role = .TEXT_DIM}, states = #partial {.HOVER = {role = .TEXT}, .ON = {role = .TEXT}}},
        line = {place = .OVER, anchor = .CENTER_BOTTOM, width = {kind = .PERCENT, percent = 1, rest = 8}, height = ui.Fixed(2), radius = ROUND, fill = {role = .ACCENT}},
    }
}

@(private)
collapsingLook :: proc(tree: bool) -> ui.CollapsingStyle {
    look: ui.CollapsingStyle = {
        box = {direction = .HORIZONTAL, align_x = .LEFT, align_y = .CENTER, padding = {left = 6, right = 6}, gap = 6, wash = {role = .TEXT}},
        arrow = ARROW,
        label = {face = .REGULAR if tree else .STRONG, ink = {role = .TEXT}},
    }
    if tree { look.box.radius = -2 } else { look.box.fill = {role = .TRACK} }
    return look
}

@(private)
menuLook :: proc(top: bool) -> ui.MenuStyle {
    look: ui.MenuStyle = {
        box = {direction = .HORIZONTAL, align_x = .CENTER, align_y = .CENTER, radius = -2, wash = {role = .TEXT}, states = #partial {.OPEN = {wash = {role = .TEXT}}}},
        label = labelLook(.STRONG if top else .REGULAR),
        end = endBox(4),
        arrow = ARROW,
    }
    if !top { look.box.align_x, look.box.padding = .LEFT, {left = 8, right = 8} }
    return look
}

@(private)
menuItemLook :: proc() -> ui.MenuItemStyle {
    look: ui.MenuItemStyle = {
        box = rowBox(),
        slot = {width = ui.Fixed(16), height = ui.Fixed(16)},
        check = {ink = {role = .ACCENT}, states = #partial {.DISABLED = {role = .ACCENT}}},
        label = labelLook(.REGULAR),
        end = endBox(10),
        shortcut = {ink = {role = .TEXT_DIM}, states = #partial {.DISABLED = {role = .TEXT_DIM}}},
    }
    look.box.padding, look.box.gap = {left = 5, right = 10}, 5
    // checked is not chosen: only the mark tells
    look.box.states[.ON] = {}
    return look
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

// The radius of a box that has none of its own, or one below zero: that much less than the one of the theme
ThemeRadius :: proc(theme: ^Theme, rect: ui.Rect, corner: ui.PartCorner, less: f32 = 0) -> f32 {
    rounding: f32 = theme.panel_rounding if corner == .PANEL else theme.rounding
    biggest: f32 = theme.panel_max_radius if corner == .PANEL else theme.max_radius
    return ui.RoundedRadius(rect, rounding, max(biggest + less, 0.01))
}

// A box that is a part, or the outer box of a widget
DrawPartBox :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    DrawBox(ctx, info, {cast(^ui.BoxStyle)info.part.own, cast(^ui.BoxStyle)info.part.base})
}

// A box as its styles say: shadow, ring of the focus, fill and border. `flat`: no shadow whatever they say
DrawBox :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo, part: ui.BoxPart, flat: bool = false) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    style: ui.BoxStyle = ui.BoxResolve(part, {})
    set: ui.PartFields
    if part.own != nil { set += part.own.zero }
    if part.base != nil { set += part.base.zero }
    radius: f32 = style.radius
    if radius < 0 || (radius == 0 && .RADIUS not_in set) { radius = ThemeRadius(theme, info.rect, style.corner, radius) }
    border_width: f32 = style.border_width
    if border_width == 0 && .BORDER_WIDTH not_in set { border_width = theme.border_width }

    fill: ui.Color = PaintColor(theme, style.fill)
    border: ui.Color = PaintColor(theme, style.border)
    wash: ui.Color = PaintColor(theme, style.wash)
    rest: f32                                   // how much of the wash is there without the pointer
    if .ON in info.flags || .SELECTED in info.flags {
        on: ^ui.BoxPaint = &style.states[.ON]
        if ui.PaintIsSet(on.fill) { fill = PaintColor(theme, on.fill) }
        if ui.PaintIsSet(on.border) { border = PaintColor(theme, on.border) }
        if ui.PaintIsSet(on.wash) { wash = PaintColor(theme, on.wash) }
    }
    if .OPEN in info.flags {
        open: ^ui.BoxPaint = &style.states[.OPEN]
        if ui.PaintIsSet(open.fill) { fill = PaintColor(theme, open.fill) }
        if ui.PaintIsSet(open.border) { border = PaintColor(theme, open.border) }
        if ui.PaintIsSet(open.wash) { wash, rest = PaintColor(theme, open.wash), theme.press }
    }
    if .DISABLED in info.flags {
        disabled: ^ui.BoxPaint = &style.states[.DISABLED]
        fill = PaintColor(theme, disabled.fill) if ui.PaintIsSet(disabled.fill) else Faded(theme, fill)
        border = PaintColor(theme, disabled.border) if ui.PaintIsSet(disabled.border) else Faded(theme, border)
    } else {
        automatic: ui.Color = fill
        if wash.a > 0 {
            // over a fill the wash is mixed in, without one it is the fill
            automatic = StateWash(theme, wash, info, rest)
            if fill.a > 0 {
                automatic = ui.ColorLerp(fill, wash, f32(automatic.a) / 255) if rest > 0 else StateColor(theme, fill, wash, info)
                automatic.a = fill.a
            }
        }
        fill = stateMix(theme, fill, automatic, style.states[.HOVER].fill, style.states[.PRESS].fill, info)
        border = stateMix(theme, border, border, style.states[.HOVER].border, style.states[.PRESS].border, info)
    }

    // the outer box of a widget has a ring, a part only when its style gives it one
    ring: bool = .FOCUSED in info.flags && (info.kind != .PART_BOX || ui.PaintIsSet(style.states[.FOCUS].border))
    focus: ui.Color = PaintColor(theme, ui.PaintFirst(style.states[.FOCUS].border, {role = .FOCUS})) if ring else {}
    if style.shadow > 0 && !flat { Shadow(painter, info.rect, radius, style.shadow) }
    if ring && style.ring != .INSIDE {
        around: ui.Rect = ui.RectShrink(info.rect, -2)
        RingRounded(painter, around, min(radius + 2, min(around.z, around.w) * 0.5), 2, focus)
    }
    half: f32 = max(min(info.rect.z, info.rect.w) * 0.5, 0.001)
    all_around: bool = style.edges == {}
    FillRoundedBorder(painter, info.rect, min(radius / half, 1), fill, border, border_width if border.a > 0 && all_around else 0)
    if !all_around && border.a > 0 && border_width > 0 {
        rect: ui.Rect = info.rect
        if .TOP in style.edges { painter.fill_rect(painter, {rect.x, rect.y, rect.z, border_width}, border) }
        if .BOTTOM in style.edges { painter.fill_rect(painter, {rect.x, rect.y + rect.w - border_width, rect.z, border_width}, border) }
        if .LEFT in style.edges { painter.fill_rect(painter, {rect.x, rect.y, border_width, rect.w}, border) }
        if .RIGHT in style.edges { painter.fill_rect(painter, {rect.x + rect.z - border_width, rect.y, border_width, rect.w}, border) }
    }
    if ring && style.ring == .INSIDE { RingRounded(painter, info.rect, radius, 2, focus) }
}

@(private)
inkOf :: proc(theme: ^Theme, ink: ui.Paint, states: ^[ui.PartState]ui.Paint, info: ^ui.DrawInfo) -> ui.Color {
    color: ui.Color = PaintColor(theme, ink)
    if (.ON in info.flags || .SELECTED in info.flags) && ui.PaintIsSet(states[.ON]) { color = PaintColor(theme, states[.ON]) }
    if .OPEN in info.flags && ui.PaintIsSet(states[.OPEN]) { color = PaintColor(theme, states[.OPEN]) }
    if .FOCUSED in info.flags && ui.PaintIsSet(states[.FOCUS]) { color = PaintColor(theme, states[.FOCUS]) }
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
