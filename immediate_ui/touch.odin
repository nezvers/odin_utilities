package ui

import "core:math"

// A finger on the ui. The glue fills `Input.touch` while a touch is down (and on the frame it goes up); a touch is also the left button (`mouse_down`, `mouse_position`),
// so every widget that a mouse can click or drag works by touch without knowing it. What a mouse does not need and a finger does, is here:
//   - no hover: a finger that is up is over nothing (no stuck highlight, no tooltip of the last tap); the mode ends when the real mouse moves.
//   - scroll by dragging: a finger that lands on something that is only tapped (a button, a row, a label, a panel; `TOUCH_TAP_KIND`) inside of a scrolling container and then moves more
//     than `TOUCH_SLOP` scrolls that container (the wheel of the frame is the motion, so every scroll area, list and table follows) and the tap is cancelled; a finger that lands on
//     a slider, a knob, a canvas or a window title drags that widget as before. A fling goes on for a moment after the finger leaves.
//   - long press: a finger held still for `TOUCH_LONG_SECONDS` is a right press (the context menu of what is under it) and the tap is cancelled.
//   - size: what is tapped (a button, a slider, a row, a menu item, the head of a table) is at least `Settings.touch_height` (44) high, and a scroll bar, the handle of a split and the edges
//     of a window are wider (`Settings.touch_size` says when). It changes between two touches, never under a finger. A size that the program gives stays, and so does the look of the
//     parts: the knob of a slider and the mark of a toggle do not grow. A widget asks for its height with `UiControlHeight`, never with `metrics.control_height`.
// Limits: one finger (no pinch, no two finger scroll), a scroll gesture does not pass on to the container around when the inner one is at its end, a list row is selected when the
// finger lands (not when it leaves), the on-screen keyboard is the glue's.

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
    container: Id,              // the scrolling container under the finger when it landed (0: none, or the finger landed on a widget that takes drags)
    scrolling: bool,
    horizontal: bool,           // the axis of the scroll, decided when the slop is passed
    velocity: f32,              // pixels per second along that axis, smoothed
    fling: bool,
    long_done: bool,            // the long press fired: the release is no click
}

// What a finger may start a scroll on: these are tapped, not dragged
touchTapKind :: proc(kind: StyleKind) -> bool {
    #partial switch kind {
    case .NONE, .PANEL, .LABEL, .BUTTON, .TOGGLE, .RADIO, .SELECTABLE, .TAB, .COLLAPSING, .DROPDOWN, .DROPDOWN_ITEM, .MENU_ITEM, .SWITCH, .CHIP, .SEGMENT, .BREADCRUMB,
         .DATE_CELL, .SWATCH, .SCROLL_AREA, .SEPARATOR, .SEPARATOR_TEXT, .BADGE, .AVATAR, .ICON, .BULLET, .FILL, .PROGRESS, .SPINNER, .GLYPH:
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
    ended_scroll: bool
    step: f32 = max(ctx.style.metrics.font_size * 2.5, 1)       // the pixels of a wheel line (scrollStep without the zoom of a container: a zoomed one divides it again)

    if input.mouse_pressed {
        tap: bool = ctx.hover == 0 || touchTapKind(ctx.hover_kind)
        touch^ = {mode = true, last_position = touch.last_position, tracking = true, start = input.mouse_position, previous = input.mouse_position, container = ctx.hover_scroll if tap else 0}
    } else if touch.tracking && input.mouse_down {
        touch.held += ctx.delta_time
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
            if moved.x * moved.x + moved.y * moved.y <= TOUCH_SLOP * TOUCH_SLOP && ctx.hover != 0 {
                input.right_pressed = true
                touch.long_done = true
                ctx.active = 0          // the tap is over: the release is no click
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
        ctx.hover = 0
    } else if !finger {
        ctx.hover, ctx.hover_info = 0, 0
    }
}

@(private)
touchPan :: proc(ctx: ^Context, pan: f32, step: f32) {
    if ctx.touch.horizontal { ctx.input.wheel.x += pan / step } else { ctx.input.wheel.y += pan / step }
}
