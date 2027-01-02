package ui_default

// The parts of widgets and the elements of layout functions (part_style.odin of the core): one proc for a box, one for a text, one for an icon, whatever widget they belong to, and the
// shared styles of the widgets that are made of them.

import ui ".."
import "core:unicode/utf8"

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
labelLook :: proc(face: ui.PartFace, wrap: ui.PartTextWrap = .INHERIT) -> ui.TextStyle {
    return {face = face, wrap = wrap, ink = {role = .TEXT}, states = #partial {.DISABLED = {role = .TEXT_DIM}}}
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
        // a name that is too long ends in "..." before the number: the slider is as wide as the name alone, so that it does not change its width with the number
        label = labelLook(.STRONG, .DOTS),
        end = {place = .ASIDE, direction = .HORIZONTAL, align_y = .CENTER, auto_margin = {.LEFT}, margin = {left = 8}},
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

// Paints are handed around by pointer while a part is drawn (nil: not set). One is five bytes, and a copy of it that is read back right away waits for its bytes to arrive in memory: with
// paints by value those waits were half of what a box cost.
@(private)
paintSet :: #force_inline proc(paint: ^ui.Paint) -> ^ui.Paint {
    return paint if paint.role != .INHERIT || transmute(u32)paint.color != 0 else nil
}

@(private)
paintColorOf :: #force_inline proc(theme: ^Theme, paint: ^ui.Paint) -> ui.Color {
    if paint == nil { return {} }
    return paint.color if paint.role == .INHERIT else RoleColor(theme, paint.role)
}

// A paint through the states of the widget: the paint the state has of its own, else what `automatic` made of the normal one
@(private)
stateMix :: proc(theme: ^Theme, normal: ui.Color, automatic: ui.Color, hover: ^ui.Paint, press: ^ui.Paint, info: ^ui.DrawInfo) -> ui.Color {
    if hover == nil && press == nil { return automatic }
    result: ui.Color = normal
    if hover != nil { result = ui.ColorLerp(result, paintColorOf(theme, hover), info.hover) }
    if press != nil { result = ui.ColorLerp(result, paintColorOf(theme, press), info.press) }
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

// What a box style says about the drawing, looked up in the own style and then in the shared one. The paints of the states are asked for one by one (boxStateFill...): a box is drawn in one or
// two of them, and to put together all six was half of what a box cost.
@(private)
BoxLook :: struct {
    fill, border, wash: ^ui.Paint,
    corner: ui.PartCorner,
    ring: ui.PartRing,
    edges: ui.PartEdges,
    zero: ui.PartFields,
    border_width: f32,
    radius: f32,
    shadow: f32,
}

// Is anything set that is not the same on all sides or corners? It is asked for in every box and hardly ever there: one test for all of it.
@(private)
boxUneven :: #force_inline proc(style: ^ui.BoxStyle) -> bool {
    #assert(offset_of(ui.BoxStyle, radii) == offset_of(ui.BoxStyle, border_widths) + size_of(ui.Padding) && size_of(ui.PartCorners) == 16)
    words: ^[8]u32 = cast(^[8]u32)&style.border_widths
    return (words[0] | words[1] | words[2] | words[3] | words[4] | words[5] | words[6] | words[7]) != 0 || boxSided(style)
}

// Has a side of the border a color of its own?
@(private)
boxSided :: #force_inline proc(style: ^ui.BoxStyle) -> bool {
    #assert(size_of(ui.PartSides) == 20 && offset_of(ui.BoxStyle, border_colors) % 4 == 0)
    words: ^[5]u32 = cast(^[5]u32)&style.border_colors
    return (words[0] | words[1] | words[2] | words[3] | words[4]) != 0
}

// Has a style no paint for any state? (Asked for a box that has none without a state.)
@(private)
boxStatesEmpty :: #force_inline proc(style: ^ui.BoxStyle) -> bool {
    if style == nil { return true }
    words: ^[size_of(style.states) / 4]u32 = cast(^[size_of(style.states) / 4]u32)&style.states
    all: u32
    for word in words { all |= word }
    return all == 0
}

@(private)
boxLook :: proc(part: ui.BoxPart) -> (look: BoxLook) {
    for over in ([2]^ui.BoxStyle{part.base, part.own}) {
        if over == nil { continue }
        look.zero += over.zero
        if over.corner != .INHERIT { look.corner = over.corner }
        if over.ring != .INHERIT { look.ring = over.ring }
        if over.edges != {} { look.edges = over.edges }
        if over.border_width != 0 || .BORDER_WIDTH in over.zero { look.border_width = over.border_width }
        if over.radius != 0 || .RADIUS in over.zero { look.radius = over.radius }
        if over.shadow != 0 || .SHADOW in over.zero { look.shadow = over.shadow }
        if paint := paintSet(&over.fill); paint != nil { look.fill = paint }
        if paint := paintSet(&over.border); paint != nil { look.border = paint }
        if paint := paintSet(&over.wash); paint != nil { look.wash = paint }
    }
    return
}

