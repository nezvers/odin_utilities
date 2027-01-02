package ui

import "core:math"

// A finger on the ui. The glue fills `Input.touch` while a touch is down (and on the frame it goes up); a touch is also the left button (`mouse_down`, `mouse_position`),
// so every widget that a mouse can click or drag works by touch without knowing it. What a mouse does not need and a finger does, is here:
//   - no hover: a finger that is up is over nothing (no stuck highlight, no tooltip of the last tap); the mode ends when the real mouse moves.
//   - scroll by dragging: a finger that lands on something that is only tapped (a button, a row, a label, a panel; `TOUCH_TAP_KIND`) inside of a scrolling container and then moves more
//     than `TOUCH_SLOP` scrolls that container (the wheel of the frame is the motion, so every scroll area, list and table follows) and the tap is cancelled; a finger that lands on
//     a slider, a knob, a canvas or a window title drags that widget as before. A fling goes on for a moment after the finger leaves.
//   - a scroll that reaches the end of a container goes on with the scroll container around it (`Touch.chain`, found by `hoverUpdate`).
//   - long press: a finger held still for `TOUCH_LONG_SECONDS` is a right press (the context menu of what is under it) and the tap is cancelled. On a text field or area it selects the word under
//     the finger (`TouchSelectWord`) and the release asks for the menu; the drag goes on from the word. A slider, a knob, a fader or a scroll bar has none (`touchDragKind`): held still, then moved, it drags.
//   - two fingers (`Input.touch_count`, `touch_second`): the distance changing more than the middle is a pinch, the wheel of the views that zoom with it (`TOUCH_PINCH_STEP`); the middle moving is a scroll.
//     Nothing is clicked or dragged by what is left of the one finger gestures.
//   - size: what is tapped (a button, a slider, a row, a menu item, the head of a table) is at least `Settings.touch_height` (44) high, and a scroll bar, the handle of a split and the edges
//     of a window are wider (`Settings.touch_size` says when). It changes between two touches, never under a finger. A size that the program gives stays, and so does the look of the
//     parts: the knob of a slider and the mark of a toggle do not grow. A widget asks for its height with `UiControlHeight`, never with `metrics.control_height`.
// Limits: two fingers at most, a view that zooms with the wheel zooms under a two finger scroll too and one notch size fits all views, the handles of a selection (TouchHandlesDraw) are
// round grips under the two ends in a text field or area, without the magnifier or the small menu over the selection that phones show, a list row is selected when the finger lands (not when it leaves), the on-screen keyboard is the glue's.

// The on-screen keyboard. A text field or area that can be typed into and has the focus sets `keyboard_wanted` (`UiKeyboardWanted`, read after `UiEnd`): the glue shows the system
// keyboard while it is true and hides it when it turns false. The glue reports the keyboard's height in `Input.keyboard_height`: `UiBegin` makes the ui that much shorter, so the
// layout, the windows (`keep_inside`) and a scrolling container that reveals the focused field all stay above the keyboard, at the bottom of a page too. `Input.keyboard_hide` (the
// keyboard was closed by the person, or Android Back) drops the focus of the field; Escape does the same through the cancel action of the field.
UiKeyboardWanted :: proc(ctx: ^Context) -> (wanted: bool, field: Rect) {
    return ctx.keyboard_wanted, ctx.keyboard_rect
}

TOUCH_HEIGHT :: 44              // logical pixels: the least height of what a finger taps
TOUCH_BAR_WIDTH :: 14           // a scroll bar as it is drawn
TOUCH_BAR_GRAB :: 32            // and how wide its thumb takes the finger
TOUCH_SPLITTER :: 24            // the handle between two sections
TOUCH_GRIP_EDGE :: 12           // the edges of a window that can be resized; wider ones would take the taps of what is in the window
TOUCH_GRIP_CORNER :: 32
TOUCH_SLOP :: 10                // logical pixels a finger may move and still be a tap
TOUCH_LONG_SECONDS :: 0.5
TOUCH_CHAIN :: 4                // scrolling containers inside each other that a finger can hand the motion on through
TOUCH_PINCH_STEP :: 1.15        // a pinch that changes the distance by this factor is one notch of the wheel (the timeline's zoom step; the graph's is 1.1)
TOUCH_FLING_MIN :: 200          // pixels per second: slower leaves no fling
TOUCH_FLING_STOP :: 20
TOUCH_FLING_DECAY :: 3.5        // per second: the speed is divided by e^decay after a second

