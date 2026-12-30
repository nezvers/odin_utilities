#+build !js

package ui_dock

import "core:testing"
import th "../../harness"
import ui "../.."

@(test)
test_dragging_a_tab_to_the_edge_of_a_panel_splits_it_and_the_middle_makes_a_tab :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    th.harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    c, _ := DockPanelAdd(dock, "C")
    DockPanelDock(dock, a, DockLeafOf(dock, b), .LEFT)
    @(static) shown: [3]int
    shown = {}
    content :: proc(ctx: ^ui.Context, dock: ^Dock, panel: int, user: rawptr) {
        shown[panel] += 1
        ui.UiLabel(ctx, "content")
    }
    dock_id: ui.Id
    frame_with :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, id: ^ui.Id, input: ui.Input) {
        th.frame(harness, input)
        id^ = ui.UiId(&harness.ctx, "dock")
        UiDock(&harness.ctx, "dock", dock, content, size = {ui.Fixed(380), ui.Fixed(280)})
        ui.UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { frame_with(harness, dock, content, &dock_id, th.pointerAt({-50, -50})) }
    testing.expect(t, shown[a] > 0 && shown[c] > 0, "the panel that is shown in each leaf got its content call")
    testing.expect_value(t, shown[b], 0)                                                  // b is a tab behind c (the last one added is the shown one)
    tab_of :: proc(ctx: ^ui.Context, dock_id: ui.Id, panel: int) -> ui.Rect {
        rect, _ := ui.UiElementRect(ctx, ui.IdFromIndex(u32(panel), ui.IdFromString("tab", dock_id)))
        return rect
    }
    leaf_b, _ := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(DockLeafOf(dock, b)), dock_id))
    from: ui.Vec2 = ui.RectCenter(tab_of(&harness.ctx, dock_id, c))
    drag :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, id: ^ui.Id, from: ui.Vec2, to: ui.Vec2) {
        frame_with(harness, dock, content, id, th.pointerAt(from))
        frame_with(harness, dock, content, id, th.pointerAt(from, down = true, pressed = true))
        frame_with(harness, dock, content, id, th.pointerAt(from + {20, 0}, down = true))
        frame_with(harness, dock, content, id, th.pointerAt(to, down = true))
        frame_with(harness, dock, content, id, th.pointerAt(to, released = true))
        frame_with(harness, dock, content, id, th.pointerAt(to))
    }
    // onto the bottom edge of the right panel: c gets a place below it
    drag(harness, dock, content, &dock_id, from, {leaf_b.x + leaf_b.z * 0.5, leaf_b.y + leaf_b.w - 6})
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, dock.nodes[DockLeafOf(dock, c)].panel_count, 1)
    testing.expect_value(t, dock.nodes[dock.nodes[DockLeafOf(dock, b)].parent].direction, ui.SplitDirection.VERTICAL)
    testing.expect(t, DockLeafOf(dock, c) != DockLeafOf(dock, b))
    // back into the middle of the left panel as a tab
    leaf_a, _ := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(DockLeafOf(dock, a)), dock_id))
    drag(harness, dock, content, &dock_id, ui.RectCenter(tab_of(&harness.ctx, dock_id, c)), ui.RectCenter(leaf_a))
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, DockLeafOf(dock, c), DockLeafOf(dock, a))
    testing.expect_value(t, harness.ctx.problems, ui.Problems{})
}

@(test)
test_the_handle_of_a_dock_split_moves_its_proportion :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    th.harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    DockPanelDock(dock, a, DockLeafOf(dock, b), .LEFT)
    content :: proc(ctx: ^ui.Context, dock: ^Dock, panel: int, user: rawptr) {}
    run :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, input: ui.Input) {
        th.frame(harness, input)
        UiDock(&harness.ctx, "dock", dock, content, size = {ui.Fixed(400), ui.Fixed(200)})
        ui.UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { run(harness, dock, content, th.pointerAt({-50, -50})) }
    before: f32 = dock.nodes[dock.root].ratio
    handle: ui.Rect
    handle, _ = ui.UiElementRect(&harness.ctx, ui.IdFromString("handle", ui.IdFromIndex(u32(dock.root), ui.UiIdPath("dock"))))
    start: ui.Vec2 = ui.RectCenter(handle)
    run(harness, dock, content, th.pointerAt(start))
    run(harness, dock, content, th.pointerAt(start, down = true, pressed = true))
    run(harness, dock, content, th.pointerAt(start + {80, 0}, down = true))
    run(harness, dock, content, th.pointerAt(start + {80, 0}, released = true))
    testing.expect(t, dock.nodes[dock.root].ratio > before + 0.1, "the first part grew by the drag")
    run(harness, dock, content, th.pointerAt(start + {-3000, 0}, down = true))
    testing.expect(t, DockCheck(dock))
}

