package widgets

import "core:testing"
import tui ".."

TREE_DEPTH_MAX :: 64                                     // levels the guide lines are tracked for (deeper nodes draw without guides of their own level)

// One node of a tree, in a flat list in depth-first order: the children of a node are the items right after it with a greater depth.
//
// `open` makes the node a branch that can be expanded and collapsed; it points at a flag you own (usually in your own node type), which the
// tree flips. Leaves leave it nil. A branch may have no children yet, so you can load them when it is opened.
TreeItem :: struct {
    text: string,
    depth: int,                                          // 0 for the top level
    open: ^bool,
}

TreeState :: struct {
    selected: int,                                       // index into the items (always a visible one)
    offset: int,                                         // first visible row
    activated: bool,                                     // Enter was pressed, or the selection double-clicked, this frame
    // Scratch of the caller: the tree writes the index of the item shown on every row into it. It needs one entry per visible item (at most
    // `len(items)`); a shorter slice cuts the rows that do not fit, an empty one shows nothing.
    rows: []int,
}

TreeOptions :: struct {
    indent: int,                                         // cells per level (0 means the default, 2)
    markup: bool,                                        // item texts are markup instead of plain text
    scrollbar: bool,                                     // when the rows do not fit
    guides: bool,                                        // lines from each branch to its children
    name: string,                                        // what the tree is called for `UiAccess` (an item is listed by its text)
}

