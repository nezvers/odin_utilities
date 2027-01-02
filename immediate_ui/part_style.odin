package ui

import "base:runtime"

// Part styles: what the parts of a widget (its box, its icon, its label) and the elements of a layout function look like, as plain data.
//
//     //ui:style
//     @(rodata)
//     CARD := ui.BoxStyle{padding = {16, 16, 16, 16}, gap = 8, fill = {role = .SURFACE}}
//
//     //ui:layout
//     LoginLayout :: proc(ctx: ^ui.Context, s: ^LoginState) {
//         if ui.UiContainer(ctx, "card", &CARD) {
//             ui.UiText(ctx, "title", s.title, &TITLE)
//             s.login = ui.UiButton(ctx, "login", text = "Log in", style = &LOGIN)
//         }
//     }
//
// A value is looked for in the element's own style, then in the style of the widget it is a part of, then in the defaults of the theme. A field that is zero is not set;
// a zero that is meant is listed in `zero` (`zero = {.PADDING}`). Directions, alignments, faces and roles start with INHERIT, so every real choice is a set value.
//
// A style is given by pointer and read again when the frame is drawn: it has to live until UiRender (a package variable, as above). Nothing is copied or merged in memory, and an element
// without a style of its own costs one nil test. Where a value came from is not kept: the editor (ui_editor) reads that from the source.

// A color of the theme by what it is for, so a style follows the theme. The default style gives the colors (ui_default.RoleColor).
Role :: enum u8 {
    INHERIT,
    NONE,               // nothing is drawn
    BACKGROUND,
    SURFACE,            // cards, windows
    SURFACE_HIGH,       // popups, menus
    CONTROL,
    TRACK,              // wells: fields, the empty part of a bar
    TRACK_STRONG,
    BORDER,
    BORDER_SOFT,
    TEXT,
    TEXT_DIM,
    ACCENT,
    ACCENT_TEXT,
    ACCENT_SOFT,
    ACCENT_SOFT_TEXT,
    FOCUS,
    DANGER,
    DANGER_TEXT,
    WARNING,
    SUCCESS,
}

// A role of the theme, or a color of its own (role INHERIT and a color that is not all zero)
Paint :: struct {
    role: Role,
    color: Color,
}

PartFlow :: enum u8 { INHERIT, VERTICAL, HORIZONTAL }
PartAlignX :: enum u8 { INHERIT, LEFT, CENTER, RIGHT }
PartAlignY :: enum u8 { INHERIT, TOP, CENTER, BOTTOM }
PartSpread :: enum u8 { INHERIT, TOGETHER, BETWEEN, AROUND, EVENLY }       // the room that is left along the direction: all in one place (the alignment), or between the children
PartAlignSelf :: enum u8 { INHERIT, AUTO, START, CENTER, END, STRETCH }        // AlignSelf
PartSwitch :: enum u8 { INHERIT, NO, YES }
PartWrap :: PartSwitch                                  // a row or a column that starts a new line when there is no room for a child
PartAlignLines :: enum u8 { INHERIT, STRETCH, START, CENTER, END, BETWEEN, AROUND, EVENLY }        // AlignLines
PartTextWrap :: enum u8 { INHERIT, NO, WORDS, DOTS }     // a text without the room for it: goes on (a new line only where the text has one), breaks between words, or is one line that ends in "..."
PartPlace :: enum u8 { INHERIT, FLOW, OVER, ASIDE }   // OVER: out of the flow, on its parent at `anchor`, drawn in the order it is declared. ASIDE: in the flow, but its parent does not get wider for it and the others make room (Layout.aside)
PartAnchor :: enum u8 { INHERIT, LEFT_TOP, LEFT_CENTER, LEFT_BOTTOM, CENTER_TOP, CENTER_CENTER, CENTER_BOTTOM, RIGHT_TOP, RIGHT_CENTER, RIGHT_BOTTOM }       // where on its parent a box that is OVER sits
PartCorner :: enum u8 { INHERIT, CONTROL, PANEL }      // which radius of the theme a box without one of its own has
PartRing :: enum u8 { INHERIT, OUTSIDE, INSIDE }       // where the ring of the focus is: inside when boxes touch each other (rows)
PartEdge :: enum u8 { LEFT, RIGHT, TOP, BOTTOM }
PartEdges :: bit_set[PartEdge; u8]
PartFace :: enum u8 { INHERIT, REGULAR, STRONG, ITALIC, MONO, MONO_STRONG }

// The faces as tags ("strong", "italic", "mono"): what a measure proc asks for
@(private)
FaceTag :: enum u8 { STRONG, ITALIC, MONO }

// The states of the widget a part belongs to that may have paints of their own; without them the default style mixes them from the normal ones
PartState :: enum u8 { HOVER, PRESS, FOCUS, ON, DISABLED, OPEN }

