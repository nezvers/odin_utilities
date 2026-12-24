package widgets

import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import tui ".."

LIST_QUERY_MAX :: 64                                     // bytes of the filter a list keeps
LIST_MARKER :: "› "                                      // before the selected row, unless the options say otherwise
LIST_WHEEL_STEP :: 3

// What every list like widget (list, table, select, menu) keeps: the selection and the scroll.
RowsState :: struct {
    selected: int,                                       // index of the selected item (into `items`, also while filtering)
    offset: int,                                         // first visible row (of the matching items, while filtering)
    activated: bool,                                     // Enter was pressed, or the selection double-clicked, this frame
}

ListState :: struct {
    using rows: RowsState,                               // first, so a pointer to the state is also a pointer to it
    query: [LIST_QUERY_MAX]u8,                           // the filter typed so far, UTF-8
    query_length: int,
    // Where the filter writes the indexes of the matching items. Without it (or empty) `filter` does nothing; with a slice shorter than the
    // list only the first `len(shown)` matches show. The caller owns it: size it like the items.
    shown: []int,
    shown_count: int,
}

ListOptions :: struct {
    marker: Maybe(string),                               // drawn before the selected item (default LIST_MARKER)
    markup: bool,                                        // items are markup instead of plain text
    scrollbar: bool,                                     // when the items don't fit
    filter: bool,                                        // typing narrows the items (j and k then type, too); needs `state.shown`
    hints: []string,                                     // parallel to the items: drawn right-aligned in muted, e.g. a size
    name: string,                                        // what the list is called for `UiAccess` (rows are listed by their text)
}

// The scroll position 0..1 that `UiAccess` reports for a list, a table or a tree.
ListScrollValue :: proc(offset: int, count: int, height: int) -> f32 {
    if count <= height || height <= 0 {
        return 0
    }
    return f32(clamp(offset, 0, count - height)) / f32(count - height)
}

// A scrollable, selectable list of strings the caller owns. While focused: Up Down (or k j), PageUp PageDown, Home End move, Enter or a double
// click activates. Clicking selects (and focuses), the wheel scrolls. Returns true when the selection changed.
//
// With `options.filter` (and a `state.shown` buffer), printable keys and paste build a query instead (so j and k type), Backspace and Ctrl+U
// edit it and Escape clears it; Backspace and Escape on an empty query are left to the program. Only the items that have the query's
// characters in order, ignoring case (see FuzzyScore), are shown, in their order, with the best scoring match of each in theme.match, and
// the query on the bottom row; `options.hints` are not matched. `state.selected` stays an index into `items`: a selection the query hides
// moves to the next match. With no matches, Enter does nothing. Markup items are matched as written, tags included, and not highlighted.
List :: proc(ui: ^Ui, area: tui.Rect, items: []string, state: ^ListState, options: ListOptions = {}) -> (changed: bool) {
    state.activated = false
    state.shown_count = 0
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    old: int = state.selected
    body: tui.Rect = area
    // value is the scroll position, filled in below once the number of rows is known
    list_node: int = ui.access_count
    list_listed: bool = ui.access_count < ACCESS_MAX
    UiAccess(ui, {role = .LIST, name = options.name, text = ListQuery(state), rect = area, focusable = true, focused = UiFocused(ui, state)})
    defer if list_listed {
        ui.access[list_node].value = ListScrollValue(state.offset, state.shown_count if options.filter && state.query_length > 0 else len(items), area.height)
    }
    filter: bool = options.filter && len(state.shown) > 0

    // The query keys go first, so a burst of typing and arrows in one frame moves through the matches of the final query.
    query_changed: bool = filter && ListEditQuery(ui, state)
    query: string = ListQuery(state)
    filtering: bool = filter && query != ""

    // While filtering the rows are positions in `shown`; the selection is mapped to one for ListSelectRows and back.
    shown: []int
    if filtering {
        for item, index in items {
            if state.shown_count == len(state.shown) {
                break
            }
            if FuzzyMatch(item, query) {
                state.shown[state.shown_count] = index
                state.shown_count += 1
            }
        }
        shown = state.shown[:state.shown_count]
        state.selected = ListNearestMatch(shown, state.selected)
        if body.height >= 2 {
            row: tui.Rect
            row, body = tui.TuiRectCutBottom(body, 1)
            ListDrawQuery(ui, row, query, len(shown), len(items))
        }
    }
    count: int = len(shown) if filtering else len(items)
    bar: tui.Rect
    if options.scrollbar && count > body.height {
        bar, body = tui.TuiRectCutRight(body, 1)
    }
    if query_changed {
        // bring the selection into view once; afterwards the wheel may move away
        row: int = ListPositionOf(shown, state.selected) if filtering else state.selected
        state.offset = clamp(state.offset, row - body.height + 1, row)
    }

    if filtering && len(shown) == 0 {
        // keys and clicks are still the list's, but there is nothing to select
        offset: int = state.offset
        ListSelectRows(ui, state, &state.rows, body, 0, 0)
        state.selected, state.offset = old, offset
        state.activated = false
        TextDraw(ui.t, body.x, body.y, "no matches", ui.theme.muted, body.width)
        return false
    }

    if filtering {
        state.selected = ListPositionOf(shown, state.selected)
    }
    ListSelectRows(ui, state, &state.rows, body, 0, count)
    row_style: tui.Style = ui.theme.selected if UiFocused(ui, state) else ui.theme.selected_unfocused
    hot: Maybe(int)
    if _, y, over := UiHover(ui, state, body); over {
        hot = state.offset + y - body.y
    }
    DrawRows(ui, body, items, state.selected, state.offset, row_style, {
        marker = options.marker.? or_else LIST_MARKER,
        markup = options.markup,
        shown = shown,
        filtered = filtering,
        query = query if filtering else "",
        hot = hot,
        hints = options.hints,
        access = AccessRole.LIST_ITEM,
    })
    if filtering {
        state.selected = shown[state.selected]
    }
    if bar.width > 0 {
        Scrollbar(ui, bar, count, body.height, &state.offset)
    }
    return state.selected != old
}

