package ui

// A choice box with one column of options and no search: the box shows the chosen option and an arrow, the list opens on the side of the box that has more room, as wide as its widest
// option (the box's width when that is more), and when the options do not fit the room it scrolls (the wheel, the bar, the keys). `UiDropdown` splits a long list into columns and `UiCombo`
// has a field to type in; this is the list of a small plugin window where neither fits.
//
//     if ui.UiDropList(&ctx, "Type", types, &type) { ... }
//
// The keyboard: Enter or Space on the focused box opens it at the chosen option; then Up and Down walk the options, Home and End go to the first and the last, Page Up and Page Down move by a
// view, Enter or Space takes the option, Escape closes. Walking only moves the highlight, the choice changes when the option is taken. A click takes the option that is clicked, a press
// anywhere else closes.

// The width of a box that shows any of `options`: the longest one, the left padding and the square of the arrow. The arrow sits in the middle of that square, so the gap between the text
// and the arrow is the gap between the arrow and the right edge of the box.
UiDropListWidth :: proc(ctx: ^Context, options: []string) -> f32 {
    widest: f32 = 0
    for option in options { widest = max(widest, textWidth(ctx, option)) }
    return widest + ctx.style.metrics.padding.x + ctx.style.metrics.control_height
}

// The text of a box that is narrower than the option: cut and ended with dots, so that it keeps off the arrow
@(private)
dropListText :: proc(ctx: ^Context, text: string, width: f32) -> string {
    metrics: ^Metrics = &ctx.style.metrics
    room: f32 = width - metrics.padding.x - metrics.control_height
    if textWidth(ctx, text) <= room { return text }
    cut: int = len(text)
    for cut > 0 && textWidth(ctx, UiFormat(ctx, "%s...", text[:cut])) > room { cut -= 1 }
    return UiFormat(ctx, "%s...", text[:cut])
}