Touch :: struct {
    mode: bool,                 // the last pointer was a finger
    last_position: Vec2,        // the pointer of the frame before: a move without a touch ends the mode
    tracking: bool,             // a finger is down and nothing took the press yet
    start: Vec2,
    previous: Vec2,
    held: f32,                  // seconds the finger has been down
    container: Id,              // the scrolling container the motion goes to now (0: none, or the finger landed on a widget that takes drags)
    chain: [TOUCH_CHAIN]Id,     // the containers under the finger when it landed, inside out: the first that can still move in the direction of the finger takes the motion
    chain_count: int,
    scrolling: bool,
    horizontal: bool,           // the axis of the scroll, decided when the slop is passed
    velocity: f32,              // pixels per second along that axis, smoothed
    fling: bool,
    long_done: bool,            // the long press fired: the release is no click
    word_held: bool,            // the word is selected and the finger has not moved yet: the drag must not take the selection back
    select_word: bool,          // the long press landed on a text: the widget takes the word under the finger (TouchSelectWord)
    menu_after: bool,           // and the release then asks for the menu of that text (a right press), as a phone does after a selection
    two: bool,                  // two fingers are, or were a moment ago, down: what is left of the gesture is no tap
    two_mode: TouchTwo,
    two_distance: f32,          // between the fingers in the last frame
    two_mid: Vec2,              // and the middle of them
    two_spread: f32,            // how far the distance has changed and the middle moved since the start (the gesture is decided when one passes the slop)
    two_drift: Vec2,
}

// The handles of a selection (TouchHandleBegin): kept apart from `Touch`, which a new press starts again
TouchGrips :: struct {
    grab: int,                  // a finger holds a handle of a selection: 1 the anchor end, 2 the cursor end
    grab_id: Id,
    grab_offset: Vec2,          // from the finger to the middle of the handle it took
    handle_id: Id,              // the field whose handles were declared in the frame before (`handle_frame`), and where they are
    handle_frame: u32,
    handle_at: [2]Vec2,
    handle_shown: [2]bool,
    handle_style: BoxStyle,     // the grips are drawn by pointer: the style lives here
}

// What two fingers do: decided once they have moved more than the slop, by whether the distance or the middle changed more
TouchTwo :: enum u8 { UNDECIDED, PINCH, PAN }

// What a long press does not end: a finger that holds a slider or the thumb of a scroll bar and then moves drags it, a press that is held is not a right click there
touchDragKind :: proc(kind: StyleKind) -> bool {
    #partial switch kind {
    case .SLIDER, .VALUE_BAR, .MIXER_FADER, .RANGE_SLIDER, .XY_PAD, .WHEEL, .SCROLL_BAR_THIN, .SCROLLBAR, .KNOB, .SPLITTER:
        return true
    }
    return false
}

// For a text field or area: true once in the frame after a long press on it (the finger is still down, the widget is the pressed one), where it has to select the word under the finger. The release then opens its menu.
TouchSelectWord :: proc(ctx: ^Context, id: Id) -> bool {
    if !ctx.touch.select_word || ctx.active != id { return false }
    ctx.touch.select_word, ctx.touch.word_held = false, true
    return true
}

// True while the finger that selected a word stays where it is: the widget leaves the selection alone (a drag that starts after the slop extends it from the word)
TouchWordHeld :: proc(ctx: ^Context) -> bool {
    return ctx.touch.word_held
}

// The hit box of a small control that the style draws small: at least `tap_height` each way, around the same middle, so a finger that lands beside it still takes it. Only kinds that are
// drawn small on purpose (the look does not grow, as the knob of a slider does not).
touchHitGrow :: proc(ctx: ^Context, rect: Rect, kind: StyleKind) -> Rect {
    #partial switch kind {
    case .SWATCH, .KNOB, .MIXER_FADER, .WHEEL, .RANGE_SLIDER, .SCROLL_BAR_THIN, .XY_PAD:
        want: f32 = f32(ctx.tap_height)
        grown: Rect = rect
        if rect.z < want { grown.x, grown.z = rect.x - (want - rect.z) / 2, want }
        if rect.w < want { grown.y, grown.w = rect.y - (want - rect.w) / 2, want }
        return grown
    }
    return rect
}