// The filter typed into a list with `filter` set ("" when none).
ListQuery :: proc(state: ^ListState) -> string {
    return string(state.query[:clamp(state.query_length, 0, len(state.query))])
}

// Replaces the filter of a list (cut to fit at a character boundary; "" clears it).
ListSetQuery :: proc(state: ^ListState, query: string) {
    state.query_length = 0
    ListQueryAppend(state, query)
}

// How the rows of DrawRows differ from the plain list.
RowsOptions :: struct {
    marker: string,                                      // drawn before the selected row; its width is kept free on every row ("" for none)
    markup: bool,                                        // items are markup (then the query is not highlighted)
    // With `filtered`, row i is items[shown[i]]: `selected`, `offset`, `hot` and the row count are positions in `shown` (an empty `shown`
    // then draws no rows). `query` marks the characters it matches in theme.match.
    shown: []int,
    filtered: bool,
    query: string,
    hot: Maybe(int),                                     // the row under the pointer: drawn in theme.hover unless it is the selected one
    hints: []string,                                     // by item index: right aligned in theme.muted, at most half the row
    access: Maybe(AccessRole),                           // lists every drawn row with this role (LIST_ITEM, OPTION, MENU_ITEM), `selected` set on the selected one
}

// Draws the items of `items` from row `offset` down the area `body`, one per line: the `selected` one filled with `row_style` and preceded
// by `options.marker`. Every row is filled first (theme.text), text wider than the row ends in an ellipsis. Draws only; reading the keys
// and the pointer is the caller's (ListSelectRows, UiHover).
//
//   DrawRows(ui, body, names, state.selected, state.offset, ui.theme.selected, {marker = "› ", hints = sizes})
DrawRows :: proc(ui: ^Ui, body: tui.Rect, items: []string, selected: int, offset: int, row_style: tui.Style, options: RowsOptions = {}) {
    marker_width: int = TextCells(options.marker)
    count: int = len(options.shown) if options.filtered else len(items)
    hot: int = options.hot.? or_else -1
    for row in max(offset, 0) ..< min(offset + body.height, count) {
        y: int = body.y + row - offset
        line: tui.Rect = {body.x, y, body.width, 1}
        base: tui.Style = ui.theme.text
        switch {
        case row == selected:
            base = StylePatch(base, row_style)
        case row == hot:
            base = StylePatch(base, ui.theme.hover)
        }
        tui.TuiFill(ui.t, line, ' ', base)
        if role, listed := options.access.?; listed {
            listed_index: int = options.shown[row] if options.filtered else row
            UiAccess(ui, {role = role, name = items[listed_index], rect = line, selected = row == selected})
        }
        if row == selected && marker_width > 0 {
            pen: Pen = PenBegin(ui.t, line, ui.glyphs[:], .CLIP, .LEFT, base)
            PenWrite(&pen, options.marker)
            PenFinish(&pen)
        }
        index: int = options.shown[row] if options.filtered else row
        item: tui.Rect = {body.x + marker_width, y, body.width - marker_width, 1}
        if item.width <= 0 {
            continue
        }
        if index < len(options.hints) && options.hints[index] != "" && item.width > 2 {
            hint_width: int = min(TextCells(options.hints[index]), item.width / 2)
            item.width -= hint_width + 1
            hint_style: tui.Style = base if row == selected else StylePatch(base, ui.theme.muted)
            pen: Pen = PenBegin(ui.t, {item.x + item.width + 1, y, hint_width, 1}, ui.glyphs[:], .ELLIPSIS, .RIGHT, hint_style)
            PenWrite(&pen, options.hints[index])
            PenFinish(&pen)
        }
        pen: Pen = PenBegin(ui.t, item, ui.glyphs[:], .ELLIPSIS, .LEFT, base)
        switch {
        case options.markup:
            PenMarkup(&pen, items[index])
        case options.query != "":
            ListWriteHighlighted(&pen, items[index], options.query, ui.theme.match)
        case:
            PenWrite(&pen, items[index])
        }
        PenFinish(&pen)
    }
}

