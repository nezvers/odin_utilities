package widgets

import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode"
import "core:unicode/utf8"
import tui ".."

// A menu bar and context menus with submenus, mnemonics and shortcuts. The items are slices of the caller: literals, static arrays or a
// `MenuStore` (a fixed buffer filled with `MenuAdd`). Nothing is copied or allocated.

MENU_DEPTH_MAX :: 8                                      // the first menu and its submenus

MenuItem :: struct {
    // "&" marks the mnemonic: the letter that chooses the item while its menu is open, drawn underlined ("&Open", "Save &As…"; "&&" is a plain
    // &). Without one it is the first letter.
    label: string,
    id: int,                                             // what MenuBar and MenuContext return when it is chosen
    shortcut: string,                                    // "Ctrl+S", "Alt+F4", "F5": shown on the right, and `MenuBar` runs it (see MenuShortcutMatch)
    disabled: bool,                                      // drawn muted, cannot be highlighted or chosen
    separator: bool,                                     // a rule between groups instead of an item
    submenu: []MenuItem,                                 // opens beside it instead of being chosen
}

// A title of a menu bar and the items it opens. Its mnemonic works like an item's: Alt with that letter opens it.
Menu :: struct {
    title: string,
    items: []MenuItem,
}

MenuState :: struct {
    open: bool,
    menu: int,                                           // MenuBar: the open menu
    x, y: int,                                           // MenuContext: where it opened
    level: int,                                          // how many submenus are open past the first menu
    highlight: [MENU_DEPTH_MAX]int,                      // the item under the cursor in each open menu (-1 none); valid while `open`
    // What the overlay draws, kept from the frame it was asked for.
    root: []MenuItem,
    popups: [MENU_DEPTH_MAX]tui.Rect,
    // Labels without their "&" marks for `UiAccess` (the strings of the list point in here); reset when the bar or the context menu is called.
    name_store: [MENU_NAMES_BYTES]u8,
    name_used: int,
}

MENU_NAMES_BYTES :: 1536

// `label` without its "&" marks, kept in the state until the next MenuBar or MenuContext call (the label itself when it has none or the room is used).
@(private)
MenuAccessName :: proc(state: ^MenuState, label: string) -> string {
    marks: int
    for index in 0 ..< len(label) {
        marks += 1 if label[index] == '&' else 0
    }
    if marks == 0 || state.name_used + len(label) > len(state.name_store) {
        return label
    }
    start: int = state.name_used
    position: int
    for position < len(label) {
        if label[position] == '&' && position + 1 < len(label) {
            position += 1                                // the mark goes, the character after it stays (also another "&")
        }
        state.name_store[state.name_used] = label[position]
        state.name_used += 1
        position += 1
    }
    return string(state.name_store[start:state.name_used])
}

// A fixed buffer of the caller that menu items are collected in. A submenu is a run of items that sit together: remember `count`, add the
// children, take the run with `MenuRange`, then add the parent with it:
//
//   store: MenuStore = {items = buffer[:]}
//   start: int = store.count
//   MenuAdd(&store, {label = "&PNG", id = EXPORT_PNG})
//   MenuAdd(&store, {label = "&SVG", id = EXPORT_SVG})
//   MenuAdd(&store, {label = "&Export", submenu = MenuRange(&store, start)})
MenuStore :: struct {
    items: []MenuItem,
    count: int,
}

// Adds an item; false (nothing happens) when the buffer is full.
MenuAdd :: proc(store: ^MenuStore, item: MenuItem) -> bool {
    if store.count >= len(store.items) {
        return false
    }
    store.items[store.count] = item
    store.count += 1
    return true
}

// The items added from index `from` on.
MenuRange :: proc(store: ^MenuStore, from: int) -> []MenuItem {
    return store.items[clamp(from, 0, store.count):store.count]
}

// A row of menu titles across `area` (its first row, usually the top of the screen). Alt with a title's mnemonic, F10 (the first menu) or a click
// open one as a dropdown under its title, over every other widget. While open it takes every event of the frame: Up Down Home End move, Right
// opens a submenu or goes to the next menu, Left closes a submenu or goes to the previous menu, Enter, Space, a letter (an item's mnemonic) or a
// click choose, Esc closes a submenu or the menu, a click anywhere else closes it. The pointer moves the highlight, opens submenus and, over
// another title, that menu. While closed, a key that matches the shortcut of an enabled item chooses it. Returns the id of the item chosen this
// frame.
//
//   if id, ok := MenuBar(&ui, {0, 0, screen.width, 1}, menus, &bar); ok { Run(id) }
//
// Draw it before the widgets it covers: it takes Alt+letter and the shortcuts whether anything has the focus or not.
MenuBar :: proc(ui: ^Ui, area: tui.Rect, menus: []Menu, state: ^MenuState) -> (id: int, chosen: bool) {
    if len(menus) == 0 || area.width <= 0 || area.height <= 0 {
        state.open = false
        return
    }
    bar: tui.Rect = {area.x, area.y, area.width, 1}
    state.menu = clamp(state.menu, 0, len(menus) - 1)
    state.name_used = 0

    if SelectHeld(ui, &state.open) {
        id, chosen = MenuInput(ui, state, bar, menus, nil)
    } else if !state.open {
        for event, index in ui.events {
            if ui.handled[index] {
                continue
            }
            #partial switch value in event {
            case tui.Key:
                switch {
                case value.code == .F10 && value.modifiers == {}:
                    MenuOpenBar(state, menus, 0, true)
                case value.code == .CHARACTER && value.modifiers == {.ALT} && MenuTitleFor(menus, value.character) >= 0:
                    MenuOpenBar(state, menus, MenuTitleFor(menus, value.character), true)
                case:
                    shortcut_id, found := MenuFindShortcut(menus, value)
                    if !found {
                        continue
                    }
                    id, chosen = shortcut_id, true
                }
            case tui.Mouse:
                if value.kind != .PRESS || value.button != .LEFT || !tui.TuiRectContains(tui.TuiClipRect(ui.t), value.x, value.y) {
                    continue
                }
                title: int = MenuTitleAt(bar, menus, value.x, value.y)
                if title < 0 {
                    continue
                }
                MenuOpenBar(state, menus, title, false)
            case:
                continue
            }
            UiConsume(ui, index)
            break
        }
    }

    // The bar, with the open title selected and the one under the pointer hovered.
    tui.TuiFill(ui.t, bar, ' ', ui.theme.status_bar)
    hot: int = -1
    if x, y, over := UiHover(ui, state, bar); over {
        hot = MenuTitleAt(bar, menus, x, y)
    }
    for menu, index in menus {
        style: tui.Style = ui.theme.status_bar
        switch {
        case state.open && index == state.menu:
            style = StylePatch(style, ui.theme.selected)
        case index == hot:
            style = StylePatch(style, ui.theme.hover)
        }
        title: tui.Rect = MenuTitleRect(bar, menus, index)
        UiAccess(ui, {role = .MENU, name = MenuAccessName(state, menu.title), rect = title, open = state.open && index == state.menu})
        tui.TuiFill(ui.t, title, ' ', style)
        MenuLabelDraw(ui, {title.x + 1, title.y, max(title.width - 1, 0), 1}, menu.title, style)
    }

    if state.open {
        root: []MenuItem = menus[state.menu].items
        MenuFix(root, state)
        UiPopup(ui, &state.open)
        state.root = root
        state.popups = MenuLayout(ui, root, state, MenuTitleRect(bar, menus, state.menu), true)
        UiOverlay(ui, MenuOverlay, state, &state.open)
    }
    return
}