// The fields that can be set to zero on purpose
PartField :: enum u8 { WIDTH, HEIGHT, PADDING, GAP, BORDER_WIDTH, RADIUS, SHADOW, MARGIN, AUTO_MARGIN, LETTER_SPACING, OPACITY, LINE_GAP }
PartFields :: bit_set[PartField; u16]

// A radius for each corner, in pixels. Two that do not fit on a side together are made smaller by the same share, as in CSS.
PartCorners :: struct { left_top, right_top, right_bottom, left_bottom: f32 }

// A paint for each side, in the order of Padding
PartSides :: struct { left, right, top, bottom: Paint }

BoxPaint :: struct {
    fill: Paint,
    border: Paint,
    wash: Paint,                    // what is mixed into the fill under the pointer and under a press, when `states` has no paint for it
}

BoxStyle :: struct {
    direction: PartFlow,
    align_x: PartAlignX,            // where the children sit in the room that is left
    align_y: PartAlignY,
    spread: PartSpread,             // Layout.spread
    wrap: PartWrap,                 // Layout.wrap
    align_lines: PartAlignLines,    // Layout.align_lines: for a box that wraps
    stretch: PartSwitch,            // Layout.stretch: the children take all the room across the direction
    align_self: PartAlignSelf,      // where this box sits across the direction of its parent (Layout.align_self)
    auto_margin: PartEdges,         // the sides of the margin that take the room that is left in the parent (Layout.auto_margin)
    place: PartPlace,
    anchor: PartAnchor,
    corner: PartCorner,
    ring: PartRing,
    edges: PartEdges,               // the sides that have the border, not set: all
    zero: PartFields,
    width: SizingAxis,
    height: SizingAxis,
    padding: Padding,
    margin: Padding,                // the free room around the box, outside of what is drawn (Layout.margin)
    gap: f32,                       // the free room between two children
    line_gap: f32,                  // the free room between two lines of a box that wraps (Layout.line_gap), not set: `gap`
    using paint: BoxPaint,
    border_width: f32,              // not set: the one of the theme
    radius: f32,                    // pixels, not set: the one of the theme, below zero: that much less than the one of the theme (a box inside of the border of another)
    border_widths: Padding,         // a width for each side, in place of `border_width` and `edges` (a side at zero has no border)
    radii: PartCorners,             // a radius for each corner, in place of `radius` (zero: sharp, below zero: as `radius`)
    border_colors: PartSides,       // the sides of the border that have a color of their own, the others have `border` (without one they are not there). A border of a state is one for all sides
    shadow: f32,                    // strength, 1 is the shadow of a card
    opacity: f32,                   // of the box with everything in it, 0 to 1; not set: 1 (Layout.fade)
    states: [PartState]BoxPaint,    // the border of FOCUS is the ring outside of the box; without one only the outer box of a widget has a ring
}

TextStyle :: struct {
    face: PartFace,
    align: PartAlignX,
    auto_margin: PartEdges,
    align_self: PartAlignSelf,      // stretched it is as wide as its column, and `align` places the lines in that
    wrap: PartTextWrap,             // not set: what the call of UiText says
    zero: PartFields,               // only MARGIN, AUTO_MARGIN and LETTER_SPACING
    margin: Padding,
    size: f32,                      // not set: the font size of the style
    line_height: f32,               // from one line to the next, in sizes of the text (`line-height: 1.5` of CSS), not set: 1
    letter_spacing: f32,            // pixels of free room after every letter, below zero they move together (`letter-spacing`)
    ink: Paint,
    states: [PartState]Paint,
}

IconStyle :: struct {
    auto_margin: PartEdges,
    align_self: PartAlignSelf,
    zero: PartFields,               // only MARGIN and AUTO_MARGIN
    margin: Padding,
    size: f32,
    ink: Paint,
    states: [PartState]Paint,
}

ButtonStyle :: struct {
    box: BoxStyle,
    icon: IconStyle,
    label: TextStyle,
}

// A style of a part and what it falls back to
BoxPart :: struct { own, base: ^BoxStyle }
TextPart :: struct { own, base: ^TextStyle }
IconPart :: struct { own, base: ^IconStyle }

// The looks a button gets by the tags around it (UiTagged): "primary", "danger"...
ButtonVariant :: enum u8 { PLAIN, DANGER, PRIMARY, SECONDARY, OUTLINE, GHOST }

@(private, rodata)
VARIANT_NAMES := [ButtonVariant]string{.PLAIN = "", .DANGER = "danger", .PRIMARY = "primary", .SECONDARY = "secondary", .OUTLINE = "outline", .GHOST = "ghost"}