// Keyboard and mouse handling shared by the list like widgets: `rows` is the area the items occupy (after any header), the `header` rows
// above it are part of the widget but not selectable, `count` the number of items. `id` is the identity for focus (the widget's state).
// Up Down k j PageUp PageDown Home End Enter, a click (selects, focuses, a double click activates), the wheel, a left drag (the selection
// follows the pointer; above or below the rows it scrolls one row for every move reported there, as the terminal reports moves only).
ListSelectRows :: proc(ui: ^Ui, id: rawptr, state: ^RowsState, rows: tui.Rect, header: int, count: int) {
    height: int = rows.height
    page: int = max(height - 1, 1)
    last: int = max(count - 1, 0)
    top: int = max(count - height, 0)

    // Every event starts from a state in range (the first one too, after `count` or the area changed), so a burst of events in one frame ends
    // where the same events one frame each would.
    state.selected = clamp(state.selected, 0, last)
    state.offset = clamp(state.offset, 0, top)

    key_it: EventIter
    for key, index in UiNextKey(ui, id, &key_it) {
        used: bool = true
        switch key.code {
        case .UP:
            state.selected -= 1
        case .DOWN:
            state.selected += 1
        case .PAGE_UP:
            state.selected -= page
        case .PAGE_DOWN:
            state.selected += page
        case .HOME:
            state.selected = 0
        case .END:
            state.selected = count - 1
        case .ENTER:
            state.activated = count > 0
        case .CHARACTER:
            switch {
            case key.character == 'k' && key.modifiers == {}:
                state.selected -= 1
            case key.character == 'j' && key.modifiers == {}:
                state.selected += 1
            case:
                used = false
            }
        case .NONE, .TAB, .BACKSPACE, .ESCAPE, .LEFT, .RIGHT, .INSERT, .DELETE, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12:
            used = false
        }
        if used {
            UiConsume(ui, index)
            state.selected = clamp(state.selected, 0, last)
            // keep the selection on screen
            if state.selected < state.offset {
                state.offset = state.selected
            }
            if state.selected >= state.offset + height {
                state.offset = state.selected - height + 1
            }
            state.offset = clamp(state.offset, 0, top)
        }
    }

    whole: tui.Rect = {rows.x, rows.y - header, rows.width, rows.height + header}
    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, id, whole, &mouse_it) {
        switch result, row := RowsDrag(ui, id, mouse, index, whole, rows, count, &state.offset); result {
        case .SKIP, .ENDED:
            continue
        case .MOVED:
            state.selected = row
            continue
        case .NONE:
        }
        #partial switch mouse.kind {
        case .PRESS:
            UiFocus(ui, id)
            if (mouse.button == .LEFT || mouse.button == .RIGHT) && mouse.y >= rows.y {
                if item := state.offset + mouse.y - rows.y; item < count {
                    state.selected = item
                    state.activated ||= mouse.button == .LEFT && mouse.clicks == 2
                }
            }
            // A right press selects the row and is left for a context menu drawn after.
            if mouse.button != .RIGHT {
                UiConsume(ui, index)
            }
        case .WHEEL_UP, .WHEEL_DOWN:
            state.offset += LIST_WHEEL_STEP if mouse.kind == .WHEEL_DOWN else -LIST_WHEEL_STEP
            state.offset = clamp(state.offset, 0, top)
            UiConsume(ui, index)
        }
    }
}

RowsDragResult :: enum u8 {
    NONE,                                                // not part of a drag: the caller handles the event (a press, the wheel)
    SKIP,                                                // not the widget's: leave it
    ENDED,                                               // the release: used
    MOVED,                                               // a drag moved the selection to `row`: used
}

