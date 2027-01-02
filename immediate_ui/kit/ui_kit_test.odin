#+build !js
package ui_kit

import "core:sync"
import "core:testing"
import ui ".."
import ui_default "../default_style"
import kit "../../demo_kit"

// The tests run on several threads and two of them rebind the one table of the kit
@(private = "file")
table_lock: sync.Mutex

@(private = "file")
actionsOf :: proc(keys: kit.KeySet, mouse: kit.MouseButtons = {}) -> ui.Actions {
    ctx: kit.Context
    ctx.input.keys_pressed = keys
    ctx.input.keys_repeat = keys            // a key that goes down is a repeat too (the kit makes the set)
    ctx.input.keys_down = keys
    ctx.input.mouse_pressed = mouse
    return InputFrom(&ctx).actions
}

@(test)
test_a_focused_widget_of_the_ui_is_shared_as_the_focus_of_the_kit :: proc(t: ^testing.T) {
    ui_ctx: ^ui.Context = new(ui.Context)             // too big for the stack
    defer free(ui_ctx)
    kit_ctx: kit.Context
    FocusShare(ui_ctx, &kit_ctx)
    testing.expect(t, !kit_ctx.ui_focus_external, "nothing is focused")
    ui.UiFocus(ui_ctx, 7)
    FocusShare(ui_ctx, &kit_ctx)
    testing.expect(t, kit_ctx.ui_focus_external, "a focused widget of the ui")
    ui.UiFocus(ui_ctx, 0)
    FocusShare(ui_ctx, &kit_ctx)
    testing.expect(t, !kit_ctx.ui_focus_external, "and it is let go again")
}

@(test)
test_a_device_with_only_a_touch_screen_starts_with_the_sizes_of_a_finger :: proc(t: ^testing.T) {
    ui_ctx: ^ui.Context = new(ui.Context)             // too big for the stack
    defer free(ui_ctx)
    backend: kit.Backend
    kit_ctx: kit.Context
    kit_ctx.backend = &backend
    TouchSizeShare(ui_ctx, &kit_ctx)
    testing.expect_value(t, ui_ctx.settings.touch_size, ui.TouchSize.AUTO)        // a mouse and keyboard device grows its controls after the first touch
    backend.touch_only = true
    TouchSizeShare(ui_ctx, &kit_ctx)
    testing.expect_value(t, ui_ctx.settings.touch_size, ui.TouchSize.ALWAYS)
    ui_ctx.settings.touch_size = .NEVER                                          // the program chose
    TouchSizeShare(ui_ctx, &kit_ctx)
    testing.expect_value(t, ui_ctx.settings.touch_size, ui.TouchSize.NEVER)
}

// A phone draws at the density of its screen: the painter multiplies, a zoom keeps the density out of its own factor, and a program's scale is kept
@(test)
test_the_density_of_the_screen_multiplies_the_scale_of_the_painter :: proc(t: ^testing.T) {
    painter: ui_default.Painter
    testing.expect_value(t, ui_default.PainterScale(&painter), 1)
    painter.density = 3
    testing.expect_value(t, ui_default.PainterScale(&painter), 3)
    painter.scale = 2                                   // the scale demo: its own choice on top of the density
    testing.expect_value(t, ui_default.PainterScale(&painter), 6)
    painter.theme.scale = 1.25                          // and the one of the skin
    testing.expect_value(t, ui_default.PainterScale(&painter), 7.5)
    // the pointer and the screen the ui sees are in points: a finger at 330 pixels is at 110 points at the density 3
    source: kit.Input
    source.mouse_position = {330, 90}
    testing.expect_value(t, InputFrom(&kit.Context{input = source}, 3).mouse_position, ui.Vec2{110, 30})
}