// The paints of a state: of the own style, else of the shared one, nil when neither has one
@(private)
boxStateFill :: #force_inline proc(part: ui.BoxPart, state: ui.PartState) -> (paint: ^ui.Paint) {
    if part.own != nil { paint = paintSet(&part.own.states[state].fill) }
    if paint == nil && part.base != nil { paint = paintSet(&part.base.states[state].fill) }
    return
}

@(private)
boxStateBorder :: #force_inline proc(part: ui.BoxPart, state: ui.PartState) -> (paint: ^ui.Paint) {
    if part.own != nil { paint = paintSet(&part.own.states[state].border) }
    if paint == nil && part.base != nil { paint = paintSet(&part.base.states[state].border) }
    return
}

@(private)
boxStateWash :: #force_inline proc(part: ui.BoxPart, state: ui.PartState) -> (paint: ^ui.Paint) {
    if part.own != nil { paint = paintSet(&part.own.states[state].wash) }
    if paint == nil && part.base != nil { paint = paintSet(&part.base.states[state].wash) }
    return
}

// A box as its styles say: shadow, ring of the focus, fill and border. `flat`: no shadow whatever they say
DrawBox :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo, part: ui.BoxPart, flat: bool = false) {
    painter: ^Painter = painterOf(ctx)
    theme: ^Theme = &painter.theme
    style: BoxLook = boxLook(part)
    // a part that only holds others, as half of the boxes of a slider do: nothing to draw
    if style.fill == nil && style.border == nil && style.wash == nil && style.shadow == 0 && info.kind == .PART_BOX && boxStatesEmpty(part.base) && boxStatesEmpty(part.own) && (part.base == nil || !boxSided(part.base)) && (part.own == nil || !boxSided(part.own)) { return }
    radius: f32 = style.radius
    if radius < 0 || (radius == 0 && .RADIUS not_in style.zero) { radius = ThemeRadius(theme, info.rect, style.corner, radius) }
    border_width: f32 = style.border_width
    if border_width == 0 && .BORDER_WIDTH not_in style.zero { border_width = theme.border_width }

    fill: ui.Color = paintColorOf(theme, style.fill)
    border: ui.Color = paintColorOf(theme, style.border)
    wash: ui.Color = paintColorOf(theme, style.wash)
    rest: f32                                   // how much of the wash is there without the pointer
    if .ON in info.flags || .SELECTED in info.flags {
        if paint := boxStateFill(part, .ON); paint != nil { fill = paintColorOf(theme, paint) }
        if paint := boxStateBorder(part, .ON); paint != nil { border = paintColorOf(theme, paint) }
        if paint := boxStateWash(part, .ON); paint != nil { wash = paintColorOf(theme, paint) }
    }
    if .OPEN in info.flags {
        if paint := boxStateFill(part, .OPEN); paint != nil { fill = paintColorOf(theme, paint) }
        if paint := boxStateBorder(part, .OPEN); paint != nil { border = paintColorOf(theme, paint) }
        if paint := boxStateWash(part, .OPEN); paint != nil { wash, rest = paintColorOf(theme, paint), theme.press }
    }
    if .DISABLED in info.flags {
        disabled_fill, disabled_border: ^ui.Paint = boxStateFill(part, .DISABLED), boxStateBorder(part, .DISABLED)
        fill = paintColorOf(theme, disabled_fill) if disabled_fill != nil else Faded(theme, fill)
        border = paintColorOf(theme, disabled_border) if disabled_border != nil else Faded(theme, border)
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
        fill = stateMix(theme, fill, automatic, boxStateFill(part, .HOVER), boxStateFill(part, .PRESS), info)
        border = stateMix(theme, border, border, boxStateBorder(part, .HOVER), boxStateBorder(part, .PRESS), info)
    }

    // the outer box of a widget has a ring, a part only when its style gives it one
    ring: bool
    focus: ui.Color
    if .FOCUSED in info.flags {
        paint: ^ui.Paint = boxStateBorder(part, .FOCUS)
        ring = info.kind != .PART_BOX || paint != nil
        focus = paintColorOf(theme, paint) if paint != nil else theme.focus
    }
    if style.edges != {} || (part.base != nil && boxUneven(part.base)) || (part.own != nil && boxUneven(part.own)) {
        drawBoxFrame(painter, info, part, &style, radius, border_width, fill, border, focus, ring, flat)
        return
    }
    if style.shadow > 0 && !flat { Shadow(painter, info.rect, radius, style.shadow) }
    if ring && style.ring != .INSIDE {
        around: ui.Rect = ui.RectShrink(info.rect, -2)
        RingRounded(painter, around, min(radius + 2, min(around.z, around.w) * 0.5), 2, focus)
    }
    half: f32 = max(min(info.rect.z, info.rect.w) * 0.5, 0.001)
    FillRoundedBorder(painter, info.rect, min(radius / half, 1), fill, border, border_width if border.a > 0 else 0)
    if ring && style.ring == .INSIDE { RingRounded(painter, info.rect, radius, 2, focus) }
}