// The shared styles of the widgets, one table in a Style (`style.parts`)
PartStyles :: struct {
    kinds: bit_set[StyleKind; u128],            // the widgets that are made of parts in this style. A style with a proc of its own for a whole widget takes its kind out: the widget is one element again
    button: [ButtonVariant]ButtonStyle,
    toggle: ToggleStyle,
    radio: RadioStyle,
    slider: [BarVariant]SliderStyle,
    progress: [BarVariant]ProgressStyle,
    row: RowStyle,                              // UiSelectable
    option: RowStyle,                           // of a list that opens
    dropdown: DropdownStyle,
    tab: TabStyle,
    collapsing: CollapsingStyle,
    tree_node: CollapsingStyle,
    menu: MenuStyle,                            // a title in a bar
    submenu: MenuStyle,                         // an entry that opens another menu
    menu_item: MenuItemStyle,
    window_title: WindowTitleStyle,
    // boxes that are looked up when they are drawn: also the ones a program declares by their kind have these
    panel: [PanelVariant]BoxStyle,
    separator: BoxStyle,
    menu_bar: BoxStyle,
    field: BoxStyle,                            // of a text field and a text area; the text in it is drawn by the style
    layouts: WidgetLayouts,
}

// Layout functions of the program in place of the ones of the library, for every widget of a kind; nil: the one of the library. The widget keeps its behavior and gives its layout the same state:
//
//     //ui:shared
//     SharedStyles :: proc(parts: ^ui.PartStyles) {
//         parts.layouts.toggle = ToggleLayout             // proc(ctx: ^ui.Context, s: ^ui.ToggleState) of the program
//     }
//
// Such a function declares one UiWidget with the parts inside, and never the widget it is the layout of: that would not end.
WidgetLayouts :: struct {
    button: proc(ctx: ^Context, s: ^ButtonState),
    toggle: proc(ctx: ^Context, s: ^ToggleState),
    radio: proc(ctx: ^Context, s: ^RadioState),
    slider: proc(ctx: ^Context, s: ^SliderState),
    progress: proc(ctx: ^Context, s: ^ProgressState),
    row: proc(ctx: ^Context, s: ^RowState),                     // UiSelectable and the options of a list
    dropdown: proc(ctx: ^Context, s: ^DropdownState),
    tab: proc(ctx: ^Context, s: ^TabState),
    collapsing: proc(ctx: ^Context, s: ^CollapsingState),       // also the nodes of a tree
    menu: proc(ctx: ^Context, s: ^MenuState),                   // a title in a bar and an entry that opens another menu
    menu_item: proc(ctx: ^Context, s: ^MenuItemState),
    window_title: proc(ctx: ^Context, s: ^WindowTitleState),
}

@(private)
layoutOr :: #force_inline proc(own: proc(ctx: ^Context, s: ^$S), library: proc(ctx: ^Context, s: ^S)) -> proc(ctx: ^Context, s: ^S) {
    return own if own != nil else library
}

// A panel by its name and its tags: "tooltip", "menu"... and the tag "popup" are raised, the tag "bubble" (with "mine") is a message of a chat, "code" a block of code
PanelVariant :: enum u8 { CARD, RAISED, BUBBLE, BUBBLE_MINE, CODE }

// Which of the panel styles a panel has
PanelVariantOf :: proc(info: ^DrawInfo) -> PanelVariant {
    if DrawInfoHasTag(info, "bubble") { return .BUBBLE_MINE if DrawInfoHasTag(info, "mine") else .BUBBLE }
    switch info.name {
    case "code": return .CODE
    case "tooltip", "dropdown", "combo", "menu", "drag": return .RAISED
    }
    return .RAISED if DrawInfoHasTag(info, "popup") else .CARD
}

// What a part tells the style proc about itself (DrawInfo.part)
PartInfo :: struct {
    owner: Id,                      // the widget it is a part of (0: none): the pointer, the press and the focus are the ones of that widget
    own: rawptr,                    // ^BoxStyle, ^TextStyle or ^IconStyle by the kind of the command
    base: rawptr,
}

// ------------------------------------------------------------------------------------------------------------------------
// Looking a value up

PaintIsSet :: proc "contextless" (paint: Paint) -> bool {
    return paint.role != .INHERIT || paint.color != {}
}

// The first paint that is set
PaintFirst :: proc "contextless" (own: Paint, base: Paint, default: Paint = {}) -> Paint {
    if PaintIsSet(own) { return own }
    if PaintIsSet(base) { return base }
    return default
}

// The style of a box with every field looked up (`defaults` for what nobody set). The states are looked up one by one.
BoxResolve :: proc(part: BoxPart, defaults: BoxStyle) -> BoxStyle {
    result: BoxStyle = defaults
    if part.base != nil { boxOver(&result, part.base) }
    if part.own != nil { boxOver(&result, part.own) }
    return result
}

