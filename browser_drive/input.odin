package browser_drive

// Keys with a name, the double click and the mouse wheel: what DriverClick and DriverType do not cover. The same call works for both protocols.

import "core:fmt"
import "core:strings"

// How long a key stays down: a program that looks at the keys once per frame (a game, a canvas ui) does not see a key that goes down and up inside one frame (about 16 ms)
KEY_HOLD_MS :: 60

// How long a modifier is down before the key that it changes goes down
MODIFIER_LEAD_MS :: 40

Modifier :: enum {
    CTRL,
    SHIFT,
    ALT,
    META,       // Cmd on macOS, the Windows key elsewhere
}

@(private)
Key :: struct {
    name: string,       // what the caller writes
    key: string,        // DOM `key`
    code: string,       // DOM `code`
    virtual_code: int,  // windows virtual key code (CDP)
    text: string,       // the text the key types, "" for none
    bidi: string,       // WebDriver special key value
}

@(private)
KEYS := [?]Key{
    {"Enter", "Enter", "Enter", 13, "\r", "\uE006"},
    {"Escape", "Escape", "Escape", 27, "", "\uE00C"},
    {"Tab", "Tab", "Tab", 9, "", "\uE004"},
    {"Backspace", "Backspace", "Backspace", 8, "", "\uE003"},
    {"Delete", "Delete", "Delete", 46, "", "\uE017"},
    {"ArrowLeft", "ArrowLeft", "ArrowLeft", 37, "", "\uE012"},
    {"ArrowUp", "ArrowUp", "ArrowUp", 38, "", "\uE013"},
    {"ArrowRight", "ArrowRight", "ArrowRight", 39, "", "\uE014"},
    {"ArrowDown", "ArrowDown", "ArrowDown", 40, "", "\uE015"},
    {"Home", "Home", "Home", 36, "", "\uE011"},
    {"End", "End", "End", 35, "", "\uE010"},
    {"PageUp", "PageUp", "PageUp", 33, "", "\uE00E"},
    {"PageDown", "PageDown", "PageDown", 34, "", "\uE00F"},
    {"Space", " ", "Space", 32, " ", " "},
}

// The editing commands that a headless Chromium does not run for a Ctrl+letter key event by itself
@(private)
driverEditCommand :: proc(letter: u8) -> string {
    switch letter {
    case 'a': return "selectAll"
    case 'c': return "copy"
    case 'x': return "cut"
    case 'v': return "paste"
    case 'z': return "undo"
    case 'y': return "redo"
    }
    return ""
}

// The `modifiers` bit of a CDP key event
@(private)
driverModifierBit :: proc(modifier: Modifier) -> int {
    switch modifier {
    case .ALT:   return 1
    case .CTRL:  return 2
    case .META:  return 4
    case .SHIFT: return 8
    }
    return 0
}

