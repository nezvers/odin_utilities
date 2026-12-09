package widgets

import "core:time"
import tui ".."

// Immediate mode widgets. Calling a widget draws it, handles the input meant for it and reports what happened:
//
//   UiBegin(&ui)                                          // takes this frame's events from the Tui
//   inner := Box(&ui, area, "Processes")
//   if List(&ui, inner, names, &list_state) { ... }        // the selection changed
//   UiEnd(&ui)                                            // popups, tooltip and toasts over everything
//   tui.TuiPresent(&screen)
//
// A stateful widget takes a pointer to a state struct you own; that pointer is also its identity for keyboard focus (`UiFocus`,
// `UiFocusOrder`). Events a widget uses are consumed; `UiUnhandled` gives the rest to the program. Nothing allocates: the Ui is one struct with
// fixed storage, and the state structs of the widgets take their buffers from you. The Ui holds slices into itself after `UiBegin`: do not copy it.

EVENTS_MAX :: 64                                         // events one frame handles (the rest wait for the next frame)
OVERLAYS_MAX :: 8
POPUPS_MAX :: 8                                          // popups open at the same time
CLIPBOARD_MAX :: 4096
CLICK_MS :: 500                                          // presses this close in time and place are a double or triple click

// The pointer, kept from the events of every frame.
Pointer :: struct {
    x, y: int,
    inside: bool,                                        // over the terminal, as far as we know
    // The terminal reports motion without a button held. Until a Move was seen nothing is hovered: a terminal that reports clicks only would
    // leave the hover where the last click was.
    moves: bool,
}

// Why the pointer is not over the widgets being drawn now.
PointerHold :: enum u8 {
    NO,
    MODAL,                                               // under a modal (until `Modal` is called)
    POPUP,                                               // an open popup has the whole frame
}

// A procedure that draws a popup (a select's options, an open menu, a calendar) over everything once all widgets are drawn. `data` is the state
// of the widget, which is yours and stays where it is.
Overlay :: struct {
    draw: proc(ui: ^Ui, data: rawptr),
    data: rawptr,
    owner: ^bool,                                        // the `open` flag of the popup (see `UiPopup`): the topmost popup is drawn last
}

Ui :: struct {
    t: ^tui.Tui,
    theme: Theme,
    now: time.Tick,                                      // when the frame began: toasts and animations run on it
    frame: u64,

    // This frame's events. The widgets see `events` (empty under a modal or a popup), `store` holds all.
    store: [EVENTS_MAX]tui.Event,
    handled_store: [EVENTS_MAX]bool,
    store_count: int,
    events: []tui.Event,
    handled: []bool,                                     // parallel to `events`: used by a widget
    held: []tui.Event,                                   // the frame's events, held back from the widgets under a modal
    popup: ^bool,                                        // `open` of the popup that takes every event, or nil
    popup_events: []tui.Event,
    modal_open: ^bool,                                   // `open` of the modal drawn last frame (set again by the modal drawn now)
    // The popups that are open stack: the one that opened last is on top, takes all events of the frame and is drawn over the others; when it
    // closes the one under it has the events. `popup_seen` collects the popups drawn this frame (`UiPopup`), `popups` is the stack the frame began with.
    popups: [POPUPS_MAX]^bool,
    popup_count: int,
    popup_seen: [POPUPS_MAX]^bool,
    popup_seen_count: int,
    pointer_held: PointerHold,

    // Kept from frame to frame.
    focus: rawptr,                                       // the state of the widget that receives keys
    active: rawptr,                                      // the widget being dragged with the mouse
    hover: rawptr,                                       // the widget that claimed the pointer this frame...
    hover_last: rawptr,                                  // ...and last frame
    pointer: Pointer,
    pointer_moved: bool,                                 // this frame's events moved the pointer...
    pointer_acted: bool,                                 // ...or pressed, clicked or scrolled something
    click_x, click_y: int,
    click_at: time.Tick,
    click_count: u8,
    animating: bool,                                     // something drawn last frame is still moving (a tween): keep drawing frames

    overlays: [OVERLAYS_MAX]Overlay,
    overlay_count: int,

    clipboard: [CLIPBOARD_MAX]u8,
    clipboard_length: int,
    copied: bool,                                        // something was copied this frame: `UiEnd` sends it with OSC 52

    glyphs: [PEN_LINE_MAX]Glyph,                         // scratch line of the pens

    access: [ACCESS_MAX]AccessNode,                      // what the widgets list of themselves while they are drawn (see access.odin)
    access_count: int,
    access_lost: int,

    toasts: Toasts,
    tooltip: TooltipMemory,
    modal_fade: ModalFade,
}

