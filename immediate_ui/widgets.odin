package ui

// The widgets: immediate mode. A widget is a call in the frame, it says what it is and gets back what the person did with it.
//
//     if ui.UiButton(&ctx, "Save") { Save() }
//     ui.UiSlider(&ctx, "Volume", &volume, 0, 100)
//     if ui.UiPanel(&ctx, "Options") {          // everything in the block is inside of the panel
//         ui.UiToggle(&ctx, "Music", &music)
//     }
//
// A widget does not draw: it declares an element with a `StyleKind` and the values the style needs (see DrawInfo). Interaction is tested
// against the layout of the last frame, so a widget reacts to what the person saw.
//
// Names are ids: the same name in the same container is the same widget. "Save##slot2" shows "Save" and hashes the whole string.
// Sizes: a zero `Size` takes what the style metrics say, a given axis (Grow(), Fixed(200), Percent(0.5)) is used as it is.

import "core:unicode/utf8"

// What a person did with a widget in this frame
Interaction :: struct {
    hovered: bool,
    pressed: bool,      // holds the mouse press
    clicked: bool,      // the press ended on it
    double_clicked: bool,   // pressed a second time within 0.35 s of the first press on it
    rect: Rect,         // where it was at the end of the last frame (0 the first time)
}

// The time between two presses that makes a double click, by default (`UiSettings(&ctx).double_click_seconds` changes it)
DOUBLE_CLICK_SECONDS :: 0.35

// Everything declared inside of this block is disabled: drawn greyed out, no pointer, no focus (a group of widgets that do not apply now):
//     if ui.UiDisabled(&ctx, !have_selection) { ui.UiButton(&ctx, "Delete") ... }
// With `disabled` false the block is plain. Blocks nest.
@(deferred_in = UiDisabledEnd)
UiDisabled :: proc(ctx: ^Context, disabled: bool = true) -> bool {
    if disabled { ctx.disabled_depth += 1 }
    return true
}

UiDisabledEnd :: proc(ctx: ^Context, disabled: bool = true) {
    if disabled { ctx.disabled_depth -= 1 }
}

// The id a widget with this name has in the open container (after UiEnd: directly in the root)
UiId :: proc(ctx: ^Context, name: string) -> Id {
    seed: Id = ROOT_ID
    if ctx.open_count > 0 { seed = ctx.seed_stack[ctx.open_count - 1] }
    return IdFromString(name, seed)
}

// The id of a widget inside of containers, from the outside of a frame (tests, tools): UiIdPath("Settings", "Volume") is the Volume
// slider declared in the window Settings
UiIdPath :: proc(names: ..string) -> Id {
    id: Id = ROOT_ID
    for name in names {
        id = IdFromString(name, id)
    }
    return id
}

// The pointer is over this widget (and no other widget holds the press)
UiIsHovered :: proc(ctx: ^Context, id: Id) -> bool {
    return ctx.hover == id && (ctx.active == 0 || ctx.active == id)
}

// The widget holds the mouse press (a button that is down, a slider that is dragged)
UiIsPressed :: proc(ctx: ^Context, id: Id) -> bool {
    return ctx.active == id
}

widgetBehavior :: proc(ctx: ^Context, id: Id, disabled: bool = false) -> Interaction {
    result: Interaction
    state: ^WidgetState = stateFind(ctx, id)
    if state != nil { result.rect = state.rect }
    if disabled || ctx.disabled_depth > 0 { return result }
    ctx.last_id = id
    result.hovered = ctx.hover == id && (ctx.active == 0 || ctx.active == id)
    if result.hovered && ctx.input.mouse_pressed {
        ctx.active = id
        ctx.focus = id
        result.double_clicked = ctx.last_press_id == id && ctx.time - ctx.last_press_time <= ctx.settings.double_click_seconds
        ctx.last_press_id = id
        ctx.last_press_time = ctx.time
        ctx.press_position = ctx.input.mouse_position
    }
    if ctx.activate && ctx.focus == id {
        result.clicked = true       // the confirm key or button of a gamepad
        ctx.activate = false        // one click per press: a widget that opens (a dropdown) does not click what appears under the focus
    }
    result.pressed = ctx.active == id
    if ctx.active == id && ctx.input.mouse_released {
        result.clicked = ctx.hover == id && !(ctx.drag.active && ctx.drag.source == id)       // a drag that ends on its source is not a click
        ctx.active = 0
    }
    return result
}

// An axis that was not set (fit, no minimum) takes the default, one that was set stays
axisOrDefault :: proc(axis: SizingAxis, default: f32) -> SizingAxis {
    if axis.kind == .FIT && axis.min == 0 && axis.max == 0 {
        return Fit(default)
    }
    return axis
}

widgetSize :: proc(size: Size, default_width: f32, default_height: f32) -> Size {
    return {axisOrDefault(size.width, default_width), axisOrDefault(size.height, default_height)}
}

textWidth :: proc(ctx: ^Context, text: string) -> f32 {
    return measureText(ctx, text, ctx.style.metrics.font_size).x
}

// ------------------------------------------------------------------------------------------------------------------------
// Containers: `if UiPanel(...) { children }`. The block closes the element when it ends.

// A background with children. A zero layout is a column with the padding and the gap of the style; `exact = true` keeps a zero padding and gap (panels that sit flush against each other).
@(deferred_in = UiPanelEnd)
UiPanel :: proc(ctx: ^Context, name: string = "", layout: Layout = {}, blocks_pointer: bool = true, style: ^BoxStyle = nil) -> bool {
    id: Id = UiId(ctx, name) if name != "" else 0
    if id != 0 { _ = stateGet(ctx, id) }
    hit: HitKinds = {.BLOCKER} if blocks_pointer else {}
    result: Layout = layoutOrDefault(ctx, layout)
    if style != nil { layoutOver(&result, style) }
    return ElementOpen(ctx, {
        id = id,
        layout = result,
        absolute = boxAbsolute({own = style}),
        hit = hit,
        draw = {kind = .PANEL, name = IdSplitName(name), font_size = ctx.style.metrics.font_size, part = {own = style}},
    })
}