// The colors of the sides of a border, false when they are all `border`. A side nobody gave a color, on a box without a border, is not there: its width is taken away
@(private)
sideColors :: proc(theme: ^Theme, info: ^ui.DrawInfo, part: ui.BoxPart, border: ui.Color, widths: ^ui.Padding, colors: ^[ui.PartEdge]ui.Color) -> bool {
    paints: [ui.PartEdge]^ui.Paint
    any_set: bool
    // as BoxResolve does it: a border of the own style is one for all sides
    for over in ([2]^ui.BoxStyle{part.base, part.own}) {
        if over == nil { continue }
        if ui.PaintIsSet(over.border) { paints, any_set = {}, false }
        if !boxSided(over) { continue }
        for &paint, side in cast(^[ui.PartEdge]ui.Paint)&over.border_colors {
            if set := paintSet(&paint); set != nil { paints[side], any_set = set, true }
        }
    }
    if !any_set { return false }
    wide: ^[ui.PartEdge]f32 = cast(^[ui.PartEdge]f32)widths
    for paint, side in paints {
        if paint != nil {
            colors[side] = borderInState(theme, info, part, paintColorOf(theme, paint))
        } else {
            colors[side] = border
            if border.a == 0 { wide[side] = 0 }
        }
    }
    return true
}

// The color of a side in the state of the box, as DrawBox has it for the whole border
@(private)
borderInState :: proc(theme: ^Theme, info: ^ui.DrawInfo, part: ui.BoxPart, color: ui.Color) -> ui.Color {
    border: ui.Color = color
    if .ON in info.flags || .SELECTED in info.flags {
        if paint := boxStateBorder(part, .ON); paint != nil { border = paintColorOf(theme, paint) }
    }
    if .OPEN in info.flags {
        if paint := boxStateBorder(part, .OPEN); paint != nil { border = paintColorOf(theme, paint) }
    }
    if .DISABLED in info.flags {
        paint: ^ui.Paint = boxStateBorder(part, .DISABLED)
        return paintColorOf(theme, paint) if paint != nil else Faded(theme, border)
    }
    return stateMix(theme, border, border, boxStateBorder(part, .HOVER), boxStateBorder(part, .PRESS), info)
}

// A box whose sides or corners are not all the same. Not inlined: few boxes are like this, and all of them would wait for it.
@(private)
drawBoxFrame :: #force_no_inline proc(painter: ^Painter, info: ^ui.DrawInfo, part: ui.BoxPart, style: ^BoxLook, radius: f32, border_width: f32, fill: ui.Color, border: ui.Color, focus: ui.Color, ring: bool, flat: bool) {
    rect: ui.Rect = info.rect
    radii: [4]f32 = {radius, radius, radius, radius}
    widths: ui.Padding = ui.PaddingAll(border_width)
    edges: ui.PartEdges
    // as BoxResolve does it: one number goes over the four of the style below it, and the other way round
    for over in ([2]^ui.BoxStyle{part.base, part.own}) {
        if over == nil { continue }
        if over.edges != {} { edges = over.edges }
        if over.border_widths != {} {
            widths = over.border_widths
            if over.edges == {} { edges = {} }
        } else if over.border_width != 0 || .BORDER_WIDTH in over.zero { widths = ui.PaddingAll(border_width) }
        if over.radii != {} {
            radii = {over.radii.left_top, over.radii.right_top, over.radii.right_bottom, over.radii.left_bottom}
            for &corner in radii { if corner < 0 { corner = ThemeRadius(&painter.theme, rect, style.corner, corner) } }
        } else if over.radius != 0 || .RADIUS in over.zero { radii = {radius, radius, radius, radius} }
    }
    radii = ui.CornersFit(rect, radii)
    if edges != {} {
        if .LEFT not_in edges { widths.left = 0 }
        if .RIGHT not_in edges { widths.right = 0 }
        if .TOP not_in edges { widths.top = 0 }
        if .BOTTOM not_in edges { widths.bottom = 0 }
    }
    if style.shadow > 0 && !flat { ShadowAround(painter, rect, radii, style.shadow) }
    if ring && style.ring != .INSIDE {
        // a sharp corner has a sharp ring
        around: [4]f32
        for corner, i in radii { around[i] = corner + 2 if corner > 0 else 0 }
        BorderFrame(painter, ui.RectShrink(rect, -2), around, {2, 2, 2, 2}, {}, focus)
    }
    colors: [ui.PartEdge]ui.Color
    sided: bool = sideColors(&painter.theme, info, part, border, &widths, &colors)
    BorderFrame(painter, rect, radii, widths, fill, border, &colors if sided else nil)
    if ring && style.ring == .INSIDE { BorderFrame(painter, rect, radii, {2, 2, 2, 2}, {}, focus) }
}

