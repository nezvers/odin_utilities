package ui

// The context of a ui: one per ui (a game may have one for the HUD and one for a menu). It owns no memory: the buffers come from a
// `Storage` of the user, the number of widgets with state is the constant UI_STATES.
//
//     storage: ui.Storage(512, 1024, 512, 8192)       // elements, commands, text lines, bytes of formatted text
//     ctx: ui.Context
//     ui.UiInit(&ctx, &storage, MeasureText)
//
//     // every frame
//     ui.UiBegin(&ctx, input, delta_time, screen_size, &style)
//     if ui.UiPanel(&ctx, "Settings") {
//         if ui.UiButton(&ctx, "Reset") { ... }
//         ui.UiSlider(&ctx, "Volume", &volume, 0, 100)
//     }
//     ui.UiEnd(&ctx)
//     ui.UiRender(&ctx)       // where the frame wants it: the style procs draw into whatever batch is open

import hm "core:container/handle_map"
import "core:fmt"
import "core:math"
import "core:mem"

// The memory of a context, sized by the user. `ELEMENTS` is the most elements (a widget is one or two, a text line is one) in a frame,
// `COMMANDS` the most things to draw, `LINES` the most wrapped text lines, `TEXT` the bytes UiFormat may use in a frame.
Storage :: struct($ELEMENTS: int, $COMMANDS: int, $LINES: int, $TEXT: int) {
    elements: [ELEMENTS]Element,
    children: [ELEMENTS]i32,
    child_buffer: [ELEMENTS]i32,
    scratch: [ELEMENTS]i32,
    element_slots: [ELEMENTS * 2]i32,
    hits: [ELEMENTS]HitBox,
    commands: [COMMANDS]Command,
    lines: [LINES]TextLine,
    text: [TEXT]u8,
}

StorageDefault :: Storage(1024, 2048, 1024, 16384)         // a label of a button is a text line too

// The element that covers the screen: the container every widget of the frame is in, unless it is declared in another one
ROOT_ID :: Id(0x7a6d426d)       // IdFromString("ui_root"), a test keeps them equal