UiPanelEnd :: proc(ctx: ^Context, name: string = "", layout: Layout = {}, blocks_pointer: bool = true, style: ^BoxStyle = nil) {
    ElementClose(ctx)
}

// A panel that floats at `position` of the screen (above the rest of the frame, the pointer over it is not for what is below).
// `z_index` orders windows: the higher is on top.
@(deferred_in = UiWindowEnd)
UiWindow :: proc(ctx: ^Context, name: string, position: Vec2, size: Size = {}, layout: Layout = {}, z_index: i16 = 0) -> bool {
    id: Id = UiId(ctx, name)
    _ = stateGet(ctx, id)
    result: Layout = layoutOrDefault(ctx, layout)
    result.size = size
    return ElementOpen(ctx, {
        id = id,
        layout = result,
        floating = {attach_to = .ROOT, parent_point = .LEFT_TOP, element_point = .LEFT_TOP, offset = position, z_index = z_index, capture = true},
        hit = {.BLOCKER},
        draw = {kind = .PANEL, name = IdSplitName(name), font_size = ctx.style.metrics.font_size},
    })
}

UiWindowEnd :: proc(ctx: ^Context, name: string, position: Vec2, size: Size = {}, layout: Layout = {}, z_index: i16 = 0) {
    ElementClose(ctx)
}

// The padding and the gap of the style for a layout that has none
@(private)
layoutOrDefault :: proc(ctx: ^Context, layout: Layout) -> Layout {
    result: Layout = layout
    if !layout.exact && layout.padding == {} && layout.gap == 0 {
        result.padding = PaddingAll(ctx.style.metrics.gap + 4)
        result.gap = ctx.style.metrics.gap
    }
    return result
}

// Written where it stays (elementTake)
@(private)
groupOpen :: proc(ctx: ^Context, #by_ptr layout: Layout, direction: LayoutDirection) -> bool {
    element: ^Element = elementTake(ctx)
    if element == nil { return false }
    element.decl = {}
    result: ^Layout = &element.decl.layout
    result^ = layout
    result.direction = direction
    if layout.gap == 0 && !layout.exact { result.gap = ctx.style.metrics.gap }
    return elementOpened(ctx, element)
}

// A group of widgets side by side, nothing drawn
@(deferred_in = UiRowEnd)
UiRow :: proc(ctx: ^Context, layout: Layout = {}) -> bool {
    return groupOpen(ctx, layout, .LEFT_TO_RIGHT)
}

UiRowEnd :: proc(ctx: ^Context, layout: Layout = {}) {
    ElementClose(ctx)
}

// A group of widgets one under the other, nothing drawn
@(deferred_in = UiColumnEnd)
UiColumn :: proc(ctx: ^Context, layout: Layout = {}) -> bool {
    return groupOpen(ctx, layout, .TOP_TO_BOTTOM)
}

UiColumnEnd :: proc(ctx: ^Context, layout: Layout = {}) {
    ElementClose(ctx)
}

// Any element of the user's design: its layout, a style kind (or a custom draw proc), nothing else is assumed
@(deferred_in = UiBoxEnd)
UiBox :: proc(ctx: ^Context, decl: Decl) -> bool {
    return ElementOpen(ctx, decl)
}

UiBoxEnd :: proc(ctx: ^Context, decl: Decl) {
    ElementClose(ctx)
}

// How far one step of the wheel scrolls a container, in the units of its scroll offset: two and a half lines of text on the screen, so in a zoomed container (where the offset is in
// logical units) the step is the same on the screen at every zoom.
scrollStep :: proc(ctx: ^Context, state: ^WidgetState) -> f32 {
    zoom: f32 = state.zoom if state.zoom > 0 else 1
    return ctx.style.metrics.font_size * 2.5 / zoom
}

// A container that cuts its children at its edge and scrolls them with the mouse wheel. Give it a height (Fixed, Percent or Grow inside of
// something that has one): a Fit height grows to the content and there is nothing to scroll.
@(deferred_in = UiScrollEnd)
UiScroll :: proc(ctx: ^Context, name: string, size: Size = {}, layout: Layout = {}) -> bool {
    id: Id = UiId(ctx, name)
    state: ^WidgetState = stateGet(ctx, id)
    if ctx.hover_scroll == id && ctx.input.wheel.y != 0 {
        state.scroll.y += ctx.input.wheel.y * scrollStep(ctx, state)
    }
    scrollbarDrag(ctx, id, state)
    // the focus moved with the keyboard: show the focused widget when it is one of this container's
    if ctx.reveal && ctx.focus != 0 {
        scrollReveal(ctx, state)
    }
    if ctx.reveal_open != 0 {
        scrollRevealBody(ctx, state)
    }
    // limits from the last frame: how much the content is bigger than the view
    limit: f32 = max(state.content_size.y - state.rect.w, 0)
    state.scroll.y = clamp(state.scroll.y, -limit, 0)

    result: Layout = layoutOrDefault(ctx, layout)
    result.size = {
        size.width if size.width != {} else Grow(),
        size.height if size.height != {} else Grow(),
    }
    // the bar gets a lane of its own while the content overflows (known from the last frame), so it never covers a child
    if limit > 0.5 {
        result.padding.right += UiScrollbarWidth(ctx) + 2
    }
    return ElementOpen(ctx, {
        id = id,
        layout = result,
        clip = {vertical = true, offset = state.scroll},
        hit = {.SCROLL, .BLOCKER},
        draw = {kind = .SCROLL_AREA, name = IdSplitName(name), font_size = ctx.style.metrics.font_size},
    })
}