// A menu that opens where the right mouse button is pressed in `area`, over every other widget, shifted to stay on the screen. Its keys and
// mouse are those of an open `MenuBar` menu without the titles: Left and Esc close a submenu, Esc the menu. Returns the id of the item chosen
// this frame. `state.x` and `state.y` keep where it opened, to tell what it was opened on. Call it after the widgets in `area`, so the ones that
// use the right button get it first (a list leaves a right press for it); `MenuContextOpen` opens it from the keyboard.
//
//   if id, ok := MenuContext(&ui, files_area, file_items, &context); ok { Run(id, context.x, context.y) }
MenuContext :: proc(ui: ^Ui, area: tui.Rect, items: []MenuItem, state: ^MenuState) -> (id: int, chosen: bool) {
    if len(items) == 0 {
        state.open = false
        return
    }
    state.name_used = 0
    if SelectHeld(ui, &state.open) {
        id, chosen = MenuInput(ui, state, {}, nil, items)
    } else if !state.open {
        it: EventIter
        for mouse, index in UiNextMouse(ui, nil, area, &it) {
            if mouse.kind == .PRESS && mouse.button == .RIGHT {
                MenuContextOpen(state, mouse.x, mouse.y)
                UiConsume(ui, index)
                break
            }
        }
    }
    if state.open {
        MenuFix(items, state)
        UiPopup(ui, &state.open)
        state.root = items
        state.popups = MenuLayout(ui, items, state, {state.x, state.y, 1, 1}, false)
        UiOverlay(ui, MenuOverlay, state, &state.open)
    }
    return
}

// Opens a context menu at the cell x, y with nothing highlighted: for the Menu key, Shift+F10, or the menu of the focused row.
MenuContextOpen :: proc(state: ^MenuState, x: int, y: int) {
    state.open = true
    state.x, state.y = x, y
    state.level = 0
    state.highlight = -1
}

// ---- shortcuts ------------------------------------------------------------------------------------------------------------------------------------------------

// Whether `key` is the shortcut written as text: modifiers joined with + ("Ctrl", "Shift", "Alt", "Super"), then a character or a key name
// ("Ctrl+S", "Ctrl+Shift+Z", "Alt+F4", "F5", "Enter", "Esc", "Del", "PgDn", "Space", "Up"). Case of letters is ignored. Anything that does not
// parse matches nothing.
MenuShortcutMatch :: proc(shortcut: string, key: tui.Key) -> bool {
    modifiers: tui.Modifiers
    rest: string = shortcut
    for {
        plus: int = -1
        for index in 1 ..< len(rest) {
            if rest[index] == '+' {
                plus = index
                break
            }
        }
        if plus < 0 {
            break
        }
        modifier, ok := MenuModifier(rest[:plus])
        if !ok {
            return false
        }
        modifiers += {modifier}
        rest = rest[plus + 1:]
    }
    code: tui.KeyCode = .NONE
    character: rune
    for named in MENU_KEY_NAMES {
        if strings.equal_fold(rest, named.name) {
            code, character = named.code, named.character
            break
        }
    }
    if code == .NONE && len(rest) > 1 && (rest[0] == 'F' || rest[0] == 'f') {
        if number, ok := strconv.parse_int(rest[1:]); ok && number >= 1 && number <= 12 {
            code = tui.KeyCode(int(tui.KeyCode.F1) + number - 1)
        }
    }
    if code == .NONE {
        size: int
        character, size = utf8.decode_rune_in_string(rest)
        if size == 0 || size != len(rest) {
            return false                                 // empty, or a word that is no key
        }
        code = .CHARACTER
    }
    if key.code != code {
        return false
    }
    if code != .CHARACTER {
        return key.modifiers == modifiers
    }
    // Shift is lenient for characters: a terminal reports Shift+1 as '!' with or without the flag.
    return unicode.to_lower(key.character) == unicode.to_lower(character) && key.modifiers - {.SHIFT} == modifiers - {.SHIFT} &&
        (.SHIFT not_in modifiers || .SHIFT in key.modifiers || unicode.is_upper(key.character))
}