@(private)
boxOver :: proc(result: ^BoxStyle, over: ^BoxStyle) {
    if over.direction != .INHERIT { result.direction = over.direction }
    if over.align_x != .INHERIT { result.align_x = over.align_x }
    if over.align_y != .INHERIT { result.align_y = over.align_y }
    if over.spread != .INHERIT { result.spread = over.spread }
    if over.wrap != .INHERIT { result.wrap = over.wrap }
    if over.align_lines != .INHERIT { result.align_lines = over.align_lines }
    if over.stretch != .INHERIT { result.stretch = over.stretch }
    if over.align_self != .INHERIT { result.align_self = over.align_self }
    if over.auto_margin != {} || .AUTO_MARGIN in over.zero { result.auto_margin = over.auto_margin }
    if over.place != .INHERIT { result.place = over.place }
    if over.anchor != .INHERIT { result.anchor = over.anchor }
    if over.corner != .INHERIT { result.corner = over.corner }
    if over.ring != .INHERIT { result.ring = over.ring }
    if over.edges != {} { result.edges = over.edges }
    if over.opacity != 0 || .OPACITY in over.zero { result.opacity = over.opacity }
    if over.width != {} || .WIDTH in over.zero { result.width = over.width }
    if over.height != {} || .HEIGHT in over.zero { result.height = over.height }
    if over.padding != {} || .PADDING in over.zero { result.padding = over.padding }
    if over.margin != {} || .MARGIN in over.zero { result.margin = over.margin }
    // as in CSS a gap is one for both ways: it goes over the one of the lines in the style below it
    if over.gap != 0 || .GAP in over.zero { result.gap, result.line_gap = over.gap, 0 }
    if over.line_gap != 0 || .LINE_GAP in over.zero { result.line_gap = over.line_gap }
    // one number for all sides goes over the four of the style below it, and the other way round
    if over.border_width != 0 || .BORDER_WIDTH in over.zero { result.border_width, result.border_widths = over.border_width, {} }
    if over.border_widths != {} {
        result.border_widths = over.border_widths
        if over.edges == {} { result.edges = {} }
    }
    if over.radius != 0 || .RADIUS in over.zero { result.radius, result.radii = over.radius, {} }
    if over.radii != {} { result.radii = over.radii }
    if over.shadow != 0 || .SHADOW in over.zero { result.shadow = over.shadow }
    if PaintIsSet(over.fill) { result.fill = over.fill }
    // a color for the border is one for all its sides, in the same style the sides go before it
    if PaintIsSet(over.border) { result.border, result.border_colors = over.border, {} }
    if over.border_colors != {} {
        sides, above: ^[PartEdge]Paint = cast(^[PartEdge]Paint)&result.border_colors, cast(^[PartEdge]Paint)&over.border_colors
        for paint, side in above { if PaintIsSet(paint) { sides[side] = paint } }
    }
    if PaintIsSet(over.wash) { result.wash = over.wash }
    for state in PartState {
        if PaintIsSet(over.states[state].fill) { result.states[state].fill = over.states[state].fill }
        if PaintIsSet(over.states[state].border) { result.states[state].border = over.states[state].border }
        if PaintIsSet(over.states[state].wash) { result.states[state].wash = over.states[state].wash }
    }
}

TextResolve :: proc(part: TextPart, defaults: TextStyle) -> TextStyle {
    result: TextStyle = defaults
    for over in ([2]^TextStyle{part.base, part.own}) {
        if over == nil { continue }
        if over.face != .INHERIT { result.face = over.face }
        if over.align != .INHERIT { result.align = over.align }
        if over.margin != {} || .MARGIN in over.zero { result.margin = over.margin }
        if over.auto_margin != {} || .AUTO_MARGIN in over.zero { result.auto_margin = over.auto_margin }
        if over.size != 0 { result.size = over.size }
        if over.wrap != .INHERIT { result.wrap = over.wrap }
        if over.align_self != .INHERIT { result.align_self = over.align_self }
        if over.line_height != 0 { result.line_height = over.line_height }
        if over.letter_spacing != 0 || .LETTER_SPACING in over.zero { result.letter_spacing = over.letter_spacing }
        if PaintIsSet(over.ink) { result.ink = over.ink }
        for state in PartState {
            if PaintIsSet(over.states[state]) { result.states[state] = over.states[state] }
        }
    }
    return result
}

IconResolve :: proc(part: IconPart, defaults: IconStyle) -> IconStyle {
    result: IconStyle = defaults
    for over in ([2]^IconStyle{part.base, part.own}) {
        if over == nil { continue }
        if over.margin != {} || .MARGIN in over.zero { result.margin = over.margin }
        if over.auto_margin != {} || .AUTO_MARGIN in over.zero { result.auto_margin = over.auto_margin }
        if over.size != 0 { result.size = over.size }
        if over.align_self != .INHERIT { result.align_self = over.align_self }
        if PaintIsSet(over.ink) { result.ink = over.ink }
        for state in PartState {
            if PaintIsSet(over.states[state]) { result.states[state] = over.states[state] }
        }
    }
    return result
}