// The same sideways: a container that cuts its children at its left and right edge and scrolls them with the wheel and a bar under it (the bar has a lane of its own while the
// content is wider than the view, known from the last frame). Give it a width (Fixed, Percent or Grow inside of something that has one). Limits: one direction only, no keyboard reveal.
// The id of the box (the name in the open container) holds the scroll area as "##area" inside of it, so the end finds it again.
@(deferred_in = UiScrollXEnd)
UiScrollX :: proc(ctx: ^Context, name: string, size: Size = {}, layout: Layout = {}) -> bool {
    box: Id = UiId(ctx, name)
    area: Id = IdFromString("##area", box)
    state: ^WidgetState = stateGet(ctx, area)
    limit: f32 = max(state.content_size.x - state.rect.z, 0)
    if ctx.hover_scroll == area && (ctx.input.wheel.y != 0 || ctx.input.wheel.x != 0) {
        state.scroll.x += (ctx.input.wheel.y + ctx.input.wheel.x) * scrollStep(ctx, state)
    }
    state.scroll.x = clamp(state.scroll.x, -limit, 0)
    ElementOpen(ctx, {id = box, layout = {size = {size.width if size.width != {} else Grow(), size.height if size.height != {} else Grow()}, direction = .TOP_TO_BOTTOM, exact = true}})
    result: Layout = layoutOrDefault(ctx, layout)
    result.size = {Grow(), Grow()}
    return ElementOpen(ctx, {
        id = area,
        layout = result,
        clip = {horizontal = true, offset = state.scroll},
        hit = {.SCROLL, .BLOCKER},
    })
}

UiScrollXEnd :: proc(ctx: ^Context, name: string, size: Size = {}, layout: Layout = {}) {
    ElementClose(ctx)
    state: ^WidgetState = stateGet(ctx, UiId(ctx, "##area"))
    if state.content_size.x - state.rect.z > 0.5 {
        offset: f32 = -state.scroll.x
        if UiScrollBar(ctx, "##bar", &offset, state.content_size.x, state.rect.z, true, {Grow(), Fixed(UiScrollbarWidth(ctx) + 2)}) {
            state.scroll.x = -offset
        }
    }
    ElementClose(ctx)
}

// The id the scrollbar of a scrolling container has for the pointer
@(private)
scrollbarId :: proc(scroll_id: Id) -> Id {
    return IdFromString("scrollbar", scroll_id)
}

// The scrollbar is dragged by its thumb (the pointer keeps its place on the thumb), a press on the track beside the thumb centers the thumb on the pointer.
// The length of the thumb is the part of the track that the view is of the content (at least twice the width of the bar), which is what a style draws.
@(private)
scrollbarDrag :: proc(ctx: ^Context, id: Id, state: ^WidgetState) {
    view: f32 = state.rect.w
    content: f32 = state.content_size.y
    range: f32 = content - view
    if view <= 0 || range <= 0.5 { return }
    bar: Interaction = widgetBehavior(ctx, scrollbarId(id))
    if bar.pressed && ctx.input.mouse_pressed { UiTextSelectionKeep(ctx) }
    if !bar.pressed || !ctx.input.mouse_down { return }
    thumb: f32 = clamp(max(view * clamp(view / content, 0, 1), UiScrollbarWidth(ctx) * 2), 0, view)
    free: f32 = view - thumb
    if free <= 0 { return }
    if ctx.input.mouse_pressed {
        top: f32 = state.rect.y + free * clamp(-state.scroll.y / range, 0, 1)
        y: f32 = ctx.input.mouse_position.y
        state.drag.y = y - top if (y >= top && y <= top + thumb) || ctx.tap_height > 0 else thumb * 0.5      // a finger only gets here near the thumb
    }
    value: f32 = clamp((ctx.input.mouse_position.y - state.drag.y - state.rect.y) / free, 0, 1)
    state.scroll.y = -value * range
}

// Moves the scroll position so that the focused widget is inside of the view, when it sits in this container (its hit box was clipped by the
// view of the container: the same clip rectangle)
@(private)
scrollReveal :: proc(ctx: ^Context, state: ^WidgetState) {
    view: Rect = state.rect
    if view.w <= 0 { return }
    for i in 0 ..< ctx.hit_count {
        box: ^HitBox = &ctx.hits[i]
        if box.id != ctx.focus { continue }
        if abs(box.clip_rect.y - view.y) > 0.5 || abs(box.clip_rect.w - view.w) > 0.5 { break }       // another container's (or the view changed size: the fallback below)
        margin: f32 = 4
        top: f32 = box.rect.y
        bottom: f32 = box.rect.y + box.rect.w
        if top < view.y + margin {
            state.scroll.y += view.y + margin - top
        } else if bottom > view.y + view.w - margin {
            state.scroll.y -= bottom - (view.y + view.w - margin)
        }
        return
    }
    // the field is culled (it is below the shorter view the keyboard left): the rectangle the field had in the last frame says where it is, when it is in this container's content
    if ctx.keyboard_before {
        place: Rect = ctx.keyboard_rect
        content_top: f32 = view.y + state.scroll.y
        inside: bool = place.x >= view.x - 0.5 && place.x + place.z <= view.x + view.z + 0.5 && place.y >= content_top - 0.5 && place.y + place.w <= content_top + state.content_size.y + 0.5
        if !inside { return }
        if place.y + place.w > view.y + view.w - 4 { state.scroll.y -= place.y + place.w - (view.y + view.w - 4) }
    }
}

// A header was opened (with the mouse or the keyboard): shows what it opened, as much as the view can hold, with the header itself kept in view
@(private)
scrollRevealBody :: proc(ctx: ^Context, state: ^WidgetState) {
    body: ^WidgetState = stateFind(ctx, ctx.reveal_open)
    if body == nil {
        ctx.reveal_open = 0                 // closed again
        return
    }
    view: Rect = state.rect
    place: Rect = body.rect
    if view.w <= 0 || place.w <= 0 { return }       // not laid out yet: next frame
    // the body has to be inside of this container, and so it is when it starts inside of the view's width
    if place.x < view.x - 1 || place.x > view.x + view.z { return }
    margin: f32 = 4
    header_top: f32 = place.y - UiControlHeight(ctx) - 4
    overflow: f32 = place.y + place.w - (view.y + view.w - margin)
    if overflow > 0 {
        // down as far as the bottom of the body needs, not so far that the header leaves the view
        state.scroll.y -= min(overflow, max(header_top - (view.y + margin), 0))
    }
    ctx.reveal_open = 0
}

UiScrollEnd :: proc(ctx: ^Context, name: string, size: Size = {}, layout: Layout = {}) {
    ElementClose(ctx)
}

// Where a scrolling container is scrolled to (0 at the top, positive downwards, in pixels)
UiScrollGet :: proc(ctx: ^Context, id: Id) -> f32 {
    state: ^WidgetState = stateFind(ctx, id)
    if state == nil { return 0 }
    return -state.scroll.y
}