Context :: struct {
    // buffers of the user's Storage
    elements: []Element,
    element_count: int,
    children: []i32,
    children_count: int,
    child_buffer: []i32,
    child_buffer_count: int,
    scratch: []i32,
    element_slots: []i32,           // element index + 1 by id, 0 for empty
    hits: []HitBox,
    hit_count: int,                 // kept from the last frame
    commands: []Command,
    command_count: int,
    lines: []TextLine,
    line_count: int,
    text_buffer: []u8,
    text_used: int,

    // the stacks of the elements that are open
    open_stack: [UI_MAX_DEPTH]i32,
    seed_stack: [UI_MAX_DEPTH]Id,
    clip_stack: [UI_MAX_DEPTH * 2]i32,
    root_stack: [UI_MAX_DEPTH]i32,
    open_count: int,
    clip_count: int,
    root_stack_count: int,
    split_stack: [UI_MAX_SPLITS]SplitFrame,   // the splits that are open (resize.odin)
    split_count: int,
    split_lost: int,                          // splits opened deeper than the stack: they are plain boxes
    extensions: Extensions,                   // the states of the widget packages (extension.odin)
    clipboard: Clipboard,
    settings: Settings,             // click times, drag distances (settings.odin)
    select: TextSelect,             // the selection of the text that is read (select.odin)
    combo_filter: [UI_COMBO_FILTER]u8,              // the text of the search field of the combo box that is open (widgets_combo.odin)
    combo_filter_length: int,
    type_buffer: [TYPE_AHEAD_MAX]u8,    // the type-ahead prefix (typeahead.odin), lower case
    type_length: int,
    type_idle: f32,                 // seconds since the last letter
    type_fresh: bool,               // a letter was typed in this frame
    combo_owner: Id,                                // the combo box that is open
    entry_id: Id,                                   // the value bar that is being typed into (0: none): one at a time, its text is in entry_buffer
    entry_buffer: [24]u8,
    entry_length: int,
    text_undo: TextUndo,                            // the history of the text field that has the focus (textundo.odin)
    edit: EditMode,                                 // edit mode: the mask and the pick (edit.odin)
    measure_cache: MeasureCache,                    // sizes of texts already measured (measure.odin)
    roots: [UI_MAX_ROOTS]Root,
    root_count: int,
    aspect_count: int,              // the elements of the frame with an aspect ratio: without any their passes are left out
    placed_id: Id,                  // while the elements get their places: the widget whose parts are drawn, and its state
    placed_state: ^WidgetState,

    // widgets that remember something between frames
    states: hm.Static_Handle_Map(UI_STATES, WidgetState, StateHandle),
    state_slots: [UI_STATES * 2]StateSlot,
    dummy_state: WidgetState,

    // the frame
    input: Input,
    delta_time: f32,
    time: f64,
    screen: Vec2,
    frame: u32,
    style: ^Style,
    measure: MeasureProc,
    user: rawptr,                   // for the glue: the painter that knows the framework
    culling: bool,                  // leave out what is outside of the screen and of its clip (on by default)

    // who has the pointer and the keyboard
    hover: Id,                      // the interactive element under the pointer (from the layout of the last frame)
    hover_scroll: Id,               // the scrolling container the wheel is for
    hover_scrolls: [TOUCH_CHAIN]Id, // and the ones around it, inside out: a finger that reaches the end of the first goes on with the next (touch.odin)
    hover_scroll_count: int,
    hover_kind: StyleKind,          // what the hovered element draws
    touch: Touch,                   // the finger: see touch.odin
    grips: TouchGrips,              // the handles of a selection under a finger: see touch.odin
    tap_height: f32,                // the least height of what is tapped in this frame, 0 with a mouse (UiControlHeight)
    pointer_over_ui: bool,          // the pointer is over something of the ui: a game should not take the click
    active: Id,                     // the widget that holds the mouse press
    focus: Id,                      // the widget that gets the keyboard, the gamepad and the navigation (see nav.odin)
    hover_root: Id,                 // the floating element (popup, window) the hovered widget is in, 0 for the main layer
    focus_memory: [UI_MAX_ROOTS * 2]FocusMemory,     // per window or popup: the widget in it that had the focus last
    focus_memory_count: int,
    drag: DragState,
    press_position: Vec2,           // where the last press was (a drag starts some pixels from it)
    tag_stack: [16]Id,
    tag_count: int,
    face_tags: [FaceTag]Id,         // the names of the faces as tags, for the texts of layout functions
    section: u8,                    // the section that is open: every element declared now carries its number to the style, which may have a theme of its own for it (default_style/theme_section.odin). 0: none
    section_count: int,             // how many the frame has so far
    section_depth: int,
    measure_tags: [DRAW_TAGS]Id,    // the tags of the text that is measured right now (all 0: none): a measure proc reads them to measure in the face the style draws that text in (UiMeasureHasTag)
    disabled_depth: int,            // UiDisabled scopes that are open
    animating: bool,                // some fade of the last frame had not arrived yet (UiAnimating)
    cursor: Cursor,                 // what the pointer is over (UiCursor)
    last_press_id: Id,              // the widget of the last press and when, for double clicks
    last_press_time: f64,
    peak: Usage,                    // the highest use of each buffer so far (UiUsage)
    hover_info: Id,                 // the HOVER element under the pointer
    tooltip_shown: bool,            // this frame has a tooltip: a name that was cut short does not put another one over it
    cut_name: CutName,
    reveal_open: Id,                // the body of a header that was just opened: a scrolling container shows it (as much as fits) once it is laid out
    modal_root: Id,                 // the dialog that was open at the end of the last frame: navigation stays in it
    modal_next: Id,
    open_menu: Id,                  // the menu of the bar that is open
    menu_close: bool,               // a menu item was used this frame: the menus close
    menu_depth: int,
    menu_opened: [8]bool,
    menu_popups: [8]Id,             // the popup of the open menu at each depth (0: none): a press in a submenu is a press in the menu
    menu_type: [8]MenuTypeAhead,    // per menu depth: what the items declared so far say about where a typed letter goes
    fold_stack: [UI_MAX_DEPTH]Id,   // the headers whose body is open at the moment (UiCollapsing)
    fold_count: int,
    activate: bool,                 // UiActivate was called this frame
    dropdown_picked: Id,            // the dropdown whose option was clicked this frame, also when it was the chosen one already (UiDropdownPicked)
    cancel_pending: bool,           // the cancel action came this frame and nothing took it yet (a dropdown, a text field: UiCancelled is what is left)
    reveal_next: bool,              // the focus moved late in the last frame (type-ahead): `reveal` in this one
    keyboard_wanted: bool,          // a text field that can be typed into has the focus this frame: the glue shows the on-screen keyboard (UiKeyboardWanted)
    keyboard_before: bool,          // keyboard_wanted of the frame before (a container opens before the field is declared)
    keyboard_rect: Rect,            // that field (x, y, width, height), from the last frame
    keyboard_reveal: int,           // frames left that show the focused field after the keyboard changed its height
    keyboard_last: f32,             // Input.keyboard_height of the frame before: a change reveals the focused field
    reveal: bool,                   // the focus moved this frame: a scrolling container shows the focused widget
    last_id: Id,                    // the last widget declared (UiNavLink works on it)
    problems: Problems,
    overflow: bool,
}

