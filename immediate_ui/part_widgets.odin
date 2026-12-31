package ui

// The base widgets as parts, after the pattern of the button (part_style.odin): a `...Style` with a style for each part, a `...State` with all the layout reads, a `//ui:layout` proc that
// declares the parts, and a private proc that fills the state from the call. The behavior stays in the widget (widgets.odin, widgets_more.odin).

// The looks of a bar by the tag around it: "thin" is a line without texts
BarVariant :: enum u8 { PLAIN, THIN }

@(private)
barVariant :: proc(ctx: ^Context) -> BarVariant {
    if ctx.tag_count == 0 { return .PLAIN }
    wanted: Id = IdFromString("thin")
    for i in 0 ..< min(ctx.tag_count, DRAW_TAGS) {
        if ctx.tag_stack[ctx.tag_count - 1 - i] == wanted { return .THIN }
    }
    return .PLAIN
}

// The number of a size that is fixed, by the caller or by a style, else `fallback`
@(private)
fixedOr :: proc(own: SizingAxis, base: SizingAxis, fallback: f32) -> f32 {
    if own.kind == .FIXED { return own.min }
    if own == {} && base.kind == .FIXED { return base.min }
    return fallback
}

// ------------------------------------------------------------------------------------------------------------------------
// The check box

ToggleStyle :: struct {
    box: BoxStyle,          // the row: mark and name
    mark: BoxStyle,
    check: IconStyle,       // in the mark while it is on
    label: TextStyle,
}

ToggleState :: struct {
    widget: WidgetPart,
    text: string,
    on: bool,
    box, mark: BoxPart,
    check: IconPart,
    label: TextPart,
}

//ui:layout
ToggleLayout :: proc(ctx: ^Context, s: ^ToggleState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if UiContainer(ctx, "mark", s.mark.own, s.mark.base) {
            if s.on { UiPicture(ctx, "check", .CHECK, s.check.own, s.check.base) }
        }
        if s.text != "" { UiText(ctx, "label", s.text, s.label.own, s.label.base) }
    }
}

@(private)
toggleStateMake :: proc(ctx: ^Context, id: Id, text: string, on: bool, size: Size, disabled: bool, flags: Flags, style: ^ToggleStyle) -> ToggleState {
    shared: ^ToggleStyle = &ctx.style.parts.toggle
    number: f32 = 1 if on else 0
    state: ToggleState = {
        widget = {
            id = id, kind = .TOGGLE, name = text, size = size, fallback = {{}, Fit(ctx.style.metrics.control_height)}, disabled = disabled, flags = flags,
            value = number, actual = number, maximum = 1,
        },
        text = text,
        on = on,
        box = {base = &shared.box},
        mark = {base = &shared.mark},
        check = {base = &shared.check},
        label = {base = &shared.label},
    }
    if style != nil { state.box.own, state.mark.own, state.check.own, state.label.own = &style.box, &style.mark, &style.check, &style.label }
    return state
}

// ------------------------------------------------------------------------------------------------------------------------
// The radio button

RadioStyle :: struct {
    box: BoxStyle,
    mark: BoxStyle,
    dot: BoxStyle,          // in the mark of the chosen one
    label: TextStyle,
}

RadioState :: struct {
    widget: WidgetPart,
    text: string,
    on: bool,
    box, mark, dot: BoxPart,
    label: TextPart,
}

//ui:layout
RadioLayout :: proc(ctx: ^Context, s: ^RadioState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if UiContainer(ctx, "mark", s.mark.own, s.mark.base) {
            if s.on {
                if UiContainer(ctx, "dot", s.dot.own, s.dot.base) {}
            }
        }
        if s.text != "" { UiText(ctx, "label", s.text, s.label.own, s.label.base) }
    }
}