// Moves a scrolling container to `offset` pixels from the top (it is limited to the content in the next frame)
UiScrollSet :: proc(ctx: ^Context, id: Id, offset: f32) {
    state: ^WidgetState = stateFind(ctx, id)
    if state != nil { state.scroll.y = -offset }
}

// ------------------------------------------------------------------------------------------------------------------------
// Text and decoration

// A text. It is wrapped when `wrap` is .WORDS and the width it gets is smaller than the text.
UiLabel :: proc(ctx: ^Context, text: string, wrap: TextWrap = .NONE, align: TextAlign = .LEFT) {
    TextOpen(ctx, IdSplitName(text), {wrap = wrap, align = align})
}

// A text made like fmt.tprintf, in memory of the frame
UiLabelf :: proc(ctx: ^Context, format: string, args: ..any) {
    UiLabel(ctx, UiFormat(ctx, format, ..args))
}

// A line across the container it is in. Its style may give it another thickness, a length and a margin.
UiSeparator :: proc(ctx: ^Context, style: ^BoxStyle = nil) {
    horizontal: bool = true
    if ctx.open_count > 0 {
        horizontal = ctx.elements[ctx.open_stack[ctx.open_count - 1]].decl.layout.direction == .TOP_TO_BOTTOM
    }
    size: Size = {Grow(), Fixed(2)} if horizontal else {Fixed(2), Grow()}
    layout: Layout = {size = size}
    part: BoxPart = {style, &ctx.style.parts.separator}
    layoutAlone(&layout, {}, part)
    ElementOpen(ctx, {layout = layout, absolute = boxAbsolute(part), draw = {kind = .SEPARATOR, part = {own = style}}})
    ElementClose(ctx)
}

// Room: grows to take what is left unless the size says otherwise
UiSpacer :: proc(ctx: ^Context, size: Size = {}) {
    sized: Size = {
        size.width if size.width != {} else Grow(),
        size.height if size.height != {} else Grow(),
    }
    ElementOpen(ctx, {layout = {size = sized}})
    ElementClose(ctx)
}

// ------------------------------------------------------------------------------------------------------------------------
// Controls

// True in the frame the button was clicked (pressed on it and let go on it). An `icon` is drawn before the name; a button with an icon and no shown name ("##save") is a square.
// The style picks the look by the tags around it (the default style: "primary", "secondary", "outline", "ghost", "danger").
// `text` is shown in place of the name (a layout function names its elements apart from what they say), `style` is the look of this one (part_style.odin).
UiButton :: proc(ctx: ^Context, name: string, size: Size = {}, disabled: bool = false, icon: Icon = .NONE, text: string = "", style: ^ButtonStyle = nil) -> (clicked: bool) {
    id: Id = UiId(ctx, name)
    _ = stateGet(ctx, id)
    interaction: Interaction = widgetBehavior(ctx, id, disabled)
    metrics: ^Metrics = &ctx.style.metrics
    shown: string = text if text != "" else IdSplitName(name)
    if .BUTTON in ctx.style.parts.kinds {
        state: ButtonState = buttonStateMake(ctx, id, shown, size, disabled, icon, style)
        layoutOr(ctx.style.parts.layouts.button, ButtonLayout)(ctx, &state)
        return interaction.clicked
    }
    // the style draws the whole button itself
    flags: Flags = {.DISABLED} if disabled else {}
    hit: HitKinds = {} if disabled else {.INTERACTIVE}
    width: f32 = textWidth(ctx, shown) + metrics.padding.x * 2
    if icon != .NONE { width = UiControlHeight(ctx) if shown == "" else width + metrics.font_size + 6 }
    ElementOpen(ctx, {
        id = id,
        layout = {size = widgetSize(size, width, UiControlHeight(ctx))},
        hit = hit,
        draw = {kind = .BUTTON, name = shown, icon = icon, font_size = metrics.font_size, flags = flags},
    })
    ElementClose(ctx)
    return interaction.clicked
}

// A box that is on or off. True in the frame it was flipped.
UiToggle :: proc(ctx: ^Context, name: string, value: ^bool, size: Size = {}, disabled: bool = false, text: string = "", style: ^ToggleStyle = nil) -> (changed: bool) {
    id: Id = UiId(ctx, name)
    _ = stateGet(ctx, id)
    interaction: Interaction = widgetBehavior(ctx, id, disabled)
    if interaction.clicked {
        value^ = !value^
        changed = true
    }
    metrics: ^Metrics = &ctx.style.metrics
    shown: string = text if text != "" else IdSplitName(name)
    flags: Flags = {}
    if value^ { flags += {.ON} }
    if .TOGGLE in ctx.style.parts.kinds {
        state: ToggleState = toggleStateMake(ctx, id, shown, value^, size, disabled, flags, style)
        layoutOr(ctx.style.parts.layouts.toggle, ToggleLayout)(ctx, &state)
        return
    }
    if disabled { flags += {.DISABLED} }
    hit: HitKinds = {} if disabled else {.INTERACTIVE}
    // a square for the box, then the name
    width: f32 = metrics.control_height + metrics.padding.x + textWidth(ctx, shown)
    ElementOpen(ctx, {
        id = id,
        layout = {size = widgetSize(size, width, UiControlHeight(ctx))},
        hit = hit,
        draw = {kind = .TOGGLE, name = shown, value = 1 if value^ else 0, actual = 1 if value^ else 0, minimum = 0, maximum = 1, font_size = metrics.font_size, flags = flags},
    })
    ElementClose(ctx)
    return
}