// The states of a text or an icon: of the own style, then of the shared one
@(private)
InkStates :: struct { own, base: ^[ui.PartState]ui.Paint }

@(private)
inkState :: #force_inline proc(states: InkStates, state: ui.PartState) -> (paint: ^ui.Paint) {
    if states.own != nil { paint = paintSet(&states.own[state]) }
    if paint == nil && states.base != nil { paint = paintSet(&states.base[state]) }
    return
}

@(private)
inkOf :: proc(theme: ^Theme, ink: ^ui.Paint, states: InkStates, info: ^ui.DrawInfo) -> ui.Color {
    color: ui.Color = paintColorOf(theme, ink) if ink != nil else theme.text
    if .ON in info.flags || .SELECTED in info.flags {
        if paint := inkState(states, .ON); paint != nil { color = paintColorOf(theme, paint) }
    }
    if .OPEN in info.flags {
        if paint := inkState(states, .OPEN); paint != nil { color = paintColorOf(theme, paint) }
    }
    if .FOCUSED in info.flags {
        if paint := inkState(states, .FOCUS); paint != nil { color = paintColorOf(theme, paint) }
    }
    if .DISABLED in info.flags {
        paint: ^ui.Paint = inkState(states, .DISABLED)
        return paintColorOf(theme, paint) if paint != nil else Faded(theme, color)
    }
    return stateMix(theme, color, color, inkState(states, .HOVER), inkState(states, .PRESS), info)
}

DrawPartText :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    face: ui.PartFace
    ink: ^ui.Paint
    states: InkStates
    letter_spacing: f32
    if base := cast(^ui.TextStyle)info.part.base; base != nil { face, ink, states.base, letter_spacing = base.face, paintSet(&base.ink), &base.states, base.letter_spacing }
    if own := cast(^ui.TextStyle)info.part.own; own != nil {
        if own.letter_spacing != 0 || .LETTER_SPACING in own.zero { letter_spacing = own.letter_spacing }
        if own.face != .INHERIT { face = own.face }
        if paint := paintSet(&own.ink); paint != nil { ink = paint }
        states.own = &own.states
    }
    switch face {
    case .INHERIT, .REGULAR: painter.face = .REGULAR
    case .STRONG: painter.face = .STRONG
    case .ITALIC: painter.face = .ITALIC
    case .MONO, .MONO_STRONG:
        // a painter without a code face draws numbers in the regular one
        if painter.glue_fonts[.MONO] != 0 { painter.face = .MONO if face == .MONO else .MONO_STRONG } else { painter.face = .REGULAR }
    }
    color: ui.Color = inkOf(&painter.theme, ink, states, info)
    if letter_spacing == 0 { painter.draw_text(painter, info.text, {info.rect.x, info.rect.y}, info.font_size, color) } else { textSpaced(painter, info.text, {info.rect.x, info.rect.y}, info.font_size, letter_spacing, color) }
    painter.face = .REGULAR
}

// Letter by letter, so that no glue has to know about the room between them. What a letter takes is what it adds to the next one: the font may pull a pair together (kerning).
// Not inlined: in the proc of every text it made the drawing of a check box a tenth slower.
@(private)
textSpaced :: #force_no_inline proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, letter_spacing: f32, color: ui.Color) {
    x: f32 = position.x
    at: int
    _, length := utf8.decode_rune_in_string(text)
    for at < len(text) {
        _, next := utf8.decode_rune_in_string(text[at + length:])
        painter.draw_text(painter, text[at:at + length], {x, position.y}, size, color)
        if next > 0 { x += painter.measure_text(painter, text[at:at + length + next], size).x - painter.measure_text(painter, text[at + length:at + length + next], size).x + letter_spacing }
        at += length
        length = next
    }
}

DrawPartIcon :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    paint: ^ui.Paint
    states: InkStates
    if base := cast(^ui.IconStyle)info.part.base; base != nil { paint, states.base = paintSet(&base.ink), &base.states }
    if own := cast(^ui.IconStyle)info.part.own; own != nil {
        if set := paintSet(&own.ink); set != nil { paint = set }
        states.own = &own.states
    }
    ink: ui.Color = inkOf(&painter.theme, paint, states, info)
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