// The left drag that row widgets share (lists, tables, the tree): a left press takes the pointer (`ui.active`), so the drag stays the widget's
// outside its area; the selection follows the pointer by row, above or below `rows` it scrolls one row a reported move (a terminal reports
// moves only), the release ends it anywhere. Call for every event of `UiNextMouse(ui, id, area, ...)`; `row` is a position among the `count`
// rows, `offset` the first one in view.
RowsDrag :: proc(ui: ^Ui, id: rawptr, mouse: tui.Mouse, index: int, area: tui.Rect, rows: tui.Rect, count: int, offset: ^int) -> (result: RowsDragResult, row: int) {
    inside: bool = tui.TuiRectContains(area, mouse.x, mouse.y)
    #partial switch mouse.kind {
    case .PRESS:
        if ui.active == id && !inside {
            ui.active = nil                              // a press elsewhere after a release we never saw
            return .SKIP, 0
        }
        if mouse.button == .LEFT {
            ui.active = id
        }
    case .DRAG:
        if ui.active != id || count == 0 {
            return .SKIP, 0
        }
        top: int = max(count - rows.height, 0)
        switch {
        case mouse.y < rows.y:
            offset^ = max(offset^ - 1, 0)
            row = offset^
        case mouse.y >= rows.y + rows.height:
            offset^ = min(offset^ + 1, top)
            row = offset^ + rows.height - 1
        case:
            row = offset^ + mouse.y - rows.y
        }
        UiConsume(ui, index)
        return .MOVED, clamp(row, 0, count - 1)
    case .RELEASE:
        if ui.active != id {
            return .SKIP, 0
        }
        ui.active = nil
        UiConsume(ui, index)
        return .ENDED, 0
    case .WHEEL_UP, .WHEEL_DOWN, .WHEEL_LEFT, .WHEEL_RIGHT:
        if !inside {
            return .SKIP, 0                              // the wheel over another widget while ours is held
        }
    case .MOVE:
        if !inside {
            return .SKIP, 0
        }
    }
    return .NONE, 0
}

// `selected` if it is in `shown`, else the first match after it, else the last match (or `selected` when nothing matches).
@(private)
ListNearestMatch :: proc(shown: []int, selected: int) -> int {
    for index in shown {
        if index >= selected {
            return index
        }
    }
    return shown[len(shown) - 1] if len(shown) > 0 else selected
}

@(private)
ListPositionOf :: proc(shown: []int, index: int) -> int {
    for value, position in shown {
        if value == index {
            return position
        }
    }
    return 0
}

@(private)
ListQueryAppend :: proc(state: ^ListState, text: string) {
    state.query_length = clamp(state.query_length, 0, len(state.query))
    for character in text {
        if character < 0x20 || character == 0x7f {
            continue
        }
        bytes, size := utf8.encode_rune(character)
        if state.query_length + size > len(state.query) {
            return
        }
        copy(state.query[state.query_length:], bytes[:size])
        state.query_length += size
    }
}

@(private)
ListFirstLine :: proc(text: string) -> string {
    for character, index in text {
        if character == '\n' || character == '\r' {
            return text[:index]
        }
    }
    return text
}

// Takes the keys and the paste that edit the query. Returns true when it changed.
@(private)
ListEditQuery :: proc(ui: ^Ui, state: ^ListState) -> (changed: bool) {
    if !UiFocused(ui, state) {
        return false
    }
    for event, index in ui.events {
        if ui.handled[index] {
            continue
        }
        before: int = state.query_length
        used: bool = true
        #partial switch value in event {
        case tui.Key:
            ctrl: bool = .CTRL in value.modifiers
            alt: bool = .ALT in value.modifiers
            #partial switch value.code {
            case .CHARACTER:
                switch {
                case !ctrl && !alt:
                    bytes, size := utf8.encode_rune(value.character)
                    ListQueryAppend(state, string(bytes[:size]))
                case ctrl && value.character == 'u' && before > 0:
                    state.query_length = 0
                case:
                    used = false
                }
            case .BACKSPACE:
                if before > 0 {
                    _, size := utf8.decode_last_rune_in_string(ListQuery(state))
                    state.query_length -= size
                } else {
                    used = false
                }
            case .ESCAPE:
                used = before > 0
                state.query_length = 0
            case:
                used = false
            }
        case tui.Paste:
            ListQueryAppend(state, ListFirstLine(value.text))
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
            changed ||= state.query_length != before
        }
    }
    return
}

// "/ query          3/22" on one row.
@(private)
ListDrawQuery :: proc(ui: ^Ui, row: tui.Rect, query: string, matches: int, total: int) {
    digits: [24]u8
    count: [24]u8
    text: string = ListCountText(count[:], digits[:], matches, total)
    right_width: int = min(TextCells(text) + 1, max(row.width - 3, 0))
    right: tui.Rect
    right, _ = tui.TuiRectCutRight(row, right_width)
    left: tui.Rect = {row.x, row.y, row.width - right_width, 1}
    tui.TuiFill(ui.t, row, ' ', ui.theme.text)
    pen: Pen = PenBegin(ui.t, left, ui.glyphs[:], .ELLIPSIS, .LEFT, ui.theme.text)
    PenWrite(&pen, "/ ", ui.theme.key)
    PenWrite(&pen, query)
    PenFinish(&pen)
    pen = PenBegin(ui.t, right, ui.glyphs[:], .CLIP, .RIGHT, StylePatch(ui.theme.text, ui.theme.muted))
    PenWrite(&pen, text)
    PenFinish(&pen)
}