// A bar that sets `value` between `minimum` and `maximum` while the mouse is dragged on it. True while it changes.
// The style gets value 0..1, the real number (`actual`) and its text made with `format`. Dragging with Shift held moves the value at a tenth of the speed (KNOB_FINE_FACTOR, from
// where it is, not to the pointer, until the button goes up); with a `default_value` a Ctrl + click sets it.
// `text` is shown in place of the formatted number, for a slider over a position whose value reads differently ("-3.0 dB", "1.2 kHz"); it is copied, so it may be a local buffer.
UiSlider :: proc(ctx: ^Context, name: string, value: ^f32, minimum: f32 = 0, maximum: f32 = 1, size: Size = {}, format: string = "%.2f", disabled: bool = false, default_value: Maybe(f32) = nil, text: string = "", style: ^SliderStyle = nil) -> (changed: bool) {
    id: Id = UiId(ctx, name)
    state: ^WidgetState = stateGet(ctx, id)
    interaction: Interaction = widgetBehavior(ctx, id, disabled)
    range: f32 = maximum - minimum
    // the frame the button goes up still counts: the pointer may have moved since the last one
    if interaction.pressed && (ctx.input.mouse_down || ctx.input.mouse_released) && state.rect.z > 0 && range != 0 {
        // state.cursor: 0 the pointer sets the value, 1 a Ctrl + click set the default (the drag leaves it), 2 a fine drag (relative, Shift makes it a tenth)
        if ctx.input.mouse_pressed {
            state.drag = ctx.input.mouse_position
            state.cursor = 0
            if reset, has_default := default_value.?; has_default && .CTRL in ctx.input.modifiers {
                state.cursor = 1
                if reset != value^ {
                    value^ = clamp(reset, min(minimum, maximum), max(minimum, maximum))
                    changed = true
                }
            }
        }
        if state.cursor == 0 && .SHIFT in ctx.input.modifiers {
            state.cursor = 2
            state.drag = ctx.input.mouse_position
        }
        new_value: f32 = value^
        switch state.cursor {
        case 0:
            t: f32 = clamp((ctx.input.mouse_position.x - state.rect.x) / state.rect.z, 0, 1)
            new_value = minimum + t * range
        case 2:
            moved: f32 = (ctx.input.mouse_position.x - state.drag.x) / state.rect.z
            state.drag = ctx.input.mouse_position
            new_value = clamp(value^ + moved * range * (KNOB_FINE_FACTOR if .SHIFT in ctx.input.modifiers else 1), min(minimum, maximum), max(minimum, maximum))
        }
        if new_value != value^ {
            value^ = new_value
            changed = true
        }
    }
    // left and right of the navigation: a twentieth of the range per step
    state.adjustable = true
    if state.pending_adjust != 0 && range != 0 {
        new_value: f32 = clamp(value^ + f32(state.pending_adjust) * range / 20, min(minimum, maximum), max(minimum, maximum))
        if new_value != value^ {
            value^ = new_value
            changed = true
        }
    }
    state.pending_adjust = 0
    metrics: ^Metrics = &ctx.style.metrics
    normalized: f32 = 0
    if range != 0 { normalized = clamp((value^ - minimum) / range, 0, 1) }
    flags: Flags = {.DISABLED} if disabled else {}
    hit: HitKinds = {} if disabled else {.INTERACTIVE}
    shown: string
    if text != "" {
        shown = UiFormat(ctx, "%s", text)
    } else if format != "" {
        shown = UiFormat(ctx, format, value^)
    }
    if .SLIDER in ctx.style.parts.kinds {
        widget: WidgetPart = {
            id = id, kind = .SLIDER, name = IdSplitName(name), text = shown, size = size, disabled = disabled, cursor = .RESIZE_HORIZONTAL,
            value = normalized, actual = value^, minimum = minimum, maximum = maximum,
        }
        slider: SliderState = sliderStateMake(ctx, widget, style)
        layoutOr(ctx.style.parts.layouts.slider, SliderLayout)(ctx, &slider)
        // (`open`: textTruncate says so of the widget that holds the text)
        if state.open && ctx.hover_info == id { cutNameNote(ctx, id, widget.name) }
        return
    }
    ElementOpen(ctx, {
        id = id,
        layout = {size = widgetSize(size, metrics.control_width, UiControlHeight(ctx))},
        hit = hit,
        cursor = .RESIZE_HORIZONTAL,
        draw = {
            kind = .SLIDER, name = IdSplitName(name), text = shown,
            value = normalized, actual = value^, minimum = minimum, maximum = maximum,
            font_size = metrics.font_size, flags = flags,
        },
    })
    ElementClose(ctx)
    return
}

// Shows how far something is: `value` between `minimum` and `maximum`. Nothing to click.
UiProgress :: proc(ctx: ^Context, name: string, value: f32, minimum: f32 = 0, maximum: f32 = 1, size: Size = {}, format: string = "%.0f", style: ^ProgressStyle = nil) {
    metrics: ^Metrics = &ctx.style.metrics
    range: f32 = maximum - minimum
    normalized: f32 = 0
    if range != 0 { normalized = clamp((value - minimum) / range, 0, 1) }
    if .PROGRESS in ctx.style.parts.kinds {
        widget: WidgetPart = {
            id = UiId(ctx, name), kind = .PROGRESS, name = IdSplitName(name), text = UiFormat(ctx, format, value), size = size, passive = true,
            value = normalized, actual = value, minimum = minimum, maximum = maximum,
        }
        progress: ProgressState = progressStateMake(ctx, widget, style)
        layoutOr(ctx.style.parts.layouts.progress, ProgressLayout)(ctx, &progress)
        return
    }
    ElementOpen(ctx, {
        id = UiId(ctx, name),
        layout = {size = widgetSize(size, metrics.control_width, metrics.control_height * 0.75)},
        draw = {
            kind = .PROGRESS, name = IdSplitName(name), text = UiFormat(ctx, format, value),
            value = normalized, actual = value, minimum = minimum, maximum = maximum,
            font_size = metrics.font_size,
        },
    })
    ElementClose(ctx)
}