@(private)
MenuKeyName :: struct {
    name: string,
    code: tui.KeyCode,
    character: rune,
}

@(private, rodata)
MENU_KEY_NAMES := [?]MenuKeyName {
    {"enter", .ENTER, 0}, {"return", .ENTER, 0}, {"tab", .TAB, 0}, {"esc", .ESCAPE, 0}, {"escape", .ESCAPE, 0},
    {"backspace", .BACKSPACE, 0}, {"del", .DELETE, 0}, {"delete", .DELETE, 0}, {"ins", .INSERT, 0}, {"insert", .INSERT, 0},
    {"home", .HOME, 0}, {"end", .END, 0}, {"pgup", .PAGE_UP, 0}, {"pageup", .PAGE_UP, 0}, {"pgdn", .PAGE_DOWN, 0},
    {"pagedown", .PAGE_DOWN, 0}, {"up", .UP, 0}, {"down", .DOWN, 0}, {"left", .LEFT, 0}, {"right", .RIGHT, 0},
    {"space", .CHARACTER, ' '},
}

@(private)
MenuModifier :: proc(name: string) -> (modifier: tui.Modifier, ok: bool) {
    switch {
    case strings.equal_fold(name, "ctrl"), strings.equal_fold(name, "control"):
        return .CTRL, true
    case strings.equal_fold(name, "shift"):
        return .SHIFT, true
    case strings.equal_fold(name, "alt"), strings.equal_fold(name, "option"):
        return .ALT, true
    case strings.equal_fold(name, "super"), strings.equal_fold(name, "cmd"), strings.equal_fold(name, "meta"), strings.equal_fold(name, "win"):
        return .SUPER, true
    }
    return .CTRL, false
}

// The id of the enabled item (in any menu or submenu) whose shortcut `key` is, first in the order of the menus.
MenuFindShortcut :: proc(menus: []Menu, key: tui.Key) -> (id: int, ok: bool) {
    for menu in menus {
        if id, ok = MenuFindShortcutIn(menu.items, key, 0); ok {
            return
        }
    }
    return 0, false
}

@(private)
MenuFindShortcutIn :: proc(items: []MenuItem, key: tui.Key, depth: int) -> (id: int, ok: bool) {
    for item in items {
        if !MenuSelectable(item) {
            continue
        }
        if len(item.submenu) > 0 && depth + 1 < MENU_DEPTH_MAX {
            if id, ok = MenuFindShortcutIn(item.submenu, key, depth + 1); ok {
                return
            }
        } else if item.shortcut != "" && MenuShortcutMatch(item.shortcut, key) {
            return item.id, true
        }
    }
    return 0, false
}

// ---- input of an open menu ------------------------------------------------------------------------------------------------------------------------------------

// One frame of input for an open menu. It takes every event; the ones after the one that closes it or chooses an item are dropped.
// `menus` is the bar's (nil for a context menu, whose items are `context_items`).
@(private)
MenuInput :: proc(ui: ^Ui, state: ^MenuState, bar: tui.Rect, menus: []Menu, context_items: []MenuItem) -> (id: int, chosen: bool) {
    is_bar: bool = len(menus) > 0
    root: []MenuItem = menus[state.menu].items if is_bar else context_items
    MenuFix(root, state)

    for event, index in ui.popup_events {
        defer ui.handled_store[index] = true
        if !state.open || chosen {
            continue
        }
        anchor: tui.Rect = MenuTitleRect(bar, menus, state.menu) if is_bar else {state.x, state.y, 1, 1}
        popups: [MENU_DEPTH_MAX]tui.Rect = MenuLayout(ui, root, state, anchor, is_bar)
        items: []MenuItem = MenuItemsAt(root, state, state.level)
        current: int = state.highlight[state.level]

        #partial switch value in event {
        case tui.Key:
            #partial switch value.code {
            case .UP:
                state.highlight[state.level] = MenuStep(items, current, -1)
            case .DOWN:
                state.highlight[state.level] = MenuStep(items, current, 1)
            case .HOME:
                state.highlight[state.level] = MenuStep(items, -1, 1)
            case .END:
                state.highlight[state.level] = MenuStep(items, len(items), -1)
            case .ENTER:
                id, chosen = MenuActivate(state, items, current, true)
            case .ESCAPE:
                if state.level > 0 {
                    state.level -= 1
                } else {
                    state.open = false
                }
            case .F10:
                if is_bar {
                    state.open = false
                }
            case .RIGHT:
                if current >= 0 && current < len(items) && MenuSelectable(items[current]) && len(items[current].submenu) > 0 {
                    MenuActivate(state, items, current, true)
                } else if is_bar {
                    root = MenuOpenBar(state, menus, (state.menu + 1) % len(menus), true)
                }
            case .LEFT:
                if state.level > 0 {
                    state.level -= 1
                } else if is_bar {
                    root = MenuOpenBar(state, menus, (state.menu + len(menus) - 1) % len(menus), true)
                }
            case .CHARACTER:
                switch {
                case value.character == ' ' && value.modifiers == {}:
                    id, chosen = MenuActivate(state, items, current, true)
                case value.modifiers == {.ALT} && is_bar:
                    if title: int = MenuTitleFor(menus, value.character); title >= 0 {
                        root = MenuOpenBar(state, menus, title, true)
                    }
                case value.modifiers <= {.SHIFT}:
                    id, chosen = MenuActivate(state, items, MenuItemFor(items, value.character), true)
                }
            }
        case tui.Mouse:
            // The deepest menu under the pointer, and the row in it (-1: its border).
            level: int = -1
            row: int = -1
            for depth: int = state.level; depth >= 0; depth -= 1 {
                if !tui.TuiRectContains(popups[depth], value.x, value.y) {
                    continue
                }
                level = depth
                inside: tui.Rect = SelectInside(ui, popups[depth])
                if tui.TuiRectContains(inside, value.x, value.y) && value.y - inside.y < len(MenuItemsAt(root, state, depth)) {
                    row = value.y - inside.y
                }
                break
            }
            title: int = MenuTitleAt(bar, menus, value.x, value.y) if is_bar else -1
            #partial switch value.kind {
            case .MOVE, .DRAG:
                switch {
                case level >= 0 && row >= 0:
                    at: []MenuItem = MenuItemsAt(root, state, level)
                    state.level = level
                    if !MenuSelectable(at[row]) {
                        state.highlight[level] = -1
                    } else {
                        state.highlight[level] = row
                        if len(at[row].submenu) > 0 {
                            MenuActivate(state, at, row, false)
                        }
                    }
                case level < 0 && title >= 0 && title != state.menu:
                    root = MenuOpenBar(state, menus, title, false)
                }
            case .PRESS:
                switch {
                case level >= 0:
                    if row >= 0 && (value.button == .LEFT || value.button == .RIGHT) {
                        state.level = level
                        id, chosen = MenuActivate(state, MenuItemsAt(root, state, level), row, false)
                    }
                case title >= 0 && value.button == .LEFT:
                    if title == state.menu {
                        state.open = false
                    } else {
                        root = MenuOpenBar(state, menus, title, false)
                    }
                case:
                    state.open = false                   // a click anywhere else
                }
            }
        }
        if state.open && !chosen {
            MenuFix(root, state)
        }
    }
    return
}