@(test)
test_a_dock_tab_is_reordered_by_a_drop_on_the_bar_and_a_close_button_closes_it :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    th.harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    c, _ := DockPanelAdd(dock, "C")
    DockPanelSetClosable(dock, b)
    content :: proc(ctx: ^ui.Context, dock: ^Dock, panel: int, user: rawptr) {}
    dock_id: ui.Id
    run :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, id: ^ui.Id, input: ui.Input) {
        th.frame(harness, input)
        id^ = ui.UiId(&harness.ctx, "dock")
        UiDock(&harness.ctx, "dock", dock, content, size = {ui.Fixed(380), ui.Fixed(280)})
        ui.UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { run(harness, dock, content, &dock_id, th.pointerAt({-50, -50})) }
    tab_rect :: proc(ctx: ^ui.Context, dock_id: ui.Id, panel: int) -> ui.Rect {
        rect, _ := ui.UiElementRect(ctx, ui.IdFromIndex(u32(panel), ui.IdFromString("tab", dock_id)))
        return rect
    }
    // C (the third tab) onto the left half of A: C comes first
    from: ui.Vec2 = ui.RectCenter(tab_rect(&harness.ctx, dock_id, c))
    a_rect: ui.Rect = tab_rect(&harness.ctx, dock_id, a)
    to: ui.Vec2 = {a_rect.x + 4, a_rect.y + a_rect.w * 0.5}
    run(harness, dock, content, &dock_id, th.pointerAt(from))
    run(harness, dock, content, &dock_id, th.pointerAt(from, true, true))
    run(harness, dock, content, &dock_id, th.pointerAt(from + {-20, 0}, true))
    run(harness, dock, content, &dock_id, th.pointerAt(to, true))
    run(harness, dock, content, &dock_id, th.pointerAt(to, false, false, true))
    run(harness, dock, content, &dock_id, th.pointerAt(to))
    leaf: ^DockNode = &dock.nodes[DockLeafOf(dock, a)]
    testing.expect_value(t, leaf.panels[0], i8(c))
    testing.expect_value(t, leaf.panel_count, 3)
    testing.expect(t, DockCheck(dock))
    // the close button of B (the only closable one)
    close_rect, found := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(b), ui.IdFromString("close", dock_id)))
    testing.expect(t, found)
    _, no_close := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(a), ui.IdFromString("close", dock_id)))
    testing.expect(t, !no_close, "a tab that is not closable has no button")
    at: ui.Vec2 = ui.RectCenter(close_rect)
    run(harness, dock, content, &dock_id, th.pointerAt(at))
    run(harness, dock, content, &dock_id, th.pointerAt(at, true, true))
    run(harness, dock, content, &dock_id, th.pointerAt(at, false, false, true))
    run(harness, dock, content, &dock_id, th.pointerAt(at))
    testing.expect(t, !DockPanelIsOpen(dock, b), "the button closed the panel")
    testing.expect_value(t, leaf.panel_count, 2)
    testing.expect(t, DockCheck(dock))
}

@(test)
test_a_dock_tab_let_go_outside_floats_and_its_title_docks_it_again :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    th.harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    DockPanelDock(dock, a, DockLeafOf(dock, b), .LEFT)
    @(static) shown_floating: int
    shown_floating = 0
    content :: proc(ctx: ^ui.Context, dock: ^Dock, panel: int, user: rawptr) {
        if DockPanelIsFloating(dock, panel) { shown_floating += 1 }
    }
    dock_id: ui.Id
    run :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, id: ^ui.Id, input: ui.Input) {
        th.frame(harness, input, {600, 500})
        id^ = ui.UiId(&harness.ctx, "dock")
        UiDock(&harness.ctx, "dock", dock, content, size = {ui.Fixed(300), ui.Fixed(200)})
        ui.UiEnd(&harness.ctx)
    }
    drag :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, id: ^ui.Id, from: ui.Vec2, to: ui.Vec2) {
        run(harness, dock, content, id, th.pointerAt(from))
        run(harness, dock, content, id, th.pointerAt(from, true, true))
        run(harness, dock, content, id, th.pointerAt(from + {10, 10}, true))
        run(harness, dock, content, id, th.pointerAt(to, true))
        run(harness, dock, content, id, th.pointerAt(to, false, false, true))
        run(harness, dock, content, id, th.pointerAt(to))
        run(harness, dock, content, id, th.pointerAt(to))
    }
    for _ in 0 ..< 3 { run(harness, dock, content, &dock_id, th.pointerAt({-50, -50})) }
    tab: ui.Rect
    tab, _ = ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(b), ui.IdFromString("tab", dock_id)))
    drag(harness, dock, content, &dock_id, ui.RectCenter(tab), {450, 400})
    testing.expect(t, DockPanelIsFloating(dock, b), "let go outside of the dock the tab became a window")
    testing.expect(t, DockCheck(dock))
    testing.expect(t, dock.panels[b].float_position.x > 300 && dock.panels[b].float_position.y > 300, "where the pointer let go")
    testing.expect(t, shown_floating > 0, "its content is declared in the window")
    testing.expect_value(t, dock.root, DockLeafOf(dock, a))
    // the title of the window onto the middle of the remaining panel: docked as a tab
    title, found := ui.UiElementRect(&harness.ctx, ui.IdFromString("title", ui.IdFromIndex(u32(b), ui.IdFromString("float", dock_id))))
    testing.expect(t, found)
    leaf, _ := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(DockLeafOf(dock, a)), dock_id))
    drag(harness, dock, content, &dock_id, ui.RectCenter(title), ui.RectCenter(leaf))
    testing.expect(t, !DockPanelIsFloating(dock, b), "docked again")
    testing.expect_value(t, DockLeafOf(dock, b), DockLeafOf(dock, a))
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, harness.ctx.problems, ui.Problems{})
}