@(private)
radioStateMake :: proc(ctx: ^Context, id: Id, text: string, on: bool, size: Size, style: ^RadioStyle) -> RadioState {
    shared: ^RadioStyle = &ctx.style.parts.radio
    state: RadioState = {
        widget = {id = id, kind = .RADIO, name = text, size = size, fallback = {{}, Fit(ctx.style.metrics.control_height)}, flags = {.ON} if on else {}},
        text = text,
        on = on,
        box = {base = &shared.box},
        mark = {base = &shared.mark},
        dot = {base = &shared.dot},
        label = {base = &shared.label},
    }
    if style != nil { state.box.own, state.mark.own, state.dot.own, state.label.own = &style.box, &style.mark, &style.dot, &style.label }
    return state
}

// ------------------------------------------------------------------------------------------------------------------------
// The slider

SliderStyle :: struct {
    box: BoxStyle,
    room: BoxStyle,         // where the fill and the knob move
    fill: BoxStyle,         // as wide as the value
    grip: BoxStyle,         // no width of its own, at the end of the fill: the knob is centered on it
    knob: BoxStyle,
    label: TextStyle,
    end: BoxStyle,          // over the whole slider, with the number at its right end
    value: TextStyle,
}

SliderState :: struct {
    widget: WidgetPart,
    label_text: string,     // "" for the look without texts
    value_text: string,
    fill_size: Size,
    knob_size: Size,        // set when the slider is not as high as its style thinks
    box, room, fill, grip, knob, end: BoxPart,
    label, value: TextPart,
}

//ui:layout
SliderLayout :: proc(ctx: ^Context, s: ^SliderState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if UiContainer(ctx, "room", s.room.own, s.room.base) {
            if UiContainer(ctx, "fill", s.fill.own, s.fill.base, s.fill_size) {}
            if UiContainer(ctx, "grip", s.grip.own, s.grip.base) {
                if UiContainer(ctx, "knob", s.knob.own, s.knob.base, s.knob_size) {}
            }
        }
        if s.label_text != "" { UiText(ctx, "label", s.label_text, s.label.own, s.label.base) }
        if s.value_text != "" {
            if UiContainer(ctx, "end", s.end.own, s.end.base) { UiText(ctx, "value", s.value_text, s.value.own, s.value.base) }
        }
    }
}

@(private)
sliderStateMake :: proc(ctx: ^Context, widget: WidgetPart, style: ^SliderStyle) -> SliderState {
    variant: BarVariant = barVariant(ctx)
    shared: ^SliderStyle = &ctx.style.parts.slider[variant]
    metrics: ^Metrics = &ctx.style.metrics
    state: SliderState = {
        widget = widget,
        box = {base = &shared.box},
        room = {base = &shared.room},
        fill = {base = &shared.fill},
        grip = {base = &shared.grip},
        knob = {base = &shared.knob},
        end = {base = &shared.end},
        label = {base = &shared.label},
        value = {base = &shared.value},
    }
    state.widget.fallback = {Fit(metrics.control_width), Fit(metrics.control_height)}
    if style != nil {
        state.box.own, state.room.own, state.fill.own, state.grip.own, state.knob.own = &style.box, &style.room, &style.fill, &style.grip, &style.knob
        state.end.own, state.label.own, state.value.own = &style.end, &style.label, &style.value
    }
    knob: f32 = fixedOr(style.knob.width if style != nil else {}, shared.knob.width, 16)
    height: f32 = widget.size.height.min if widget.size.height.kind == .FIXED else metrics.control_height
    margin: f32 = 0                                     // between the knob and the ends of the room
    if variant == .PLAIN {
        margin = 4
        state.label_text, state.value_text = widget.name, widget.text
    }
    if height != metrics.control_height {
        // a low or a high slider: the knob follows it
        fitting: f32 = max(height - 10, 8) if variant == .PLAIN else min(height, knob)
        if fitting != knob {
            knob = fitting
            state.knob_size = {Fixed(knob), Fixed(knob)}
        }
    }
    // the fill ends under the middle of the knob, which is where the pointer is; the knob stays whole inside of the room at both ends
    state.fill_size.width = {kind = .PERCENT, percent = widget.value, min = knob * 0.5 + margin, rest = knob * 0.5 + margin}
    return state
}