// Chooses item `index` of the deepest menu, or opens its submenu. Chosen items close the menu.
@(private)
MenuActivate :: proc(state: ^MenuState, items: []MenuItem, index: int, keyboard: bool) -> (id: int, chosen: bool) {
    if index < 0 || index >= len(items) || !MenuSelectable(items[index]) {
        return
    }
    state.highlight[state.level] = index
    if len(items[index].submenu) > 0 {
        if state.level + 1 < MENU_DEPTH_MAX {
            state.level += 1
            state.highlight[state.level] = MenuStep(items[index].submenu, -1, 1) if keyboard else -1
        }
        return
    }
    state.open = false
    return items[index].id, true
}

// Opens menu `menu` of a bar with its first item highlighted (from the keyboard) or none (the mouse). Returns its items.
@(private)
MenuOpenBar :: proc(state: ^MenuState, menus: []Menu, menu: int, keyboard: bool) -> []MenuItem {
    items: []MenuItem = menus[menu].items
    state.open = true
    state.menu = menu
    state.level = 0
    state.highlight = -1
    if keyboard {
        state.highlight[0] = MenuStep(items, -1, 1)
    }
    return items
}

// Keeps the state within the items: highlights in range, and each open submenu belonging to an item that has one.
@(private)
MenuFix :: proc(root: []MenuItem, state: ^MenuState) {
    state.level = clamp(state.level, 0, MENU_DEPTH_MAX - 1)
    items: []MenuItem = root
    for depth in 0 ..= state.level {
        highlight: ^int = &state.highlight[depth]
        if highlight^ < -1 || highlight^ >= len(items) || (highlight^ >= 0 && !MenuSelectable(items[highlight^])) {
            highlight^ = -1
        }
        if depth == state.level {
            break
        }
        if highlight^ < 0 || len(items[highlight^].submenu) == 0 {
            state.level = depth
            break
        }
        items = items[highlight^].submenu
    }
}

// The items of the menu open at `level` (0 is the first).
@(private)
MenuItemsAt :: proc(root: []MenuItem, state: ^MenuState, level: int) -> []MenuItem {
    items: []MenuItem = root
    for depth in 0 ..< level {
        highlight: int = state.highlight[depth]
        if highlight < 0 || highlight >= len(items) {
            return nil
        }
        items = items[highlight].submenu
    }
    return items
}

@(private)
MenuSelectable :: proc(item: MenuItem) -> bool {
    return !item.separator && !item.disabled
}

// The next item from `from` in direction `direction` (1 or -1) that can be highlighted, wrapping around; `from` when there is none. From -1
// going down (or len(items) going up) it is the first (or last) one.
@(private)
MenuStep :: proc(items: []MenuItem, from: int, direction: int) -> int {
    count: int = len(items)
    index: int = from
    for _ in 0 ..< count {
        index = (index + direction + count) % count
        if MenuSelectable(items[index]) {
            return index
        }
    }
    return clamp(from, -1, count - 1)
}

// The first item that can be chosen with the mnemonic `character` (any case), or -1.
@(private)
MenuItemFor :: proc(items: []MenuItem, character: rune) -> int {
    for item, index in items {
        key, _, size := MenuMnemonic(item.label)
        if MenuSelectable(item) && size > 0 && key == unicode.to_lower(character) {
            return index
        }
    }
    return -1
}

@(private)
MenuTitleFor :: proc(menus: []Menu, character: rune) -> int {
    for menu, index in menus {
        key, _, size := MenuMnemonic(menu.title)
        if size > 0 && key == unicode.to_lower(character) {
            return index
        }
    }
    return -1
}

// ---- titles and labels ------------------------------------------------------------------------------------------------------------------------------------------

// The cell of title `index` in the bar: its text and a space on each side, cut at the end of the bar.
@(private)
MenuTitleRect :: proc(bar: tui.Rect, menus: []Menu, index: int) -> tui.Rect {
    x: int = bar.x
    for menu, position in menus {
        width: int = max(min(MenuLabelCells(menu.title) + 2, bar.x + bar.width - x), 0)
        if position == index {
            return {x, bar.y, width, min(bar.height, 1)}
        }
        x += width
    }
    return {}
}

@(private)
MenuTitleAt :: proc(bar: tui.Rect, menus: []Menu, x: int, y: int) -> int {
    for index in 0 ..< len(menus) {
        if tui.TuiRectContains(MenuTitleRect(bar, menus, index), x, y) {
            return index
        }
    }
    return -1
}