UiInit :: proc(ctx: ^Context, storage: ^Storage($E, $C, $L, $T), measure: MeasureProc, user: rawptr = nil) {
    assert(measure != nil, "ui needs a text measuring proc")
    ctx^ = {}
    ctx.settings = SettingsDefault()
    ctx.elements = storage.elements[:]
    ctx.children = storage.children[:]
    ctx.child_buffer = storage.child_buffer[:]
    ctx.scratch = storage.scratch[:]
    ctx.element_slots = storage.element_slots[:]
    ctx.hits = storage.hits[:]
    ctx.commands = storage.commands[:]
    ctx.lines = storage.lines[:]
    ctx.text_buffer = storage.text[:]
    ctx.measure = measure
    ctx.face_tags = {.STRONG = IdFromString("strong"), .ITALIC = IdFromString("italic"), .MONO = IdFromString("mono")}
    ctx.user = user
    ctx.culling = true
}

// Starts a frame. `screen` is the size of the area the ui covers (the window). `style` is used by the widgets for their sizes and
// by UiRender for the drawing, and has to stay alive until the frame is rendered.
UiBegin :: proc(ctx: ^Context, input: Input, delta_time: f32, screen: Vec2, style: ^Style) {
    assert(style != nil)
    ctx.frame += 1
    ctx.time += f64(delta_time)
    ctx.delta_time = delta_time
    ctx.screen = {screen.x, max(screen.y - max(input.keyboard_height, 0), 0)}      // the ui lays out above the keyboard: windows keep inside and a field is never under it
    ctx.style = style
    ctx.input = input
    typeAheadUpdate(ctx)
    extensionsBegin(ctx)
    editFilterInput(ctx)
    ctx.element_count = 0
    ctx.children_count = 0
    ctx.child_buffer_count = 0
    ctx.command_count = 0
    ctx.line_count = 0
    ctx.text_used = 0
    ctx.open_count = 0
    ctx.clip_count = 0
    ctx.root_stack_count = 0
    ctx.split_count = 0
    ctx.split_lost = 0
    ctx.root_count = 0
    ctx.aspect_count = 0
    ctx.problems = {}
    ctx.overflow = false
    ctx.activate = false
    ctx.disabled_depth = 0
    ctx.tag_count = 0
    ctx.section, ctx.section_count, ctx.section_depth = 0, 0, 0
    ctx.menu_close = false
    ctx.menu_depth = 0
    ctx.fold_count = 0
    ctx.cancel_pending = false
    ctx.dropdown_picked = 0
    ctx.tooltip_shown = false
    ctx.cut_name.text = ""
    // a container learns its new (shorter) size one frame late: the focused field is shown for a few frames after the keyboard's height changed
    if input.keyboard_height != ctx.keyboard_last { ctx.keyboard_reveal = 3 }
    ctx.reveal = ctx.reveal_next || ctx.keyboard_reveal > 0
    ctx.keyboard_reveal = max(ctx.keyboard_reveal - 1, 0)
    ctx.keyboard_last = input.keyboard_height
    if input.keyboard_hide && ctx.keyboard_wanted { ctx.focus = 0 }      // closed by the person: the field lets go (focus is cleared again by nothing else, so it stays closed)
    ctx.keyboard_before = ctx.keyboard_wanted
    ctx.keyboard_wanted = false
    ctx.reveal_next = false
    mem.zero_slice(ctx.element_slots)

    // the pointer of this frame against the layout of the last one
    hoverUpdate(ctx)
    if input.mouse_pressed {
        ctx.focus = 0           // a click that lands on a text field gives it the focus back
    }
    if !input.mouse_down && !input.mouse_released {
        ctx.active = 0
    }
    touchUpdate(ctx)
    touchSizeUpdate(ctx)

    // the default actions of this frame move the focus before any widget is declared, so the widgets of this frame see it
    ctx.cancel_pending = .CANCEL in input.actions || .ESCAPE in input.keys
    ctx.select.group_count, ctx.select.row_group, ctx.select.keep_press = 0, 0, false      // the lists of the frame register themselves again
    if ctx.select.tag == 0 { ctx.select.tag = IdFromString(TEXT_SELECTABLE) }
    // with Shift the arrows, Home and End move the end of a selection of read text (select.odin) and not the focus
    select_keys: Actions = selectKeysTaken(ctx, input)
    for action in Action {
        if action in input.actions && action not_in select_keys { UiAction(ctx, action) }
    }

    // the root covers the screen, every other element is inside of it
    ElementOpen(ctx, {
        id = ROOT_ID,
        layout = {size = {Fixed(ctx.screen.x), Fixed(ctx.screen.y)}},
    })
    ctx.roots[0] = {element = 0, parent = -1, clip = -1}
    ctx.root_count = 1
    ctx.root_stack[0] = 0
    ctx.root_stack_count = 1
}