// One test: the table of the kit is a global
@(test)
test_the_default_hotkeys_are_the_keys_that_were_fixed_before_and_can_be_rebound :: proc(t: ^testing.T) {
    sync.mutex_lock(&table_lock)
    defer sync.mutex_unlock(&table_lock)
    KeyMapOf()^ = KeyMapDefault()
    defer KeyMapOf()^ = KeyMapDefault()
    testing.expect_value(t, actionsOf({.ENTER}), ui.Actions{.ACCEPT})
    testing.expect_value(t, actionsOf({.SPACE}), ui.Actions{.ACCEPT, .SELECT})
    testing.expect_value(t, actionsOf({.ESCAPE}), ui.Actions{.CANCEL})
    testing.expect_value(t, actionsOf({.TAB}), ui.Actions{.FOCUS_NEXT})
    testing.expect_value(t, actionsOf({.TAB, .LEFT_SHIFT}), ui.Actions{.FOCUS_PREV})
    testing.expect_value(t, actionsOf({.UP}), ui.Actions{.UP})
    testing.expect_value(t, actionsOf({.LEFT}), ui.Actions{.LEFT, .TEXT_LEFT})
    testing.expect_value(t, actionsOf({.LEFT, .LEFT_SHIFT}), ui.Actions{.LEFT, .TEXT_LEFT})                // Shift extends a selection: the arrow is still the arrow
    testing.expect_value(t, actionsOf({.PAGE_DOWN}), ui.Actions{.PAGE_DOWN})
    testing.expect_value(t, actionsOf({.HOME}), ui.Actions{.HOME, .TEXT_LINE_START})
    testing.expect_value(t, actionsOf({.F2}), ui.Actions{.RENAME})
    testing.expect_value(t, actionsOf({.C}), ui.Actions{})
    testing.expect_value(t, actionsOf({.C, .LEFT_CTRL}), ui.Actions{.COPY})
    testing.expect_value(t, actionsOf({.X, .LEFT_CTRL}), ui.Actions{.CUT})
    testing.expect_value(t, actionsOf({.V, .LEFT_CTRL}), ui.Actions{.PASTE})
    testing.expect_value(t, actionsOf({.A, .LEFT_CTRL}), ui.Actions{.SELECT_ALL})
    testing.expect_value(t, actionsOf({.LEFT, .LEFT_CTRL}), ui.Actions{.LEFT, .TEXT_WORD_LEFT})
    testing.expect_value(t, actionsOf({.BACKSPACE}), ui.Actions{.TEXT_BACKSPACE})
    testing.expect_value(t, actionsOf({.BACKSPACE, .LEFT_CTRL}), ui.Actions{.TEXT_BACKSPACE_WORD})
    testing.expect_value(t, actionsOf({.DELETE}), ui.Actions{.TEXT_DELETE})
    // the text editing keys are rebound like any hotkey: Ctrl+B walks the caret left, and Left no longer does
    table: ^ui.KeyMap = KeyMapOf()
    for &slot in table.slots[.TEXT_LEFT] { slot = {} }
    table.slots[.TEXT_LEFT][0] = {device = .KEYBOARD, code = u16(kit.Key.B), ctrl = .YES, alt = .NO}
    testing.expect_value(t, actionsOf({.B, .LEFT_CTRL}) & {.TEXT_LEFT}, ui.Actions{.TEXT_LEFT})
    testing.expect_value(t, actionsOf({.LEFT}) & {.TEXT_LEFT}, ui.Actions{})
    testing.expect_value(t, actionsOf({.D, .LEFT_CTRL}), ui.Actions{.DUPLICATE})
    testing.expect_value(t, actionsOf({.Z, .LEFT_CTRL}), ui.Actions{.UNDO})
    testing.expect_value(t, actionsOf({.Z, .LEFT_CTRL, .LEFT_SHIFT}), ui.Actions{.REDO})
    testing.expect_value(t, actionsOf({.Y, .LEFT_CTRL}), ui.Actions{.REDO})
    // Alt and a letter are the commands of the editors, Alt and an arrow turn and are no arrow; with Ctrl as well they are arrows
    testing.expect_value(t, actionsOf({.I, .LEFT_ALT}), ui.Actions{.INVERT})
    testing.expect_value(t, actionsOf({.R, .RIGHT_ALT}), ui.Actions{.REVERSE})
    testing.expect_value(t, actionsOf({.D, .LEFT_ALT}), ui.Actions{.REPEAT})
    testing.expect_value(t, actionsOf({.LEFT, .LEFT_ALT}), ui.Actions{.ROTATE_LEFT})
    testing.expect_value(t, actionsOf({.RIGHT, .LEFT_ALT}), ui.Actions{.ROTATE_RIGHT})
    testing.expect_value(t, actionsOf({.LEFT, .LEFT_ALT, .LEFT_CTRL}), ui.Actions{.LEFT})
    testing.expect_value(t, actionsOf({.D, .LEFT_ALT, .LEFT_CTRL}), ui.Actions{.DUPLICATE})

    // rebinding: Copy on K (with Ctrl), the old key goes with the old binding; a mouse button does Cancel; the accept key is gone
    rebound: ^ui.KeyMap = KeyMapOf()
    ui.KeyMapClear(rebound, .COPY)
    ui.KeyMapSet(rebound, .COPY, 0, {device = .KEYBOARD, code = u16(kit.Key.K), ctrl = .YES})
    testing.expect_value(t, actionsOf({.C, .LEFT_CTRL}), ui.Actions{})
    testing.expect_value(t, actionsOf({.K, .LEFT_CTRL}), ui.Actions{.COPY})
    testing.expect_value(t, actionsOf({}, {.RIGHT}), ui.Actions{})
    ui.KeyMapSet(rebound, .CANCEL, 1, {device = .MOUSE, code = u16(kit.MouseButton.RIGHT)})
    testing.expect_value(t, actionsOf({}, {.RIGHT}), ui.Actions{.CANCEL})
    testing.expect_value(t, actionsOf({.ESCAPE}), ui.Actions{.CANCEL})
    ui.KeyMapClear(rebound, .ACCEPT)
    testing.expect_value(t, actionsOf({.ENTER}), ui.Actions{})
    testing.expect_value(t, actionsOf({.SPACE}), ui.Actions{.SELECT})
}

