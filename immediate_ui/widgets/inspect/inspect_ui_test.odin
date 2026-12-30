#+build !js

package ui_inspect

import "core:testing"
import ui "../.."
import th "../../harness"

@(private = "file")
inspectorFrame :: proc(ctx: ^ui.Context, style: ^ui.Style, input: ui.Input) {
    ui.UiBegin(ctx, input, 1.0 / 60, {800, 600}, style)
    if ui.ElementOpen(ctx, {layout = {direction = .LEFT_TO_RIGHT}}) {
        UiInspector(ctx, "Inspector", {ui.Fixed(300), ui.Fixed(300)})
        ui.UiButton(ctx, "Target", {ui.Fixed(100), ui.Fixed(28)})
        ui.UiLabel(ctx, "a note")
        ui.ElementClose(ctx)
    }
    ui.UiEnd(ctx)
    ui.UiRender(ctx)
}

@(test)
test_the_measure_cache_of_a_quiet_ui_misses_only_on_the_counters_of_the_inspector :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    defer free(storage)
    ctx: ^ui.Context = new(ui.Context)
    defer free(ctx)
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    for _ in 0 ..< 10 { inspectorFrame(ctx, &style, th.pointerAt({-10, -10})) }
    // a ui that does not change is all hits; what is missed each frame is the text of the inspector with a number in it that is new every frame
    inspector: ^Inspector = inspectorState(ctx)
    for _ in 0 ..< 5 {
        inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
        testing.expectf(t, inspector.frame_misses <= 6, "a quiet frame misses %d texts", inspector.frame_misses)
        testing.expect(t, inspector.frame_hits > inspector.frame_misses)
    }
}

@(test)
test_the_inspector_lists_the_elements_of_the_last_frame_without_its_own_and_picks_by_the_pointer :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    defer free(storage)
    ctx: ^ui.Context = new(ui.Context)
    defer free(ctx)
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    th.seen = {}
    for _ in 0 ..< 4 { inspectorFrame(ctx, &style, th.pointerAt({-10, -10})) }
    testing.expect_value(t, ctx.problems, ui.Problems{})
    rows: []InspectorRow = InspectorRows(ctx)
    testing.expect(t, len(rows) > 0)
    target: int = -1
    for row, i in rows {
        testing.expect(t, row.id != ui.UiIdPath("Inspector"), "its own elements are not in the list")
        testing.expect(t, !row.is_text, "texts are left out until asked for")
        if row.id == ui.UiIdPath("Target") { target = i }
    }
    testing.expect(t, target >= 0, "the button is in the list")
    testing.expect_value(t, rows[target].kind, ui.StyleKind.BUTTON)
    testing.expect_value(t, rows[target].rect, ui.Rect{300, 0, 100, 28})
    testing.expect(t, rows[target].depth >= 1, "it is inside of the row that holds it")
    testing.expect_value(t, inspectorRowAt(ctx, {350, 14}), target)
    testing.expect_value(t, inspectorRowAt(ctx, {750, 500}), ui.VIRTUAL_NONE)

    // picking: the pointer inside of the panel picks nothing, outside a press selects what is under it and ends the picking
    inspectorState(ctx).pick = true
    inspectorFrame(ctx, &style, th.pointerAt({100, 100}, true, true))
    testing.expect(t, inspectorState(ctx).pick, "a press on the panel is for the panel")
    inspectorFrame(ctx, &style, th.pointerAt({350, 14}))
    inspectorFrame(ctx, &style, th.pointerAt({350, 14}, true, true))
    testing.expect(t, !inspectorState(ctx).pick)
    selected: int = inspectorState(ctx).list.selected
    testing.expect(t, selected != ui.VIRTUAL_NONE && InspectorRows(ctx)[selected].id == ui.UiIdPath("Target"), "the button is selected in the tree")
    testing.expect(t, inspectorState(ctx).list.reveal || inspectorState(ctx).list.selected >= 0)
    // what its layout was told: a fixed width of 100 and a fixed height of 28, and the size it got
    detail, found := UiInspectorDetail(ctx)
    testing.expect(t, found)
    testing.expect(t, detail.layout.size.width.kind == .FIXED && detail.layout.size.width.min == 100 && detail.layout.size.height.kind == .FIXED && detail.layout.size.height.min == 28)
    testing.expect(t, detail.size == ui.Vec2{100, 28} && !detail.floating.capture && !detail.absolute.enabled)
    // a filter keeps the rows that match (the selected element stays, wherever it is) and the selection follows its element
    filter: string = "targ"
    copy(inspectorState(ctx).filter[:], filter)
    inspectorState(ctx).filter_length = len(filter)
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    testing.expect_value(t, inspectorState(ctx).row_count, 1)
    testing.expect(t, inspectorState(ctx).list.selected == 0 && InspectorRows(ctx)[0].id == ui.UiIdPath("Target"))
    inspectorState(ctx).filter_length = 0
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    testing.expect(t, inspectorState(ctx).row_count > 1)
    selected = inspectorState(ctx).list.selected
    testing.expect(t, selected != ui.VIRTUAL_NONE && InspectorRows(ctx)[selected].id == ui.UiIdPath("Target"), "the same element is selected when the rows change")
    // the kind of an element can be filtered by too
    kind_filter: string = "button"
    copy(inspectorState(ctx).filter[:], kind_filter)
    inspectorState(ctx).filter_length = len(kind_filter)
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    testing.expect_value(t, inspectorState(ctx).row_count, 1)
    inspectorState(ctx).filter_length = 0
    // the texts come in when asked for
    inspectorState(ctx).show_text = true
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    texts: int
    for row in InspectorRows(ctx) {
        if row.is_text { texts += 1 }
    }
    testing.expect(t, texts > 0)
    selected = inspectorState(ctx).list.selected
    testing.expect(t, selected != ui.VIRTUAL_NONE && InspectorRows(ctx)[selected].id == ui.UiIdPath("Target"), "and the selection stays on its element")
    // a frame without the inspector takes no snapshot
    ui.UiBegin(ctx, th.pointerAt({-10, -10}), 1.0 / 60, {800, 600}, &style)
    ui.UiButton(ctx, "Only")
    ui.UiEnd(ctx)
    previous: int = len(InspectorRows(ctx))
    ui.UiBegin(ctx, th.pointerAt({-10, -10}), 1.0 / 60, {800, 600}, &style)
    ui.UiButton(ctx, "Only")
    ui.UiEnd(ctx)
    testing.expect_value(t, len(InspectorRows(ctx)), previous)
}

