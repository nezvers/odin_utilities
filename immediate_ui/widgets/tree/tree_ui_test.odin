#+build !js

package ui_tree

import "core:testing"
import ui "../.."
import th "../../harness"

@(private = "file")
treeFrame :: proc(ctx: ^ui.Context, style: ^ui.Style, tree: ^Tree, view: ^TreeView, input: ui.Input) {
    ui.UiBegin(ctx, input, 1.0 / 60, {800, 600}, style)
    UiTree(ctx, "Files", tree, view, {ui.Fixed(200), ui.Fixed(200)}, 20)
    ui.UiEnd(ctx)
    ui.UiRender(ctx)
}

@(private = "file")
treeClick :: proc(ctx: ^ui.Context, style: ^ui.Style, tree: ^Tree, view: ^TreeView, at: ui.Vec2) {
    treeFrame(ctx, style, tree, view, th.pointerAt(at))
    treeFrame(ctx, style, tree, view, th.pointerAt(at, true, true))
    treeFrame(ctx, style, tree, view, th.pointerAt(at, false, false, true))
}

@(private = "file")
treeAction :: proc(ctx: ^ui.Context, style: ^ui.Style, tree: ^Tree, view: ^TreeView, action: ui.Action) {
    input: ui.Input = th.pointerAt({-10, -10})
    input.actions = {action}
    treeFrame(ctx, style, tree, view, input)
}

@(test)
test_a_tree_widget_opens_with_the_arrow_selects_with_a_click_and_moves_with_left_and_right :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    defer free(storage)
    ctx: ^ui.Context = new(ui.Context)
    defer free(ctx)
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    tree: ^Tree = new(Tree)
    defer free(tree)
    TreeInit(tree)
    view: ^TreeView = new(TreeView)
    defer free(view)
    TreeViewInit(view)
    src, _ := TreeAdd(tree, {}, "src", branch = true)
    main, _ := TreeAdd(tree, src, "main.odin")
    util, _ := TreeAdd(tree, src, "util", branch = true)
    TreeAdd(tree, util, "deep.odin")
    TreeAdd(tree, {}, "README")
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    testing.expect_value(t, ctx.problems, ui.Problems{})
    testing.expect_value(t, view.row_count, 2)

    // the arrow of the first row (after the 4 pixels of indent, 16 wide): the node opens, the program is told
    treeClick(ctx, &style, tree, view, {12, 10})
    testing.expect_value(t, TreeGet(tree, src).expanded, true)
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    testing.expect_value(t, view.row_count, 4)                          // the rows are found at the start of the next frame
    testing.expect_value(t, view.toggled, TreeHandle{})                 // told in the frame it happened

    // a click on the name of the second row selects it, and does not open anything
    treeClick(ctx, &style, tree, view, {120, 30})
    testing.expect_value(t, view.selected, main)
    testing.expect(t, view.changed || view.selected == main)
    // left: a node without children goes to its parent; on an open node it closes it
    treeAction(ctx, &style, tree, view, .LEFT)
    testing.expect_value(t, view.selected, src)
    treeAction(ctx, &style, tree, view, .LEFT)
    testing.expect_value(t, TreeGet(tree, src).expanded, false)
    testing.expect_value(t, view.toggled, src)
    testing.expect_value(t, view.row_count, 2)
    // right: a closed node opens, an open one goes to its first child
    treeAction(ctx, &style, tree, view, .RIGHT)
    testing.expect_value(t, TreeGet(tree, src).expanded, true)
    treeAction(ctx, &style, tree, view, .RIGHT)
    testing.expect_value(t, view.selected, main)
    // down and up through the visible rows
    treeAction(ctx, &style, tree, view, .DOWN)
    testing.expect_value(t, view.selected, util)
    // a node that is closed while it holds the selection hands it to its visible parent
    TreeExpand(tree, util)
    treeAction(ctx, &style, tree, view, .DOWN)
    deep: TreeHandle = TreeGet(tree, util).first_child
    testing.expect_value(t, view.selected, deep)
    TreeExpand(tree, src, false)
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    testing.expect_value(t, view.selected, src)
    // a double click on a branch activates and toggles it (after the time of a double click since the last press)
    for _ in 0 ..< 30 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 10}))
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 10}, true, true))
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 10}, false, false, true))
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 10}, true, true))
    testing.expect(t, view.activated)
    testing.expect_value(t, view.toggled, src)
    testing.expect_value(t, TreeGet(tree, src).expanded, true)
}

