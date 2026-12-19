package widgets

import "core:fmt"
import tui ".."

// What the screen shows as a list of things with a role, a name and a state: for a test or an agent that drives the program by what it says and
// not by where it is (`ScriptClickOn(.BUTTON, "Save")`), and for a program that reads the screen to a person. Every widget lists itself while it is
// drawn (`UiAccess`), the list is of the frame that was drawn last (it is cleared by `UiBegin`, so read it after `UiEnd` or from a script step).
// It costs a few copies of small structs per widget; the strings point at the caller's memory and live as long as the frame.

ACCESS_MAX :: 256                                        // the things of one frame (what does not fit is left out, `access_lost` counts it)

AccessRole :: enum u8 {
    TEXT,
    BUTTON,
    CHECKBOX,                                            // `on`
    RADIO,                                               // `on`
    TOGGLE,                                              // `on`
    SLIDER,                                              // `value` is 0..1, `text` the number
    NUMBER,                                              // a number field
    TEXT_FIELD,                                          // a text input or text area: `text` is the content
    COMBO_BOX,                                           // a select: `text` is the chosen option, `open`
    OPTION,                                              // an option of an open select or menu: `selected`
    TAB,                                                 // `selected`
    LIST_ITEM,                                           // a row of a list, a table or a tree
    LIST,                                                // the list itself (`value` is the scroll position 0..1)
    TABLE,
    TREE,
    TREE_ITEM,                                           // `open`
    MENU,
    MENU_ITEM,
    DIALOG,                                              // a modal
    TOAST,
    TOOLTIP,
    GAUGE,                                               // a gauge, a progress bar, a meter
    SCROLLBAR,
    CHART,                                               // a chart, a canvas, a heat map, an image
    VIEW,                                                // a scrolling text view: a log, code, markdown, a paragraph
    STATUS,                                              // a status bar, key hints, a spinner
    GROUP,                                               // a box with a title: `name` is the title without its markup
    OTHER,
}

AccessNode :: struct {
    role: AccessRole,
    name: string,                                        // what a person reads: the label of the widget
    text: string,                                        // the content or the shown value
    value: f32,
    rect: tui.Rect,
    focusable: bool,                                     // the Tab key stops here
    focused: bool,
    disabled: bool,
    on: bool,
    selected: bool,
    open: bool,
}

ACCESS_ROLE_NAMES := [AccessRole]string {
    .TEXT = "text", .BUTTON = "button", .CHECKBOX = "checkbox", .RADIO = "radio", .TOGGLE = "toggle", .SLIDER = "slider", .NUMBER = "number",
    .TEXT_FIELD = "textbox", .COMBO_BOX = "combobox", .OPTION = "option", .TAB = "tab", .LIST_ITEM = "listitem", .LIST = "list", .TABLE = "table",
    .TREE = "tree", .TREE_ITEM = "treeitem", .MENU = "menu", .MENU_ITEM = "menuitem", .DIALOG = "dialog", .TOAST = "toast", .TOOLTIP = "tooltip",
    .GAUGE = "gauge", .SCROLLBAR = "scrollbar", .CHART = "chart", .VIEW = "view", .STATUS = "status", .GROUP = "group", .OTHER = "other",
}

// Lists a thing of this frame. A widget calls it once, with the rectangle it was given (not cut by the clip: a test can see what is scrolled out).
UiAccess :: proc(ui: ^Ui, node: AccessNode) {
    if ui.access_count < ACCESS_MAX {
        ui.access[ui.access_count] = node
        ui.access_count += 1
    } else {
        ui.access_lost += 1
    }
}

// The things of the frame drawn last, in the order they were drawn.
UiAccessNodes :: proc(ui: ^Ui) -> []AccessNode {
    return ui.access[:ui.access_count]
}

// The first thing with this role and this name (`name == ""`: any name; a name matches when it is equal or when it contains the word).
UiAccessFind :: proc(ui: ^Ui, role: AccessRole, name: string = "") -> (node: AccessNode, ok: bool) {
    for candidate in ui.access[:ui.access_count] {
        if candidate.role == role && (name == "" || candidate.name == name) {
            return candidate, true
        }
    }
    for candidate in ui.access[:ui.access_count] {
        if candidate.role == role && AccessContains(candidate.name, name) {
            return candidate, true
        }
    }
    return {}, false
}

// Where a named thing is (any role): for layout checks and for clicks.
UiElementRect :: proc(ui: ^Ui, name: string) -> (rect: tui.Rect, ok: bool) {
    for candidate in ui.access[:ui.access_count] {
        if candidate.name == name {
            return candidate.rect, true
        }
    }
    return {}, false
}

// The thing that has the keyboard focus, if it lists itself.
UiAccessFocused :: proc(ui: ^Ui) -> (node: AccessNode, ok: bool) {
    for candidate in ui.access[:ui.access_count] {
        if candidate.focused {
            return candidate, true
        }
    }
    return {}, false
}

// A line for every thing, `role "name" = "text" [states]`, into `buffer` (what does not fit is left out). For a log, a test or an agent.
UiAccessDescribe :: proc(ui: ^Ui, buffer: []u8) -> string {
    used: int
    for node in ui.access[:ui.access_count] {
        states: [64]u8
        state_count: int
        add :: proc(states: ^[64]u8, count: ^int, word: string) {
            if count^ + len(word) + 1 > len(states) {
                return
            }
            if count^ > 0 {
                states[count^] = ' '
                count^ += 1
            }
            copy(states[count^:], word)
            count^ += len(word)
        }
        if node.focused {
            add(&states, &state_count, "focused")
        }
        if node.disabled {
            add(&states, &state_count, "disabled")
        }
        if node.on {
            add(&states, &state_count, "on")
        }
        if node.selected {
            add(&states, &state_count, "selected")
        }
        if node.open {
            add(&states, &state_count, "open")
        }
        line: string
        role: string = ACCESS_ROLE_NAMES[node.role]
        if node.role == .TEXT {
            line = fmt.bprintf(buffer[used:], "text %q", node.name if node.name != "" else node.text)
        } else if node.text != "" && node.text != node.name {
            line = fmt.bprintf(buffer[used:], "%s %q = %q", role, node.name, node.text)
        } else {
            line = fmt.bprintf(buffer[used:], "%s %q", role, node.name)
        }
        used += len(line)
        if state_count > 0 {
            used += len(fmt.bprintf(buffer[used:], " [%s]", string(states[:state_count])))
        }
        if used < len(buffer) {
            buffer[used] = '\n'
            used += 1
        }
        if used >= len(buffer) {
            break
        }
    }
    return string(buffer[:used])
}

@(private)
AccessContains :: proc(text: string, part: string) -> bool {
    if part == "" || len(part) > len(text) {
        return false
    }
    for start in 0 ..= len(text) - len(part) {
        if text[start:start + len(part)] == part {
            return true
        }
    }
    return false
}