// What a style says about the layout, over what is there
@(private)
layoutOver :: proc(layout: ^Layout, over: ^BoxStyle) {
    switch over.direction {
    case .INHERIT:
    case .VERTICAL: layout.direction = .TOP_TO_BOTTOM
    case .HORIZONTAL: layout.direction = .LEFT_TO_RIGHT
    }
    switch over.align_x {
    case .INHERIT:
    case .LEFT: layout.align.x = .LEFT
    case .CENTER: layout.align.x = .CENTER
    case .RIGHT: layout.align.x = .RIGHT
    }
    switch over.align_y {
    case .INHERIT:
    case .TOP: layout.align.y = .TOP
    case .CENTER: layout.align.y = .CENTER
    case .BOTTOM: layout.align.y = .BOTTOM
    }
    switch over.spread {
    case .INHERIT:
    case .TOGETHER: layout.spread = .NONE
    case .BETWEEN: layout.spread = .BETWEEN
    case .AROUND: layout.spread = .AROUND
    case .EVENLY: layout.spread = .EVENLY
    }
    if over.wrap != .INHERIT { layout.wrap = over.wrap == .YES }
    if over.align_lines != .INHERIT { layout.align_lines = AlignLines(int(over.align_lines) - 1) }
    if over.stretch != .INHERIT { layout.stretch = over.stretch == .YES }
    if over.place != .INHERIT { layout.aside = over.place == .ASIDE }
    if over.align_self != .INHERIT { layout.align_self = alignSelfOf(over.align_self) }
    if over.auto_margin != {} || .AUTO_MARGIN in over.zero { layout.auto_margin = over.auto_margin }
    if over.width != {} || .WIDTH in over.zero { layout.size.width = over.width }
    if over.height != {} || .HEIGHT in over.zero { layout.size.height = over.height }
    if over.padding != {} || .PADDING in over.zero { layout.padding = over.padding }
    if over.margin != {} || .MARGIN in over.zero { layout.margin = over.margin }
    if over.gap != 0 || .GAP in over.zero { layout.gap, layout.line_gap = over.gap, 0 }
    if over.line_gap != 0 || .LINE_GAP in over.zero { layout.line_gap = over.line_gap if over.line_gap != 0 else -1 }
    if over.opacity != 0 || .OPACITY in over.zero { layout.fade = 1 - clamp(over.opacity, 0, 1) }
}

// Puts what a style sets over another one of its type: how a program changes a shared style and keeps the rest of it. For the start of the program (it goes over the fields by reflection):
//
//     //ui:shared
//     SharedStyles :: proc(parts: ^ui.PartStyles) {
//         ui.UiStyleOver(&parts.button[.PRIMARY], &PRIMARY)
//     }
UiStyleOver :: proc(under: ^$T, over: ^T) {
    StyleOver(under, over, T)
}

// The same for a type that is known only while the program runs
StyleOver :: proc(under: rawptr, over: rawptr, type: typeid) {
    styleOver(under, over, type_info_of(type))
}

@(private)
styleOver :: proc(under: rawptr, over: rawptr, info: ^runtime.Type_Info) {
    switch info.id {
    case BoxStyle:
        box, above: ^BoxStyle = cast(^BoxStyle)under, cast(^BoxStyle)over
        zero: PartFields = box.zero
        // a value over a zero that was meant takes its mark away
        if above.width != {} { zero -= {.WIDTH} }
        if above.height != {} { zero -= {.HEIGHT} }
        if above.padding != {} { zero -= {.PADDING} }
        if above.margin != {} { zero -= {.MARGIN} }
        if above.auto_margin != {} { zero -= {.AUTO_MARGIN} }
        if above.gap != 0 { zero -= {.GAP} }
        if above.gap != 0 || .GAP in above.zero || above.line_gap != 0 { zero -= {.LINE_GAP} }
        if above.border_width != 0 || above.border_widths != {} { zero -= {.BORDER_WIDTH} }
        if above.radius != 0 || above.radii != {} { zero -= {.RADIUS} }
        if above.opacity != 0 { zero -= {.OPACITY} }
        if above.shadow != 0 { zero -= {.SHADOW} }
        boxOver(box, above)
        box.zero = zero + above.zero
        return
    case TextStyle:
        text, above: ^TextStyle = cast(^TextStyle)under, cast(^TextStyle)over
        zero: PartFields = text.zero - ({.MARGIN} if above.margin != {} else {}) - ({.AUTO_MARGIN} if above.auto_margin != {} else {}) - ({.LETTER_SPACING} if above.letter_spacing != 0 else {}) + above.zero
        text^ = TextResolve({above, nil}, text^)
        text.zero = zero
        return
    case IconStyle:
        icon, above: ^IconStyle = cast(^IconStyle)under, cast(^IconStyle)over
        zero: PartFields = icon.zero - ({.MARGIN} if above.margin != {} else {}) - ({.AUTO_MARGIN} if above.auto_margin != {} else {}) + above.zero
        icon^ = IconResolve({above, nil}, icon^)
        icon.zero = zero
        return
    }
    if structure, is_struct := runtime.type_info_base(info).variant.(^runtime.Type_Info_Struct); is_struct {
        for i in 0 ..< int(structure.field_count) {
            styleOver(rawptr(uintptr(under) + structure.offsets[i]), rawptr(uintptr(over) + structure.offsets[i]), structure.types[i])
        }
        return
    }
    for value in (cast([^]u8)over)[:info.size] {
        if value == 0 { continue }
        runtime.mem_copy(under, over, info.size)
        break
    }
}