// ------------------------------------------------------------------------------------------------------------------------
// The progress bar

ProgressStyle :: struct {
    box: BoxStyle,
    track: BoxStyle,
    fill: BoxStyle,
    label: TextStyle,
    label_over: TextStyle,  // the name when the fill is under its middle
}

ProgressState :: struct {
    widget: WidgetPart,
    text: string,           // "" for the look without texts
    fill_size: Size,
    box, track, fill: BoxPart,
    label: TextPart,
}

//ui:layout
ProgressLayout :: proc(ctx: ^Context, s: ^ProgressState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if UiContainer(ctx, "track", s.track.own, s.track.base) {
            if s.widget.value > 0 {
                if UiContainer(ctx, "fill", s.fill.own, s.fill.base, s.fill_size) {}
            }
        }
        if s.text != "" { UiText(ctx, "label", s.text, s.label.own, s.label.base) }
    }
}

@(private)
progressStateMake :: proc(ctx: ^Context, widget: WidgetPart, style: ^ProgressStyle) -> ProgressState {
    variant: BarVariant = barVariant(ctx)
    shared: ^ProgressStyle = &ctx.style.parts.progress[variant]
    metrics: ^Metrics = &ctx.style.metrics
    over: bool = widget.value > 0.5
    state: ProgressState = {
        widget = widget,
        box = {base = &shared.box},
        track = {base = &shared.track},
        fill = {base = &shared.fill},
        label = {base = &shared.label_over if over else &shared.label},
    }
    state.widget.fallback = {Fit(metrics.control_width), Fit(metrics.control_height * 0.75)}
    if style != nil {
        state.box.own, state.track.own, state.fill.own = &style.box, &style.track, &style.fill
        state.label.own = &style.label_over if over else &style.label
    }
    height: f32 = widget.size.height.min if widget.size.height.kind == .FIXED else metrics.control_height * 0.75
    if variant == .THIN { height = min(height, fixedOr(style.track.height if style != nil else {}, shared.track.height, height)) }
    // a bar too low for its name has none
    if variant == .PLAIN && height >= metrics.font_size { state.text = widget.name }
    // the fill keeps the round ends of the bar even when it is short
    state.fill_size.width = {kind = .PERCENT, percent = widget.value, min = height}
    return state
}

// ------------------------------------------------------------------------------------------------------------------------
// A row that can be chosen: UiSelectable, an option of a list

RowStyle :: struct {
    box: BoxStyle,
    label: TextStyle,
}

RowState :: struct {
    widget: WidgetPart,
    text: string,
    box: BoxPart,
    label: TextPart,
}

//ui:layout
RowLayout :: proc(ctx: ^Context, s: ^RowState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if s.text != "" { UiText(ctx, "label", s.text, s.label.own, s.label.base) }
    }
}

// Declares a row, made of parts or whole as the style says
@(private)
listRow :: proc(ctx: ^Context, id: Id, kind: StyleKind, text: string, size: Size, flags: Flags, index: f32 = 0, disabled: bool = false, no_focus: bool = false, style: ^RowStyle = nil) {
    if kind in ctx.style.parts.kinds {
        shared: ^RowStyle = &ctx.style.parts.row
        state: RowState = {
            widget = {id = id, kind = kind, name = text, size = size, disabled = disabled, no_focus = no_focus, flags = flags, value = index, actual = index},
            text = text,
            box = {base = &shared.box},
            label = {base = &shared.label},
        }
        // an option starts where the text of its box starts
        if kind == .DROPDOWN_ITEM { state.box.base, state.label.base = &ctx.style.parts.option.box, &ctx.style.parts.option.label }
        if style != nil { state.box.own, state.label.own = &style.box, &style.label }
        layoutOr(ctx.style.parts.layouts.row, RowLayout)(ctx, &state)
        return
    }
    hit: HitKinds = {} if disabled else {.INTERACTIVE}
    if no_focus && !disabled { hit += {.NO_FOCUS} }
    ElementOpen(ctx, {
        id = id,
        layout = {size = size},
        hit = hit,
        draw = {kind = kind, name = text, font_size = ctx.style.metrics.font_size, flags = flags, value = index, actual = index},
    })
    ElementClose(ctx)
}