@(test)
test_a_node_moves_with_its_children_and_never_into_itself :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    TreeInit(tree)
    a, _ := TreeAdd(tree, {}, "a", branch = true)
    b, _ := TreeAdd(tree, {}, "b", branch = true)
    c, _ := TreeAdd(tree, {}, "c")
    a1, _ := TreeAdd(tree, a, "a1")
    a2, _ := TreeAdd(tree, a, "a2")
    testing.expect(t, TreeMove(tree, a2, b), "into another folder as the last child")
    testing.expect_value(t, TreeGet(tree, a).child_count, 1)
    testing.expect_value(t, TreeGet(tree, b).child_count, 1)
    testing.expect_value(t, TreeGet(tree, a2).parent, b)
    testing.expect(t, TreeMove(tree, c, {}, a), "before a sibling at the top")
    testing.expect_value(t, tree.first, c)
    testing.expect_value(t, TreeGet(tree, c).next, a)
    testing.expect_value(t, TreeGet(tree, a).previous, c)
    testing.expect(t, TreeMove(tree, a1, b, a2), "before a node of the new parent")
    testing.expect_value(t, TreeGet(tree, b).first_child, a1)
    testing.expect_value(t, TreeGet(tree, a1).next, a2)
    testing.expect_value(t, TreeGet(tree, b).last_child, a2)
    testing.expect_value(t, TreeGet(tree, a).child_count, 0)
    testing.expect_value(t, TreeGet(tree, a).first_child, TreeHandle{})
    testing.expect(t, TreeMove(tree, b, a), "a folder with children moves")
    testing.expect_value(t, TreeGet(tree, a2).parent, b)
    testing.expect(t, !TreeMove(tree, a, b), "not under its own child")
    testing.expect(t, !TreeMove(tree, a, a), "not into itself")
    testing.expect(t, !TreeMove(tree, c, a, a1), "before a node that is not a child of the parent")
    // to the top, last
    testing.expect(t, TreeMove(tree, a1, {}))
    testing.expect_value(t, tree.last, a1)
    testing.expect_value(t, TreeGet(tree, b).child_count, 1)
    // the rows follow
    rows: [16]TreeRow
    TreeExpand(tree, a)
    TreeExpand(tree, b)
    testing.expect_value(t, TreeVisible(tree, rows[:]), 5)                     // c, a, b, a2, a1
    testing.expect(t, TreeRename(tree, c, "renamed") && TreeName(TreeGet(tree, c)) == "renamed")
    testing.expect(t, !TreeRename(tree, c, ""))
}

@(test)
test_a_tree_widget_drops_a_node_into_a_folder_and_renames_in_place :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    ctx: ^ui.Context = new(ui.Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    src, _ := TreeAdd(tree, {}, "src", branch = true)
    main, _ := TreeAdd(tree, src, "main")
    readme, _ := TreeAdd(tree, {}, "README")
    TreeExpand(tree, src)
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    // drag README (row 2) onto the folder (row 0): a press, a move far enough, the release over the folder
    treeFrame(ctx, &style, tree, view, th.pointerAt({100, 50}))
    treeFrame(ctx, &style, tree, view, th.pointerAt({100, 50}, true, true))
    treeFrame(ctx, &style, tree, view, th.pointerAt({100, 30}, true))
    treeFrame(ctx, &style, tree, view, th.pointerAt({100, 10}, true))
    testing.expect(t, view.dragging && view.drop_row == 0, "the folder is the target")
    treeFrame(ctx, &style, tree, view, th.pointerAt({100, 10}, false, false, true))
    testing.expect_value(t, view.moved, readme)
    testing.expect_value(t, TreeGet(tree, readme).parent, src)
    testing.expect_value(t, TreeGet(tree, src).last_child, readme)
    testing.expect(t, !view.dragging)
    // a short press and release is a click, not a drag
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    treeClick(ctx, &style, tree, view, {100, 30})
    testing.expect_value(t, view.moved, TreeHandle{})
    testing.expect_value(t, view.selected, main)
    // F2: the name is edited with the whole name selected, typed text replaces it, Enter keeps it
    treeAction(ctx, &style, tree, view, .RENAME)
    testing.expect_value(t, view.renaming, main)
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    typed: ui.Input = th.pointerAt({-10, -10})
    typed.text[0], typed.text[1], typed.text_count = '!', '?', 2
    treeFrame(ctx, &style, tree, view, typed)
    enter: ui.Input = th.pointerAt({-10, -10})
    enter.keys = {.ENTER}
    treeFrame(ctx, &style, tree, view, enter)
    testing.expect_value(t, view.renamed, main)
    testing.expect(t, TreeName(TreeGet(tree, main)) == "!?", "the typed text replaced the selected name")
    testing.expect_value(t, view.renaming, TreeHandle{})
    // Escape: nothing is changed
    treeAction(ctx, &style, tree, view, .RENAME)
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    treeAction(ctx, &style, tree, view, .CANCEL)
    testing.expect_value(t, view.renaming, TreeHandle{})
    testing.expect(t, TreeName(TreeGet(tree, main)) == "!?")
}