@(test)
test_the_glyphs_of_the_kit_name_keys_and_pad_buttons_and_take_a_texture_when_set :: proc(t: ^testing.T) {
    GlyphTextures = {}
    defer GlyphTextures = {}
    glyph: ui.Glyph = GlyphOf(nil, {device = .KEYBOARD, code = u16(kit.Key.SPACE)})
    testing.expect_value(t, glyph.shape, ui.GlyphShape.KEY)
    testing.expect_value(t, glyph.label, "Space")
    testing.expect_value(t, GlyphOf(nil, {device = .KEYBOARD, code = u16(kit.Key.N5)}).label, "5")
    testing.expect_value(t, GlyphOf(nil, {device = .KEYBOARD, code = u16(kit.Key.Q)}).label, "Q")
    testing.expect_value(t, GlyphOf(nil, {device = .MOUSE, code = u16(kit.MouseButton.RIGHT)}).label, "RMB")
    a: ui.Glyph = GlyphOf(nil, {device = .GAMEPAD, code = u16(kit.PadButton.FACE_DOWN)})
    testing.expect_value(t, a.shape, ui.GlyphShape.FACE)
    testing.expect_value(t, a.label, "A")
    testing.expect_value(t, a.texture, u32(0))
    testing.expect_value(t, GlyphOf(nil, {device = .GAMEPAD, code = u16(kit.PadButton.LEFT_TRIGGER)}).shape, ui.GlyphShape.TRIGGER)
    testing.expect_value(t, GlyphOf(nil, {device = .GAMEPAD, code = u16(kit.PadButton.DPAD_UP)}).label, "U")
    testing.expect_value(t, GlyphOf(nil, {}).shape, ui.GlyphShape.KEY)
    GlyphTextures[.FACE_DOWN] = {kit.Texture(9), {0, 0, 32, 32}}
    a = GlyphOf(nil, {device = .GAMEPAD, code = u16(kit.PadButton.FACE_DOWN)})
    testing.expect_value(t, a.texture, u32(9))
    testing.expect_value(t, a.source, ui.Rect{0, 0, 32, 32})
    testing.expect_value(t, a.label, "A")                       // the label stays: a program that draws no texture still has a name
    testing.expect_value(t, GlyphOf(nil, {device = .GAMEPAD, code = u16(kit.PadButton.FACE_UP)}).texture, u32(0))
}

@(test)
test_the_pressed_binding_is_the_pad_then_the_key_then_the_mouse_and_a_pad_button_does_a_ui_action :: proc(t: ^testing.T) {
    sync.mutex_lock(&table_lock)
    defer sync.mutex_unlock(&table_lock)
    input: kit.Input
    testing.expect_value(t, BindingPressed(&input), ui.Binding{})
    input.keys_pressed = {.K}
    testing.expect_value(t, BindingPressed(&input), ui.Binding{device = .KEYBOARD, code = u16(kit.Key.K)})
    input.mouse_pressed = {.LEFT}
    testing.expect_value(t, BindingPressed(&input).device, ui.InputDevice.KEYBOARD)
    input.keys_pressed = {}
    testing.expect_value(t, BindingPressed(&input), ui.Binding{device = .MOUSE, code = u16(kit.MouseButton.LEFT)})
    input.pad_pressed = {.START}
    testing.expect_value(t, BindingPressed(&input), ui.Binding{device = .GAMEPAD, code = u16(kit.PadButton.START)})
    // a table binding on a pad button works through the probe of the kit
    KeyMapOf()^ = KeyMapDefault()
    defer KeyMapOf()^ = KeyMapDefault()
    ui.KeyMapSet(KeyMapOf(), .ACCEPT, 3, {device = .GAMEPAD, code = u16(kit.PadButton.START)})
    ctx: kit.Context
    ctx.input.pad_pressed = {.START}
    testing.expect_value(t, InputFrom(&ctx).actions, ui.Actions{.ACCEPT})
    ctx.input.pad_pressed = {.BACK}
    testing.expect_value(t, InputFrom(&ctx).actions, ui.Actions{})
}