// A part that is only there for the layout: a box without a fill, a border or a shadow in any state. What picks an element by the pointer looks through it
UiPartIsEmpty :: proc(info: ^DrawInfo) -> bool {
    if info.kind != .PART_BOX { return false }
    style: BoxStyle = BoxResolve({cast(^BoxStyle)info.part.own, cast(^BoxStyle)info.part.base}, {})
    if PaintIsSet(style.fill) || PaintIsSet(style.border) || PaintIsSet(style.wash) || style.shadow > 0 { return false }
    for state in style.states {
        if PaintIsSet(state.fill) || PaintIsSet(state.border) || PaintIsSet(state.wash) { return false }
    }
    return true
}

@(private)
alignSelfOf :: #force_inline proc(value: PartAlignSelf) -> AlignSelf { return AlignSelf(max(int(value) - 1, 0)) }

// The size and the margin a style gives an element that has no children: the line, a text field. `size` is what the caller asked for, it wins.
@(private)
layoutAlone :: proc(layout: ^Layout, size: Size, part: BoxPart) {
    for over in ([2]^BoxStyle{part.base, part.own}) {
        if over == nil { continue }
        if size.width == {} && over.width != {} { layout.size.width = over.width }
        if size.height == {} && over.height != {} { layout.size.height = over.height }
        if over.margin != {} || .MARGIN in over.zero { layout.margin = over.margin }
        if over.auto_margin != {} || .AUTO_MARGIN in over.zero { layout.auto_margin = over.auto_margin }
        if over.align_self != .INHERIT { layout.align_self = alignSelfOf(over.align_self) }
        if over.opacity != 0 || .OPACITY in over.zero { layout.fade = 1 - clamp(over.opacity, 0, 1) }
    }
}

// The widget and its flags that an element declared now is a part of
@(private)
partScope :: proc(ctx: ^Context) -> (owner: Id, flags: Flags) {
    if ctx.overflow || ctx.open_count == 0 { return }
    draw: ^DrawInfo = &ctx.elements[ctx.open_stack[ctx.open_count - 1]].decl.draw
    return draw.part.owner, draw.flags
}

// ------------------------------------------------------------------------------------------------------------------------
// The elements of a layout function

// Out of the flow of its parent, when a style says so
@(private)
boxAbsolute :: proc(part: BoxPart) -> Absolute {
    place: PartPlace
    anchor: PartAnchor
    if part.base != nil { place, anchor = part.base.place, part.base.anchor }
    if part.own != nil {
        if part.own.place != .INHERIT { place = part.own.place }
        if part.own.anchor != .INHERIT { anchor = part.own.anchor }
    }
    if place != .OVER { return {} }
    return {enabled = true, anchor = .LEFT_TOP if anchor == .INHERIT else AttachPoint(int(anchor) - 1)}
}

// A box with children: a column unless its style says otherwise, nothing drawn unless its style has a fill, a border or a shadow. `base` is for the parts of a widget.
// `size` is a size that changes while the program runs (the fill of a bar): it wins over the styles.
@(deferred_in = UiContainerEnd)
UiContainer :: proc(ctx: ^Context, name: string, style: ^BoxStyle = nil, base: ^BoxStyle = nil, size: Size = {}) -> bool {
    return UiContainerOpen(ctx, name, style, base, size)
}

