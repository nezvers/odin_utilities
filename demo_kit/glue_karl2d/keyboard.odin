package demo_kit_karl2d

import kit "../../demo_kit"
import "../../karl2d"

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
        keyboard_touch_only :: proc() -> i32 ---
    }
}

// Once per frame: shows or hides the keyboard by what the guis of the last frame wanted, and tells the input how much of the window it covers and whether the person closed it.
@(private)
keyboardSync :: proc(backend: ^kit.Backend, input: ^kit.Input, screen_height: f32) {
    when KEYBOARD_WEB {
        // scripts click fixed places of the desktop look: a test window keeps those sizes
        backend.touch_only = keyboard_touch_only() != 0 && !kit.DEMO_TEST
        backend.density = karl2d.get_window_scale() if backend.touch_only else 0
        keyboard_show(1 if backend.keyboard_wanted else 0)
        backend.keyboard_wanted = false
        input.keyboard_height = keyboard_height(screen_height)
        input.keyboard_hide = keyboard_closed() != 0
    } else {
        // Karl2D's own keyboard (Android; a no-op elsewhere): its height is what the window's visible part leaves. The person closes it with Back, which the app never sees, so a
        // keyboard that went away while a field still wanted it is the same as `keyboard_hide`
        // scripts click fixed places of the desktop look: a test window keeps those sizes
        backend.touch_only = ODIN_PLATFORM_SUBTARGET == .Android && !kit.DEMO_TEST
        backend.density = karl2d.get_window_scale() if backend.touch_only else 0
        wanted: bool = backend.keyboard_wanted
        backend.keyboard_wanted = false
        karl2d.set_soft_keyboard_visible(wanted)
        height: f32 = karl2d.get_soft_keyboard_height()
        input.keyboard_height = height
        input.keyboard_hide = wanted && native_keyboard_was_up && height == 0
        native_keyboard_was_up = height > 0 && !input.keyboard_hide
    }
}

@(private)
native_keyboard_was_up: bool