@(test)
test_a_tree_filter_keeps_the_matches_and_opens_the_nodes_above_them :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    ctx: ^ui.Context = new(ui.Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    src, _ := TreeAdd(tree, {}, "src", branch = true)
    TreeAdd(tree, src, "main.odin")
    util, _ := TreeAdd(tree, src, "util", branch = true)
    deep, _ := TreeAdd(tree, util, "deep.odin")
    docs, _ := TreeAdd(tree, {}, "docs", branch = true)
    readme, _ := TreeAdd(tree, docs, "readme")
    top, _ := TreeAdd(tree, {}, "README")
    rows: [16]TreeRow
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], ""), 3)                  // no filter: the closed tree
    // "DEEP" (case does not matter): src and util are opened for it, nothing else is there
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "DEEP"), 3)
    testing.expect(t, rows[0].node == src && rows[0].expanded && rows[0].depth == 0)
    testing.expect(t, rows[1].node == util && rows[1].expanded && rows[1].depth == 1)
    testing.expect(t, rows[2].node == deep && rows[2].depth == 2 && !rows[2].expandable)
    testing.expect_value(t, TreeGet(tree, src).expanded, false)                         // the nodes themselves are not changed
    // "readme": the folder docs is kept for its child, and the one at the top
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "readme"), 3)
    testing.expect(t, rows[0].node == docs && rows[1].node == readme && rows[1].depth == 1 && rows[2].node == top && rows[2].depth == 0)
    // a node that matches keeps itself closed unless a child matches too: "src" shows only itself
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "src"), 1)
    testing.expect(t, !rows[0].expanded)
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "nothing like this"), 0)
    // the widget: the filter of the view
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    TreeViewFilter(view, "deep")
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    testing.expect_value(t, view.rows[2].node, deep)
    TreeViewFilter(view, "")
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    testing.expect_value(t, view.rows[0].node, src)
    testing.expect_value(t, ctx.problems, ui.Problems{})
}