// Press and release a key, with modifiers held: a name of KEYS ("Enter", "Escape", "Tab", "Backspace", "Delete", the arrows, "Home", "End", "PageUp", "PageDown", "Space") or one character
// ("a" with {.CTRL} is Ctrl+A). Use DriverType for text. .PROTOCOL when the name is not known.
DriverPress :: proc(driver: ^Driver, name: string, modifiers: bit_set[Modifier] = {}) -> Error {
    entry: Key
    found: bool
    for candidate in KEYS {
        if candidate.name == name {
            entry, found = candidate, true
            break
        }
    }
    letter: u8
    if !found {
        if len(name) != 1 {
            driverSetError(driver, fmt.tprintf("DriverPress: unknown key %q", name))
            return .PROTOCOL
        }
        letter = name[0]
        lower: u8 = letter + 32 if letter >= 'A' && letter <= 'Z' else letter
        upper: u8 = letter - 32 if letter >= 'a' && letter <= 'z' else letter
        code: string = fmt.tprintf("Key%c", upper) if upper >= 'A' && upper <= 'Z' else (fmt.tprintf("Digit%c", upper) if upper >= '0' && upper <= '9' else "")
        entry = {name, name, code, int(upper), name, name}
        letter = lower
    }

    if driver.protocol == .CDP {
        mask: int = (1 if .ALT in modifiers else 0) | (2 if .CTRL in modifiers else 0) | (4 if .META in modifiers else 0) | (8 if .SHIFT in modifiers else 0)
        // a key that is held with Ctrl, Alt or Meta types nothing
        text: string = entry.text if .CTRL not_in modifiers && .ALT not_in modifiers && .META not_in modifiers else ""
        commands: string
        if .CTRL in modifiers || .META in modifiers {
            if command := driverEditCommand(letter); len(command) > 0 { commands = fmt.tprintf(`,"commands":[%s]`, quote(command)) }
        }
        // the modifier keys go down and up as keys too: a program that follows the keys (Karl2D) never sees a modifier that is only in the `modifiers` of the event
        held := [?]struct { modifier: Modifier, key, code: string, virtual_code: int }{{.CTRL, "Control", "ControlLeft", 17}, {.SHIFT, "Shift", "ShiftLeft", 16}, {.ALT, "Alt", "AltLeft", 18}, {.META, "Meta", "MetaLeft", 91}}
        pressed: int
        for hold in held {
            if hold.modifier not_in modifiers { continue }
            pressed |= driverModifierBit(hold.modifier)
            if _, error := DriverCall(driver, "Input.dispatchKeyEvent", fmt.tprintf(`{{"type":"rawKeyDown","key":%s,"code":%s,"windowsVirtualKeyCode":%d,"modifiers":%d}}`, quote(hold.key), quote(hold.code), hold.virtual_code, pressed)); error != .NONE { return error }
        }
        // a program that follows the keys frame by frame (Karl2D in the branded Chrome) saw the key before the modifier when both came in the same instant
        if pressed != 0 { DriverWait(driver, MODIFIER_LEAD_MS) }
        down_type: string = "keyDown" if len(text) > 0 else "rawKeyDown"
        if _, error := DriverCall(driver, "Input.dispatchKeyEvent", fmt.tprintf(`{{"type":"%s","key":%s,"code":%s,"windowsVirtualKeyCode":%d,"modifiers":%d,"text":%s%s}}`,
            down_type, quote(entry.key), quote(entry.code), entry.virtual_code, mask, quote(text), commands)); error != .NONE { return error }
        DriverWait(driver, KEY_HOLD_MS)
        if _, error := DriverCall(driver, "Input.dispatchKeyEvent", fmt.tprintf(`{{"type":"keyUp","key":%s,"code":%s,"windowsVirtualKeyCode":%d,"modifiers":%d}}`,
            quote(entry.key), quote(entry.code), entry.virtual_code, mask)); error != .NONE { return error }
        #reverse for hold in held {
            if hold.modifier not_in modifiers { continue }
            pressed &= ~driverModifierBit(hold.modifier)
            if _, error := DriverCall(driver, "Input.dispatchKeyEvent", fmt.tprintf(`{{"type":"keyUp","key":%s,"code":%s,"windowsVirtualKeyCode":%d,"modifiers":%d}}`, quote(hold.key), quote(hold.code), hold.virtual_code, pressed)); error != .NONE { return error }
        }
        return .NONE
    }

    actions: strings.Builder
    strings.builder_init(&actions, context.temp_allocator)
    add :: proc(actions: ^strings.Builder, kind, value: string) {
        fmt.sbprintf(actions, `%s{{"type":"%s","value":%s}}`, "," if strings.builder_len(actions^) > 0 else "", kind, quote(value))
    }
    held := [?]struct { modifier: Modifier, value: string }{{.CTRL, "\uE009"}, {.SHIFT, "\uE008"}, {.ALT, "\uE00A"}, {.META, "\uE03D"}}
    for hold in held { if hold.modifier in modifiers { add(&actions, "keyDown", hold.value) } }
    add(&actions, "keyDown", entry.bidi)
    fmt.sbprintf(&actions, `,{{"type":"pause","duration":%d}}`, KEY_HOLD_MS)
    add(&actions, "keyUp", entry.bidi)
    #reverse for hold in held { if hold.modifier in modifiers { add(&actions, "keyUp", hold.value) } }
    _, error := DriverCall(driver, "input.performActions", fmt.tprintf(`{{"context":%s,"actions":[{{"type":"key","id":"keyboard","actions":[%s]}}]}}`, quote(driverContext(driver)), strings.to_string(actions)))
    return error
}