// "matches/total" written into `into` (a scratch of `digits` holds each number).
@(private)
ListCountText :: proc(into: []u8, digits: []u8, matches: int, total: int) -> string {
    length: int
    for value, part in ([2]int{matches, total}) {
        if part == 1 {
            into[length] = '/'
            length += 1
        }
        number: string = strconv.write_int(digits, i64(value), 10)
        copy(into[length:], number)
        length += len(number)
    }
    return string(into[:length])
}

// Writes `text` with the characters that match `query` in `style`.
@(private)
ListWriteHighlighted :: proc(pen: ^Pen, text: string, query: string, style: tui.Style) {
    positions: [FUZZY_QUERY_MAX]int
    _, matched, _ := FuzzyScore(text, query, positions[:])
    next: int
    run_start: int
    run_hit: bool
    position: int
    for position < len(text) {
        bytes, _ := TextCluster(text[position:])
        if bytes == 0 {
            bytes = 1
        }
        hit: bool = next < matched && positions[next] == position
        if hit {
            next += 1
        }
        if hit != run_hit && position > run_start {
            PenWrite(pen, text[run_start:position], style if run_hit else {})
            run_start = position
        }
        run_hit = hit
        position += bytes
    }
    PenWrite(pen, text[run_start:], style if run_hit else {})
}