@(test)
test_a_tree_selects_several_nodes_and_moves_them_together :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    ctx: ^ui.Context = new(ui.Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    a, _ := TreeAdd(tree, {}, "a")
    b, _ := TreeAdd(tree, {}, "b")
    c, _ := TreeAdd(tree, {}, "c")
    d, _ := TreeAdd(tree, {}, "d")
    folder, _ := TreeAdd(tree, {}, "folder", branch = true)
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    // rows are 20 high from y 0: a 10, b 30, c 50, d 70, folder 90
    click :: proc(ctx: ^ui.Context, style: ^ui.Style, tree: ^Tree, view: ^TreeView, y: f32, modifiers: ui.Modifiers) {
        for step in 0 ..< 3 {
            input: ui.Input = th.pointerAt({120, y}, step == 1, step == 1, step == 2)
            input.modifiers = modifiers
            treeFrame(ctx, style, tree, view, input)
        }
    }
    marks: [8]TreeHandle
    click(ctx, &style, tree, view, 10, {})                                       // a
    click(ctx, &style, tree, view, 50, {.CTRL})                                  // and c, with the selected one first
    testing.expect_value(t, TreeMarked(tree, marks[:]), 2)
    testing.expect(t, marks[0] == a && marks[1] == c)
    click(ctx, &style, tree, view, 70, {.CTRL})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 3)
    click(ctx, &style, tree, view, 50, {.CTRL})                                  // Ctrl again takes it off
    testing.expect_value(t, TreeMarked(tree, marks[:]), 2)
    // a plain click selects one node and clears the marks
    click(ctx, &style, tree, view, 30, {})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 0)
    testing.expect_value(t, view.selected, b)
    // Shift and a click: the visible rows from the anchor (b) to the node (d)
    click(ctx, &style, tree, view, 70, {.SHIFT})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 3)
    testing.expect(t, marks[0] == b && marks[1] == c && marks[2] == d)
    // the marked rows are drawn as selected
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    testing.expect(t, view.chosen[1] && view.chosen[2] && view.chosen[3] && !view.chosen[0] && !view.chosen[4])
    // a click on a marked node without a drag selects only it (when the button is up)
    click(ctx, &style, tree, view, 50, {})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 0)
    testing.expect_value(t, view.selected, c)
    // mark b, c, d again and drag c onto the folder: all three go in, in their order
    click(ctx, &style, tree, view, 30, {})
    click(ctx, &style, tree, view, 70, {.SHIFT})
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 50}))
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 50}, true, true))
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 70}, true))
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 90}, true))
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 90}, false, false, true))
    testing.expect_value(t, view.moved_count, 3)
    testing.expect_value(t, view.moved, b)
    testing.expect(t, TreeGet(tree, b).parent == folder && TreeGet(tree, c).parent == folder && TreeGet(tree, d).parent == folder)
    testing.expect(t, TreeGet(tree, folder).first_child == b && TreeGet(tree, b).next == c && TreeGet(tree, c).next == d && TreeGet(tree, folder).last_child == d)
    testing.expect_value(t, TreeGet(tree, a).parent, TreeHandle{})
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    testing.expect_value(t, ctx.problems, ui.Problems{})
}

@(test)
test_a_tree_drop_goes_before_or_after_the_row_by_how_far_down_the_pointer_is :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    ctx: ^ui.Context = new(ui.Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    a, _ := TreeAdd(tree, {}, "a")
    b, _ := TreeAdd(tree, {}, "b")
    c, _ := TreeAdd(tree, {}, "c")
    folder, _ := TreeAdd(tree, {}, "folder", branch = true)
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    // rows are 20 high from y 0; drag from the middle of a row to a height in another row
    drag :: proc(ctx: ^ui.Context, style: ^ui.Style, tree: ^Tree, view: ^TreeView, from: f32, to: f32) {
        treeFrame(ctx, style, tree, view, th.pointerAt({120, from}))
        treeFrame(ctx, style, tree, view, th.pointerAt({120, from}, true, true))
        treeFrame(ctx, style, tree, view, th.pointerAt({120, (from + to) / 2}, true))
        treeFrame(ctx, style, tree, view, th.pointerAt({120, to}, true))
        treeFrame(ctx, style, tree, view, th.pointerAt({120, to}, false, false, true))
        treeFrame(ctx, style, tree, view, th.pointerAt({-10, -10}))
    }
    order :: proc(tree: ^Tree) -> [8]TreeHandle {
        result: [8]TreeHandle
        i: int
        for current := tree.first; current != {} && i < 8; current = TreeGet(tree, current).next {
            result[i] = current
            i += 1
        }
        return result
    }
    drag(ctx, &style, tree, view, 50, 2)                                         // c onto the top edge of a: before it
    first := order(tree)
    testing.expect(t, first[0] == c && first[1] == a && first[2] == b && first[3] == folder)
    drag(ctx, &style, tree, view, 10, 58)                                        // c (row 0 now) onto the bottom of b (row 2): after it
    second := order(tree)
    testing.expect(t, second[0] == a && second[1] == b && second[2] == c && second[3] == folder)
    // a branch: the top quarter is before it, the bottom quarter after it (a sibling, not inside), the middle is inside
    drag(ctx, &style, tree, view, 10, 62)                                        // a onto the top of folder (row 3)
    third := order(tree)
    testing.expect(t, third[0] == b && third[1] == c && third[2] == a && third[3] == folder)
    drag(ctx, &style, tree, view, 10, 78)                                        // b onto the bottom of folder: after it
    fourth := order(tree)
    testing.expect(t, fourth[0] == c && fourth[1] == a && fourth[2] == folder && fourth[3] == b)
    testing.expect_value(t, TreeGet(tree, folder).child_count, 0)
    drag(ctx, &style, tree, view, 10, 50)                                        // c onto the middle of folder (row 2: y 40 .. 60): inside
    testing.expect_value(t, TreeGet(tree, c).parent, folder)
    testing.expect_value(t, ctx.problems, ui.Problems{})
}