// A line of text the person edits. The text lives in `buffer` (`length` bytes of it are used): no allocations. `changed` when the
// content changed, `submitted` in the frame Enter was pressed. The text starts `metrics.padding.x` from the left edge of the rect.
// A text longer than the field moves to the left to keep the caret in view (and is clipped to the field); for a long text that people read or paste (a code, an address, a token) a `UiTextArea`
// wraps it instead. `read_only`: the text can be selected and copied but not changed.
UiTextField :: proc(ctx: ^Context, name: string, buffer: []u8, length: ^int, size: Size = {}, disabled: bool = false, read_only: bool = false, style: ^BoxStyle = nil) -> (changed: bool, submitted: bool) {
    id: Id = UiId(ctx, name)
    state: ^WidgetState = stateGet(ctx, id)
    interaction: Interaction = widgetBehavior(ctx, id, disabled)
    metrics: ^Metrics = &ctx.style.metrics
    length^ = clamp(length^, 0, len(buffer))
    state.cursor = clamp(state.cursor, 0, length^)

    state.anchor = clamp(state.anchor, 0, length^)
    grab, grab_point := TouchHandleBegin(ctx, id, state.rect.w)
    if grab != 0 {
        // a finger holds a handle of the selection: that end follows it
        at: int = textFieldCursorAt(ctx, string(buffer[:length^]), grab_point.x - state.rect.x - metrics.padding.x + state.scroll.x)
        if grab == 1 { state.anchor = at } else { state.cursor = at }
    } else if interaction.hovered && ctx.input.mouse_pressed {
        ctx.focus = id
        state.cursor = textFieldCursorAt(ctx, string(buffer[:length^]), ctx.input.mouse_position.x - state.rect.x - metrics.padding.x + state.scroll.x)
        if .SHIFT not_in ctx.input.modifiers { state.anchor = state.cursor }       // shift keeps the old end: the selection grows to the pointer
        if interaction.double_clicked {
            state.anchor, state.cursor = textWordAt(string(buffer[:length^]), state.cursor)
        }
    } else if interaction.pressed && ctx.input.mouse_down && !ctx.input.mouse_pressed && ctx.focus == id && TouchSelectWord(ctx, id) {
        state.anchor, state.cursor = textWordAt(string(buffer[:length^]), state.cursor)      // a long press of a finger selects the word
    } else if interaction.pressed && ctx.input.mouse_down && !ctx.input.mouse_pressed && ctx.focus == id && TouchWordHeld(ctx) {
        // the finger stays on the word it selected
    } else if interaction.pressed && ctx.input.mouse_down && !ctx.input.mouse_pressed && ctx.focus == id {
        // dragging with the button held selects from where it went down. A pointer past the edge of a text that is longer than the field walks the cursor along the text, faster the
        // farther it is (the view follows through the clamp below); inside of the field the cursor is where the pointer is
        mouse_x: f32 = ctx.input.mouse_position.x
        left: f32 = state.rect.x + metrics.padding.x
        right: f32 = state.rect.x + state.rect.z - metrics.padding.x
        text: string = string(buffer[:length^])
        overflows: bool = measureText(ctx, text, metrics.font_size).x > right - left
        beyond: f32 = left - mouse_x if mouse_x < left else mouse_x - right if mouse_x > right else 0
        if overflows && beyond > 0 {
            state.drag.x += (6 + beyond * 0.5) * ctx.delta_time
            steps: int = int(state.drag.x)
            state.drag.x -= f32(steps)
            for _ in 0 ..< steps {
                if mouse_x < left {
                    if state.cursor > 0 { _, width := utf8.decode_last_rune_in_string(text[:state.cursor]); state.cursor -= width }
                } else if state.cursor < len(text) {
                    _, width := utf8.decode_rune_in_string(text[state.cursor:])
                    state.cursor += width
                }
            }
        } else {
            state.drag.x = 0
            state.cursor = textFieldCursorAt(ctx, text, mouse_x - state.rect.x - metrics.padding.x + state.scroll.x)
        }
    }
    state.editing = ctx.focus == id
    if state.editing {
        changed, submitted = textFieldEdit(ctx, state, buffer, length, false, read_only)
    }
    // A text longer than the field: the text moves to the left so that the caret stays in view (like every text field), and goes back to its start when the field loses the focus
    if state.editing {
        text: string = string(buffer[:length^])
        caret_x: f32 = measureText(ctx, text[:state.cursor], metrics.font_size).x
        visible: f32 = state.rect.z - 2 * metrics.padding.x
        if visible > 8 {
            room: f32 = 2                                      // the caret is a line of its own: it must fit
            if caret_x - state.scroll.x > visible - room { state.scroll.x = caret_x - visible + room }
            if caret_x - state.scroll.x < 0 { state.scroll.x = caret_x }
            total: f32 = measureText(ctx, text, metrics.font_size).x
            state.scroll.x = clamp(state.scroll.x, 0, max(0, total - visible + room))
        }
        // where the caret is in the field, under the text: a list that opens at the caret (UiComplete) is placed by it
        state.caret = {metrics.padding.x + caret_x - state.scroll.x, max(state.rect.w, UiControlHeight(ctx))}
        state.caret_top = 0
    } else {
        state.scroll.x = 0
    }

    flags: Flags = {.DISABLED} if disabled else {}
    hit: HitKinds = {} if disabled else {.INTERACTIVE}
    layout: Layout = {size = widgetSize(size, metrics.control_width, UiControlHeight(ctx))}
    part: BoxPart = {style, &ctx.style.parts.field}
    layoutAlone(&layout, size, part)
    ElementOpen(ctx, {
        id = id,
        layout = layout,
        absolute = boxAbsolute(part),
        hit = hit,
        cursor = .TEXT,
        draw = {
            kind = .TEXT_FIELD, name = IdSplitName(name), text = string(buffer[:length^]),
            cursor = state.cursor, anchor = state.anchor, scroll = state.scroll.x, font_size = metrics.font_size, flags = flags, part = {own = style},
        },
    })
    ElementClose(ctx)
    if state.editing && !disabled && state.anchor != state.cursor {
        text: string = string(buffer[:length^])
        ends: [2]Vec2
        shown: [2]bool
        for end, k in ([2]int{state.anchor, state.cursor}) {
            x: f32 = state.rect.x + metrics.padding.x + measureText(ctx, text[:end], metrics.font_size).x - state.scroll.x
            ends[k] = {x, state.rect.y + state.rect.w}
            shown[k] = x >= state.rect.x && x <= state.rect.x + state.rect.z
        }
        TouchHandlesDraw(ctx, id, ends, shown)
    }
    return
}