// How long the pointer rests between two steps of a drag: a program that reads it once per frame gets a position per frame
DRAG_STEP_MS :: 20
DRAG_STEPS :: 8

// Press the left button at a point, move to another one in DRAG_STEPS steps and let go there (a slider, a window, a card on a canvas)
DriverDrag :: proc(driver: ^Driver, from_x, from_y, to_x, to_y: f64) -> Error {
    return dragPointer(driver, from_x, from_y, to_x, to_y, false)
}

// The same with a finger: touchstart, steps of touchmove, touchend (pointer events of the type "touch"). A page that handles only the mouse sees nothing, one that
// handles pointers (Karl2D turns the first touch into the mouse) sees a drag
DriverTouchDrag :: proc(driver: ^Driver, from_x, from_y, to_x, to_y: f64) -> Error {
    return dragPointer(driver, from_x, from_y, to_x, to_y, true)
}

// A short touch at a point: a tap, with the time between down and up that a program needs to see it in one frame
DriverTap :: proc(driver: ^Driver, x, y: f64) -> Error {
    if driver.protocol == .CDP {
        if _, error := DriverCall(driver, "Input.dispatchTouchEvent", fmt.tprintf(`{{"type":"touchStart","touchPoints":[{{"x":%v,"y":%v,"id":1}}]}}`, x, y)); error != .NONE { return error }
        DriverWait(driver, KEY_HOLD_MS)
        _, error := DriverCall(driver, "Input.dispatchTouchEvent", `{"type":"touchEnd","touchPoints":[]}`)
        return error
    }
    _, error := DriverCall(driver, "input.performActions", fmt.tprintf(
        `{{"context":%s,"actions":[{{"type":"pointer","id":"finger","parameters":{{"pointerType":"touch"}},"actions":[{{"type":"pointerMove","x":%d,"y":%d}},{{"type":"pointerDown","button":0}},{{"type":"pause","duration":%d}},{{"type":"pointerUp","button":0}}]}}]}}`,
        quote(driverContext(driver)), int(x), int(y), KEY_HOLD_MS))
    return error
}

