package box3d_odin

// Framework agnostic input snapshot. The demo of each framework fills it once per frame.
MouseButton :: enum {
    LEFT,
    RIGHT,
    MIDDLE,
}

// The keys the Box3D samples and the sample browser read (the KEY_* of samples/gfx/keycodes.h)
Key :: enum {
    NONE,
    A, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
    N0, N1, N2, N3, N4, N5, N6, N7, N8, N9,
    SPACE, ENTER, TAB, ESCAPE, BACKSPACE,
    COMMA, PERIOD, MINUS, EQUAL, SLASH, LEFT_BRACKET, RIGHT_BRACKET,
    LEFT, RIGHT, UP, DOWN,
    HOME, END, PAGE_UP, PAGE_DOWN,
    LEFT_SHIFT, RIGHT_SHIFT,
    LEFT_CONTROL, RIGHT_CONTROL,
    LEFT_ALT, RIGHT_ALT,
    F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
}

Input :: struct {
    mouse: Vec2,            // screen pixels
    mouse_delta: Vec2,
    wheel: f32,             // positive = scroll up
    mouse_down: [MouseButton]bool,
    mouse_pressed: [MouseButton]bool,
    mouse_released: [MouseButton]bool,
    key_down: [Key]bool,
    key_pressed: [Key]bool,
}

InputShift :: proc(input: ^Input) -> bool {
    return input.key_down[.LEFT_SHIFT] || input.key_down[.RIGHT_SHIFT]
}

InputControl :: proc(input: ^Input) -> bool {
    return input.key_down[.LEFT_CONTROL] || input.key_down[.RIGHT_CONTROL]
}

InputAlt :: proc(input: ^Input) -> bool {
    return input.key_down[.LEFT_ALT] || input.key_down[.RIGHT_ALT]
}