// What a finger may start a scroll on: these are tapped, not dragged
touchTapKind :: proc(kind: StyleKind) -> bool {
    #partial switch kind {
    case .NONE, .PANEL, .LABEL, .BUTTON, .TOGGLE, .RADIO, .SELECTABLE, .TAB, .COLLAPSING, .DROPDOWN, .DROPDOWN_ITEM, .MENU_ITEM, .SWITCH, .CHIP, .SEGMENT, .BREADCRUMB,
         .DATE_CELL, .SWATCH, .SCROLL_AREA, .SEPARATOR, .SEPARATOR_TEXT, .BADGE, .AVATAR, .ICON, .BULLET, .FILL, .PROGRESS, .SPINNER, .GLYPH, .IMAGE:
        return true
    }
    return false
}

// The height of a control, or a part of it for a lower one (a chip, a menu item). Not less than a finger needs while there is one.
UiControlHeight :: proc(ctx: ^Context, part: f32 = 1) -> f32 {
    return max(ctx.style.metrics.control_height * part, ctx.tap_height)
}

// How wide a scroll bar is drawn
UiScrollbarWidth :: proc(ctx: ^Context) -> f32 {
    return touchOr(ctx, ctx.style.metrics.scrollbar_width, TOUCH_BAR_WIDTH)
}

// How thick the handle between two sections is
UiSplitterThickness :: proc(ctx: ^Context) -> f32 {
    return touchOr(ctx, SPLITTER_THICKNESS, TOUCH_SPLITTER)
}

// A measure that is bigger for a finger
touchOr :: proc(ctx: ^Context, plain: f32, finger: f32) -> f32 {
    return max(plain, finger) if ctx.tap_height > 0 else plain
}

// The sizes of this frame. A finger that is down keeps the ones it landed on: else its button would move away before it is up.
@(private)
touchSizeUpdate :: proc(ctx: ^Context) {
    settings: ^Settings = &ctx.settings
    wanted: bool = settings.touch_size == .ALWAYS || (settings.touch_size == .AUTO && ctx.touch.mode)
    if ctx.touch.mode && ctx.frame > 1 && (ctx.input.mouse_down || ctx.input.mouse_released) { wanted = ctx.tap_height > 0 }
    ctx.tap_height = max(settings.touch_height, 1) if wanted else 0
}

@(private)
touchUpdate :: proc(ctx: ^Context) {
    touch: ^Touch = &ctx.touch
    input: ^Input = &ctx.input
    if input.touch {
        touch.mode = true
    } else if touch.mode && input.mouse_position != touch.last_position {
        touch.mode = false      // the real mouse moved
    }
    touch.last_position = input.mouse_position
    if !touch.mode {
        touch^ = {last_position = touch.last_position}
        return
    }
    if touchTwoFingers(ctx) { return }
    ended_scroll: bool
    step: f32 = max(ctx.style.metrics.font_size * 2.5, 1)       // the pixels of a wheel line (scrollStep without the zoom of a container: a zoomed one divides it again)

    if input.mouse_pressed {
        tap: bool = ctx.hover == 0 || touchTapKind(ctx.hover_kind)
        touch^ = {mode = true, last_position = touch.last_position, tracking = true, start = input.mouse_position, previous = input.mouse_position, container = ctx.hover_scroll if tap else 0}
        if tap { touch.chain, touch.chain_count = ctx.hover_scrolls, ctx.hover_scroll_count }
    } else if touch.tracking && input.mouse_down {
        touch.held += ctx.delta_time
        if touch.word_held {
            gone: Vec2 = input.mouse_position - touch.start
            if gone.x * gone.x + gone.y * gone.y > TOUCH_SLOP * TOUCH_SLOP { touch.word_held = false }
        }
        delta: Vec2 = input.mouse_position - touch.previous
        touch.previous = input.mouse_position
        if !touch.scrolling && !touch.long_done && touch.container != 0 {
            moved: Vec2 = input.mouse_position - touch.start
            if moved.x * moved.x + moved.y * moved.y > TOUCH_SLOP * TOUCH_SLOP {
                touch.scrolling = true
                touch.horizontal = abs(moved.x) > abs(moved.y)
                delta = moved                       // what moved before the slop counts
            }
        }
        if touch.scrolling {
            pan: f32 = delta.x if touch.horizontal else delta.y
            touchPan(ctx, pan, step)
            if ctx.delta_time > 0 { touch.velocity = touch.velocity * 0.6 + pan / ctx.delta_time * 0.4 }
        } else if !touch.long_done && touch.held >= TOUCH_LONG_SECONDS {
            moved: Vec2 = input.mouse_position - touch.start
            if moved.x * moved.x + moved.y * moved.y <= TOUCH_SLOP * TOUCH_SLOP && ctx.hover != 0 && !touchDragKind(ctx.hover_kind) {
                touch.long_done = true
                if ctx.hover_kind == .TEXT_FIELD || ctx.hover_kind == .TEXT_AREA {
                    touch.select_word, touch.menu_after = true, true      // the word is selected now, the menu comes when the finger leaves; the press goes on, so a drag extends the selection
                } else {
                    input.right_pressed = true
                    ctx.active = 0          // the tap is over: the release is no click
                }
            }
        }
    } else if touch.tracking && input.mouse_released {
        ended_scroll = touch.scrolling
        if touch.scrolling && abs(touch.velocity) >= TOUCH_FLING_MIN { touch.fling = true } else { touch.scrolling = false }
        touch.tracking = false
    } else if touch.fling {
        touch.velocity *= math.exp(-TOUCH_FLING_DECAY * ctx.delta_time)
        if abs(touch.velocity) < TOUCH_FLING_STOP {
            touch.fling = false
            touch.scrolling = false
        } else {
            touchPan(ctx, touch.velocity * ctx.delta_time, step)
        }
    }

    // a scrolling finger or a held one does not click what it passes or leaves; a finger that is up is over nothing
    finger: bool = input.mouse_down || input.mouse_released
    if touch.scrolling || touch.fling || ended_scroll {
        ctx.active, ctx.hover, ctx.hover_info = 0, 0, 0
        ctx.hover_scroll = touch.container
    } else if touch.long_done && input.mouse_released {
        if touch.menu_after { input.right_pressed, touch.menu_after = true, false } else { ctx.hover = 0 }
    } else if !finger {
        ctx.hover, ctx.hover_info = 0, 0
    }
}