@(test)
test_a_floating_dock_window_is_resized_by_its_edges_and_corners_and_keeps_a_minimum :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    th.harnessInit(harness)
    DockInit(dock)
    DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    DockPanelFloat(dock, b, {200, 150}, {240, 160})
    content :: proc(ctx: ^ui.Context, dock: ^Dock, panel: int, user: rawptr) {}
    run :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, input: ui.Input) {
        th.frame(harness, input, {600, 500})
        UiDock(&harness.ctx, "dock", dock, content, size = {ui.Fixed(150), ui.Fixed(100)})
        ui.UiEnd(&harness.ctx)
    }
    drag :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, from: ui.Vec2, to: ui.Vec2) {
        run(harness, dock, content, th.pointerAt(from))
        run(harness, dock, content, th.pointerAt(from, true, true))
        run(harness, dock, content, th.pointerAt((from + to) * 0.5, true))
        run(harness, dock, content, th.pointerAt(to, true))
        run(harness, dock, content, th.pointerAt(to, false, false, true))
        run(harness, dock, content, th.pointerAt(to))
    }
    for _ in 0 ..< 3 { run(harness, dock, content, th.pointerAt({-50, -50})) }
    testing.expect_value(t, dock.panels[b].float_size, ui.Vec2{240, 160})
    serial: u64 = dock.serial
    // the bottom right corner (the window is at (200, 150), 240 x 160)
    drag(harness, dock, content, {436, 306}, {496, 346})
    testing.expect_value(t, dock.panels[b].float_size, ui.Vec2{300, 200})
    testing.expect_value(t, dock.panels[b].float_position, ui.Vec2{200, 150})
    testing.expect(t, dock.serial > serial, "the layout changed")
    // the left edge moves the window and keeps the right edge where it is
    drag(harness, dock, content, {202, 250}, {162, 250})
    testing.expect_value(t, dock.panels[b].float_size.x, 340)
    testing.expect_value(t, dock.panels[b].float_position.x, 160)
    // never below the minimum
    drag(harness, dock, content, {498, 250}, {-300, 250})
    testing.expect_value(t, dock.panels[b].float_size.x, DOCK_FLOAT_MIN.x)
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, harness.ctx.problems, ui.Problems{})
}

@(test)
test_a_press_raises_a_floating_dock_window_and_a_drop_on_a_window_is_for_nobody :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    th.harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    c, _ := DockPanelAdd(dock, "C")
    d, _ := DockPanelAdd(dock, "D")
    DockPanelFloat(dock, b, {300, 100}, {200, 150})
    DockPanelFloat(dock, c, {350, 150}, {200, 150})                    // over b, and later: on top
    testing.expect(t, dock.panels[c].float_z > dock.panels[b].float_z)
    content :: proc(ctx: ^ui.Context, dock: ^Dock, panel: int, user: rawptr) {}
    run :: proc(harness: ^th.Harness, dock: ^Dock, content: DockContentProc, input: ui.Input) {
        th.frame(harness, input, {700, 500})
        UiDock(&harness.ctx, "dock", dock, content, size = {ui.Fixed(250), ui.Fixed(200)})
        ui.UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { run(harness, dock, content, th.pointerAt({-50, -50})) }
    // a press on the part of b that c does not cover
    point: ui.Vec2 = {320, 130}
    run(harness, dock, content, th.pointerAt(point))
    run(harness, dock, content, th.pointerAt(point, true, true))
    run(harness, dock, content, th.pointerAt(point, false, false, true))
    testing.expect(t, dock.panels[b].float_z > dock.panels[c].float_z, "the pressed window is on top now")
    // the tab of d (shown in the leaf of a) let go over the window b: nothing happens, the tab stays where it is
    run(harness, dock, content, th.pointerAt({-50, -50}))
    tab, _ := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(d), ui.IdFromString("tab", ui.UiIdPath("dock"))))
    from: ui.Vec2 = ui.RectCenter(tab)
    over: ui.Vec2 = {400, 200}
    run(harness, dock, content, th.pointerAt(from))
    run(harness, dock, content, th.pointerAt(from, true, true))
    run(harness, dock, content, th.pointerAt(from + {12, 12}, true))
    run(harness, dock, content, th.pointerAt(over, true))
    run(harness, dock, content, th.pointerAt(over, false, false, true))
    run(harness, dock, content, th.pointerAt(over))
    testing.expect(t, !DockPanelIsFloating(dock, d), "it did not become a window under another window")
    testing.expect_value(t, DockLeafOf(dock, d), DockLeafOf(dock, a))
    testing.expect(t, DockCheck(dock))
}