@(test)
ListTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    items: []string = {"alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta"}
    state: ListState
    area: tui.Rect = {0, 0, 12, 3}
    frame :: proc(rig: ^UiRig, area: tui.Rect, items: []string, state: ^ListState, options: ListOptions = {}) -> bool {
        UiRigBegin(rig)
        changed: bool = List(&rig.ui, area, items, state, options)
        UiRigEnd(rig)
        return changed
    }

    // rows, the marker and the colors of a focused list
    UiFocus(&rig.ui, &state)
    testing.expect(t, !frame(rig, area, items, &state))
    testing.expect_value(t, UiRigRow(rig, 0), "› alpha")
    testing.expect_value(t, UiRigRow(rig, 1), "  beta")
    testing.expect_value(t, UiRigRow(rig, 2), "  gamma")
    testing.expect_value(t, UiRigRow(rig, 3), "")
    testing.expect_value(t, UiRigCell(rig, 11, 0).style.bg, tui.COLOR_CYAN)
    testing.expect_value(t, UiRigCell(rig, 3, 1).style.bg, tui.Color{})

    // keys: Down, j and k, End, Home; the view follows
    UiRigKey(rig, .DOWN)
    testing.expect(t, frame(rig, area, items, &state))
    testing.expect_value(t, state.selected, 1)
    UiRigType(rig, "jj")
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 3)
    testing.expect_value(t, state.offset, 1)
    testing.expect_value(t, UiRigRow(rig, 2), "› delta")
    UiRigType(rig, "k")
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 2)
    UiRigKey(rig, .END)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 6)
    testing.expect_value(t, state.offset, 4)
    UiRigKey(rig, .HOME)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 0)
    testing.expect_value(t, state.offset, 0)
    // at the first item Up changes nothing
    UiRigKey(rig, .UP)
    testing.expect(t, !frame(rig, area, items, &state))

    // PageDown moves by the height less one, PageUp back
    UiRigKey(rig, .PAGE_DOWN)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 2)
    UiRigKey(rig, .PAGE_DOWN)
    UiRigKey(rig, .PAGE_DOWN)
    UiRigKey(rig, .PAGE_DOWN)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 6)
    UiRigKey(rig, .PAGE_UP)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 4)

    // Enter activates, the next frame forgets it
    UiRigKey(rig, .ENTER)
    frame(rig, area, items, &state)
    testing.expect(t, state.activated)
    frame(rig, area, items, &state)
    testing.expect(t, !state.activated)

    // the wheel scrolls without moving the selection, and stops at the end
    state = {}
    UiRigMouse(rig, .WHEEL_DOWN, 2, 1)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 3)
    testing.expect_value(t, state.selected, 0)
    UiRigMouse(rig, .WHEEL_DOWN, 2, 1)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 4)
    UiRigMouse(rig, .WHEEL_UP, 2, 1)
    UiRigMouse(rig, .WHEEL_UP, 2, 1)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 0)

    // a click selects and focuses; a second one on the same cell activates
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .PRESS, 4, 2)
    testing.expect(t, frame(rig, area, items, &state))
    testing.expect_value(t, state.selected, 2)
    testing.expect(t, !state.activated)
    testing.expect(t, UiFocused(&rig.ui, &state))
    UiRigMouse(rig, .PRESS, 4, 2)
    frame(rig, area, items, &state)
    testing.expect(t, state.activated)
    // a click outside the list is not ours
    UiRigMouse(rig, .PRESS, 4, 6)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 2)

    // the pointer over a row paints the hover color, the selected row keeps its own
    UiRigMouse(rig, .MOVE, 3, 0)
    frame(rig, area, items, &state)
    testing.expect_value(t, UiRigCell(rig, 4, 0).style.fg, tui.COLOR_CYAN)
    testing.expect_value(t, UiRigCell(rig, 4, 0).style.bg, tui.Color{})
    UiRigMouse(rig, .MOVE, 3, 2)
    frame(rig, area, items, &state)
    testing.expect_value(t, UiRigCell(rig, 4, 2).style.bg, tui.COLOR_CYAN)

    // an unfocused list shows the quiet selection; a custom marker
    UiFocus(&rig.ui, nil)
    frame(rig, area, items, &state, {marker = "> "})
    testing.expect_value(t, UiRigRow(rig, 2), "> gamma")
    testing.expect_value(t, UiRigCell(rig, 4, 2).style.bg, tui.COLOR_GRAY)
    UiFocus(&rig.ui, &state)

    // hints on the right, text wider than the row ends in an ellipsis, wide characters
    wide: []string = {"abcdefghijkl", "世界世界世界", "x"}
    hints: []string = {"", "", "9 KB"}
    state = {}
    state.selected = 2
    frame(rig, {0, 0, 12, 3}, wide, &state, {hints = hints})
    testing.expect_value(t, UiRigRow(rig, 0), "  abcdefghi…")
    testing.expect_value(t, UiRigRow(rig, 1), "  世界世界…")
    testing.expect_value(t, UiRigRow(rig, 2), "› x     9 KB")
    frame(rig, {0, 0, 8, 3}, wide, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "  abcde…")
    testing.expect_value(t, UiRigRow(rig, 1), "  世界…")
    // a hint never takes more than half of the row
    long_hint: []string = {"a very long hint"}
    state = {}
    frame(rig, {0, 0, 12, 1}, wide[:1], &state, {hints = long_hint})
    testing.expect_value(t, UiRigRow(rig, 0), "› abc… a ve…")
    // markup items
    marked: []string = {"[b]bold[/] text"}
    frame(rig, {0, 0, 12, 1}, marked, &state, {markup = true})
    testing.expect_value(t, UiRigRow(rig, 0), "› bold text")
    testing.expect(t, .BOLD in UiRigCell(rig, 2, 0).style.attrs)

    // the scrollbar when the rows do not fit
    state = {}
    frame(rig, {0, 0, 12, 3}, items, &state, {scrollbar = true})
    testing.expect_value(t, UiRigCell(rig, 11, 0).character, '┃')
    testing.expect_value(t, UiRigCell(rig, 11, 2).character, '│')
    // ...and none when they fit
    frame(rig, {0, 0, 12, 10}, items, &state, {scrollbar = true})
    testing.expect_value(t, UiRigCell(rig, 11, 0).character, ' ')

    // an empty list and a zero size area
    state = {}
    UiRigKey(rig, .ENTER)
    testing.expect(t, !frame(rig, area, nil, &state))
    testing.expect(t, !state.activated)
    testing.expect_value(t, UiRigRow(rig, 0), "")
    UiRigKey(rig, .DOWN)
    UiRigMouse(rig, .PRESS, 1, 1)
    testing.expect(t, !frame(rig, area, nil, &state))
    testing.expect_value(t, state.selected, 0)
    testing.expect(t, !frame(rig, {0, 0, 0, 3}, items, &state))
    testing.expect(t, !frame(rig, {0, 0, 5, 0}, items, &state))
    // a row that holds only the marker
    frame(rig, {0, 0, 2, 1}, items, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "›")
}

