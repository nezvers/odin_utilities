package mux

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"

// The options of tmux (`set-option`, `show-options`): the names, types and defaults come from tmux 3.6's table (options_table.odin). A set of options holds the
// values that were set; what is not set comes from its parent (a window's options, then the session's) and last from the default of the table. User options
// start with `@` and hold text. Values are text or numbers in fixed storage, the text is allocated with the allocator of the set.

OPTIONS_MAX :: 224
USER_OPTIONS_MAX :: 32
ARRAY_SEPARATOR :: "\n"                                  // the items of an array option live in one text

OptionValue :: struct {
    set: bool,
    number: int,
    text: string,
}

UserOption :: struct {
    name: string,
    text: string,
}

Options :: struct {
    values: [OPTIONS_MAX]OptionValue,
    users: [USER_OPTIONS_MAX]UserOption,
    user_count: int,
    parent: ^Options,
    allocator: mem.Allocator,
}

OptionsInit :: proc(o: ^Options, parent: ^Options, allocator: mem.Allocator) {
    assert(len(OPTION_TABLE) <= OPTIONS_MAX)
    o^ = {parent = parent, allocator = allocator}
}

OptionsDestroy :: proc(o: ^Options) {
    for &value in o.values {
        delete(value.text, o.allocator)
    }
    for &user in o.users[:o.user_count] {
        delete(user.name, o.allocator)
        delete(user.text, o.allocator)
    }
    o^ = {}
}

// The place of an option in the table (-1: tmux does not know it).
OptionFind :: proc(name: string) -> int {
    for i in 0 ..< len(OPTION_TABLE) {
        if OPTION_TABLE[i].name == name {
            return i
        }
    }
    return -1
}

// The value an option has here: set in this set, else in a parent, else the default.
@(private)
OptionValueOf :: proc(o: ^Options, index: int) -> OptionValue {
    for set: ^Options = o; set != nil; set = set.parent {
        if set.values[index].set {
            return set.values[index]
        }
    }
    return {number = OPTION_TABLE[index].number, text = OPTION_TABLE[index].text}
}

// The number of a number, flag or choice option (a choice is its place in the list), 0 for a name tmux does not have.
OptionNumber :: proc(o: ^Options, name: string) -> int {
    index: int = OptionFind(name)
    if index < 0 {
        return 0
    }
    return OptionValueOf(o, index).number
}

// The text of a string or key option, or of a user option (`@name`); "" when there is none.
OptionText :: proc(o: ^Options, name: string) -> string {
    if strings.has_prefix(name, "@") {
        for set: ^Options = o; set != nil; set = set.parent {
            for user in set.users[:set.user_count] {
                if user.name == name {
                    return user.text
                }
            }
        }
        return ""
    }
    index: int = OptionFind(name)
    if index < 0 {
        return ""
    }
    return OptionValueOf(o, index).text
}

// The words tmux accepts for a flag: on, off, yes, no, true, false, 1, 0.
@(private)
ParseFlag :: proc(text: string) -> (value: int, ok: bool) {
    switch text {
    case "on", "yes", "true", "1":
        return 1, true
    case "off", "no", "false", "0":
        return 0, true
    }
    return 0, false
}

// Sets an option from text the way `set-option` does. `add` adds to a string (or the items of an array), `toggle` flips a flag when there is no value. The
// name may carry an index for an array (`status-format[1]`). `reason` says what was wrong.
OptionSet :: proc(o: ^Options, name: string, value: string, add: bool = false, has_value: bool = true) -> (reason: string, ok: bool) {
    base: string = name
    item: int = -1
    if open := strings.index_byte(name, '['); open > 0 && strings.has_suffix(name, "]") {
        base = name[:open]
        number, valid := strconv.parse_int(name[open + 1:len(name) - 1])
        if !valid || number < 0 {
            return fmt.tprintf("bad index: %s", name), false
        }
        item = number
    }
    if strings.has_prefix(base, "@") {
        return UserSet(o, base, value, add)
    }
    index: int = OptionFind(base)
    if index < 0 {
        return fmt.tprintf("invalid option: %s", base), false
    }
    info: OptionInfo = OPTION_TABLE[index]
    if item >= 0 && !info.array {
        return fmt.tprintf("not an array: %s", base), false
    }
    slot: ^OptionValue = &o.values[index]
    current: OptionValue = OptionValueOf(o, index)
    switch info.kind {
    case .FLAG:
        number: int
        if has_value {
            valid: bool
            number, valid = ParseFlag(value)
            if !valid {
                return fmt.tprintf("bad value: %s", value), false
            }
        } else {
            number = 1 - current.number                   // no value: toggle
        }
        slot.number = number
    case .NUMBER:
        number, valid := strconv.parse_int(value)
        if !valid {
            return fmt.tprintf("value is invalid: %s", value), false
        }
        if add {
            number += current.number
        }
        slot.number = number
    case .CHOICE:
        found: int = -1
        for choice, place in info.choices {
            if choice == value {
                found = place
            }
        }
        if !has_value && len(info.choices) == 2 {
            found = 1 - current.number                    // an on/off choice toggles
        }
        if found < 0 {
            return fmt.tprintf("unknown value: %s", value), false
        }
        slot.number = found
    case .KEY, .STRING:
        text: string = value
        if info.array {
            lines: [dynamic]string = make([dynamic]string, 0, 8, context.temp_allocator)
            if add || item >= 0 {
                if current.text != "" {
                    append(&lines, ..strings.split(current.text, ARRAY_SEPARATOR, context.temp_allocator))
                }
            }
            if item >= 0 {
                for len(lines) <= item {
                    append(&lines, "")
                }
                lines[item] = value
            } else {
                free: int = 0                            // tmux appends at the first free index
                for free < len(lines) && lines[free] != "" {
                    free += 1
                }
                if free < len(lines) {
                    lines[free] = value
                } else {
                    append(&lines, value)
                }
            }
            text = strings.join(lines[:], ARRAY_SEPARATOR, context.temp_allocator)
        } else if add {
            text = strings.concatenate({current.text, value}, context.temp_allocator)
        }
        delete(slot.text, o.allocator)
        slot.text = strings.clone(text, o.allocator)
    }
    slot.set = true
    return "", true
}