// `selected` is an index of `options`, true in the frame it changed. `size`: the default width is `UiDropListWidth`.
UiDropList :: proc(ctx: ^Context, name: string, options: []string, selected: ^int, size: Size = {}, disabled: bool = false) -> (changed: bool) {
    id: Id = UiId(ctx, name)
    state: ^WidgetState = stateGet(ctx, id)
    interaction: Interaction = widgetBehavior(ctx, id, disabled)
    metrics: ^Metrics = &ctx.style.metrics
    selected^ = clamp(selected^, 0, max(len(options) - 1, 0))
    popup_id: Id = IdFromString("popup", id)
    was_open: bool = state.open
    accepted: bool                                  // the option at the cursor is taken
    if interaction.clicked {
        switch {
        case !state.open:
            state.open = true
            state.cursor = selected^                // the keyboard starts at the chosen option
            ctx.focus = id
        case ctx.input.mouse_released: state.open = false           // a click on the box closes it
        case: accepted = true                       // Enter or Space on the box while the list is open
        }
    }
    if state.open && ctx.cancel_pending {
        state.open = false
        ctx.cancel_pending = false
        ctx.focus = id
    }

    box_width: f32 = UiDropListWidth(ctx, options)
    width: f32 = box_width
    flags: Flags = {.DISABLED} if disabled else {}
    if state.open { flags += {.OPEN} }
    hit: HitKinds = {} if disabled else {.INTERACTIVE}
    size_used: Size = widgetSize(size, box_width, metrics.control_height)
    if size.width.kind == .FIXED { width = size.width.min }
    ElementOpen(ctx, {
        id = id,
        layout = {size = size_used},
        hit = hit,
        draw = {kind = .DROPDOWN, name = IdSplitName(name), text = dropListText(ctx, options[selected^], width) if len(options) > 0 else "", value = 1 if state.open else 0, font_size = metrics.font_size, flags = flags},
    })
    ElementClose(ctx)
    ctx.last_id = id
    if !state.open { return }

    // the size of the list: as high as the options, as high as the room on its side of the box when that is less (then it scrolls)
    item_height: f32 = metrics.control_height
    margin: f32 = 2
    edge: f32 = 4                                   // it keeps this far from the edge of the screen: its outline and its shadow are seen
    wanted: f32 = f32(len(options)) * item_height + margin * 2
    room_below: f32 = ctx.screen.y - (state.rect.y + state.rect.w) - edge
    room_above: f32 = state.rect.y - edge
    below: bool = room_below >= wanted || room_below >= room_above
    height: f32 = min(wanted, max(room_below if below else room_above, item_height + margin * 2))
    scrolls: bool = height < wanted
    widest: f32 = 0
    for option in options { widest = max(widest, textWidth(ctx, option)) }
    list_width: f32 = max(widest + metrics.padding.x * 2 + (metrics.scrollbar_width + 2 if scrolls else 0) + margin * 2, max(state.rect.z, width))
    // joined at the left edge of the box, at the right edge when the list would leave the screen on the right
    right: bool = state.rect.x + list_width > ctx.screen.x - edge && state.rect.x + state.rect.z - list_width >= 0
    parent_point: AttachPoint = (.RIGHT_BOTTOM if right else .LEFT_BOTTOM) if below else (.RIGHT_TOP if right else .LEFT_TOP)
    element_point: AttachPoint = (.RIGHT_TOP if right else .LEFT_TOP) if below else (.RIGHT_BOTTOM if right else .LEFT_BOTTOM)
    ElementOpen(ctx, {
        id = popup_id,
        layout = {size = {Fixed(list_width), Fixed(height)}, padding = PaddingAll(margin), exact = true},
        floating = {attach_to = .ELEMENT_WITH_ID, parent = id, parent_point = parent_point, element_point = element_point, z_index = 100, capture = true, keep_inside_x = true},
        hit = {.INTERACTIVE, .BLOCKER},
        draw = {kind = .PANEL, name = "dropdown", font_size = metrics.font_size},
    })
    over_popup: bool = ctx.hover_root == popup_id || ctx.hover == popup_id

    // the keyboard (state.cursor is the option it is at)
    scroll_id: Id = UiId(ctx, "##options")
    view: f32 = height - margin * 2
    page: int = max(int(view / item_height) - 1, 1)
    before: int = state.cursor
    cursor: int = state.cursor
    if was_open {
        if UiActionPressed(ctx, .DOWN) { cursor += 1 }
        if UiActionPressed(ctx, .UP) { cursor -= 1 }
        if UiActionPressed(ctx, .PAGE_DOWN) { cursor += page }
        if UiActionPressed(ctx, .PAGE_UP) { cursor -= page }
        if UiActionPressed(ctx, .HOME) { cursor = 0 }
        if UiActionPressed(ctx, .END) { cursor = len(options) - 1 }
        if UiActionPressed(ctx, .SELECT) { accepted = true }
    }
    cursor = clamp(cursor, 0, max(len(options) - 1, 0))
    if cursor != before {
        // the option the keyboard is at stays in view
        top: f32 = f32(cursor) * item_height
        offset: f32 = UiScrollGet(ctx, scroll_id)
        if top < offset { UiScrollSet(ctx, scroll_id, top) }
        if top + item_height > offset + view { UiScrollSet(ctx, scroll_id, top + item_height - view) }
    }
    state.cursor = cursor
    ctx.focus = id                                  // the arrows are for the list: the focus does not wander off to the controls
    if accepted && len(options) > 0 {
        if selected^ != cursor { changed = true }
        selected^ = cursor
        state.open = false
        ctx.dropdown_picked = id
    }

    if UiScroll(ctx, "##options", {Grow(), Grow()}, {direction = .TOP_TO_BOTTOM, gap = 0, exact = true}) {
        for option, i in options {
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
            item_flags: Flags = {.SELECTED} if i == state.cursor else {}
            ElementOpen(ctx, {
                id = item_id,
                layout = {size = {Grow(), Fixed(item_height)}},
                hit = {.INTERACTIVE},
                draw = {kind = .DROPDOWN_ITEM, name = option, font_size = metrics.font_size, flags = item_flags, value = f32(i), actual = f32(i)},
            })
            ElementClose(ctx)
        }
    }
    ElementClose(ctx)
    // a press anywhere else closes the list
    if ctx.input.mouse_pressed && !over_popup && ctx.hover != id { state.open = false }
    return
}