@(test)
ListFilterTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    items: []string = {"apple", "banana", "cherry", "apricot", "grape"}
    matches: [8]int
    state: ListState = {shown = matches[:]}
    area: tui.Rect = {0, 0, 14, 5}
    frame :: proc(rig: ^UiRig, area: tui.Rect, items: []string, state: ^ListState) -> bool {
        UiRigBegin(rig)
        changed: bool = List(&rig.ui, area, items, state, {filter = true})
        UiRigEnd(rig)
        return changed
    }
    UiFocus(&rig.ui, &state)
    state.selected = 1

    // without a query everything shows and j moves
    UiRigType(rig, "j")
    frame(rig, area, items, &state)
    testing.expect_value(t, ListQuery(&state), "j")
    ListSetQuery(&state, "")
    UiRigKey(rig, .HOME)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 0)

    // typing filters, the selection moves to the next match
    state.selected = 1
    UiRigType(rig, "ap")
    frame(rig, area, items, &state)
    testing.expect_value(t, ListQuery(&state), "ap")
    testing.expect_value(t, state.shown_count, 3)
    testing.expect_value(t, matches[0], 0)
    testing.expect_value(t, matches[1], 3)
    testing.expect_value(t, matches[2], 4)
    testing.expect_value(t, state.selected, 3)
    testing.expect_value(t, UiRigRow(rig, 0), "  apple")
    testing.expect_value(t, UiRigRow(rig, 1), "› apricot")
    testing.expect_value(t, UiRigRow(rig, 2), "  grape")
    testing.expect_value(t, UiRigRow(rig, 4), "/ ap       3/5")
    // the matched characters wear the match style
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 2, 0).style.attrs)
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 3, 0).style.attrs)
    testing.expect(t, .UNDERLINE not_in UiRigCell(rig, 4, 0).style.attrs)
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 3, 1).style.attrs)

    // arrows move through the matches and the selection stays an index into the items
    UiRigKey(rig, .DOWN)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 4)
    UiRigKey(rig, .UP)
    UiRigKey(rig, .UP)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 0)
    UiRigKey(rig, .ENTER)
    frame(rig, area, items, &state)
    testing.expect(t, state.activated)

    // a click on the second row selects the second match
    UiRigMouse(rig, .PRESS, 3, 1)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 3)

    // Backspace edits, Ctrl+U clears
    UiRigKey(rig, .BACKSPACE)
    frame(rig, area, items, &state)
    testing.expect_value(t, ListQuery(&state), "a")
    UiRigType(rig, "n")
    frame(rig, area, items, &state)
    testing.expect_value(t, state.shown_count, 1)
    testing.expect_value(t, state.selected, 1)
    UiRigKey(rig, .CHARACTER, 'u', {.CTRL})
    frame(rig, area, items, &state)
    testing.expect_value(t, ListQuery(&state), "")

    // nothing matches: a note, no activation, the selection is kept
    UiRigType(rig, "zz")
    frame(rig, area, items, &state)
    selected: int = state.selected
    testing.expect_value(t, UiRigRow(rig, 0), "no matches")
    testing.expect_value(t, UiRigRow(rig, 4), "/ zz       0/5")
    UiRigKey(rig, .ENTER)
    UiRigKey(rig, .DOWN)
    frame(rig, area, items, &state)
    testing.expect(t, !state.activated)
    testing.expect_value(t, state.selected, selected)
    UiRigKey(rig, .ESCAPE)
    frame(rig, area, items, &state)
    testing.expect_value(t, ListQuery(&state), "")
    testing.expect_value(t, UiRigRow(rig, 0), "  apple")

    // Escape and Backspace on an empty query belong to the program
    UiRigKey(rig, .ESCAPE)
    UiRigKey(rig, .BACKSPACE)
    UiRigBegin(rig)
    List(&rig.ui, area, items, &state, {filter = true})
    it: EventIter
    count: int
    for {
        _, more := UiUnhandled(&rig.ui, &it)
        if !more {
            break
        }
        count += 1
    }
    UiRigEnd(rig)
    testing.expect_value(t, count, 2)

    // paste takes the first line; wide characters filter and highlight whole
    wide: []string = {"日本語", "abc", "日記"}
    state.selected = 0
    UiRigPush(rig, tui.Paste{text = "日\nignored"})
    frame(rig, area, wide, &state)
    testing.expect_value(t, ListQuery(&state), "日")
    testing.expect_value(t, state.shown_count, 2)
    testing.expect_value(t, UiRigRow(rig, 0), "› 日本語")
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 2, 0).style.attrs)
    testing.expect(t, .UNDERLINE not_in UiRigCell(rig, 4, 0).style.attrs)

    // a shorter result buffer shows the first matches only; no buffer means no filter
    small: [1]int
    state = {shown = small[:]}
    UiFocus(&rig.ui, &state)
    ListSetQuery(&state, "a")
    frame(rig, area, items, &state)
    testing.expect_value(t, state.shown_count, 1)
    plain: ListState
    UiFocus(&rig.ui, &plain)
    UiRigType(rig, "a")
    frame(rig, area, items, &plain)
    testing.expect_value(t, ListQuery(&plain), "")

    // the query is cut at a character boundary
    ListSetQuery(&state, "ééééééééééééééééééééééééééééééééééééé")
    testing.expect_value(t, state.query_length, 64)
}