@(private)
UserSet :: proc(o: ^Options, name: string, value: string, add: bool) -> (reason: string, ok: bool) {
    for &user in o.users[:o.user_count] {
        if user.name == name {
            text: string = strings.concatenate({user.text, value}, o.allocator) if add else strings.clone(value, o.allocator)
            delete(user.text, o.allocator)
            user.text = text
            return "", true
        }
    }
    if o.user_count >= USER_OPTIONS_MAX {
        return "too many user options", false
    }
    o.users[o.user_count] = {strings.clone(name, o.allocator), strings.clone(value, o.allocator)}
    o.user_count += 1
    return "", true
}

// True when this set has its own value for the option (not one of a parent or the default).
OptionIsSet :: proc(o: ^Options, name: string) -> bool {
    if strings.has_prefix(name, "@") {
        for user in o.users[:o.user_count] {
            if user.name == name {
                return true
            }
        }
        return false
    }
    index: int = OptionFind(name)
    return index >= 0 && o.values[index].set
}

// `set-option -u`: the value goes back to what the parent (or the default) says.
OptionUnset :: proc(o: ^Options, name: string) -> bool {
    if strings.has_prefix(name, "@") {
        for i in 0 ..< o.user_count {
            if o.users[i].name == name {
                delete(o.users[i].name, o.allocator)
                delete(o.users[i].text, o.allocator)
                o.user_count -= 1
                o.users[i] = o.users[o.user_count]
                o.users[o.user_count] = {}
                return true
            }
        }
        return false
    }
    index: int = OptionFind(name)
    if index < 0 {
        return false
    }
    delete(o.values[index].text, o.allocator)
    o.values[index] = {}
    return true
}

// Was the option set here or in what this set inherits from (not just the table's default)?
OptionSetAnywhere :: proc(o: ^Options, name: string) -> bool {
    for set: ^Options = o; set != nil; set = set.parent {
        if OptionIsSet(set, name) {
            return true
        }
    }
    return false
}

// How `show-options` prints a value: on/off for a flag, the word for a choice, the number, the text (quoted when it has spaces, as tmux does not: it prints text
// as it is, so does this).
OptionShow :: proc(o: ^Options, name: string) -> (text: string, ok: bool) {
    if strings.has_prefix(name, "@") {
        for set: ^Options = o; set != nil; set = set.parent {
            for user in set.users[:set.user_count] {
                if user.name == name {
                    return user.text, true
                }
            }
        }
        return "", false
    }
    index: int = OptionFind(name)
    if index < 0 {
        return "", false
    }
    info: OptionInfo = OPTION_TABLE[index]
    value: OptionValue = OptionValueOf(o, index)
    switch info.kind {
    case .FLAG:
        return "on" if value.number != 0 else "off", true
    case .NUMBER:
        return fmt.tprintf("%d", value.number), true
    case .CHOICE:
        if value.number >= 0 && value.number < len(info.choices) {
            return info.choices[value.number], true
        }
        return "", true
    case .KEY, .STRING:
        return value.text, true
    }
    return "", false
}

@(test)
OptionsTest :: proc(t: ^testing.T) {
    session: Options
    window: Options
    OptionsInit(&session, nil, context.allocator)
    OptionsInit(&window, &session, context.allocator)
    defer OptionsDestroy(&session)
    defer OptionsDestroy(&window)
    testing.expect_value(t, OptionNumber(&session, "base-index"), 0)
    testing.expect_value(t, OptionNumber(&session, "history-limit"), 2000)
    _, ok := OptionSet(&session, "base-index", "1")
    testing.expect(t, ok)
    testing.expect_value(t, OptionNumber(&window, "base-index"), 1)      // a window sees the session's value
    OptionSet(&window, "pane-base-index", "5")
    testing.expect_value(t, OptionNumber(&window, "pane-base-index"), 5)
    testing.expect_value(t, OptionNumber(&session, "pane-base-index"), 0)
    OptionSet(&session, "renumber-windows", "on")
    testing.expect_value(t, OptionNumber(&window, "renumber-windows"), 1)
    OptionSet(&session, "renumber-windows", "", false, false)            // toggle
    testing.expect_value(t, OptionNumber(&session, "renumber-windows"), 0)
    reason: string
    reason, ok = OptionSet(&session, "no-such-option", "1")
    testing.expect(t, !ok)
    testing.expect_value(t, reason, "invalid option: no-such-option")
    _, ok = OptionSet(&session, "renumber-windows", "maybe")
    testing.expect(t, !ok)
    OptionSet(&session, "status-left", "[x] ")
    OptionSet(&session, "status-left", "more", true)
    testing.expect_value(t, OptionText(&session, "status-left"), "[x] more")
    OptionSet(&session, "@theme", "dark")
    testing.expect_value(t, OptionText(&window, "@theme"), "dark")
    OptionSet(&session, "status-format[1]", "second")
    testing.expect(t, strings.has_suffix(OptionText(&session, "status-format"), "\nsecond"))
    testing.expect(t, OptionUnset(&session, "base-index"))
    testing.expect_value(t, OptionNumber(&window, "base-index"), 0)
    shown, _ := OptionShow(&session, "status")
    testing.expect_value(t, shown, "on")
}