// The mnemonic of a label: the character after the first single "&", else the first letter or digit. `at` is its byte offset in the label as
// written, `size` its bytes (0: none). `key` is lower case.
@(private)
MenuMnemonic :: proc(label: string) -> (key: rune, at: int, size: int) {
    position: int
    for position < len(label) {
        character, bytes := utf8.decode_rune_in_string(label[position:])
        if character == '&' && position + bytes < len(label) {
            next, next_bytes := utf8.decode_rune_in_string(label[position + bytes:])
            if next != '&' {
                return unicode.to_lower(next), position + bytes, next_bytes
            }
            position += bytes + next_bytes
            continue
        }
        position += bytes
    }
    first, first_bytes := utf8.decode_rune_in_string(label)
    if first_bytes > 0 && (unicode.is_letter(first) || unicode.is_digit(first)) && first != '&' {
        return unicode.to_lower(first), 0, first_bytes
    }
    return 0, 0, 0
}

// The cells of a label without its "&" marks.
@(private)
MenuLabelCells :: proc(label: string) -> int {
    removed: int
    position: int
    for position < len(label) {
        if label[position] == '&' && position + 1 < len(label) {
            removed += 1
            position += 2 if label[position + 1] == '&' else 1
            continue
        }
        position += 1
    }
    return TextCells(label) - removed
}

// Writes a label in `area` without its marks and with the mnemonic underlined.
@(private)
MenuLabelDraw :: proc(ui: ^Ui, area: tui.Rect, label: string, base: tui.Style) {
    _, at, size := MenuMnemonic(label)
    pen: Pen = PenBegin(ui.t, area, ui.glyphs[:], .ELLIPSIS, .LEFT, base)
    run: int
    position: int
    for position < len(label) {
        if label[position] == '&' && position + 1 < len(label) {
            PenWrite(&pen, label[run:position])
            if label[position + 1] == '&' {
                PenWrite(&pen, "&")
                position += 2
            } else {
                position += 1
            }
            run = position
            continue
        }
        if size > 0 && position == at {
            PenWrite(&pen, label[run:position])
            PenWrite(&pen, label[position:position + size], {attrs = {.UNDERLINE}})
            position += size
            run = position
            continue
        }
        position += 1
    }
    PenWrite(&pen, label[run:])
    PenFinish(&pen)
}

// ---- layout and drawing --------------------------------------------------------------------------------------------------------------------------------------------

// The size of a menu with its border: room for the widest label and shortcut, and a column for the arrows of submenus if there are any.
@(private)
MenuSize :: proc(items: []MenuItem) -> (width: int, height: int) {
    label: int
    shortcut: int
    arrows: bool
    for item in items {
        if item.separator {
            continue
        }
        label = max(label, MenuLabelCells(item.label))
        shortcut = max(shortcut, TextCells(item.shortcut))
        arrows ||= len(item.submenu) > 0
    }
    width = label + 2                                    // a space on each side
    if shortcut > 0 {
        width += shortcut + 2
    }
    if arrows {
        width += 2
    }
    return width + 2, len(items) + 2
}

// Where each open menu goes. The first opens under `anchor` (a title of the bar, above it when there is more room there) or, for a context
// menu, at its corner, shifted to stay on the screen. A submenu opens to the right of its parent, level with the item that opened it, or to the
// left when there is no room. All are cut to the screen.
@(private)
MenuLayout :: proc(ui: ^Ui, root: []MenuItem, state: ^MenuState, anchor: tui.Rect, under: bool) -> (popups: [MENU_DEPTH_MAX]tui.Rect) {
    screen: tui.Rect = tui.TuiScreenRect(ui.t)
    items: []MenuItem = root
    for depth in 0 ..= state.level {
        width, height := MenuSize(items)
        width, height = min(width, screen.width), min(height, screen.height)
        place: tui.Rect
        switch {
        case depth > 0:
            parent: tui.Rect = popups[depth - 1]
            x: int = parent.x + parent.width
            if x + width > screen.x + screen.width {
                x = parent.x - width
            }
            y: int = parent.y + state.highlight[depth - 1]
            place = {clamp(x, screen.x, screen.x + screen.width - width), clamp(y, screen.y, screen.y + screen.height - height), width, height}
        case under:
            place = SelectPlace(screen, anchor, width, height)
        case:
            place = {clamp(anchor.x, screen.x, screen.x + screen.width - width), clamp(anchor.y, screen.y, screen.y + screen.height - height), width, height}
        }
        popups[depth] = place
        if depth < state.level {
            items = items[state.highlight[depth]].submenu
        }
    }
    return
}