@(test)
ListScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        items: []string,
        state: ListState,
        shown: [8]int,
        activated: int,
        changed: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.items = {"alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta"}
    program.state.shown = program.shown[:]

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if List(ui, {0, 0, 20, 4}, program.items, &program.state, {filter = true, name = "letters"}) {
            program.changed += 1
        }
        if program.state.activated {
            program.activated += 1
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .LIST, "letters") && ThingShown(c, .LIST_ITEM, "beta") }, "the list and its rows are listed"),
        Expect(proc(c: ^ScriptContext) -> bool { return !ThingShown(c, .LIST_ITEM, "zeta") }, "rows scrolled out are not listed"),
        ClickOn(.LIST_ITEM, "gamma"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).state.selected == 2 }, "a click on a row selects it"),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .LIST_ITEM, "gamma")
            return ok && node.selected && IsFocused(c, .LIST, "letters")
        }, "the row says it is selected and the list has the focus"),
        Key(.DOWN),
        Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.state.selected == 3 && program.activated == 1
        }, "Down moves and Enter activates"),
        Scroll(2, 1, 3),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .LIST, "letters")
            return ok && node.value == 1 && ThingShown(c, .LIST_ITEM, "zeta")
        }, "the wheel scrolls to the end and the list says so"),
        Type("zet"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.state.shown_count == 1 && program.state.selected == 5 && ThingShown(c, .LIST_ITEM, "zeta") && !ThingShown(c, .LIST_ITEM, "alpha")
        }, "typing filters the rows"),
        Key(.ESCAPE),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .LIST_ITEM, "epsilon") }, "Escape clears the filter"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
ListDragTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)
    items: []string = {"alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta"}
    state: ListState
    area: tui.Rect = {0, 2, 12, 3}
    frame :: proc(rig: ^UiRig, area: tui.Rect, items: []string, state: ^ListState) {
        UiRigBegin(rig)
        List(&rig.ui, area, items, state)
        UiRigEnd(rig)
    }
    frame(rig, area, items, &state)

    // a press on a row, a drag down the rows: the selection follows the pointer
    UiRigMouse(rig, .PRESS, 3, 2)
    UiRigMouse(rig, .DRAG, 3, 3)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 1)
    testing.expect(t, rig.ui.active == &state)
    UiRigMouse(rig, .DRAG, 20, 4)                        // beside the list: still ours, by row
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 2)

    // below the rows every reported move scrolls one row, with the last row in view selected; it stops at the end
    UiRigMouse(rig, .DRAG, 3, 6)
    UiRigMouse(rig, .DRAG, 3, 7)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 2)
    testing.expect_value(t, state.selected, 4)
    for _ in 0 ..< 5 {
        UiRigMouse(rig, .DRAG, 3, 7)
    }
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 4)
    testing.expect_value(t, state.selected, 6)
    testing.expect_value(t, UiRigRow(rig, 4), "› eta")

    // above them it scrolls back, with the first row in view selected
    UiRigMouse(rig, .DRAG, 3, 0)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 3)
    testing.expect_value(t, state.selected, 3)

    // the release anywhere ends it; later moves and a wheel elsewhere are not the list's
    UiRigMouse(rig, .RELEASE, 25, 9)
    frame(rig, area, items, &state)
    testing.expect(t, rig.ui.active == nil)
    UiRigMouse(rig, .DRAG, 3, 7)
    UiRigMouse(rig, .WHEEL_UP, 25, 9)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 3)
    testing.expect_value(t, state.selected, 3)

    // a right press selects but starts no drag
    UiRigMouse(rig, .PRESS, 3, 2, .RIGHT)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 3)
    testing.expect(t, rig.ui.active == nil)
}

@(test)
ListDragScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        state: ListState,
    }
    program: Program
    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        List(ui, {4, 3, 10, 2}, {"one", "two", "three", "four", "five", "six"}, &program.state, {name = "Numbers"})
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 10)
    defer UiRigDestroy(rig)
    script := []Step{
        Wait(1),
        DragOn(.LIST, "Numbers", 0, 3, 4),               // from the second row to two below the list: three moves out there
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { program: ^Program = cast(^Program)c.data; return program.state.offset == 3 && program.state.selected == 4 && c.ui.active == nil }, "the drag scrolled three rows and ended"),
        DragOn(.LIST, "Nothing", 0, 4),
    }
    report: Report = ScriptRun(rig, script, draw, &program)
    testing.expect_value(t, report.failure_count, 1)
    testing.expect(t, report.failure_count == 1 && strings.contains(FailureMessage(&report.failures[0]), "nothing to drag"))
    testing.expect(t, report.finished)
}