// Editing keys repeat while held and the others act once: the text fields and the lists of every kit demo
@(test)
test_the_editing_keys_repeat_and_enter_does_not :: proc(t: ^testing.T) {
    sync.mutex_lock(&table_lock)                  // the actions come from the table of the kit, a global that other tests rebind
    defer sync.mutex_unlock(&table_lock)
    KeyMapOf()^ = KeyMapDefault()
    defer KeyMapOf()^ = KeyMapDefault()
    ctx: kit.Context
    // BACKSPACE, LEFT and ENTER are held; the kit says BACKSPACE, LEFT and A repeat now, ENTER does not (it went down earlier)
    ctx.input.keys_down = {.BACKSPACE, .ENTER, .LEFT, .A}
    ctx.input.keys_pressed = {}
    ctx.input.keys_repeat = {.BACKSPACE, .LEFT, .A}
    input: ui.Input = InputFrom(&ctx)
    testing.expect(t, .BACKSPACE in input.keys, "backspace repeats")
    testing.expect(t, .LEFT in input.keys, "left repeats (the caret walks)")
    testing.expect(t, .LEFT in input.actions, "and the arrow is an action that repeats (lists, menus)")
    testing.expect(t, .ENTER not_in input.keys, "a held enter does not act again")
    testing.expect(t, .ACCEPT not_in input.actions, "nor accept again")
    // enter that goes down this frame acts: the kit puts it in both sets
    ctx.input.keys_pressed = {.ENTER}
    ctx.input.keys_repeat = {.ENTER}
    input = InputFrom(&ctx)
    testing.expect(t, .ENTER in input.keys && .ACCEPT in input.actions, "enter acts when it goes down")
    // a held enter does not repeat even when the kit lists it as repeating (Enter submits a field: once per press)
    ctx.input.keys_pressed = {}
    ctx.input.keys_repeat = {.ENTER}
    testing.expect(t, .ENTER not_in InputFrom(&ctx).keys, "the repeat of enter is not passed on")
    // the directions of a list repeat as actions
    ctx.input.keys_down = {.DOWN}
    ctx.input.keys_repeat = {.DOWN}
    testing.expect(t, .DOWN in InputFrom(&ctx).actions)
    ctx.input.keys_repeat = {}
    testing.expect(t, .DOWN not_in InputFrom(&ctx).actions, "held but not repeating this frame: no action")
}

@(private = "file")
Corner :: struct {
    storage: ui.Storage(64, 128, 32, 1024),
    ctx: ui.Context,
    painter: ui_default.Painter,
    style: ui.Style,
    presses: int,
}

@(private = "file")
corner: ^Corner

// One button of the ui in a corner of the screen: nearly every random click misses it
@(test)
test_random_input_finds_the_widgets_of_the_ui :: proc(t: ^testing.T) {
    corner = new(Corner)
    defer free(corner)
    demos: [1]kit.Demo = {{
        name = "corner",
        init = proc(ctx: ^kit.Context) {
            PainterInit(&corner.painter)
            corner.style = ui_default.StyleMake()
            ui.UiInit(&corner.ctx, &corner.storage, ui_default.Measure, &corner.painter)
        },
        draw = proc(ctx: ^kit.Context) {
            Begin(&corner.ctx, &corner.painter, &corner.style, ctx)
            if ui.UiButton(&corner.ctx, "go") { corner.presses += 1 }
            ui.UiEnd(&corner.ctx)
            ui.UiRender(&corner.ctx)
        },
    }}
    testing.expect(t, kit.RunRandom(demos[:], 1, 1, 600))
    testing.expectf(t, corner.presses >= 5, "600 frames press the button 5 times or more, they pressed %d", corner.presses)
}