// The byte offset in the text that is the nearest to a point `x` pixels from where the text starts
textFieldCursorAt :: proc(ctx: ^Context, text: string, x: f32) -> int {
    best: int = 0
    best_distance: f32 = abs(x)
    offset: int = 0
    for offset < len(text) {
        _, width := utf8.decode_rune_in_string(text[offset:])
        offset += width
        distance: f32 = abs(x - measureText(ctx, text[:offset], ctx.style.metrics.font_size).x)
        if distance < best_distance {
            best_distance = distance
            best = offset
        }
    }
    return best
}


// A box that opens a list of options below it. `selected` is an index of `options`, true in the frame it changed.
// The list is a floating element: it is above everything and closes with a click anywhere else or Escape.
UiDropdown :: proc(ctx: ^Context, name: string, options: []string, selected: ^int, size: Size = {}, disabled: bool = false, style: ^DropdownStyle = nil) -> (changed: bool) {
    id: Id = UiId(ctx, name)
    state: ^WidgetState = stateGet(ctx, id)
    interaction: Interaction = widgetBehavior(ctx, id, disabled)
    metrics: ^Metrics = &ctx.style.metrics
    selected^ = clamp(selected^, 0, max(len(options) - 1, 0))
    popup_id: Id = IdFromString("popup", id)
    if interaction.clicked {
        state.open = !state.open
        // opened with the keyboard: the focus goes to the chosen option, so up and down walk the list
        if state.open { ctx.focus = IdFromIndex(u32(selected^), popup_id) }
    }
    if state.open && ctx.cancel_pending {
        state.open = false
        ctx.cancel_pending = false
        ctx.focus = id                  // back on the box
    }

    current: string = options[selected^] if len(options) > 0 else ""
    widest: f32 = 0
    for option in options {
        widest = max(widest, textWidth(ctx, option))
    }
    // an open list can sit over its own box (a tall one is pushed up on the screen): the keyboard walks the options, not back to the box under them
    dropdownBox(ctx, id, IdSplitName(name), current, size, widest + metrics.padding.x * 2 + metrics.control_height, state.open, disabled, state.open, style)
    ctx.last_id = id
    if !state.open { return }
    popup_state: ^WidgetState = stateGet(ctx, popup_id)

    // The list is one column while it fits on the taller side of the box (the popup opens on that side); else columns as high as the screen, and when the columns are
    // wider than the screen too, they scroll sideways (wheel, the bar under them).
    item_height: f32 = UiControlHeight(ctx)
    count: int = len(options)
    rows: int = max(count, 1)
    if state.rect.z > 0 && f32(count) * item_height + 4 > max(ctx.screen.y - (state.rect.y + state.rect.w), state.rect.y) {
        rows = max(int((ctx.screen.y - 4) / item_height), 1)
    }
    columns: int = max((count + rows - 1) / rows, 1)
    column_width: f32 = max(widest + metrics.padding.x * 2, state.rect.z)
    content_width: f32 = f32(columns) * column_width
    scrolls: bool = columns > 1 && content_width > ctx.screen.x - 4
    popup_layout: Layout = {size = {Grow(), Fit()}, padding = PaddingAll(2)}
    if columns > 1 {
        popup_layout.size.width = Fixed(ctx.screen.x) if scrolls else Fixed(content_width + 4)
        popup_layout.direction = .TOP_TO_BOTTOM if scrolls else .LEFT_TO_RIGHT
    } else if state.rect.z > 0 && widest + metrics.padding.x * 2 + 4 > state.rect.z {
        // a box that was given less width than its longest option: the list is as wide as that needs, else as wide as the box
        popup_layout.size.width = Fixed(min(column_width + 4, ctx.screen.x))
    }
    ElementOpen(ctx, {
        id = popup_id,
        layout = popup_layout,
        floating = {attach_to = .ELEMENT_WITH_ID, parent = id, parent_point = .LEFT_BOTTOM, element_point = .LEFT_TOP, z_index = 100, capture = true, keep_inside = true},
        hit = {.INTERACTIVE, .BLOCKER},
        draw = {kind = .PANEL, name = "dropdown", font_size = metrics.font_size},
    })
    over_popup: bool = ctx.hover == popup_id
    // Type-ahead: a typed letter moves the focus to the next option that starts with it (after the focused one, wrapping), so pressing it again cycles through them.
    // Only while the focus is on an option: the box keeps its keys.
    if ctx.type_fresh {
        at: int = -1
        for i in 0 ..< count {
            if ctx.focus == IdFromIndex(u32(i), popup_id) { at = i; break }
        }
        start: int = typeAheadStart(ctx)
        for step in start ..< start + count {
            if at < 0 { break }
            candidate: int = (at + step) % count
            if typeAheadMatch(ctx, options[candidate]) {
                ctx.focus = IdFromIndex(u32(candidate), popup_id)
                break
            }
        }
    }
    if columns > 1 {
        // The keyboard walks the columns: the spatial navigation does the moves that stay in view, this finishes the ones it cannot (down at the bottom of a column goes to
        // the top of the next, up at the top to the bottom of the previous, left and right when the next column is scrolled out of view) and scrolls the focused option in.
        // `cursor` is the focused option of the last frame plus one.
        focused: int = -1
        for i in 0 ..< count {
            if ctx.focus == IdFromIndex(u32(i), popup_id) {
                focused = i
                break
            }
        }
        previous: int = popup_state.cursor - 1
        // a page is a column: the top of the next one, the top of the previous one (the last option, the first one at the ends). Set from the option of the last frame:
        // the spatial navigation may have moved the focus within the column already.
        if previous >= 0 && (UiActionPressed(ctx, .PAGE_DOWN) || UiActionPressed(ctx, .PAGE_UP)) {
            column: int = previous / rows
            target: int
            if UiActionPressed(ctx, .PAGE_DOWN) {
                target = min((column + 1) * rows, count - 1)
            } else {
                target = max((column - 1) * rows, 0)
            }
            focused = target
            previous = -2                   // taken: the keys below are for the options the navigation did not move
            ctx.focus = IdFromIndex(u32(focused), popup_id)
        }
        // Home and End: the first and the last option, not the first and last widget the spatial navigation finds on the screen
        if previous >= 0 && (UiActionPressed(ctx, .HOME) || UiActionPressed(ctx, .END)) {
            focused = 0 if UiActionPressed(ctx, .HOME) else count - 1
            previous = -2
            ctx.focus = IdFromIndex(u32(focused), popup_id)
        }
        if focused >= 0 && focused == previous {
            target: int = focused
            if UiActionPressed(ctx, .DOWN) && focused % rows == rows - 1 && focused + 1 < count { target = focused + 1 }
            if UiActionPressed(ctx, .UP) && focused % rows == 0 && focused > 0 { target = focused - 1 }
            if UiActionPressed(ctx, .RIGHT) && focused / rows < columns - 1 { target = min(focused + rows, count - 1) }
            if UiActionPressed(ctx, .LEFT) && focused >= rows { target = focused - rows }
            if target != focused {
                focused = target
                ctx.focus = IdFromIndex(u32(focused), popup_id)
            }
        }
        if scrolls && focused >= 0 && focused != previous {
            left: f32 = f32(focused / rows) * column_width
            visible: f32 = ctx.screen.x - 4
            if left < popup_state.scroll.x { popup_state.scroll.x = left }
            if left + column_width > popup_state.scroll.x + visible { popup_state.scroll.x = left + column_width - visible }
        }
        popup_state.cursor = focused + 1
    }
    if scrolls {
        visible: f32 = ctx.screen.x - 4
        popup_state.scroll.x = clamp(popup_state.scroll.x, 0, content_width - visible)
        ElementOpen(ctx, {
            id = IdFromString("view", popup_id),
            layout = {size = {Grow(), Fit()}, direction = .LEFT_TO_RIGHT},
            clip = {horizontal = true, offset = {-popup_state.scroll.x, 0}},
        })
    }
    for option, i in options {
        if columns > 1 && i % rows == 0 {
            if i > 0 { ElementClose(ctx) }
            ElementOpen(ctx, {layout = {size = {Fixed(column_width), Fit()}, direction = .TOP_TO_BOTTOM}})
        }
        item_id: Id = IdFromIndex(u32(i), popup_id)
        _ = stateGet(ctx, item_id)
        item: Interaction = widgetBehavior(ctx, item_id)
        if item.hovered { over_popup = true }
        if item.clicked {
            if selected^ != i { changed = true }
            selected^ = i
            state.open = false
            ctx.focus = id
            ctx.dropdown_picked = id
        }
        listRow(ctx, item_id, .DROPDOWN_ITEM, option, {Grow(), Fixed(item_height)}, {.SELECTED} if i == selected^ else {}, index = f32(i))
    }
    if columns > 1 { ElementClose(ctx) }
    if scrolls {
        ElementClose(ctx)
        // after the items: only they tell whether the pointer is over the popup (the wheel acts in the next frame)
        if over_popup { popup_state.scroll.x -= (ctx.input.wheel.y + ctx.input.wheel.x) * item_height * 2 }
        UiScrollBar(ctx, "##columns", &popup_state.scroll.x, content_width, ctx.screen.x - 4, true)
    }
    ElementClose(ctx)
    // a press anywhere else closes the list
    if ctx.input.mouse_pressed && !over_popup && ctx.hover != id {
        state.open = false
    }
    return
}