// UiContainer without the close at the end of the block: an ElementClose has to follow its children
UiContainerOpen :: proc(ctx: ^Context, name: string, style: ^BoxStyle = nil, base: ^BoxStyle = nil, size: Size = {}) -> bool {
    owner, flags := partScope(ctx)
    id: Id = UiId(ctx, name) if name != "" else 0
    element: ^Element = elementTake(ctx)
    if element == nil { return false }
    // written where it stays (elementTake)
    decl: ^Decl = &element.decl
    decl^ = {}
    decl.id = id
    layout: ^Layout = &decl.layout
    layout.exact = true
    if base != nil { layoutOver(layout, base) }
    if style != nil { layoutOver(layout, style) }
    if size.width != {} { layout.size.width = size.width }
    if size.height != {} { layout.size.height = size.height }
    decl.absolute = boxAbsolute({style, base})
    decl.draw.kind, decl.draw.name, decl.draw.flags = .PART_BOX, IdSplitName(name), flags
    decl.draw.part = {owner, style, base}
    return elementOpened(ctx, element)
}

UiContainerEnd :: proc(ctx: ^Context, name: string, style: ^BoxStyle = nil, base: ^BoxStyle = nil, size: Size = {}) {
    ElementClose(ctx)
}

// A text with a style. `name` tells it apart in the source and in the editor, it is no id: a text has no state.
UiText :: proc(ctx: ^Context, name: string, text: string, style: ^TextStyle = nil, base: ^TextStyle = nil, wrap: TextWrap = .NONE) {
    owner, flags := partScope(ctx)
    size, line_height, letter_spacing: f32
    face: PartFace
    align: PartAlignX
    breaks: PartTextWrap
    margin: Padding
    auto_margin: PartEdges
    align_self: AlignSelf
    for over in ([2]^TextStyle{base, style}) {
        if over == nil { continue }
        if over.size != 0 { size = over.size }
        if over.face != .INHERIT { face = over.face }
        if over.align != .INHERIT { align = over.align }
        if over.wrap != .INHERIT { breaks = over.wrap }
        if over.line_height != 0 { line_height = over.line_height }
        if over.letter_spacing != 0 || .LETTER_SPACING in over.zero { letter_spacing = over.letter_spacing }
        if over.margin != {} || .MARGIN in over.zero { margin = over.margin }
        if over.auto_margin != {} || .AUTO_MARGIN in over.zero { auto_margin = over.auto_margin }
        if over.align_self != .INHERIT { align_self = alignSelfOf(over.align_self) }
    }
    text_align: TextAlign
    switch align {
    case .INHERIT, .LEFT: text_align = .LEFT
    case .CENTER: text_align = .CENTER
    case .RIGHT: text_align = .RIGHT
    }
    text_wrap: TextWrap = wrap
    switch breaks {
    case .INHERIT:
    case .NO: text_wrap = .NONE
    case .WORDS: text_wrap = .WORDS
    case .DOTS: text_wrap = .TRUNCATE
    }
    if line_height != 0 { line_height *= size if size > 0 else (ctx.style.metrics.font_size if ctx.style != nil else 16) }
    // the measure proc knows the face by the tags of the text
    tags: int = ctx.tag_count
    switch face {
    case .INHERIT, .REGULAR:
    case .STRONG: tagPush(ctx, ctx.face_tags[.STRONG])
    case .ITALIC: tagPush(ctx, ctx.face_tags[.ITALIC])
    case .MONO: tagPush(ctx, ctx.face_tags[.MONO])
    case .MONO_STRONG:
        tagPush(ctx, ctx.face_tags[.MONO])
        tagPush(ctx, ctx.face_tags[.STRONG])
    }
    TextOpen(ctx, text, {font_size = size, line_height = line_height, letter_spacing = letter_spacing, wrap = text_wrap, align = text_align, kind = .PART_TEXT, part = {owner, style, base}, margin = margin, auto_margin = auto_margin, align_self = align_self, flags = flags})
    ctx.tag_count = tags
}

// An icon with a style
UiPicture :: proc(ctx: ^Context, name: string, icon: Icon, style: ^IconStyle = nil, base: ^IconStyle = nil) {
    owner, flags := partScope(ctx)
    side: f32 = ctx.style.metrics.font_size
    if base != nil && base.size != 0 { side = base.size }
    if style != nil && style.size != 0 { side = style.size }
    margin: Padding
    auto_margin: PartEdges
    align_self: AlignSelf
    if base != nil { margin, auto_margin, align_self = base.margin, base.auto_margin, alignSelfOf(base.align_self) }
    if style != nil && style.align_self != .INHERIT { align_self = alignSelfOf(style.align_self) }
    if style != nil && (style.margin != {} || .MARGIN in style.zero) { margin = style.margin }
    if style != nil && (style.auto_margin != {} || .AUTO_MARGIN in style.zero) { auto_margin = style.auto_margin }
    ElementOpen(ctx, {
        layout = {size = {Fixed(side), Fixed(side)}, margin = margin, auto_margin = auto_margin, align_self = align_self},
        draw = {kind = .PART_ICON, icon = icon, font_size = side, flags = flags, part = {owner, style, base}},
    })
    ElementClose(ctx)
}

