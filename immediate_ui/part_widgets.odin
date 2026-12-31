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