// True in the frame an option of the dropdown `name` was clicked, also when it is the option that was chosen already (`UiDropdown` returns changed only for another
// one): ask right after the dropdown, in the same container. For a list of places (drives) where choosing the current one means "go there again".
UiDropdownPicked :: proc(ctx: ^Context, name: string) -> bool {
    return ctx.dropdown_picked != 0 && ctx.dropdown_picked == UiId(ctx, name)
}

// An element drawn by a proc of the user, in whatever way: the proc gets the rect and `user`. It reacts to the pointer when `interactive`.
UiCustom :: proc(ctx: ^Context, name: string, draw: StyleProc, size: Size, user: rawptr = nil, value: f32 = 0, interactive: bool = false) -> Interaction {
    id: Id = UiId(ctx, name)
    _ = stateGet(ctx, id)
    interaction: Interaction
    hit: HitKinds = {}
    if interactive {
        interaction = widgetBehavior(ctx, id)
        hit = {.INTERACTIVE}
    }
    ElementOpen(ctx, {
        id = id,
        layout = {size = widgetSize(size, ctx.style.metrics.control_width, UiControlHeight(ctx))},
        hit = hit,
        draw = {kind = .CUSTOM, name = IdSplitName(name), value = value, actual = value, custom = draw, user = user, font_size = ctx.style.metrics.font_size},
    })
    ElementClose(ctx)
    return interaction
}

// Tags for styles: everything declared until UiPopTag carries the tag (nested tags are all kept, the innermost first, up to DRAW_TAGS).
//     ui.UiPushTag(&ctx, "danger"); ui.UiButton(&ctx, "Delete"); ui.UiPopTag(&ctx)
UiPushTag :: proc(ctx: ^Context, name: string) {
    tagPush(ctx, IdFromString(name))
}

@(private)
tagPush :: proc(ctx: ^Context, tag: Id) {
    if ctx.tag_count < len(ctx.tag_stack) {
        ctx.tag_stack[ctx.tag_count] = tag
        ctx.tag_count += 1
    }
}

UiPopTag :: proc(ctx: ^Context) {
    if ctx.tag_count > 0 { ctx.tag_count -= 1 }
}

// The block form: `if ui.UiTagged(&ctx, "danger") { ui.UiButton(&ctx, "Delete") }`
@(deferred_in = UiTaggedEnd)
UiTagged :: proc(ctx: ^Context, name: string) -> bool {
    UiPushTag(ctx, name)
    return true
}

UiTaggedEnd :: proc(ctx: ^Context, name: string) {
    UiPopTag(ctx)
}

// Dragging with Shift held turns a knob this much of the usual speed (fine adjustment).
KNOB_FINE_FACTOR :: 0.1

setName :: proc(buffer: []u8, length: ^int, text: string) {
    length^ = min(len(text), len(buffer))
    copy(buffer[:length^], text)
}

widgetSizeOr :: proc(size: Size, width: SizingAxis, height: SizingAxis) -> Size {
    return {size.width if size.width != {} else width, size.height if size.height != {} else height}
}