// An expandable tree. The children of a closed branch are skipped. While focused: Up Down (k j), PageUp PageDown, Home End move; Right (l)
// opens a branch, or goes to its first child when open; Left (h) closes it, or goes to the parent; Space toggles; Enter or a double click
// activates. Clicking a row selects it (and focuses), clicking the arrow of a branch toggles it, the wheel scrolls. Returns true when the
// selection changed.
//
//   items: []TreeItem = {{"src", 0, &src_open}, {"main.odin", 1, nil}, {"README.md", 0, nil}}
//   Tree(&ui, area, items, &state)                // state.rows is a []int of at least len(items)
Tree :: proc(ui: ^Ui, area: tui.Rect, items: []TreeItem, state: ^TreeState, options: TreeOptions = {}) -> (changed: bool) {
    state.activated = false
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    indent: int = options.indent if options.indent > 0 else 2
    old: int = state.selected

    // `rows` maps a visible row to its item and is rebuilt whenever a branch is toggled, so later events in the same frame see the change.
    rows: []int = TreeRows(items, state.rows)

    body: tui.Rect = area
    bar: tui.Rect
    if options.scrollbar && len(rows) > area.height {
        bar, body = tui.TuiRectCutRight(body, 1)
    }
    height: int = body.height
    page: int = max(height - 1, 1)

    row: int = TreeSettle(items, rows, state, height, false)
    key_it: EventIter
    for key, index in UiNextKey(ui, state, &key_it) {
        count: int = len(rows)
        if count == 0 {
            break
        }
        item: TreeItem = items[rows[row]]
        used: bool = true
        code: tui.KeyCode = key.code
        if code == .CHARACTER && key.modifiers == {} {
            switch key.character {
            case 'k':
                code = .UP
            case 'j':
                code = .DOWN
            case 'h':
                code = .LEFT
            case 'l':
                code = .RIGHT
            }
        }
        space: bool = key.code == .CHARACTER && key.character == ' ' && key.modifiers == {}
        #partial switch code {
        case .UP:
            row -= 1
        case .DOWN:
            row += 1
        case .PAGE_UP:
            row -= page
        case .PAGE_DOWN:
            row += page
        case .HOME:
            row = 0
        case .END:
            row = count - 1
        case .ENTER:
            state.activated = true
        case .CHARACTER:
            if space && item.open != nil {
                rows = TreeToggle(items, state, item)
            } else {
                used = false
            }
        case .RIGHT:
            switch {
            case item.open == nil:
                used = false
            case !item.open^:
                rows = TreeToggle(items, state, item)
            case row + 1 < len(rows) && items[rows[row + 1]].depth > item.depth:
                row += 1
            }
        case .LEFT:
            if item.open != nil && item.open^ {
                rows = TreeToggle(items, state, item)
            } else if parent: int = TreeParent(items, rows[row]); parent >= 0 {
                row = TreeRowOf(rows, parent)
            } else {
                used = false
            }
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
            state.selected = rows[clamp(row, 0, len(rows) - 1)]
            row = TreeSettle(items, rows, state, height)
        }
    }

    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, state, body, &mouse_it) {
        #partial switch mouse.kind {
        case .PRESS:
            if ui.active == state && !tui.TuiRectContains(body, mouse.x, mouse.y) {
                ui.active = nil                          // a press elsewhere after a release we never saw
                continue
            }
            UiFocus(ui, state)
            if mouse.button == .LEFT {
                ui.active = state                        // the drag that may follow is ours, also outside the rows
            }
            if mouse.button == .LEFT || mouse.button == .RIGHT {
                if clicked: int = state.offset + mouse.y - body.y; clicked >= 0 && clicked < len(rows) {
                    item: TreeItem = items[rows[clicked]]
                    state.selected = rows[clicked]
                    arrow: int = body.x + item.depth * indent
                    switch {
                    case mouse.button == .RIGHT:
                    case item.open != nil && mouse.x >= arrow && mouse.x < arrow + 2:
                        rows = TreeToggle(items, state, item)
                    case mouse.clicks == 2:
                        state.activated = true
                    }
                    row = TreeSettle(items, rows, state, height)
                }
            }
            // A right press selects the row and is left for a context menu drawn after.
            if mouse.button != .RIGHT {
                UiConsume(ui, index)
            }
        case .DRAG:
            // as in a list: the selection follows the pointer, above or below the rows it scrolls one row a reported move; no toggling
            if ui.active != state || len(rows) == 0 {
                continue
            }
            top: int = max(len(rows) - height, 0)
            at: int
            switch {
            case mouse.y < body.y:
                state.offset = max(state.offset - 1, 0)
                at = state.offset
            case mouse.y >= body.y + height:
                state.offset = min(state.offset + 1, top)
                at = state.offset + height - 1
            case:
                at = state.offset + mouse.y - body.y
            }
            state.selected = rows[clamp(at, 0, len(rows) - 1)]
            row = TreeSettle(items, rows, state, height)
            UiConsume(ui, index)
        case .RELEASE:
            if ui.active != state {
                continue
            }
            ui.active = nil
            UiConsume(ui, index)
        case .WHEEL_UP, .WHEEL_DOWN:
            if !tui.TuiRectContains(body, mouse.x, mouse.y) {
                continue                                 // the wheel over another widget while ours is held
            }
            state.offset += LIST_WHEEL_STEP if mouse.kind == .WHEEL_DOWN else -LIST_WHEEL_STEP
            state.offset = clamp(state.offset, 0, max(len(rows) - height, 0))
            UiConsume(ui, index)
        }
    }

    // Drawn bottom up when there are guides: `more[d]` is whether a later row at depth d comes before a shallower one, i.e. the last
    // row's ancestor at depth d (or the row itself) has a sibling below. Every row after the view counts too.
    row_style: tui.Style = ui.theme.selected if UiFocused(ui, state) else ui.theme.selected_unfocused
    more: [TREE_DEPTH_MAX]bool
    end: int = min(state.offset + height, len(rows))
    first: int = len(rows) - 1 if options.guides else end - 1
    UiAccess(ui, {role = .TREE, name = options.name, rect = area, value = ListScrollValue(state.offset, len(rows), height), focusable = true, focused = UiFocused(ui, state)})
    for current in state.offset ..< end {
        item: TreeItem = items[rows[current]]
        UiAccess(ui, {
            role = .TREE_ITEM, name = item.text, rect = {body.x, body.y + current - state.offset, body.width, 1},
            selected = current == row, open = item.open != nil && item.open^,
        })
    }
    for current: int = first; current >= state.offset; current -= 1 {
        item: TreeItem = items[rows[current]]
        depth: int = max(item.depth, 0)
        level: int = min(depth, TREE_DEPTH_MAX - 1)
        if options.guides {
            for deeper in level + 1 ..< TREE_DEPTH_MAX {
                more[deeper] = false
            }
        }
        if current < end {
            TreeDrawRow(ui, {body.x, body.y + current - state.offset, body.width, 1}, item, current == row, row_style, options, indent, &more)
        }
        if options.guides {
            more[level] = true
        }
    }

    if bar.width > 0 {
        Scrollbar(ui, bar, len(rows), height, &state.offset)
    }
    return state.selected != old
}

