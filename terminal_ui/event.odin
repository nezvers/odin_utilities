package tui

KeyCode :: enum u8 {
    NONE,
    CHARACTER,                                           // a printable character: `Key.character` has it (Ctrl+A is CHARACTER 'a' with CTRL)
    ENTER,
    TAB,
    BACKSPACE,
    ESCAPE,
    UP,
    DOWN,
    LEFT,
    RIGHT,
    HOME,
    END,
    PAGE_UP,
    PAGE_DOWN,
    INSERT,
    DELETE,
    F1,
    F2,
    F3,
    F4,
    F5,
    F6,
    F7,
    F8,
    F9,
    F10,
    F11,
    F12,
}

Modifier :: enum u8 {
    SHIFT,
    ALT,
    CTRL,
    SUPER,
}

Modifiers :: bit_set[Modifier;u8]

// Shift+Enter, Ctrl+Enter and Ctrl+letter are told apart where the terminal reports them (Windows consoles always; the kitty keyboard protocol
// and xterm's modifyOtherKeys elsewhere). A terminal that knows neither sends Shift+Enter as Enter, and Ctrl+J as Ctrl+J.
Key :: struct {
    code: KeyCode,
    character: rune,
    modifiers: Modifiers,
    followed: bool,                                      // an Enter of the Windows console with typed text already waiting behind it: a paste there is only keys
}

MouseKind :: enum u8 {
    PRESS,
    RELEASE,
    MOVE,                                                // no button held
    DRAG,                                                // moved with a button held
    WHEEL_UP,
    WHEEL_DOWN,
    WHEEL_LEFT,
    WHEEL_RIGHT,
}

MouseButton :: enum u8 {
    NONE,
    LEFT,
    MIDDLE,
    RIGHT,
}

Mouse :: struct {
    kind: MouseKind,
    button: MouseButton,
    x, y: int,                                           // cell, 0 is the top left one
    modifiers: Modifiers,
    clicks: u8,                                          // 1, 2, 3 for a press that follows another in time and place (counted by the widgets' Ui, 0 from a backend)
}

Resize :: struct {
    columns, rows: int,
}

// The text of a paste, a view into the paste buffer of the `Tui`: it is valid until the next `TuiPoll`.
Paste :: struct {
    text: string,
    cut: bool,                                           // the paste buffer was too small: this is the start of it
}

Focus :: struct {
    gained: bool,
}

Event :: union {
    Key,
    Mouse,
    Resize,
    Paste,
    Focus,
}