// ------------------------------------------------------------------------------------------------------------------------
// The box of a list that opens: UiDropdown, UiCombo, UiDropList

DropdownStyle :: struct {
    box: BoxStyle,
    label: TextStyle,       // the chosen option
    end: BoxStyle,          // over the whole box, with the arrow at its right end
    arrow: IconStyle,
}

DropdownState :: struct {
    widget: WidgetPart,
    text: string,
    open: bool,
    box, end: BoxPart,
    label: TextPart,
    arrow: IconPart,
}

//ui:layout
DropdownLayout :: proc(ctx: ^Context, s: ^DropdownState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if s.text != "" { UiText(ctx, "label", s.text, s.label.own, s.label.base) }
        if UiContainer(ctx, "end", s.end.own, s.end.base) {
            UiPicture(ctx, "arrow", .CHEVRON_UP if s.open else .CHEVRON_DOWN, s.arrow.own, s.arrow.base)
        }
    }
}

// Declares the closed box, made of parts or whole as the style says. `width` is what it takes when `size` says nothing
@(private)
dropdownBox :: proc(ctx: ^Context, id: Id, name: string, text: string, size: Size, width: f32, open: bool, disabled: bool, no_focus: bool = false, style: ^DropdownStyle = nil) {
    metrics: ^Metrics = &ctx.style.metrics
    flags: Flags = {.OPEN} if open else {}
    if disabled { flags += {.DISABLED} }
    if .DROPDOWN in ctx.style.parts.kinds {
        shared: ^DropdownStyle = &ctx.style.parts.dropdown
        state: DropdownState = {
            widget = {
                id = id, kind = .DROPDOWN, name = name, text = text, size = size, fallback = {Fit(width), Fit(metrics.control_height)},
                disabled = disabled, no_focus = no_focus, flags = flags, value = 1 if open else 0,
            },
            text = text,
            open = open,
            box = {base = &shared.box},
            end = {base = &shared.end},
            label = {base = &shared.label},
            arrow = {base = &shared.arrow},
        }
        if style != nil { state.box.own, state.end.own, state.label.own, state.arrow.own = &style.box, &style.end, &style.label, &style.arrow }
        layoutOr(ctx.style.parts.layouts.dropdown, DropdownLayout)(ctx, &state)
        return
    }
    hit: HitKinds = {} if disabled else {.INTERACTIVE}
    if no_focus && !disabled { hit += {.NO_FOCUS} }
    ElementOpen(ctx, {
        id = id,
        layout = {size = widgetSize(size, width, metrics.control_height)},
        hit = hit,
        draw = {kind = .DROPDOWN, name = name, text = text, value = 1 if open else 0, font_size = metrics.font_size, flags = flags},
    })
    ElementClose(ctx)
}

// ------------------------------------------------------------------------------------------------------------------------
// A tab

TabStyle :: struct {
    box: BoxStyle,
    label: TextStyle,
    line: BoxStyle,         // under the name of the chosen one
}

TabState :: struct {
    widget: WidgetPart,
    text: string,
    selected: bool,
    box, line: BoxPart,
    label: TextPart,
}

//ui:layout
TabLayout :: proc(ctx: ^Context, s: ^TabState) {
    if UiWidget(ctx, &s.widget, s.box) {
        UiText(ctx, "label", s.text, s.label.own, s.label.base)
        if s.selected {
            if UiContainer(ctx, "line", s.line.own, s.line.base) {}
        }
    }
}

