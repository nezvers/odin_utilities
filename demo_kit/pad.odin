package demo_kit

// The gamepad in every demo: what it does is told as the keys and mouse buttons the demos read anyway, so no demo has to know about it. A demo (or a gui library) that reads the pad itself
// says so with `ctx.pad_taken` and gets no translation, else one press would do two things.

PAD_STICK_PRESS :: 0.5          // how far a stick has to lean to hold a key
PAD_LOOK_DEADZONE :: 0.15
PAD_LOOK_SPEED :: 900.0         // pixels of mouse movement a second with the right stick all the way out

// What each button holds; .None: nothing
PAD_KEYS := [PadButton]Key{
    .DPAD_UP = .UP, .DPAD_DOWN = .DOWN, .DPAD_LEFT = .LEFT, .DPAD_RIGHT = .RIGHT,
    .FACE_DOWN = .SPACE, .FACE_RIGHT = .E, .FACE_LEFT = .R, .FACE_UP = .G,
    .LEFT_SHOULDER = .PAGE_UP, .RIGHT_SHOULDER = .PAGE_DOWN,
    .LEFT_TRIGGER = .None, .RIGHT_TRIGGER = .None,
    .LEFT_STICK = .LEFT_SHIFT, .RIGHT_STICK = .None,
    .BACK = .T, .START = .ENTER,
}

// What the pad held in the frame before: needed to tell a press from a hold
PadState :: struct {
    keys: KeySet,
    buttons: MouseButtons,
}

// Adds the pad to the keys and the mouse of this frame: the left stick is WASD, the right stick moves the mouse (to look around), the triggers are its buttons (right trigger the left one),
// the rest as PAD_KEYS says. A key the keyboard holds too is not pressed again or released by the pad.
PadTranslate :: proc(input: ^Input, state: ^PadState, delta_time: f32) {
    keys: KeySet
    buttons: MouseButtons
    for button in PadButton {
        if button in input.pad_down && PAD_KEYS[button] != .None { keys += {PAD_KEYS[button]} }
    }
    if input.pad_left.x <= -PAD_STICK_PRESS { keys += {.A} }
    if input.pad_left.x >= PAD_STICK_PRESS { keys += {.D} }
    if input.pad_left.y <= -PAD_STICK_PRESS { keys += {.W} }
    if input.pad_left.y >= PAD_STICK_PRESS { keys += {.S} }
    if .RIGHT_TRIGGER in input.pad_down { buttons += {.LEFT} }
    if .LEFT_TRIGGER in input.pad_down { buttons += {.RIGHT} }

    own_keys: KeySet = input.keys_down
    own_buttons: MouseButtons = input.mouse_down
    input.keys_down += keys
    input.keys_pressed += keys - state.keys - own_keys
    input.keys_released += state.keys - keys - own_keys
    input.mouse_down += buttons
    input.mouse_pressed += buttons - state.buttons - own_buttons
    input.mouse_released += state.buttons - buttons - own_buttons
    state^ = {keys, buttons}

    if abs(input.pad_right.x) > PAD_LOOK_DEADZONE || abs(input.pad_right.y) > PAD_LOOK_DEADZONE {
        input.mouse_delta += input.pad_right * (PAD_LOOK_SPEED * delta_time)
    }
}