// Ends the frame: the layout is calculated and the commands for UiRender are made. The input of the next UiBegin is tested against it.
UiEnd :: proc(ctx: ^Context) {
    cutNameShow(ctx)
    ElementClose(ctx)
    if ctx.open_count != 0 {
        if !ctx.overflow { ctx.problems += {.UNBALANCED} }        // after an overflow nothing is closed any more: that problem is reported already
        ctx.open_count = 0
    }
    stateSmooth(ctx)
    usageRecord(ctx)
    if !ctx.overflow {
        LayoutCalculate(ctx)
        selectAfterLayout(ctx)
    } else {
        ctx.command_count = 0
    }
    extensionsAfterLayout(ctx)
    editResolve(ctx)
    stateCollect(ctx)
    focusMemoryRecord(ctx)
    dragEnd(ctx)
    ctx.modal_root, ctx.modal_next = ctx.modal_next, 0
    if ctx.focus != 0 && stateFind(ctx, ctx.focus) == nil {
        ctx.focus = 0           // the focused widget is gone
    }
    if ctx.input.mouse_released {
        ctx.active = 0
    }
}

// True when the pointer is over something of the ui (a widget, a panel, a popup): the game should not use that click
UiPointerOverUi :: proc(ctx: ^Context) -> bool {
    return ctx.pointer_over_ui
}

// What went wrong in the last frame, empty when all is fine
UiProblems :: proc(ctx: ^Context) -> Problems {
    return ctx.problems
}

// The commands of the last frame in draw order, for a user that wants to draw them without a Style
UiCommands :: proc(ctx: ^Context) -> []Command {
    return ctx.commands[:ctx.command_count]
}

// A formatted string that lives until the end of the frame (names and values of widgets are made with it: no allocations)
UiFormat :: proc(ctx: ^Context, format: string, args: ..any) -> string {
    free_space: []u8 = ctx.text_buffer[ctx.text_used:]
    written: string = fmt.bprintf(free_space, format, ..args)
    if len(written) == len(free_space) {
        // full or exactly full: the text may be cut
        ctx.problems += {.TEXT_FULL}
    }
    ctx.text_used += len(written)
    return written
}

// Where an element was in the last frame, false when it was not there. Valid after UiEnd (and until the next UiBegin).
UiElementRect :: proc(ctx: ^Context, id: Id) -> (rect: Rect, found: bool) {
    index: i32 = elementFind(ctx, id)
    if index < 0 { return {}, false }
    return ctx.elements[index].rect, true
}

// ------------------------------------------------------------------------------------------------------------------------
// The pointer