@(private)
tabStateMake :: proc(ctx: ^Context, id: Id, text: string, selected: bool, style: ^TabStyle) -> TabState {
    shared: ^TabStyle = &ctx.style.parts.tab
    state: TabState = {
        widget = {id = id, kind = .TAB, name = text, fallback = {{}, Fixed(ctx.style.metrics.control_height)}, flags = {.SELECTED} if selected else {}},
        text = text,
        selected = selected,
        box = {base = &shared.box},
        line = {base = &shared.line},
        label = {base = &shared.label},
    }
    if style != nil { state.box.own, state.line.own, state.label.own = &style.box, &style.line, &style.label }
    return state
}

// ------------------------------------------------------------------------------------------------------------------------
// The header of a section or a tree node

CollapsingStyle :: struct {
    box: BoxStyle,
    arrow: IconStyle,
    label: TextStyle,
}

CollapsingState :: struct {
    widget: WidgetPart,
    text: string,
    open: bool,
    box: BoxPart,
    arrow: IconPart,
    label: TextPart,
}

//ui:layout
CollapsingLayout :: proc(ctx: ^Context, s: ^CollapsingState) {
    if UiWidget(ctx, &s.widget, s.box) {
        UiPicture(ctx, "arrow", .CHEVRON_DOWN if s.open else .CHEVRON_RIGHT, s.arrow.own, s.arrow.base)
        UiText(ctx, "label", s.text, s.label.own, s.label.base)
    }
}