@(private)
MenuOverlay :: proc(ui: ^Ui, data: rawptr) {
    state: ^MenuState = (^MenuState)(data)
    tee_left: rune = '├'
    tee_right: rune = '┤'
    #partial switch ui.theme.border_kind {
    case .DOUBLE:
        tee_left, tee_right = '╟', '╢'
    case .THICK:
        tee_left, tee_right = '┠', '┨'
    case .NONE:
        tee_left, tee_right = '─', '─'
    }
    for depth in 0 ..= state.level {
        items: []MenuItem = MenuItemsAt(state.root, state, depth)
        popup: tui.Rect = state.popups[depth]
        rows: tui.Rect = Box(ui, popup, "", {focused = true, fill = ui.theme.modal})
        arrows: bool
        for item in items {
            arrows ||= len(item.submenu) > 0
        }
        for item, index in items[:min(len(items), rows.height)] {
            y: int = rows.y + index
            if item.separator {
                left: int = popup.x if ui.theme.border_kind != .NONE else rows.x
                right: int = popup.x + popup.width - 1 if ui.theme.border_kind != .NONE else rows.x + rows.width - 1
                for x in left ..= right {
                    tui.TuiPut(ui.t, x, y, tee_left if x == left else tee_right if x == right else '─', ui.theme.border_focused)
                }
                continue
            }
            row: tui.Rect = {rows.x, y, rows.width, 1}
            base: tui.Style = ui.theme.text
            highlighted: bool = index == state.highlight[depth]
            UiAccess(ui, {
                role = .MENU_ITEM, name = MenuAccessName(state, item.label), text = item.shortcut, rect = row, disabled = item.disabled,
                selected = highlighted, open = len(item.submenu) > 0 && depth < state.level && highlighted,
            })
            switch {
            case item.disabled:
                base = StylePatch(base, ui.theme.muted)
            case highlighted:
                // The way to an open submenu is unfocused; the item of the deepest menu is selected.
                style: tui.Style = ui.theme.selected if depth == state.level else ui.theme.selected_unfocused
                tui.TuiFill(ui.t, row, ' ', style)
                base = StylePatch(base, style)
            }
            row = {row.x + 1, row.y, max(row.width - 2, 0), 1}
            if arrows {
                arrow: tui.Rect
                arrow, row = tui.TuiRectCutRight(row, 2)
                if len(item.submenu) > 0 {
                    tui.TuiPut(ui.t, arrow.x + 1, y, '▸', base)
                }
            }
            if item.shortcut != "" {
                width: int = min(TextCells(item.shortcut), max(row.width - 2, 0))
                right: tui.Rect
                right, row = tui.TuiRectCutRight(row, width)
                style: tui.Style = base if highlighted && !item.disabled else StylePatch(base, ui.theme.muted)
                pen: Pen = PenBegin(ui.t, right, ui.glyphs[:], .ELLIPSIS, .RIGHT, style)
                PenWrite(&pen, item.shortcut)
                PenFinish(&pen)
            }
            MenuLabelDraw(ui, row, item.label, base)
        }
    }
}

@(test)
MenuLabelTest :: proc(t: ^testing.T) {
    key, at, size := MenuMnemonic("Save &As…")
    testing.expect_value(t, key, 'a')
    testing.expect_value(t, at, 6)
    testing.expect_value(t, size, 1)
    key, at, size = MenuMnemonic("Open")
    testing.expect_value(t, key, 'o')
    testing.expect_value(t, at, 0)
    key, _, size = MenuMnemonic("R&&D")
    testing.expect_value(t, key, 'r')
    testing.expect_value(t, size, 1)
    _, _, size = MenuMnemonic("…")
    testing.expect_value(t, size, 0)
    _, _, size = MenuMnemonic("")
    testing.expect_value(t, size, 0)
    key, at, _ = MenuMnemonic("&Édit")
    testing.expect_value(t, key, 'é')
    testing.expect_value(t, at, 1)
    testing.expect_value(t, MenuLabelCells("Save &As…"), 8)
    testing.expect_value(t, MenuLabelCells("R&&D"), 3)
    testing.expect_value(t, MenuLabelCells("trailing &"), 10)

    ctrl_s: tui.Key = {code = .CHARACTER, character = 's', modifiers = {.CTRL}}
    testing.expect(t, MenuShortcutMatch("Ctrl+S", ctrl_s))
    testing.expect(t, MenuShortcutMatch("ctrl+s", ctrl_s))
    testing.expect(t, !MenuShortcutMatch("Ctrl+Shift+S", ctrl_s))
    testing.expect(t, !MenuShortcutMatch("S", ctrl_s))
    testing.expect(t, MenuShortcutMatch("Ctrl+Shift+Z", {code = .CHARACTER, character = 'Z', modifiers = {.CTRL, .SHIFT}}))
    testing.expect(t, MenuShortcutMatch("F5", {code = .F5}))
    testing.expect(t, !MenuShortcutMatch("F5", {code = .F6}))
    testing.expect(t, MenuShortcutMatch("Alt+F4", {code = .F4, modifiers = {.ALT}}))
    testing.expect(t, MenuShortcutMatch("Del", {code = .DELETE}))
    testing.expect(t, MenuShortcutMatch("Ctrl+PgDn", {code = .PAGE_DOWN, modifiers = {.CTRL}}))
    testing.expect(t, MenuShortcutMatch("Ctrl++", {code = .CHARACTER, character = '+', modifiers = {.CTRL}}))
    testing.expect(t, !MenuShortcutMatch("", {code = .NONE}))
    testing.expect(t, !MenuShortcutMatch("Hyper+S", ctrl_s))
    testing.expect(t, !MenuShortcutMatch("Ctrl+Nonsense", ctrl_s))
    testing.expect(t, !MenuShortcutMatch("F13", {code = .F12}))

    buffer: [3]MenuItem
    store: MenuStore = {items = buffer[:]}
    testing.expect(t, MenuAdd(&store, {label = "a"}))
    start: int = store.count
    testing.expect(t, MenuAdd(&store, {label = "b"}))
    testing.expect(t, MenuAdd(&store, {label = "c"}))
    testing.expect(t, !MenuAdd(&store, {label = "full"}))
    testing.expect_value(t, len(MenuRange(&store, start)), 2)
    testing.expect_value(t, MenuRange(&store, start)[1].label, "c")
    testing.expect_value(t, len(MenuRange(&store, 99)), 0)
}

