package ui

// ------------------------------------------------------------------------------------------------------------------------
// Scroll bar

SCROLL_BAR_THICKNESS :: 10
SCROLL_BAR_MIN_THUMB :: 24

// The thumb of a scroll bar on a track of `length` pixels: where it starts and how long it is
ScrollBarThumb :: proc(length: f32, offset: f32, content: f32, visible: f32) -> (start: f32, size: f32) {
    if content <= visible || content <= 0 { return 0, length }
    size = clamp(length * visible / content, min(SCROLL_BAR_MIN_THUMB, length), length)
    start = (length - size) * clamp(offset / (content - visible), 0, 1)
    return
}

// A scroll bar for a view of `visible` units of `content` units whose first visible unit is `offset`. Dragging the thumb scrolls; a press on the track beside the thumb pages by `visible`;
// the wheel over it scrolls a tenth of a page. Nothing is drawn as active when everything is visible. Default size: thin and as long as the container (`horizontal`: across).
UiScrollBar :: proc(ctx: ^Context, name: string, offset: ^f32, content: f32, visible: f32, horizontal: bool = false, size: Size = {}, disabled: bool = false) -> (changed: bool) {
    id: Id = UiId(ctx, name)
    state: ^WidgetState = stateGet(ctx, id)
    interaction: Interaction = widgetBehavior(ctx, id, disabled)
    max_offset: f32 = max(content - visible, 0)
    set :: proc(offset: ^f32, moved: f32, max_offset: f32) -> bool {
        clamped: f32 = clamp(moved, 0, max_offset)
        if clamped == offset^ { return false }
        offset^ = clamped
        return true
    }
    offset^ = clamp(offset^, 0, max_offset)
    length: f32 = state.rect.z if horizontal else state.rect.w
    if max_offset > 0 && length > 0 && !disabled {
        mouse: f32 = ctx.input.mouse_position.x if horizontal else ctx.input.mouse_position.y
        origin: f32 = state.rect.x if horizontal else state.rect.y
        start, thumb := ScrollBarThumb(length, offset^, content, visible)
        if interaction.pressed && ctx.input.mouse_pressed && interaction.hovered {
            relative: f32 = mouse - origin
            if relative >= start && relative <= start + thumb {
                state.cursor = 1
                state.anim = relative - start               // where on the thumb it was grabbed
            } else {
                state.cursor = 0
                changed = set(offset, offset^ + (visible if relative > start else -visible), max_offset) || changed
            }
        } else if interaction.pressed && state.cursor == 1 && (ctx.input.mouse_down || ctx.input.mouse_released) && length > thumb {
            changed = set(offset, (mouse - origin - state.anim) / (length - thumb) * max_offset, max_offset) || changed
        }
        if interaction.hovered && ctx.input.wheel.y != 0 {
            changed = set(offset, offset^ - ctx.input.wheel.y * visible * 0.1, max_offset) || changed
        }
    }
    thickness: f32 = touchOr(ctx, SCROLL_BAR_THICKNESS, TOUCH_SPLITTER)
    flags: Flags = {.DISABLED} if disabled || max_offset <= 0 else {}
    ElementOpen(ctx, {
        id = id,
        layout = {size = widgetSizeOr(size, Grow() if horizontal else Fixed(thickness), Fixed(thickness) if horizontal else Grow())},
        hit = {} if disabled else {.INTERACTIVE},
        draw = {
            kind = .SCROLL_BAR_THIN, name = IdSplitName(name), value = offset^ / max_offset if max_offset > 0 else 0,
            ratio = clamp(visible / content, 0, 1) if content > 0 else 1, cursor = 1 if horizontal else 0, actual = offset^, flags = flags,
        },
    })
    ElementClose(ctx)
    return
}