@(private)
collapsingStateMake :: proc(ctx: ^Context, id: Id, text: string, open: bool, tree: bool) -> CollapsingState {
    shared: ^CollapsingStyle = &ctx.style.parts.tree_node if tree else &ctx.style.parts.collapsing
    return {
        widget = {
            id = id, kind = .COLLAPSING, name = text, fallback = {Grow(), Fixed(ctx.style.metrics.control_height)}, flags = {.OPEN} if open else {},
            actual = 1 if tree else 0,
        },
        text = text,
        open = open,
        box = {base = &shared.box},
        arrow = {base = &shared.arrow},
        label = {base = &shared.label},
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The title of a menu, and an entry of a menu that opens another one

MenuStyle :: struct {
    box: BoxStyle,
    label: TextStyle,
    end: BoxStyle,          // over the whole entry, with the arrow at its right end
    arrow: IconStyle,
}

MenuState :: struct {
    widget: WidgetPart,
    text: string,
    opens_beside: bool,     // an entry of a menu: it has an arrow
    box, end: BoxPart,
    label: TextPart,
    arrow: IconPart,
}

//ui:layout
MenuLayout :: proc(ctx: ^Context, s: ^MenuState) {
    if UiWidget(ctx, &s.widget, s.box) {
        UiText(ctx, "label", s.text, s.label.own, s.label.base)
        if s.opens_beside {
            if UiContainer(ctx, "end", s.end.own, s.end.base) { UiPicture(ctx, "arrow", .CHEVRON_RIGHT, s.arrow.own, s.arrow.base) }
        }
    }
}

@(private)
menuStateMake :: proc(ctx: ^Context, id: Id, text: string, open: bool, top: bool, enabled: bool) -> MenuState {
    metrics: ^Metrics = &ctx.style.metrics
    shared: ^MenuStyle = &ctx.style.parts.menu if top else &ctx.style.parts.submenu
    state: MenuState = {
        widget = {
            id = id, kind = .MENU, name = text, fallback = {{}, Fixed(metrics.control_height)}, disabled = !enabled, flags = {.OPEN} if open else {}, actual = 0 if top else 1,
        },
        text = text,
        opens_beside = !top,
        box = {base = &shared.box},
        end = {base = &shared.end},
        label = {base = &shared.label},
        arrow = {base = &shared.arrow},
    }
    if !top { state.widget.fallback = {Grow(textWidth(ctx, text) + metrics.padding.x * 3), Fixed(metrics.control_height * 0.9)} }
    // inside of a button tag the title is that button
    if top {
        if variant := buttonVariant(ctx); variant != .PLAIN && variant != .GHOST {
            state.box.base, state.label.base = &ctx.style.parts.button[variant].box, &ctx.style.parts.button[variant].label
        }
    }
    return state
}

// ------------------------------------------------------------------------------------------------------------------------
// An entry of a menu

MenuItemStyle :: struct {
    box: BoxStyle,
    slot: BoxStyle,         // the room of the check mark, also when there is none: the names of a menu line up
    check: IconStyle,
    label: TextStyle,
    end: BoxStyle,          // over the whole entry, with the shortcut at its right end
    shortcut: TextStyle,
}

MenuItemState :: struct {
    widget: WidgetPart,
    text: string,
    shortcut_text: string,
    checked: bool,
    box, slot, end: BoxPart,
    check: IconPart,
    label, shortcut: TextPart,
}

//ui:layout
MenuItemLayout :: proc(ctx: ^Context, s: ^MenuItemState) {
    if UiWidget(ctx, &s.widget, s.box) {
        if UiContainer(ctx, "slot", s.slot.own, s.slot.base) {
            if s.checked { UiPicture(ctx, "check", .CHECK, s.check.own, s.check.base) }
        }
        UiText(ctx, "label", s.text, s.label.own, s.label.base)
        if s.shortcut_text != "" {
            if UiContainer(ctx, "end", s.end.own, s.end.base) { UiText(ctx, "shortcut", s.shortcut_text, s.shortcut.own, s.shortcut.base) }
        }
    }
}

@(private)
menuItemStateMake :: proc(ctx: ^Context, id: Id, text: string, shortcut: string, checked: bool, enabled: bool) -> MenuItemState {
    metrics: ^Metrics = &ctx.style.metrics
    shared: ^MenuItemStyle = &ctx.style.parts.menu_item
    return {
        widget = {
            id = id, kind = .MENU_ITEM, name = text, text = shortcut, disabled = !enabled, flags = {.ON} if checked else {},
            fallback = {Grow(textWidth(ctx, text) + textWidth(ctx, shortcut) + metrics.padding.x * 4), Fixed(metrics.control_height * 0.9)},
        },
        text = text,
        shortcut_text = shortcut,
        checked = checked,
        box = {base = &shared.box},
        slot = {base = &shared.slot},
        end = {base = &shared.end},
        check = {base = &shared.check},
        label = {base = &shared.label},
        shortcut = {base = &shared.shortcut},
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The title bar of a window

WindowTitleStyle :: struct {
    box: BoxStyle,          // its corners at the top are the ones of the panel it is in, less the border: they are not in the style
    label: TextStyle,
}

WindowTitleState :: struct {
    widget: WidgetPart,
    text: string,
    box: BoxPart,
    label: TextPart,
}

//ui:layout
WindowTitleLayout :: proc(ctx: ^Context, s: ^WindowTitleState) {
    if UiWidget(ctx, &s.widget, s.box) {
        UiText(ctx, "label", s.text, s.label.own, s.label.base)
    }
}

@(private)
windowTitle :: proc(ctx: ^Context, id: Id, text: string, no_focus: bool = false) {
    metrics: ^Metrics = &ctx.style.metrics
    flags: Flags = {.FOCUSED} if ctx.focus == id else {}
    if .WINDOW_TITLE in ctx.style.parts.kinds {
        shared: ^WindowTitleStyle = &ctx.style.parts.window_title
        state: WindowTitleState = {
            widget = {id = id, kind = .WINDOW_TITLE, name = text, fallback = {Grow(), Fixed(metrics.control_height)}, no_focus = no_focus, flags = flags},
            text = text,
            box = {base = &shared.box},
            label = {base = &shared.label},
        }
        layoutOr(ctx.style.parts.layouts.window_title, WindowTitleLayout)(ctx, &state)
        return
    }
    ElementOpen(ctx, {
        id = id,
        layout = {size = {Grow(), Fixed(metrics.control_height)}},
        hit = {.INTERACTIVE, .NO_FOCUS} if no_focus else {.INTERACTIVE},
        draw = {kind = .WINDOW_TITLE, name = text, font_size = metrics.font_size, flags = flags},
    })
    ElementClose(ctx)
}