@(private)
TreeDrawRow :: proc(ui: ^Ui, line: tui.Rect, item: TreeItem, selected: bool, row_style: tui.Style, options: TreeOptions, indent: int, more: ^[TREE_DEPTH_MAX]bool) {
    base: tui.Style = ui.theme.text
    if selected {
        base = StylePatch(base, row_style)
    }
    guide_style: tui.Style = base if selected else StylePatch(base, ui.theme.muted)
    depth: int = max(item.depth, 0)
    level: int = min(depth, TREE_DEPTH_MAX - 1)
    tui.TuiFill(ui.t, line, ' ', base)
    tui.TuiClip(ui.t, line)
    defer tui.TuiClipEnd(ui.t)

    x: int = line.x
    if options.guides && depth > 0 {
        for k in 1 ..< level {
            tui.TuiPut(ui.t, x, line.y, '│' if more[k] else ' ', guide_style)
            x += indent
        }
        tui.TuiPut(ui.t, x, line.y, '├' if more[level] else '└', guide_style)
        for fill in 1 ..< indent {
            tui.TuiPut(ui.t, x + fill, line.y, '─', guide_style)
        }
        x += indent
    } else {
        x += depth * indent
    }
    switch {
    case item.open != nil:
        tui.TuiPut(ui.t, x, line.y, '▾' if item.open^ else '▸', guide_style)
    case options.guides && depth > 0:
        tui.TuiPut(ui.t, x, line.y, '─', guide_style)
    }
    x += 2
    if x >= line.x + line.width {
        return
    }
    pen: Pen = PenBegin(ui.t, {x, line.y, line.x + line.width - x, 1}, ui.glyphs[:], .ELLIPSIS, .LEFT, base)
    if options.markup {
        PenMarkup(&pen, item.text)
    } else {
        PenWrite(&pen, item.text)
    }
    PenFinish(&pen)
}

// Flips a branch and rebuilds the rows.
@(private)
TreeToggle :: proc(items: []TreeItem, state: ^TreeState, item: TreeItem) -> []int {
    item.open^ = !item.open^
    return TreeRows(items, state.rows)
}

// Writes the visible items, in order (every item not under a closed branch), into `into`; returns the part that was filled.
@(private)
TreeRows :: proc(items: []TreeItem, into: []int) -> []int {
    count: int
    hide: int = -1                                       // items deeper than this are under a closed branch
    for item, index in items {
        if hide >= 0 {
            if item.depth > hide {
                continue
            }
            hide = -1
        }
        if count == len(into) {
            break
        }
        into[count] = index
        count += 1
        if item.open != nil && !item.open^ {
            hide = item.depth
        }
    }
    return into[:count]
}

// Puts the state back in range and returns the row of the selection: an item that is out of range or hidden under a closed branch gives way
// to its nearest visible ancestor. With `follow`, or when the selection had to move, the view scrolls to keep it on screen (not otherwise,
// so the wheel can scroll it away).
@(private)
TreeSettle :: proc(items: []TreeItem, rows: []int, state: ^TreeState, height: int, follow: bool = true) -> (row: int) {
    if len(rows) == 0 {
        state.selected, state.offset = 0, 0
        return 0
    }
    wanted: int = state.selected
    state.selected = clamp(state.selected, 0, len(items) - 1)
    row = TreeRowOf(rows, state.selected)
    for parent: int = state.selected; row < 0; {
        parent = TreeParent(items, parent)
        row = TreeRowOf(rows, parent) if parent >= 0 else 0
    }
    state.selected = rows[row]
    if follow || state.selected != wanted {
        if row < state.offset {
            state.offset = row
        }
        if row >= state.offset + height {
            state.offset = row - height + 1
        }
    }
    state.offset = clamp(state.offset, 0, max(len(rows) - height, 0))
    return
}