@(private)
hoverUpdate :: proc(ctx: ^Context) {
    ctx.hover = 0
    ctx.hover_info = 0
    ctx.cursor = .ARROW
    ctx.hover_root = 0
    ctx.hover_scroll, ctx.hover_scroll_count = 0, 0
    ctx.hover_kind = .NONE
    ctx.pointer_over_ui = false
    point: Vec2 = ctx.input.mouse_position
    i: int = ctx.hit_count - 1
    covered: bool       // a scroll area covers what is below for the pointer, but a finger still hands its motion on to the scroll areas around it (touch.odin)
    for ; i >= 0; i -= 1 {
        box: ^HitBox = &ctx.hits[i]
        if !RectContains(box.rect, point) || !RectContains(box.clip_rect, point) { continue }
        if covered {
            if .SCROLL in box.kinds && ctx.hover_scroll_count < TOUCH_CHAIN { ctx.hover_scrolls[ctx.hover_scroll_count] = box.id; ctx.hover_scroll_count += 1 }
            if .BLOCKER in box.kinds && .SCROLL not_in box.kinds { break }
            continue
        }
        ctx.pointer_over_ui = true
        if .HOVER in box.kinds && ctx.hover_info == 0 { ctx.hover_info = box.id }
        if .INTERACTIVE in box.kinds && ctx.hover == 0 {
            ctx.hover = box.id
            ctx.hover_kind = box.draw_kind
            ctx.hover_root = box.root
            ctx.cursor = box.cursor
        }
        if .SCROLL in box.kinds {
            if ctx.hover_scroll == 0 { ctx.hover_scroll = box.id }
            if ctx.hover_scroll_count < TOUCH_CHAIN { ctx.hover_scrolls[ctx.hover_scroll_count] = box.id; ctx.hover_scroll_count += 1 }
        }
        if .BLOCKER in box.kinds {
            if ctx.hover == 0 { ctx.hover_root = box.root }
            if .SCROLL not_in box.kinds { break }           // what is below is covered
            covered = true
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The state of widgets: a handle map of fixed size, found by id through a small table (rebuilt at the end of every frame)

stateFind :: proc(ctx: ^Context, id: Id) -> ^WidgetState {
    if id == 0 { return nil }
    slot: int = int(u32(id) % u32(len(ctx.state_slots)))
    for _ in 0 ..< len(ctx.state_slots) {
        entry: StateSlot = ctx.state_slots[slot]
        if entry.id == 0 { return nil }
        if entry.id == id {
            state, ok := hm.get(&ctx.states, entry.handle)
            if ok { return state }
            return nil
        }
        slot = (slot + 1) % len(ctx.state_slots)
    }
    return nil
}

// The state of a widget, made when it is not there yet. It lives while the widget is declared every frame.
stateGet :: proc(ctx: ^Context, id: Id) -> ^WidgetState {
    state: ^WidgetState = stateFind(ctx, id)
    if state == nil {
        handle, ok := hm.add(&ctx.states, WidgetState{id = id})
        if !ok {
            ctx.problems += {.STATES_FULL}
            ctx.dummy_state = {}
            return &ctx.dummy_state
        }
        slot: int = int(u32(id) % u32(len(ctx.state_slots)))
        for ctx.state_slots[slot].id != 0 {
            slot = (slot + 1) % len(ctx.state_slots)
        }
        ctx.state_slots[slot] = {id, handle}
        state = hm.get(&ctx.states, handle)
    }
    state.last_frame = ctx.frame
    return state
}

// The hover and press values that fade with time, for styles that animate
@(private)
stateSmooth :: proc(ctx: ^Context) {
    step: f32 = animationStep(ctx.delta_time, ANIMATION_RATE)
    ctx.animating = false
    it := hm.iterator_make(&ctx.states)
    for state, _ in hm.iterate(&it) {
        hover_target: f32 = 1 if ctx.hover == state.id && (ctx.active == 0 || ctx.active == state.id) else 0
        press_target: f32 = 1 if ctx.active == state.id else 0
        if follow(&state.hover, hover_target, step) { ctx.animating = true }
        if follow(&state.press, press_target, step) { ctx.animating = true }
    }
}

// How fast the fades of widgets arrive: the distance left is cut in half this many times a second
ANIMATION_RATE :: 18

// The part of the distance a value covers in `dt` seconds: independent of the frame rate (two frames of half the time arrive at the same place)
animationStep :: proc(dt: f32, rate: f32) -> f32 {
    return 1 - math.pow(2, -rate * max(dt, 0))
}

// Moves `value` towards `target` by `step` of the distance, and snaps when it is near. True while it is still moving.
@(private)
follow :: proc(value: ^f32, target: f32, step: f32) -> bool {
    if abs(target - value^) < 0.004 {
        value^ = target
        return false
    }
    value^ += (target - value^) * step
    return true
}

@(private)
FocusMemory :: struct {
    root: Id,
    focus: Id,
}

// Remembers which widget of which window (or popup: a floating root, 0 for the main layer) has the focus now
@(private)
focusMemoryRecord :: proc(ctx: ^Context) {
    if ctx.focus == 0 { return }
    for i in 0 ..< ctx.hit_count {
        box: ^HitBox = &ctx.hits[i]
        if box.id != ctx.focus { continue }
        for &entry in ctx.focus_memory[:ctx.focus_memory_count] {
            if entry.root == box.root {
                entry.focus = ctx.focus
                return
            }
        }
        if ctx.focus_memory_count < len(ctx.focus_memory) {
            ctx.focus_memory[ctx.focus_memory_count] = {box.root, ctx.focus}
            ctx.focus_memory_count += 1
        } else {
            ctx.focus_memory[int(ctx.frame) % len(ctx.focus_memory)] = {box.root, ctx.focus}     // full: replaces one
        }
        return
    }
}

// Frames a widget may be left out of before the ui forgets its state
STATE_GRACE_FRAMES :: 2

// Forgets the widgets that were not declared for a few frames and rebuilds the table that finds the rest
@(private)
stateCollect :: proc(ctx: ^Context) {
    for i in 0 ..< len(ctx.state_slots) {
        ctx.state_slots[i] = {}
    }
    it := hm.iterator_make(&ctx.states)
    for state, handle in hm.iterate(&it) {
        // a widget that is absent for a frame or two keeps its state (a list that scrolls a row out, a header that flickers)
        if ctx.frame - state.last_frame > STATE_GRACE_FRAMES {
            hm.remove(&ctx.states, handle)
            continue
        }
        slot: int = int(u32(state.id) % u32(len(ctx.state_slots)))
        for ctx.state_slots[slot].id != 0 {
            slot = (slot + 1) % len(ctx.state_slots)
        }
        ctx.state_slots[slot] = {state.id, handle}
    }
}

// How much of each buffer a frame used: for sizing a Storage (the numbers are in the units of its parameters)
Usage :: struct {
    elements: int,
    commands: int,
    lines: int,
    text_bytes: int,
    roots: int,
    states: int,
    hits: int,
}

// What the last frame used, and the highest of every frame so far (`peak`). Compare with the capacities of the Storage and UI_STATES.
UiUsage :: proc(ctx: ^Context) -> (now: Usage, peak: Usage) {
    now = {
        elements = ctx.element_count, commands = ctx.command_count, lines = ctx.line_count, text_bytes = ctx.text_used,
        roots = ctx.root_count, states = stateCount(ctx), hits = ctx.hit_count,
    }
    return now, ctx.peak
}

@(private)
usageRecord :: proc(ctx: ^Context) {
    now: Usage = {
        elements = ctx.element_count, commands = ctx.command_count, lines = ctx.line_count, text_bytes = ctx.text_used,
        roots = ctx.root_count, states = stateCount(ctx),
    }
    ctx.peak.elements = max(ctx.peak.elements, now.elements)
    ctx.peak.text_bytes = max(ctx.peak.text_bytes, now.text_bytes)
    ctx.peak.roots = max(ctx.peak.roots, now.roots)
    ctx.peak.states = max(ctx.peak.states, now.states)
}

// True while some fade of the widgets (hover, press) has not arrived: a host that draws on demand keeps drawing frames while it is true and
// then waits for the next input
UiAnimating :: proc(ctx: ^Context) -> bool {
    return ctx.animating
}

// What the mouse cursor should look like now: the glue sets the real one (raylib: SetMouseCursor)
UiCursor :: proc(ctx: ^Context) -> Cursor {
    return ctx.cursor
}

// A value that follows `target` in time (a fade, a slide) kept by the ui under `id` (a widget id or one made with IdFromString); a style gets the id from
// `DrawInfo.id` and the target from what it knows. The first call starts at the target.
UiAnimate :: proc(ctx: ^Context, id: Id, target: f32, rate: f32 = ANIMATION_RATE) -> f32 {
    state: ^WidgetState = stateGet(ctx, id)
    if !state.initialized {
        state.initialized = true
        state.anim = target
    }
    if follow(&state.anim, target, animationStep(ctx.delta_time, rate)) { ctx.animating = true }
    return state.anim
}

@(private)
stateCount :: proc(ctx: ^Context) -> int {
    return max(int(ctx.states.used_len) - int(ctx.states.unused_len) - 1, 0)       // slot 0 is the empty handle
}