// What a widget knows of itself before its layout function runs
WidgetPart :: struct {
    id: Id,
    kind: StyleKind,
    name: string,
    size: Size,                     // what the caller asked for: it wins over the styles
    fallback: Size,                 // when neither the caller nor a style says
    disabled: bool,
    flags: Flags,
    cursor: Cursor,
    no_focus: bool,                 // the pointer only
    passive: bool,                  // it only shows something: the pointer and the keyboard pass it
    // what a screen reader and a script read of it (DrawInfo)
    text: string,
    value, actual, minimum, maximum: f32,
}

// Between the parts of a widget whose styles do not say it
WIDGET_GAP :: f32(6)

// The outer box of a widget: it takes the pointer, and everything declared inside is a part of the widget
@(deferred_in = UiWidgetEnd)
UiWidget :: proc(ctx: ^Context, widget: ^WidgetPart, box: BoxPart) -> bool {
    metrics: ^Metrics = &ctx.style.metrics
    element: ^Element = elementTake(ctx)
    if element == nil { return false }
    decl: ^Decl = &element.decl
    decl^ = {}
    decl.id = widget.id
    layout: ^Layout = &decl.layout
    layout.size, layout.padding, layout.gap, layout.exact = widget.fallback, {metrics.padding.x, metrics.padding.x, 0, 0}, WIDGET_GAP, true
    if box.base != nil { layoutOver(layout, box.base) }
    if box.own != nil { layoutOver(layout, box.own) }
    if widget.size.width != {} { layout.size.width = widget.size.width }
    if widget.size.height != {} { layout.size.height = widget.size.height }
    // a row that takes the width of its list: a long label must not make the list wider than its place
    layout.narrow = layout.size.width.kind == .GROW || layout.size.width.kind == .PERCENT
    decl.absolute = boxAbsolute(box)
    if !widget.disabled && !widget.passive { decl.hit = {.INTERACTIVE, .NO_FOCUS} if widget.no_focus else {.INTERACTIVE} }
    if widget.kind == .SLIDER { decl.hit += {.HOVER} }          // its name may be cut short, also when it is disabled
    decl.cursor = widget.cursor
    draw: ^DrawInfo = &decl.draw
    draw.kind, draw.name, draw.text, draw.font_size, draw.flags = widget.kind, widget.name, widget.text, metrics.font_size, widget.flags
    if widget.disabled || ctx.disabled_depth > 0 { draw.flags += {.DISABLED} }
    draw.part = {widget.id, box.own, box.base}
    draw.value, draw.actual, draw.minimum, draw.maximum = widget.value, widget.actual, widget.minimum, widget.maximum
    return elementOpened(ctx, element)
}

UiWidgetEnd :: proc(ctx: ^Context, widget: ^WidgetPart, box: BoxPart) {
    ElementClose(ctx)
}

// ------------------------------------------------------------------------------------------------------------------------
// The button

ButtonState :: struct {
    widget: WidgetPart,
    text: string,
    icon: Icon,
    box: BoxPart,
    picture: IconPart,
    label: TextPart,
}

//ui:layout
ButtonLayout :: proc(ctx: ^Context, s: ^ButtonState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if s.icon != .NONE { UiPicture(ctx, "icon", s.icon, s.picture.own, s.picture.base) }
        if s.text != "" { UiText(ctx, "label", s.text, s.label.own, s.label.base) }
    }
}

// Fills the state of a button from its call. `variant` is found from the tags around it.
@(private)
buttonStateMake :: proc(ctx: ^Context, id: Id, text: string, size: Size, disabled: bool, icon: Icon, style: ^ButtonStyle) -> ButtonState {
    shared: ^ButtonStyle = &ctx.style.parts.button[buttonVariant(ctx)]
    state: ButtonState = {
        widget = {id = id, kind = .BUTTON, name = text, size = size, fallback = {{}, Fit(UiControlHeight(ctx))}, disabled = disabled},
        text = text,
        icon = icon,
        box = {base = &shared.box},
        picture = {base = &shared.icon},
        label = {base = &shared.label},
    }
    // an icon alone is a square
    if icon != .NONE && text == "" { state.widget.fallback.width = Fixed(UiControlHeight(ctx)) }
    if style != nil { state.box.own, state.picture.own, state.label.own = &style.box, &style.icon, &style.label }
    return state
}

@(private)
buttonVariant :: proc(ctx: ^Context) -> ButtonVariant {
    if ctx.tag_count == 0 { return .PLAIN }
    for name, variant in VARIANT_NAMES {
        if variant == .PLAIN { continue }
        wanted: Id = IdFromString(name)
        for i in 0 ..< min(ctx.tag_count, DRAW_TAGS) {
            if ctx.tag_stack[ctx.tag_count - 1 - i] == wanted { return variant }
        }
    }
    return .PLAIN
}