UiInit :: proc(ui: ^Ui, t: ^tui.Tui, theme: Theme = THEME_DEFAULT) {
    ui^ = {t = t, theme = theme}
}

// Starts a frame: takes the events that wait in the Tui (up to EVENTS_MAX), counts clicks, follows the pointer and fills the screen with the
// background of the theme if it has one.
UiBegin :: proc(ui: ^Ui, now: time.Tick = {}) {
    ui.now = now if now != {} else time.tick_now()
    ui.frame += 1
    ui.store_count = 0
    for ui.store_count < EVENTS_MAX {
        event, ok := tui.TuiNextEvent(ui.t)
        if !ok {
            break
        }
        if mouse, is_mouse := event.(tui.Mouse); is_mouse && mouse.kind == .PRESS && mouse.button == .LEFT {
            mouse.clicks = UiCountClick(ui, mouse.x, mouse.y)
            event = mouse
        }
        ui.store[ui.store_count] = event
        ui.handled_store[ui.store_count] = false
        ui.store_count += 1
    }
    all: []tui.Event = ui.store[:ui.store_count]
    ui.events = all
    ui.handled = ui.handled_store[:ui.store_count]
    ui.held = nil
    ui.popup = nil
    ui.popup_events = nil
    ui.pointer_held = .NO
    ui.hover_last = ui.hover
    ui.hover = nil
    ui.overlay_count = 0
    ui.access_count = 0
    ui.access_lost = 0
    ui.copied = false
    UiTrackPointer(ui, all)
    TooltipBegin(ui, all)
    ToastsBegin(ui, all)
    // An open popup takes every event, even from inside a modal. While a modal is open the widgets drawn before it see no events; `Modal` hands
    // them back.
    if top := UiPopupTop(ui); top != nil {
        ui.popup = top
        ui.popup_events = all
        ui.events = all[:0]
        ui.handled = ui.handled_store[:0]
        ui.pointer_held = .POPUP
    } else if ui.modal_open != nil && ui.modal_open^ {
        ui.held = all
        ui.events = all[:0]
        ui.handled = ui.handled_store[:0]
        ui.pointer_held = .MODAL
    }
    if ui.modal_open == nil {
        ui.modal_fade = {}                               // closed: it fades in again next time
    }
    ui.modal_open = nil
    ui.popup_seen_count = 0
    ui.animating = false
    if ui.theme.background != {} {
        tui.TuiClear(ui.t, ui.theme.background)
    }
}

// Finishes the frame: the popups, then the tooltip and the toasts, over everything else; sends what was copied.
UiEnd :: proc(ui: ^Ui) {
    UiPopupsUpdate(ui)
    top: ^bool = UiPopupTop(ui)
    tui.TuiClip(ui.t, tui.TuiScreenRect(ui.t))            // not cut by a scroll view
    for pass in 0 ..< 2 {                                // the popups under the top one first, then the top one (and what has no popup flag, in the first pass)
        for index in 0 ..< ui.overlay_count {
            overlay: Overlay = ui.overlays[index]
            if (overlay.owner != nil && overlay.owner == top) == (pass == 1) {
                overlay.draw(ui, overlay.data)
            }
        }
    }
    ui.overlay_count = 0
    TooltipDraw(ui)
    ToastsDraw(ui)
    tui.TuiClipEnd(ui.t)
    if ui.copied {
        UiSendClipboard(ui)
    }
}

// Asks for a popup to be drawn over everything at the end of the frame.
UiOverlay :: proc(ui: ^Ui, draw: proc(ui: ^Ui, data: rawptr), data: rawptr, owner: ^bool = nil) {
    if ui.overlay_count < OVERLAYS_MAX {
        ui.overlays[ui.overlay_count] = {draw, data, owner}
        ui.overlay_count += 1
    }
}

// A popup that is open and drawn this frame says so with the `open` flag of its state (call it with the overlay). The flag is the identity of the
// popup in the stack. Popups that were open before stay under the new one; more than POPUPS_MAX are ignored.
UiPopup :: proc(ui: ^Ui, open: ^bool) {
    for index in 0 ..< ui.popup_seen_count {
        if ui.popup_seen[index] == open {
            return
        }
    }
    if ui.popup_seen_count < POPUPS_MAX {
        ui.popup_seen[ui.popup_seen_count] = open
        ui.popup_seen_count += 1
    }
}

// The popup on top of the stack the frame began with (open and holding the events), nil when none.
UiPopupTop :: proc(ui: ^Ui) -> ^bool {
    for index := ui.popup_count - 1; index >= 0; index -= 1 {
        if ui.popups[index]^ {
            return ui.popups[index]
        }
    }
    return nil
}