@(private)
touchPan :: proc(ctx: ^Context, pan: f32, step: f32) {
    // a container that is at its end in the direction of the finger hands the motion on to the one around it (a list in a scrolling page)
    horizontal: bool = ctx.touch.horizontal
    for i in 0 ..< ctx.touch.chain_count {
        state: ^WidgetState = stateFind(ctx, ctx.touch.chain[i])
        if state == nil { continue }
        position: f32 = state.scroll.x if horizontal else state.scroll.y
        room: f32 = max((state.content_size.x - state.rect.z) if horizontal else (state.content_size.y - state.rect.w), 0)
        if (pan > 0 && position < -0.5) || (pan < 0 && position > -room + 0.5) {
            ctx.touch.container = ctx.touch.chain[i]
            break
        }
    }
    if ctx.touch.horizontal { ctx.input.wheel.x += pan / step } else { ctx.input.wheel.y += pan / step }
}

// Two fingers, when the glue reports them (`Input.touch_count`, `touch_second`). The one finger gestures end as the second lands (nothing is clicked or dragged by what is left of them). A
// gesture where the distance changes more than the middle moves is a pinch: it is the wheel of the views that zoom with it (a notch for every `TOUCH_PINCH_STEP` of the distance), the pointer
// is the middle of the fingers. One where the middle moves is a scroll of the container under the middle, as a single finger scrolls. Returns true while the gesture is not over: the rest of the
// touch update must not run. Limits: a view that zooms with the wheel zooms under a two finger scroll too; the notch size is one for every view.
@(private)
touchTwoFingers :: proc(ctx: ^Context) -> bool {
    touch: ^Touch = &ctx.touch
    input: ^Input = &ctx.input
    if input.touch_count >= 2 {
        first, second: Vec2 = input.mouse_position, input.touch_second
        distance: f32 = math.sqrt((first.x - second.x) * (first.x - second.x) + (first.y - second.y) * (first.y - second.y))
        mid: Vec2 = (first + second) / 2
        if !touch.two {
            touch^ = {mode = true, last_position = touch.last_position, two = true, two_distance = distance, two_mid = mid, long_done = true}
        } else {
            delta: Vec2 = mid - touch.two_mid
            touch.two_spread += distance - touch.two_distance
            touch.two_drift += delta
            if touch.two_mode == .UNDECIDED {
                drift: f32 = math.sqrt(touch.two_drift.x * touch.two_drift.x + touch.two_drift.y * touch.two_drift.y)
                if abs(touch.two_spread) > TOUCH_SLOP || drift > TOUCH_SLOP { touch.two_mode = .PINCH if abs(touch.two_spread) >= drift else .PAN }
            }
            step: f32 = max(ctx.style.metrics.font_size * 2.5, 1)
            #partial switch touch.two_mode {
            case .PINCH:
                if distance > 0 && touch.two_distance > 0 { input.wheel.y += math.ln(distance / touch.two_distance) / math.ln(f32(TOUCH_PINCH_STEP)) }
            case .PAN:
                input.wheel += delta / step
            }
            touch.two_distance, touch.two_mid = distance, mid
        }
        // the pointer is the middle, so the wheel goes to what is there; nothing is pressed
        input.mouse_position = mid
        input.mouse_down, input.mouse_pressed, input.mouse_released, input.right_pressed = false, false, false, false
        ctx.active = 0
        hoverUpdate(ctx)
        return true
    }
    if touch.two {
        // one finger is left: it is no new tap, and the gesture ends with the last finger
        if input.mouse_down || input.mouse_released {
            input.mouse_down, input.mouse_pressed, input.mouse_released = false, false, false
            ctx.active, ctx.hover, ctx.hover_info = 0, 0, 0
            return true
        }
        touch.two, touch.two_mode = false, .UNDECIDED
    }
    return false
}

