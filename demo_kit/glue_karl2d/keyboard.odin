package demo_kit_karl2d

import kit "../../demo_kit"

// The on-screen keyboard of a touch device in a web page (keyboard_web.js, added to a page by `demo_kit/tool/web`, which sets this define). A page built without it, and every desktop
// program, has no keyboard to show: `keyboardSync` does nothing there.
KEYBOARD_WEB :: #config(DEMO_WEB_KEYBOARD, false)

when KEYBOARD_WEB {
    foreign import demo_kit_keyboard "demo_kit_keyboard"

    @(default_calling_convention = "contextless")
    foreign demo_kit_keyboard {
        keyboard_show :: proc(wanted: i32) ---
        keyboard_height :: proc(logical_height: f32) -> f32 ---
        keyboard_closed :: proc() -> i32 ---
    }
}

// Once per frame: shows or hides the keyboard by what the guis of the last frame wanted, and tells the input how much of the window it covers and whether the person closed it.
@(private)
keyboardSync :: proc(backend: ^kit.Backend, input: ^kit.Input, screen_height: f32) {
    when KEYBOARD_WEB {
        keyboard_show(1 if backend.keyboard_wanted else 0)
        backend.keyboard_wanted = false
        input.keyboard_height = keyboard_height(screen_height)
        input.keyboard_hide = keyboard_closed() != 0
    } else {
        backend.keyboard_wanted = false
    }
}