// The stack for the next frame: the popups still there keep their places, the ones that opened this frame go on top (in the order they were drawn).
@(private)
UiPopupsUpdate :: proc(ui: ^Ui) {
    kept: [POPUPS_MAX]^bool
    count: int
    for index in 0 ..< ui.popup_count {
        open: ^bool = ui.popups[index]
        for seen_index in 0 ..< ui.popup_seen_count {
            if ui.popup_seen[seen_index] == open && open^ {
                kept[count] = open
                count += 1
                break
            }
        }
    }
    for seen_index in 0 ..< ui.popup_seen_count {
        open: ^bool = ui.popup_seen[seen_index]
        if !open^ {
            continue
        }
        known: bool
        for index in 0 ..< count {
            known ||= kept[index] == open
        }
        if !known && count < POPUPS_MAX {
            kept[count] = open
            count += 1
        }
    }
    ui.popups = kept
    ui.popup_count = count
}

// ---- clicks and the pointer -----------------------------------------------------------------------------------------------------------------------------

@(private)
UiCountClick :: proc(ui: ^Ui, x: int, y: int) -> u8 {
    near: bool = ui.click_count > 0 && x == ui.click_x && y == ui.click_y && time.tick_diff(ui.click_at, ui.now) < CLICK_MS * time.Millisecond
    ui.click_count = ui.click_count % 3 + 1 if near else 1
    ui.click_x, ui.click_y, ui.click_at = x, y, ui.now
    return ui.click_count
}

// Follows the mouse through the events of the frame; losing the focus of the terminal takes the pointer away until it is reported again.
@(private)
UiTrackPointer :: proc(ui: ^Ui, events: []tui.Event) {
    for event in events {
        #partial switch value in event {
        case tui.Mouse:
            ui.pointer.moves ||= value.kind == .MOVE
            ui.pointer.x, ui.pointer.y, ui.pointer.inside = value.x, value.y, true
            if value.kind == .MOVE {
                ui.pointer_moved = true
            } else {
                ui.pointer_acted = true
            }
        case tui.Focus:
            if !value.gained {
                ui.pointer.inside = false
            }
        }
    }
}

// The pointer is somewhere a widget may react to: known, and not over a toast.
@(private)
UiPointerFree :: proc(ui: ^Ui) -> bool {
    return ui.pointer.inside && ui.pointer.moves && !ToastAt(ui, ui.pointer.x, ui.pointer.y)
}

// The pointer is on `area` (inside the clip) and the widget `id` may react to it.
UiPointerOn :: proc(ui: ^Ui, id: rawptr, area: tui.Rect) -> bool {
    return ui.pointer_held == .NO && (ui.active == nil || ui.active == id) &&
        tui.TuiRectContains(area, ui.pointer.x, ui.pointer.y) && tui.TuiRectContains(tui.TuiClipRect(ui.t), ui.pointer.x, ui.pointer.y) && UiPointerFree(ui)
}

// Whether the pointer rests on `area`, and where. A widget calls it with its state pointer every frame it is drawn; `UiHovered` answers from it.
// Nothing is hovered under a modal, an open popup or a toast, while another widget is dragged, after the terminal lost focus, or in a terminal
// that does not report motion.
UiHover :: proc(ui: ^Ui, id: rawptr, area: tui.Rect) -> (x: int, y: int, ok: bool) {
    ok = UiPointerOn(ui, id, area)
    if ok {
        ui.hover = id
    }
    return ui.pointer.x, ui.pointer.y, ok
}

// Whether the pointer is over the widget with this state: as of this frame once the widget is drawn, as of the last one before that.
UiHovered :: proc(ui: ^Ui, id: rawptr) -> bool {
    return id != nil && (ui.hover == id || (ui.hover == nil && ui.hover_last == id))
}

// ---- focus and events ----------------------------------------------------------------------------------------------------------------------------------

UiFocus :: proc(ui: ^Ui, id: rawptr) {
    ui.focus = id
}

UiFocused :: proc(ui: ^Ui, id: rawptr) -> bool {
    return id != nil && ui.focus == id
}

// Tab and Shift+Tab move the focus through `order` (wrapping around). When nothing in `order` has it yet, the first widget gets it.
UiFocusOrder :: proc(ui: ^Ui, order: []rawptr) {
    if len(order) == 0 {
        return
    }
    current: int = -1
    for id, index in order {
        if id == ui.focus {
            current = index
        }
    }
    if current < 0 {
        ui.focus = order[0]
        current = 0
    }
    for event, index in ui.events {
        if ui.handled[index] {
            continue
        }
        key, is_key := event.(tui.Key)
        if !is_key || key.code != .TAB || key.modifiers - {.SHIFT} != {} {
            continue
        }
        current = (current + len(order) - 1) % len(order) if .SHIFT in key.modifiers else (current + 1) % len(order)
        ui.focus = order[current]
        ui.handled[index] = true
    }
}