@(test)
MenuScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        items: [8]MenuItem,
        menus: [2]Menu,
        state: MenuState,
        chosen: [4]int,
        chosen_count: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.items = {
        {label = "&PNG", id = 3}, {label = "&SVG", id = 4},
        {label = "&Open", id = 1, shortcut = "Ctrl+O"}, {label = "&Save", id = 2, disabled = true},
        {label = "E&xport", submenu = program.items[0:2]}, {separator = true}, {label = "&Quit", id = 5}, {},
    }
    program.menus = {{"&File", program.items[2:7]}, {"&Edit", program.items[7:8]}}

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if id, ok := MenuBar(ui, {0, 0, 40, 1}, program.menus[:1], &program.state); ok {
            program.chosen[program.chosen_count] = id
            program.chosen_count += 1
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 14)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            file, ok := UiAccessFind(c.ui, .MENU, "File")
            return ok && !file.open && !ThingShown(c, .MENU_ITEM, "Open")
        }, "a closed bar lists its titles only"),
        ClickOn(.MENU, "File"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            file, _ := UiAccessFind(c.ui, .MENU, "File")
            save, _ := UiAccessFind(c.ui, .MENU_ITEM, "Save")
            export, _ := UiAccessFind(c.ui, .MENU_ITEM, "Export")
            return file.open && ThingShown(c, .MENU_ITEM, "Open") && save.disabled && !export.open && !ThingShown(c, .MENU_ITEM, "PNG")
        }, "an open menu lists its items, names without the mnemonic mark"),
        ClickOn(.MENU_ITEM, "Export"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            export, _ := UiAccessFind(c.ui, .MENU_ITEM, "Export")
            return export.open && ThingShown(c, .MENU_ITEM, "PNG") && ThingShown(c, .MENU_ITEM, "SVG")
        }, "a submenu lists its items"),
        ClickOn(.MENU_ITEM, "SVG"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.chosen_count == 1 && program.chosen[0] == 4 && !ThingShown(c, .MENU_ITEM, "Open")
        }, "a click on an item by name chooses it and closes the menu"),
        Key(.F10),
        Wait(1),
        Type("q"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.chosen_count == 2 && program.chosen[1] == 5
        }, "F10 and a mnemonic choose an item"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
MenuTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 14)
    defer UiRigDestroy(rig)

    OPEN :: 1
    SAVE :: 2
    PNG :: 3
    SVG :: 4
    QUIT :: 5
    UNDO :: 6
    items: [8]MenuItem
    store: MenuStore = {items = items[:]}
    start: int = store.count
    MenuAdd(&store, {label = "&PNG", id = PNG})
    MenuAdd(&store, {label = "&SVG", id = SVG})
    export: []MenuItem = MenuRange(&store, start)
    file_start: int = store.count
    MenuAdd(&store, {label = "&Open", id = OPEN, shortcut = "Ctrl+O"})
    MenuAdd(&store, {label = "&Save", id = SAVE, shortcut = "Ctrl+S", disabled = true})
    MenuAdd(&store, {label = "E&xport", submenu = export})
    MenuAdd(&store, {separator = true})
    MenuAdd(&store, {label = "&Quit", id = QUIT})
    file: []MenuItem = MenuRange(&store, file_start)
    edit: []MenuItem = {{label = "&Undo", id = UNDO, shortcut = "Ctrl+Z"}}
    menus: []Menu = {{"&File", file}, {"&Edit", edit}}
    area: tui.Rect = {0, 0, 40, 1}
    bar: MenuState
    chosen_id: int
    chosen: bool
    frame :: proc(rig: ^UiRig, menus: []Menu, bar: ^MenuState, area: tui.Rect) -> (int, bool) {
        UiRigBegin(rig)
        tui.TuiText(&rig.screen, 0, 2, "text under the menu", {})
        id, ok := MenuBar(&rig.ui, area, menus, bar)
        UiRigEnd(rig)
        return id, ok
    }

    // closed: the titles
    _, chosen = frame(rig, menus, &bar, area)
    testing.expect(t, !chosen && !bar.open)
    testing.expect_value(t, UiRigRow(rig, 0), " File  Edit")
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 1, 0).style.attrs)
    testing.expect(t, .UNDERLINE not_in UiRigCell(rig, 2, 0).style.attrs)

    // Alt+F opens the first menu with its first enabled item highlighted; the popup covers the text under the bar
    UiRigKey(rig, .CHARACTER, 'f', {.ALT})
    frame(rig, menus, &bar, area)
    testing.expect(t, bar.open)
    testing.expect_value(t, bar.highlight[0], 0)
    testing.expect_value(t, UiRigRow(rig, 1), "╭──────────────────╮")
    testing.expect_value(t, UiRigRow(rig, 2), "│ Open    Ctrl+O   │")
    testing.expect_value(t, UiRigRow(rig, 3), "│ Save    Ctrl+S   │")
    testing.expect_value(t, UiRigRow(rig, 4), "│ Export         ▸ │")
    testing.expect_value(t, UiRigRow(rig, 5), "├──────────────────┤")
    testing.expect_value(t, UiRigRow(rig, 6), "│ Quit             │")
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 2, 2).style.attrs)
    testing.expect_value(t, UiRigCell(rig, 2, 2).style.bg, tui.COLOR_CYAN)   // the highlighted row
    // the disabled item is muted and skipped
    testing.expect_value(t, UiRigCell(rig, 2, 3).style.fg, tui.COLOR_GRAY)
    UiRigKey(rig, .DOWN)
    frame(rig, menus, &bar, area)
    testing.expect_value(t, bar.highlight[0], 2)
    UiRigKey(rig, .DOWN)
    frame(rig, menus, &bar, area)
    testing.expect_value(t, bar.highlight[0], 4)          // past the separator
    UiRigKey(rig, .DOWN)
    frame(rig, menus, &bar, area)
    testing.expect_value(t, bar.highlight[0], 0)          // wraps

    // Right opens a submenu beside the item, Left closes it, Enter in it chooses
    UiRigKey(rig, .DOWN)
    frame(rig, menus, &bar, area)
    UiRigKey(rig, .RIGHT)
    frame(rig, menus, &bar, area)
    testing.expect_value(t, bar.level, 1)
    testing.expect_value(t, UiRigRow(rig, 4), "│ Export         ▸ ││ PNG │")
    UiRigKey(rig, .LEFT)
    frame(rig, menus, &bar, area)
    testing.expect_value(t, bar.level, 0)
    testing.expect_value(t, UiRigRow(rig, 4), "│ Export         ▸ │")
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .ENTER)
    chosen_id, chosen = frame(rig, menus, &bar, area)
    testing.expect(t, chosen)
    testing.expect_value(t, chosen_id, SVG)
    testing.expect(t, !bar.open)

    // a mnemonic chooses; Right at the end of the first menu goes to the next one; Esc closes
    UiRigKey(rig, .CHARACTER, 'f', {.ALT})
    frame(rig, menus, &bar, area)
    UiRigType(rig, "q")
    chosen_id, chosen = frame(rig, menus, &bar, area)
    testing.expect_value(t, chosen_id, QUIT)
    testing.expect(t, chosen)
    UiRigKey(rig, .F10)
    frame(rig, menus, &bar, area)
    UiRigKey(rig, .RIGHT)
    frame(rig, menus, &bar, area)
    testing.expect_value(t, bar.menu, 1)
    testing.expect_value(t, UiRigRow(rig, 2), "text u│ Undo  Ctrl+Z │")
    UiRigKey(rig, .ESCAPE)
    _, chosen = frame(rig, menus, &bar, area)
    testing.expect(t, !bar.open && !chosen)
    testing.expect_value(t, UiRigRow(rig, 2), "text under the menu")

    // clicks: on a title opens, on an item chooses, elsewhere closes and is not given on
    UiRigMouse(rig, .PRESS, 2, 0)
    frame(rig, menus, &bar, area)
    testing.expect(t, bar.open)
    UiRigMouse(rig, .MOVE, 3, 4)
    frame(rig, menus, &bar, area)
    testing.expect_value(t, bar.level, 1)                // the pointer on Export opens its submenu
    UiRigMouse(rig, .PRESS, 22, 4)
    chosen_id, chosen = frame(rig, menus, &bar, area)
    testing.expect_value(t, chosen_id, PNG)
    UiRigMouse(rig, .PRESS, 2, 0)
    frame(rig, menus, &bar, area)
    UiRigMouse(rig, .PRESS, 30, 10)
    UiRigBegin(rig)
    testing.expect_value(t, len(rig.ui.events), 0)
    MenuBar(&rig.ui, area, menus, &bar)
    it: EventIter
    _, left := UiUnhandled(&rig.ui, &it)
    testing.expect(t, !left)
    UiRigEnd(rig)
    testing.expect(t, !bar.open)

    // a shortcut chooses a closed bar's item; a disabled item's shortcut does not
    UiRigKey(rig, .CHARACTER, 'o', {.CTRL})
    chosen_id, chosen = frame(rig, menus, &bar, area)
    testing.expect(t, chosen)
    testing.expect_value(t, chosen_id, OPEN)
    UiRigKey(rig, .CHARACTER, 's', {.CTRL})
    _, chosen = frame(rig, menus, &bar, area)
    testing.expect(t, !chosen)
    UiRigKey(rig, .CHARACTER, 'z', {.CTRL})
    chosen_id, chosen = frame(rig, menus, &bar, area)
    testing.expect_value(t, chosen_id, UNDO)

    // no menus, no room
    bar = {open = true}
    _, chosen = frame(rig, nil, &bar, area)
    testing.expect(t, !bar.open && !chosen)
    _, chosen = frame(rig, menus, &bar, {0, 0, 0, 1})
    testing.expect(t, !chosen)
    // a bar narrower than its titles cuts them
    frame(rig, menus, &bar, {0, 0, 5, 1})
    testing.expect_value(t, UiRigRow(rig, 0), " File")
}