@(test)
test_a_tree_row_shows_an_icon_before_the_name_and_a_program_can_declare_the_row :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    ctx: ^ui.Context = new(ui.Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    folder, _ := TreeAdd(tree, {}, "folder", branch = true, icon = .FOLDER)
    TreeAdd(tree, folder, "note", icon = .TEXT)
    TreeAdd(tree, {}, "plain")
    icons :: proc(ctx: ^ui.Context) -> (count: int, last: ui.Icon) {
        for command in ui.UiCommands(ctx) {
            if command.kind == .DRAW && command.info.kind == .ICON {
                count += 1
                last = ui.Icon(int(command.info.actual))
            }
        }
        return
    }
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    count, last := icons(ctx)
    testing.expect_value(t, count, 1)                                            // the folder; the other rows are not visible or have none
    testing.expect_value(t, last, ui.Icon.FOLDER)
    TreeExpand(tree, folder)
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    count, last = icons(ctx)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, last, ui.Icon.TEXT)                                     // the open folder is first, then the note
    // a program declares its own row: the default one and a badge after it
    Seen :: struct { rows: int, with_children: int }
    seen: Seen
    view.row_user = &seen
    view.row = proc(ctx: ^ui.Context, tree: ^Tree, view: ^TreeView, node: ^TreeNode, row: TreeRow, user: rawptr) {
        s: ^Seen = cast(^Seen)user
        s.rows += 1
        if node.child_count > 0 { s.with_children += 1 }
        UiTreeRowDefault(ctx, tree, view, node, row)
        ui.UiLabel(ctx, "badge")
    }
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    testing.expect(t, seen.rows >= 3 && seen.with_children >= 1, "the program declared the rows")
    count, _ = icons(ctx)
    testing.expect_value(t, count, 2)                                            // UiTreeRowDefault still draws them
    testing.expect_value(t, ctx.problems, ui.Problems{})
    // the pictures of the library are drawn for the icons it has, and the numbers above are the program's
    testing.expect(t, ui.Icon.USER > ui.Icon.AUDIO)
}

@(test)
test_the_right_button_selects_a_row_and_keeps_the_marks_it_is_one_of :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    ctx: ^ui.Context = new(ui.Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    rows: [4]TreeHandle
    names: [4]string = {"a", "b", "c", "d"}
    for &row, i in rows { row, _ = TreeAdd(tree, {}, names[i]) }
    press :: proc(ctx: ^ui.Context, style: ^ui.Style, tree: ^Tree, view: ^TreeView, row: int) {
        at: ui.Vec2 = {120, f32(row) * 20 + 10}
        treeFrame(ctx, style, tree, view, th.pointerAt(at))
        input: ui.Input = th.pointerAt(at)
        input.right_pressed = true
        treeFrame(ctx, style, tree, view, input)
    }
    treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10}))
    press(ctx, &style, tree, view, 2)
    testing.expect(t, view.context_node == rows[2] && view.selected == rows[2] && view.changed)
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 50}))
    testing.expect(t, view.context_node == {}, "for one frame")
    TreeGet(tree, rows[0]).marked, TreeGet(tree, rows[1]).marked = true, true
    press(ctx, &style, tree, view, 1)
    marks: [4]TreeHandle
    testing.expect(t, view.context_node == rows[1] && TreeMarked(tree, marks[:]) == 2, "a marked row: all marks stay")
    press(ctx, &style, tree, view, 3)
    testing.expect(t, view.context_node == rows[3] && TreeMarked(tree, marks[:]) == 0, "another row: only that one")
    // a range from the row the program selected, that was never clicked
    TreeMarkClear(tree)
    view.selected = rows[0]
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 50}))
    shift: ui.Input = th.pointerAt({120, 50})
    shift.mouse_pressed, shift.mouse_down, shift.modifiers = true, true, {.SHIFT}
    treeFrame(ctx, &style, tree, view, shift)
    testing.expect_value(t, TreeMarked(tree, marks[:]), 3)
    treeFrame(ctx, &style, tree, view, th.pointerAt({120, 50}))
    TreeViewRename(tree, view, rows[3])
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, th.pointerAt({-10, -10})) }
    testing.expect(t, view.renaming == rows[3] && ctx.focus != 0, "the name is a field")
}