@(private = "file")
dragPointer :: proc(driver: ^Driver, from_x, from_y, to_x, to_y: f64, touch: bool) -> Error {
    if driver.protocol == .CDP {
        if touch {
            if _, error := DriverCall(driver, "Input.dispatchTouchEvent", fmt.tprintf(`{{"type":"touchStart","touchPoints":[{{"x":%v,"y":%v,"id":1}}]}}`, from_x, from_y)); error != .NONE { return error }
        } else {
            if _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"mouseMoved","x":%v,"y":%v,"button":"none","buttons":0}}`, from_x, from_y)); error != .NONE { return error }
            if _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"mousePressed","x":%v,"y":%v,"button":"left","buttons":1,"clickCount":1}}`, from_x, from_y)); error != .NONE { return error }
        }
        for step in 1 ..= DRAG_STEPS {
            fraction: f64 = f64(step) / DRAG_STEPS
            x, y: f64 = from_x + (to_x - from_x) * fraction, from_y + (to_y - from_y) * fraction
            if touch {
                if _, error := DriverCall(driver, "Input.dispatchTouchEvent", fmt.tprintf(`{{"type":"touchMove","touchPoints":[{{"x":%v,"y":%v,"id":1}}]}}`, x, y)); error != .NONE { return error }
            } else {
                if _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"mouseMoved","x":%v,"y":%v,"button":"left","buttons":1}}`, x, y)); error != .NONE { return error }
            }
            DriverWait(driver, DRAG_STEP_MS)
        }
        if touch {
            _, error := DriverCall(driver, "Input.dispatchTouchEvent", `{"type":"touchEnd","touchPoints":[]}`)
            return error
        }
        _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"mouseReleased","x":%v,"y":%v,"button":"left","buttons":0,"clickCount":1}}`, to_x, to_y))
        return error
    }
    actions: strings.Builder
    strings.builder_init(&actions, context.temp_allocator)
    fmt.sbprintf(&actions, `{{"type":"pointerMove","x":%d,"y":%d}},{{"type":"pointerDown","button":0}}`, int(from_x), int(from_y))
    for step in 1 ..= DRAG_STEPS {
        fraction: f64 = f64(step) / DRAG_STEPS
        fmt.sbprintf(&actions, `,{{"type":"pointerMove","x":%d,"y":%d,"duration":%d}}`, int(from_x + (to_x - from_x) * fraction), int(from_y + (to_y - from_y) * fraction), DRAG_STEP_MS)
    }
    fmt.sbprintf(&actions, `,{{"type":"pointerUp","button":0}}`)
    _, error := DriverCall(driver, "input.performActions", fmt.tprintf(
        `{{"context":%s,"actions":[{{"type":"pointer","id":"%s","parameters":{{"pointerType":"%s"}},"actions":[%s]}}]}}`,
        quote(driverContext(driver)), "finger" if touch else "mouse", "touch" if touch else "mouse", strings.to_string(actions)))
    return error
}

// Two clicks at a point, fast enough to be a double click for the page (`dblclick`, a selected word)
DriverDoubleClick :: proc(driver: ^Driver, x: f64, y: f64) -> Error {
    if driver.protocol == .CDP {
        if _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"mouseMoved","x":%v,"y":%v,"button":"none","buttons":0}}`, x, y)); error != .NONE { return error }
        for count in 1 ..= 2 {
            for kind in ([?]string{"mousePressed", "mouseReleased"}) {
                buttons: int = 1 if kind == "mousePressed" else 0
                if _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"%s","x":%v,"y":%v,"button":"left","buttons":%d,"clickCount":%d}}`, kind, x, y, buttons, count)); error != .NONE { return error }
            }
        }
        return .NONE
    }
    _, error := DriverCall(driver, "input.performActions", fmt.tprintf(
        `{{"context":%s,"actions":[{{"type":"pointer","id":"mouse","parameters":{{"pointerType":"mouse"}},"actions":[{{"type":"pointerMove","x":%d,"y":%d}},{{"type":"pointerDown","button":0}},{{"type":"pointerUp","button":0}},{{"type":"pointerDown","button":0}},{{"type":"pointerUp","button":0}}]}}]}}`,
        quote(driverContext(driver)), int(x), int(y)))
    return error
}

// Turn the mouse wheel at a point: positive `delta_y` scrolls down (a page that zooms or scrolls on `wheel`)
DriverWheel :: proc(driver: ^Driver, x: f64, y: f64, delta_y: f64) -> Error {
    if driver.protocol == .CDP {
        _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"mouseWheel","x":%v,"y":%v,"deltaX":0,"deltaY":%v}}`, x, y, delta_y))
        return error
    }
    _, error := DriverCall(driver, "input.performActions", fmt.tprintf(
        `{{"context":%s,"actions":[{{"type":"wheel","id":"wheel","actions":[{{"type":"scroll","x":%d,"y":%d,"deltaX":0,"deltaY":%d}}]}}]}}`,
        quote(driverContext(driver)), int(x), int(y), int(delta_y)))
    return error
}