TOUCH_HANDLE :: 22              // logical pixels: the drawn grip under an end of a selection
TOUCH_HANDLE_HIT :: 44          // and the room it takes the finger from (it blocks the pointer for what lies under it)

// Handles at the ends of a selection (a finger only, a field or area that has a selection and the focus): a round grip under each end. A finger that lands on one holds that end and
// moves it to where the finger is, kept above the finger by the height of the handle so the end stays in sight; the widget calls `TouchHandleBegin` before its own pointer code, moves the
// end it names, and calls `TouchHandlesDraw` when it declares its element. The press is taken from where the grips were in the frame before.
// `line_height`: the height of the line of the end, for the point that is given back (the middle of that line under the finger).
TouchHandleBegin :: proc(ctx: ^Context, id: Id, line_height: f32) -> (grab: int, point: Vec2) {
    touch: ^TouchGrips = &ctx.grips
    if !ctx.touch.mode {
        touch.grab = 0
        return
    }
    if ctx.input.mouse_pressed && touch.handle_id == id && touch.handle_frame + 1 == ctx.frame {
        for k in 0 ..< 2 {
            offset: Vec2 = touch.handle_at[k] - ctx.input.mouse_position
            if touch.handle_shown[k] && abs(offset.x) <= TOUCH_HANDLE_HIT / 2 && abs(offset.y) <= TOUCH_HANDLE_HIT / 2 {
                touch.grab, touch.grab_id, touch.grab_offset = k + 1, id, offset
                break
            }
        }
    }
    if touch.grab != 0 && touch.grab_id == id {
        if ctx.input.mouse_down {
            ctx.focus = id            // the press that took the handle cleared the focus in UiBegin
            return touch.grab, ctx.input.mouse_position + touch.grab_offset - {0, TOUCH_HANDLE / 2 + line_height / 2}
        }
        touch.grab = 0
    }
    return
}

// `ends`: for each end of the selection the point under the line it is on (the middle of the end, the bottom of the line); `shown` says which ends are in view.
TouchHandlesDraw :: proc(ctx: ^Context, id: Id, ends: [2]Vec2, shown: [2]bool) {
    touch: ^TouchGrips = &ctx.grips
    if !ctx.touch.mode { return }
    style: ^BoxStyle = &touch.handle_style
    style^ = {}
    style.fill = {role = .ACCENT}
    style.radius = TOUCH_HANDLE / 2
    touch.handle_id, touch.handle_frame, touch.handle_shown = id, ctx.frame, shown
    for k in 0 ..< 2 {
        at: Vec2 = {ends[k].x, ends[k].y + TOUCH_HANDLE / 2 + 2}
        touch.handle_at[k] = at
        if !shown[k] { continue }
        grip: Id = IdFromString("##handle", id + Id(k))
        ElementOpen(ctx, {
            id = grip,
            layout = {size = {Fixed(TOUCH_HANDLE_HIT), Fixed(TOUCH_HANDLE_HIT)}, align = {x = .CENTER, y = .CENTER}},
            hit = {.BLOCKER},
            floating = {attach_to = .ROOT, parent_point = .LEFT_TOP, element_point = .LEFT_TOP, offset = at - {TOUCH_HANDLE_HIT / 2, TOUCH_HANDLE_HIT / 2}, z_index = 460},
        })
        ElementOpen(ctx, {
            layout = {size = {Fixed(TOUCH_HANDLE), Fixed(TOUCH_HANDLE)}},
            draw = {kind = .PANEL, part = {own = style}},
        })
        ElementClose(ctx)
        ElementClose(ctx)
    }
}