@(test)
MenuContextTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 8)
    defer UiRigDestroy(rig)

    items: []MenuItem = {{label = "&Copy", id = 1}, {label = "&Paste", id = 2}, {label = "&Delete", id = 3, disabled = true}}
    state: MenuState
    area: tui.Rect = {0, 0, 20, 8}
    frame :: proc(rig: ^UiRig, area: tui.Rect, items: []MenuItem, state: ^MenuState) -> (int, bool) {
        UiRigBegin(rig)
        id, ok := MenuContext(&rig.ui, area, items, state)
        UiRigEnd(rig)
        return id, ok
    }

    // a right press opens it at the pointer
    UiRigMouse(rig, .PRESS, 3, 2, .RIGHT)
    frame(rig, area, items, &state)
    testing.expect(t, state.open)
    testing.expect_value(t, UiRigRow(rig, 2), "   ╭────────╮")
    testing.expect_value(t, UiRigRow(rig, 3), "   │ Copy   │")
    testing.expect_value(t, UiRigRow(rig, 5), "   │ Delete │")
    testing.expect_value(t, UiRigCell(rig, 5, 5).style.fg, tui.COLOR_GRAY)
    testing.expect_value(t, state.highlight[0], -1)

    // keys: Down highlights the first item, the mnemonic chooses (Delete is disabled)
    UiRigKey(rig, .DOWN)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.highlight[0], 0)
    UiRigType(rig, "d")
    _, chosen := frame(rig, area, items, &state)
    testing.expect(t, !chosen && state.open)
    UiRigType(rig, "p")
    id: int
    id, chosen = frame(rig, area, items, &state)
    testing.expect(t, chosen && id == 2)
    testing.expect(t, !state.open)

    // near the right bottom corner it is shifted back on the screen
    UiRigMouse(rig, .PRESS, 19, 7, .RIGHT)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.popups[0], tui.Rect{10, 3, 10, 5})
    UiRigKey(rig, .ESCAPE)
    frame(rig, area, items, &state)
    testing.expect(t, !state.open)

    // opened from the keyboard; a left press outside the area is not ours; empty items close
    MenuContextOpen(&state, 1, 1)
    frame(rig, area, items, &state)
    testing.expect(t, state.open)
    frame(rig, area, nil, &state)
    testing.expect(t, !state.open)
}