@(test)
test_the_inspector_lists_commands_keeps_a_history_and_collapses_elements :: proc(t: ^testing.T) {
    storage: ^th.InspectorStorage = new(th.InspectorStorage)
    defer free(storage)
    ctx: ^ui.Context = new(ui.Context)
    defer free(ctx)
    style: ui.Style = th.makeStyle()
    ui.UiInit(ctx, storage, th.testMeasure)
    for _ in 0 ..< 4 { inspectorFrame(ctx, &style, th.pointerAt({-10, -10})) }
    commands: []InspectorCommand = InspectorCommands(ctx)
    testing.expect(t, len(commands) > 5, "the commands of the frame are listed")
    button_found: bool
    for &command in commands {
        if command.kind == .DRAW && command.style == .BUTTON && string(command.label[:command.label_length]) == "Target" { button_found = true }
    }
    testing.expect(t, button_found, "the button is one of them, with its name")
    // the history: three plots of the frames, the newest at the end
    testing.expect(t, inspectorState(ctx).element_history[INSPECTOR_HISTORY - 1] > 5 && inspectorState(ctx).command_history[INSPECTOR_HISTORY - 1] > 5)
    testing.expect(t, inspectorState(ctx).build_ms[INSPECTOR_HISTORY - 1] >= 0)
    // the view of the commands and the plots is declared without problems
    UiInspectorView(ctx, true, true)
    for _ in 0 ..< 3 { inspectorFrame(ctx, &style, th.pointerAt({-10, -10})) }
    // a fixed time for stored pictures: the whole history and the frames after it
    UiInspectorFixedTime(ctx, 0.25)
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    testing.expect(t, inspectorState(ctx).build_ms[0] == 0.25 && inspectorState(ctx).build_ms[INSPECTOR_HISTORY - 1] == 0.25)
    UiInspectorFixedTime(ctx, 0)
    testing.expect_value(t, ctx.problems, ui.Problems{})
    UiInspectorView(ctx, false, false)
    // collapsing: the element that has children, closed, hides what is under it
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    before: int = inspectorState(ctx).row_count
    parent: int = -1
    for row, i in InspectorRows(ctx) {
        if row.children > 0 && row.depth > 0 { parent = i }
    }
    testing.expect(t, parent >= 0)
    inspectorState(ctx).collapsed[InspectorRows(ctx)[parent].index] = true
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, th.pointerAt({-10, -10}))
    testing.expect(t, inspectorState(ctx).row_count < before, "the children of a collapsed element are left out")
    testing.expect_value(t, ctx.problems, ui.Problems{})
}