// Walks the events of the frame that no widget used yet.
EventIter :: struct {
    index: int,
}

// The next unused key of the frame, but only while the widget `id` has the focus. Mark it used with `UiConsume`.
//
//   it: EventIter
//   for key, index in UiNextKey(ui, id, &it) { ...; UiConsume(ui, index) }
UiNextKey :: proc(ui: ^Ui, id: rawptr, it: ^EventIter) -> (key: tui.Key, index: int, ok: bool) {
    if !UiFocused(ui, id) {
        return
    }
    for it.index < len(ui.events) {
        index = it.index
        it.index += 1
        if ui.handled[index] {
            continue
        }
        if value, is_key := ui.events[index].(tui.Key); is_key {
            return value, index, true
        }
    }
    return
}

// The next unused mouse event inside `area` and the clip (anywhere while `id` is the widget being dragged). The focus is not needed.
UiNextMouse :: proc(ui: ^Ui, id: rawptr, area: tui.Rect, it: ^EventIter) -> (mouse: tui.Mouse, index: int, ok: bool) {
    for it.index < len(ui.events) {
        index = it.index
        it.index += 1
        if ui.handled[index] {
            continue
        }
        if value, is_mouse := ui.events[index].(tui.Mouse); is_mouse {
            dragging: bool = id != nil && ui.active == id
            inside: bool = tui.TuiRectContains(area, value.x, value.y) && tui.TuiRectContains(tui.TuiClipRect(ui.t), value.x, value.y)
            if dragging || inside {
                return value, index, true
            }
        }
    }
    return
}

UiConsume :: proc(ui: ^Ui, index: int) {
    ui.handled[index] = true
}

// The next event no widget used, for the shortcuts of the program: call it after drawing the widgets.
UiUnhandled :: proc(ui: ^Ui, it: ^EventIter) -> (event: tui.Event, ok: bool) {
    all: []tui.Event = ui.store[:ui.store_count]
    for it.index < len(all) {
        index: int = it.index
        it.index += 1
        if !ui.handled_store[index] {
            return all[index], true
        }
    }
    return nil, false
}

// ---- clipboard ------------------------------------------------------------------------------------------------------------------------------------------------

// Keeps `text` as what was copied last and asks the terminal to take it (OSC 52, at the end of the frame). False when it does not fit.
UiCopy :: proc(ui: ^Ui, text: string) -> bool {
    if len(text) > CLIPBOARD_MAX {
        return false
    }
    copy(ui.clipboard[:], text)
    ui.clipboard_length = len(text)
    ui.copied = true
    return true
}

// What was copied last (by a widget of this Ui).
UiClipboard :: proc(ui: ^Ui) -> string {
    return string(ui.clipboard[:ui.clipboard_length])
}

@(private)
UiSendClipboard :: proc(ui: ^Ui) {
    tui.TuiWrite(ui.t, "\x1b]52;c;")
    source: []byte = ui.clipboard[:ui.clipboard_length]
    encoded: [256]byte
    for len(source) > 0 {
        piece: int = min(len(source), 192)               // a multiple of 3: no padding in the middle
        count: int = Base64Into(encoded[:], source[:piece])   // by hand into the fixed buffer: no allocation
        tui.TuiWrite(ui.t, string(encoded[:count]))
        source = source[piece:]
    }
    tui.TuiWrite(ui.t, "\x07")
}

@(private)
BASE64_ALPHABET := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

@(private)
Base64Into :: proc(into: []byte, data: []byte) -> int {
    count: int
    for index := 0; index < len(data); index += 3 {
        a: u32 = u32(data[index])
        b: u32 = u32(data[index + 1]) if index + 1 < len(data) else 0
        c: u32 = u32(data[index + 2]) if index + 2 < len(data) else 0
        value: u32 = a << 16 | b << 8 | c
        into[count] = BASE64_ALPHABET[value >> 18 & 63]
        into[count + 1] = BASE64_ALPHABET[value >> 12 & 63]
        into[count + 2] = BASE64_ALPHABET[value >> 6 & 63] if index + 1 < len(data) else '='
        into[count + 3] = BASE64_ALPHABET[value & 63] if index + 2 < len(data) else '='
        count += 4
    }
    return count
}