// The row showing item `index`, or -1 when it is hidden (a row that was cut off for want of room counts as hidden). Rows are sorted.
@(private)
TreeRowOf :: proc(rows: []int, index: int) -> int {
    low: int
    high: int = len(rows)
    for low < high {
        middle: int = (low + high) / 2
        if rows[middle] < index {
            low = middle + 1
        } else {
            high = middle
        }
    }
    return low if low < len(rows) && rows[low] == index else -1
}

// The index of the parent of item `index`, or -1 at the top level.
@(private)
TreeParent :: proc(items: []TreeItem, index: int) -> int {
    for other: int = index - 1; other >= 0; other -= 1 {
        if items[other].depth < items[index].depth {
            return other
        }
    }
    return -1
}

@(test)
TreeScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        items: [6]TreeItem,
        src_open: bool,
        docs_open: bool,
        state: TreeState,
        rows: [6]int,
        activated: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.src_open = true
    program.items = {
        {"src", 0, &program.src_open}, {"main.odin", 1, nil}, {"util.odin", 1, nil},
        {"docs", 0, &program.docs_open}, {"guide.md", 1, nil}, {"README.md", 0, nil},
    }
    program.state.rows = program.rows[:]

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        Tree(ui, {0, 0, 20, 8}, program.items[:], &program.state, {name = "project"})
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
        Expect(proc(c: ^ScriptContext) -> bool {
            src, _ := UiAccessFind(c.ui, .TREE_ITEM, "src")
            docs, _ := UiAccessFind(c.ui, .TREE_ITEM, "docs")
            return ThingShown(c, .TREE, "project") && src.open && !docs.open && ThingShown(c, .TREE_ITEM, "main.odin") && !ThingShown(c, .TREE_ITEM, "guide.md")
        }, "a tree lists its visible items with their open state"),
        ClickOn(.TREE_ITEM, "docs"),
        Key(.RIGHT),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            docs, _ := UiAccessFind(c.ui, .TREE_ITEM, "docs")
            return docs.selected && docs.open && ThingShown(c, .TREE_ITEM, "guide.md")
        }, "Right opens the selected branch"),
        Key(.LEFT),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return !ThingShown(c, .TREE_ITEM, "guide.md") }, "Left closes it"),
        ClickOn(.TREE_ITEM, "src"),
        Type(" "),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            return !ThingShown(c, .TREE_ITEM, "main.odin") && ThingShown(c, .TREE_ITEM, "docs")
        }, "Space folds a branch"),
        ClickOn(.TREE_ITEM, "README.md"),
        Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .TREE_ITEM, "README.md")
            return (cast(^Program)c.data).activated == 1 && node.selected
        }, "Enter activates the clicked item"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, failure.message)
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
TreeTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 10)
    defer UiRigDestroy(rig)

    src_open: bool = true
    docs_open: bool
    items: []TreeItem = {
        {"src", 0, &src_open},
        {"main.odin", 1, nil},
        {"util.odin", 1, nil},
        {"docs", 0, &docs_open},
        {"guide.md", 1, nil},
        {"README.md", 0, nil},
    }
    buffer: [8]int
    state: TreeState = {
        rows = buffer[:],
    }
    area: tui.Rect = {0, 0, 20, 5}
    frame :: proc(rig: ^UiRig, area: tui.Rect, items: []TreeItem, state: ^TreeState, options: TreeOptions = {}) -> bool {
        UiRigBegin(rig)
        changed: bool = Tree(&rig.ui, area, items, state, options)
        UiRigEnd(rig)
        return changed
    }

    // rows: a closed branch hides its children, the arrows show the state, the selection is filled
    UiFocus(&rig.ui, &state)
    testing.expect(t, !frame(rig, area, items, &state))
    testing.expect_value(t, UiRigRow(rig, 0), "▾ src")
    testing.expect_value(t, UiRigRow(rig, 1), "    main.odin")
    testing.expect_value(t, UiRigRow(rig, 2), "    util.odin")
    testing.expect_value(t, UiRigRow(rig, 3), "▸ docs")
    testing.expect_value(t, UiRigRow(rig, 4), "  README.md")
    testing.expect_value(t, UiRigCell(rig, 19, 0).style.bg, tui.COLOR_CYAN)
    testing.expect_value(t, UiRigCell(rig, 19, 1).style.bg, tui.Color{})

    // Down, j, k; Down skips the hidden children
    UiRigKey(rig, .DOWN)
    UiRigType(rig, "jj")
    testing.expect(t, frame(rig, area, items, &state))
    testing.expect_value(t, state.selected, 3)
    UiRigKey(rig, .DOWN)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 5)
    UiRigType(rig, "k")
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 3)

    // Right opens, Right again goes to the first child, Left goes to the parent, Left closes
    UiRigKey(rig, .RIGHT)
    frame(rig, area, items, &state)
    testing.expect(t, docs_open)
    testing.expect_value(t, UiRigRow(rig, 4), "    guide.md")
    UiRigKey(rig, .RIGHT)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 4)
    UiRigKey(rig, .LEFT)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 3)
    UiRigKey(rig, .LEFT)
    frame(rig, area, items, &state)
    testing.expect(t, !docs_open)
    UiRigKey(rig, .LEFT)
    testing.expect(t, !frame(rig, area, items, &state))
    UiRigKey(rig, .HOME)
    UiRigKey(rig, .LEFT)
    UiRigKey(rig, .LEFT)
    frame(rig, area, items, &state)
    testing.expect(t, !src_open)
    testing.expect_value(t, state.selected, 0)
    // Space toggles, a leaf ignores it; the keys that were not used stay for the program
    UiRigType(rig, " ")
    frame(rig, area, items, &state)
    testing.expect(t, src_open)
    UiRigKey(rig, .DOWN)
    UiRigType(rig, " ")
    UiRigBegin(rig)
    Tree(&rig.ui, area, items, &state)
    it: EventIter
    leftover: tui.Event
    leftover, _ = UiUnhandled(&rig.ui, &it)
    UiRigEnd(rig)
    testing.expect_value(t, leftover.(tui.Key).character, ' ')

    // End, PageUp, Enter; the view follows the selection
    UiRigKey(rig, .END)
    frame(rig, {0, 0, 20, 3}, items, &state)
    testing.expect_value(t, state.selected, 5)
    testing.expect_value(t, state.offset, 2)
    UiRigKey(rig, .PAGE_UP)
    frame(rig, {0, 0, 20, 3}, items, &state)
    testing.expect_value(t, state.selected, 2)
    UiRigKey(rig, .ENTER)
    frame(rig, {0, 0, 20, 3}, items, &state)
    testing.expect(t, state.activated)
    frame(rig, {0, 0, 20, 3}, items, &state)
    testing.expect(t, !state.activated)

    // the wheel scrolls without moving the selection
    state.offset = 0
    UiRigMouse(rig, .WHEEL_DOWN, 3, 1)
    frame(rig, {0, 0, 20, 3}, items, &state)
    testing.expect_value(t, state.offset, 2)
    testing.expect_value(t, state.selected, 2)

    // clicks: a row selects, the arrow toggles, a double click activates, outside is not ours
    state.offset = 0
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .PRESS, 6, 1)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 1)
    testing.expect(t, UiFocused(&rig.ui, &state))
    UiRigMouse(rig, .PRESS, 1, 3)
    frame(rig, area, items, &state)
    testing.expect(t, docs_open)
    testing.expect_value(t, state.selected, 3)
    UiRigMouse(rig, .PRESS, 8, 4)
    UiRigMouse(rig, .PRESS, 8, 4)
    frame(rig, area, items, &state)
    testing.expect(t, state.activated)
    UiRigMouse(rig, .PRESS, 30, 4)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 4)

    // a drag moves the selection without toggling the branch it passes; below the rows it scrolls; the release ends it
    UiRigMouse(rig, .RELEASE, 8, 4)
    frame(rig, area, items, &state)
    UiRigMouse(rig, .PRESS, 6, 0)
    UiRigMouse(rig, .DRAG, 1, 3)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 3)
    testing.expect(t, docs_open)
    testing.expect(t, rig.ui.active == &state)
    testing.expect_value(t, state.offset, 0)
    UiRigMouse(rig, .DRAG, 6, area.y + area.height + 2)
    UiRigMouse(rig, .DRAG, 6, area.y + area.height + 2)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.offset, 1)            // six rows in five: one to scroll, then it stops
    testing.expect_value(t, state.selected, 5)
    UiRigMouse(rig, .RELEASE, 40, 9)
    frame(rig, area, items, &state)
    testing.expect(t, rig.ui.active == nil)
    state.offset = 0
    UiRigMouse(rig, .PRESS, 8, 4)
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 4)
    UiRigMouse(rig, .RELEASE, 8, 4)
    frame(rig, area, items, &state)

    // a selection under a branch that gets closed moves up to the branch
    docs_open = false
    frame(rig, area, items, &state)
    testing.expect_value(t, state.selected, 3)

    // guides
    docs_open = true
    frame(rig, area, items, &state, {guides = true})
    testing.expect_value(t, UiRigRow(rig, 0), "▾ src")
    testing.expect_value(t, UiRigRow(rig, 1), "├── main.odin")
    testing.expect_value(t, UiRigRow(rig, 2), "└── util.odin")
    testing.expect_value(t, UiRigRow(rig, 3), "▾ docs")
    testing.expect_value(t, UiRigRow(rig, 4), "└── guide.md")
    // the line goes on past rows that are drawn only for it: a view that starts at the last child
    deep_open: bool = true
    inner_open: bool = true
    deep: []TreeItem = {
        {"a", 0, &deep_open},
        {"b", 1, &inner_open},
        {"c", 2, nil},
        {"d", 2, nil},
        {"e", 1, nil},
    }
    state = {
        rows = buffer[:],
    }
    frame(rig, {0, 0, 20, 5}, deep, &state, {guides = true})
    testing.expect_value(t, UiRigRow(rig, 1), "├─▾ b")
    testing.expect_value(t, UiRigRow(rig, 2), "│ ├── c")
    testing.expect_value(t, UiRigRow(rig, 3), "│ └── d")
    testing.expect_value(t, UiRigRow(rig, 4), "└── e")
    state.offset = 3
    frame(rig, {0, 0, 20, 2}, deep, &state, {guides = true})
    testing.expect_value(t, UiRigRow(rig, 0), "│ └── d")
    testing.expect_value(t, UiRigRow(rig, 1), "└── e")

    // markup, a custom indent, wide characters, a text wider than the row
    markup: []TreeItem = {{"[b]bold[/] node", 0, nil}, {"日本語日本語日本語", 0, nil}, {"abcdefghijklmnopqrstuvwxyz", 0, nil}}
    state = {
        rows = buffer[:],
    }
    frame(rig, {0, 0, 12, 4}, markup, &state, {markup = true, indent = 4})
    testing.expect_value(t, UiRigRow(rig, 0), "  bold node")
    testing.expect(t, .BOLD in UiRigCell(rig, 2, 0).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 1), "  日本語日…")
    testing.expect_value(t, UiRigRow(rig, 2), "  abcdefghi…")

    // the scrollbar when the rows do not fit
    frame(rig, {0, 0, 12, 2}, markup, &state, {scrollbar = true})
    testing.expect_value(t, UiRigCell(rig, 11, 0).character, '┃')
    testing.expect_value(t, UiRigCell(rig, 11, 1).character, '│')

    // a rows buffer that is too small cuts the rows; none shows nothing; an empty tree; zero size
    small: [2]int
    state = {
        rows = small[:],
    }
    frame(rig, {0, 0, 20, 5}, items, &state)
    testing.expect_value(t, UiRigRow(rig, 1), "    main.odin")
    testing.expect_value(t, UiRigRow(rig, 2), "")
    state = {}
    UiRigKey(rig, .DOWN)
    testing.expect(t, !frame(rig, area, items, &state))
    testing.expect_value(t, UiRigRow(rig, 0), "")
    state = {
        rows = buffer[:],
    }
    UiRigKey(rig, .ENTER)
    testing.expect(t, !frame(rig, area, nil, &state))
    testing.expect(t, !state.activated)
    testing.expect(t, !frame(rig, {0, 0, 0, 5}, items, &state))
    testing.expect(t, !frame(rig, {0, 0, 5, 0}, items, &state))
    testing.expect_value(t, rig.screen.clip_count, 0)
}
