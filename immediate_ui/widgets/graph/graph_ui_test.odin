#+build !js

package ui_graph

import hm "core:container/handle_map"
import "core:testing"
import th "../../harness"
import ui "../.."

@(private = "file")
coveredGraphFrame :: proc(harness: ^th.Harness, graph: ^Graph, view: ^GraphView, input: ui.Input) {
    th.frame(harness, input)
    ctx: ^ui.Context = &harness.ctx
    if UiGraph(ctx, "g", graph, view, {ui.Fixed(400), ui.Fixed(300)}) {
        order: [4]NodeHandle
        count: int = GraphNodesByDepth(graph, order[:])
        for node in order[:count] {
            if UiGraphNode(ctx, graph, node) {
                port: ^Port = GraphPort(graph, GraphNode(graph, node).first_port)
                for port != nil {
                    UiGraphPin(ctx, graph, port.handle)
                    port = GraphPort(graph, port.next_in_node)
                }
            }
        }
    }
    ui.UiEnd(ctx)
}

@(test)
test_a_node_is_dragged_by_its_body_and_the_selected_ones_go_with_it :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    first, _ := GraphNodeAdd(graph, "first", {0, 0})
    GraphPortAdd(graph, first, "out", .OUTPUT, 1)
    second, _ := GraphNodeAdd(graph, "second", {250, 0})
    GraphPortAdd(graph, second, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    a, b: ^Node = GraphNode(graph, first), GraphNode(graph, second)
    a.selected, b.selected = true, true
    // a press in the room of the body of the first node, below its title and away from its pin
    grab: ui.Vec2 = a.position + {8, a.size.y - 6}
    start_a, start_b: ui.Vec2 = a.position, b.position
    coveredGraphFrame(harness, graph, &view, th.pointerAt(grab))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(grab, true, true))
    for i in 1 ..= 5 { coveredGraphFrame(harness, graph, &view, th.pointerAt(grab + {f32(i) * 6, f32(i) * 4}, true)) }
    coveredGraphFrame(harness, graph, &view, th.pointerAt(grab + {30, 20}, false, false, true))
    testing.expect(t, abs(a.position.x - (start_a.x + 30)) < 1 && abs(a.position.y - (start_a.y + 20)) < 1, "the body drags the node")
    testing.expect(t, abs(b.position.x - (start_b.x + 30)) < 1 && abs(b.position.y - (start_b.y + 20)) < 1, "the other selected node goes with it")
}

@(test)
test_a_pin_that_another_node_covers_neither_drags_nor_connects :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    front_node, _ := GraphNodeAdd(graph, "back", {0, 0})            // declared first: below
    back_out, _ := GraphPortAdd(graph, front_node, "out", .OUTPUT, 1)
    cover, _ := GraphNodeAdd(graph, "front", {100, 0})              // declared second: above, over the right part of the first one
    cover_in, _ := GraphPortAdd(graph, cover, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    pin: ^Port = GraphPort(graph, back_out)
    target: ^Port = GraphPort(graph, cover_in)
    testing.expect(t, pin.anchor_known && target.anchor_known)
    testing.expect(t, pin.anchor.x > 100, "the pin is under the second node")

    coveredGraphFrame(harness, graph, &view, th.pointerAt(pin.anchor))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(pin.anchor, true, true))
    for i in 1 ..= 10 {
        position: ui.Vec2 = pin.anchor + (target.anchor - pin.anchor) * (f32(i) / 10)
        coveredGraphFrame(harness, graph, &view, th.pointerAt(position, true))
        _, dragging := ui.UiDragging(&harness.ctx)
        testing.expect(t, !dragging, "no cable is dragged from a covered pin")
    }
    coveredGraphFrame(harness, graph, &view, th.pointerAt(target.anchor, false, false, true))
    testing.expect_value(t, GraphLinkCount(graph), 0)
    // the press on the covered pin landed on the node above it, whose body is held: it moved with the pointer, so put it back
    GraphNodeMove(graph, cover, {100, 0})
    GraphSelectClear(graph)
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }

    // and a cable from a pin that is free cannot end on a pin that is covered
    free_node, _ := GraphNodeAdd(graph, "free", {0, 150})
    free_out, _ := GraphPortAdd(graph, free_node, "in", .INPUT, 1)          // an input: it fits the covered output, so only the cover can stop it
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    source: ^Port = GraphPort(graph, free_out)
    coveredGraphFrame(harness, graph, &view, th.pointerAt(source.anchor))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(source.anchor, true, true))
    for i in 1 ..= 10 {
        position: ui.Vec2 = source.anchor + (pin.anchor - source.anchor) * (f32(i) / 10)
        coveredGraphFrame(harness, graph, &view, th.pointerAt(position, true))
    }
    coveredGraphFrame(harness, graph, &view, th.pointerAt(pin.anchor, false, false, true))
    testing.expect_value(t, GraphLinkCount(graph), 0)
}

@(test)
test_the_delete_key_removes_the_selected_nodes_and_their_cables :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    first, _ := GraphNodeAdd(graph, "a", {0, 0})
    out, _ := GraphPortAdd(graph, first, "out", .OUTPUT, 1)
    second, _ := GraphNodeAdd(graph, "b", {200, 0})
    input, _ := GraphPortAdd(graph, second, "in", .INPUT, 1)
    third, _ := GraphNodeAdd(graph, "c", {0, 150})
    GraphConnect(graph, out, input)
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    GraphNodeSelect(graph, second)
    GraphNodeSelect(graph, third)
    deleting: ui.Input = {mouse_position = {5, 290}, keys = {.DELETE}}
    coveredGraphFrame(harness, graph, &view, deleting)
    testing.expect(t, GraphNode(graph, second) == nil && GraphNode(graph, third) == nil, "the selected nodes are gone")
    testing.expect(t, GraphNode(graph, first) != nil, "the other stays")
    testing.expect_value(t, GraphLinkCount(graph), 0)
}

@(test)
test_a_zoomed_graph_zooms_around_the_pointer_and_still_connects_and_drags :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    left, _ := GraphNodeAdd(graph, "a", {0, 0})
    out, _ := GraphPortAdd(graph, left, "out", .OUTPUT, 1)
    right, _ := GraphNodeAdd(graph, "b", {300, 0})
    input, _ := GraphPortAdd(graph, right, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    size_before: ui.Vec2 = GraphNode(graph, left).size
    anchor_before: ui.Vec2 = GraphPort(graph, out).anchor

    // two notches of the wheel over the empty canvas: 1.1 twice
    wheel: ui.Input = th.pointerAt({250, 2})
    wheel.wheel = {0, 2}
    coveredGraphFrame(harness, graph, &view, th.pointerAt({250, 2}))
    coveredGraphFrame(harness, graph, &view, wheel)
    zoom: f32 = GraphViewZoom(&view)
    testing.expect(t, abs(zoom - 1.21) < 0.001)
    testing.expect(t, abs(250 / zoom + view.origin.x - 250) < 0.01 && abs(2 / zoom + view.origin.y - 2) < 0.01, "the canvas point under the pointer did not move")
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    // what the model knows is in canvas units, whatever the zoom
    testing.expect(t, abs(GraphNode(graph, left).size.x - size_before.x) < 0.5 && abs(GraphNode(graph, left).size.y - size_before.y) < 0.5, "a node is as big as it was in canvas units")
    testing.expect(t, abs(GraphPort(graph, out).anchor.x - anchor_before.x) < 0.5 && abs(GraphPort(graph, out).anchor.y - anchor_before.y) < 0.5)
    testing.expect(t, abs(view.viewport.x - 400 / zoom) < 0.01, "the view is as many canvas units as fit in the pixels")

    // a cable from the pin to the pin, at the places they are shown
    from: ui.Vec2 = GraphToScreen(&view, GraphPort(graph, out).anchor)
    to: ui.Vec2 = GraphToScreen(&view, GraphPort(graph, input).anchor)
    coveredGraphFrame(harness, graph, &view, th.pointerAt(from))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(from, true, true))
    for i in 1 ..= 10 { coveredGraphFrame(harness, graph, &view, th.pointerAt(from + (to - from) * (f32(i) / 10), true)) }
    coveredGraphFrame(harness, graph, &view, th.pointerAt(to, false, false, true))
    testing.expect_value(t, GraphLinkCount(graph), 1)

    // a title that is dragged 40 pixels on the screen moves the node 40 / zoom canvas units
    corner: ui.Vec2 = GraphToScreen(&view, GraphNode(graph, right).position)
    title: ui.Vec2 = corner + {40, 8}
    before: f32 = GraphNode(graph, right).position.x
    coveredGraphFrame(harness, graph, &view, th.pointerAt(title))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(title, true, true))
    for i in 1 ..= 8 { coveredGraphFrame(harness, graph, &view, th.pointerAt(title + {f32(i) * 5, 0}, true)) }
    coveredGraphFrame(harness, graph, &view, th.pointerAt(title + {40, 0}, false, false, true))
    testing.expect(t, abs(GraphNode(graph, right).position.x - (before + 40 / zoom)) < 0.5, "the node followed the pointer")
}

@(test)
test_the_graph_widget_copies_cuts_and_pastes_the_selected_nodes_with_the_keys :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    clipboard: ^GraphClipboard = new(GraphClipboard)
    defer { free(graph); free(clipboard) }
    GraphInit(graph)
    view: GraphView
    view.clipboard = clipboard
    one, _ := GraphNodeAdd(graph, "one", {20, 20})
    GraphPortAdd(graph, one, "out", .OUTPUT, 1)
    two, _ := GraphNodeAdd(graph, "two", {220, 20})
    GraphPortAdd(graph, two, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    GraphNodeSelect(graph, one)
    actions :: proc(harness: ^th.Harness, graph: ^Graph, view: ^GraphView, at: ui.Vec2, actions: ui.Actions) {
        input: ui.Input = th.pointerAt(at)
        input.actions = actions
        coveredGraphFrame(harness, graph, view, input)
    }
    actions(harness, graph, &view, {300, 250}, {.COPY})
    testing.expect_value(t, clipboard.node_count, 1)
    testing.expect_value(t, GraphNodeCount(graph), 2)
    actions(harness, graph, &view, {300, 250}, {.PASTE})
    testing.expect_value(t, GraphNodeCount(graph), 3)
    pasted: ^Node
    it := hm.iterator_make(&graph.nodes)
    for node, _ in hm.iterate(&it) {
        if node.selected { pasted = node }
    }
    testing.expect(t, pasted != nil && abs(pasted.position.x - 300) < 1 && abs(pasted.position.y - 250) < 1, "pasted at the pointer")
    actions(harness, graph, &view, {300, 250}, {.DUPLICATE})
    testing.expect_value(t, GraphNodeCount(graph), 4)
    actions(harness, graph, &view, {300, 250}, {.CUT})
    testing.expect_value(t, GraphNodeCount(graph), 3)                                // the duplicate was the selection
    // without a clipboard the keys do nothing
    view.clipboard = nil
    GraphNodeSelect(graph, two)
    actions(harness, graph, &view, {300, 250}, {.COPY, .DUPLICATE})
    testing.expect_value(t, GraphNodeCount(graph), 3)
}

@(test)
test_a_double_click_on_a_title_collapses_the_node_and_on_a_cable_puts_a_reroute_point_there :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    view.reroute_on_double_click = true
    one, _ := GraphNodeAdd(graph, "one", {20, 20})
    out, _ := GraphPortAdd(graph, one, "out", .OUTPUT, 1)
    two, _ := GraphNodeAdd(graph, "two", {260, 20})
    target, _ := GraphPortAdd(graph, two, "in", .INPUT, 1)
    link, _ := GraphConnect(graph, out, target)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    testing.expect(t, GraphPort(graph, out).anchor_known)
    open_anchor: ui.Vec2 = GraphPort(graph, out).anchor
    // the title of "one": at its position, 14 down; a double click is two presses
    title: ui.Vec2 = {60, 34}
    for _ in 0 ..< 2 {
        coveredGraphFrame(harness, graph, &view, th.pointerAt(title))
        coveredGraphFrame(harness, graph, &view, th.pointerAt(title, true, true))
        coveredGraphFrame(harness, graph, &view, th.pointerAt(title, false, false, true))
    }
    testing.expect(t, GraphNode(graph, one).collapsed, "a double click on the title collapsed the node")
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    collapsed_anchor: ui.Vec2 = GraphPort(graph, out).anchor
    node: ^Node = GraphNode(graph, one)
    testing.expect(t, abs(collapsed_anchor.x - (node.position.x + node.size.x)) < 1 && abs(collapsed_anchor.y - (node.position.y + harness.ctx.style.metrics.control_height * 0.5)) < 1, "the cable goes to the edge of the title")
    testing.expect(t, node.size.y < 40, "only the title is left")
    _ = open_anchor
    // a double click on the cable, half way between its ends
    middle: ui.Vec2 = (GraphPort(graph, out).anchor + GraphPort(graph, target).anchor) * 0.5
    for _ in 0 ..< 2 {
        coveredGraphFrame(harness, graph, &view, th.pointerAt(middle))
        coveredGraphFrame(harness, graph, &view, th.pointerAt(middle, true, true))
        coveredGraphFrame(harness, graph, &view, th.pointerAt(middle, false, false, true))
    }
    testing.expect(t, GraphLink(graph, link) == nil, "the cable was split")
    testing.expect_value(t, GraphNodeCount(graph), 3)
    testing.expect_value(t, GraphLinkCount(graph), 2)
    testing.expect_value(t, GraphSelectedCount(graph), 1)
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    testing.expect_value(t, harness.ctx.problems, ui.Problems{})
}

@(test)
test_the_graph_widget_commits_edits_as_steps_and_undoes_and_redoes_with_the_keys :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    clipboard: ^GraphClipboard = new(GraphClipboard)
    states: []GraphState = make([]GraphState, 4)
    history: GraphHistory
    defer { free(graph); free(clipboard); delete(states) }
    GraphInit(graph)
    view: GraphView
    view.clipboard = clipboard
    view.history = &history
    one, _ := GraphNodeAdd(graph, "one", {20, 20})
    GraphPortAdd(graph, one, "out", .OUTPUT, 1)
    GraphHistoryInit(&history, states, graph)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    key :: proc(harness: ^th.Harness, graph: ^Graph, view: ^GraphView, actions: ui.Actions) {
        input: ui.Input = th.pointerAt({300, 250})
        input.actions = actions
        coveredGraphFrame(harness, graph, view, input)
    }
    GraphNodeSelect(graph, one)
    key(harness, graph, &view, {.DUPLICATE})
    testing.expect_value(t, GraphNodeCount(graph), 2)
    testing.expect_value(t, history.count, 2)                                   // the duplicate became a step without anybody asking
    key(harness, graph, &view, {.UNDO})
    testing.expect_value(t, GraphNodeCount(graph), 1)
    key(harness, graph, &view, {.REDO})
    testing.expect_value(t, GraphNodeCount(graph), 2)
    key(harness, graph, &view, {.UNDO})
    key(harness, graph, &view, {.UNDO})
    testing.expect_value(t, GraphNodeCount(graph), 1)
    view.history = nil
    key(harness, graph, &view, {.REDO})
    testing.expect_value(t, GraphNodeCount(graph), 1)                           // without a history the keys do nothing
}

@(test)
test_a_press_on_a_node_selects_it_and_a_press_on_another_selects_only_that_one :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    first, _ := GraphNodeAdd(graph, "first", {0, 0})
    GraphPortAdd(graph, first, "out", .OUTPUT, 1)
    second, _ := GraphNodeAdd(graph, "second", {250, 0})
    GraphPortAdd(graph, second, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    a, b: ^Node = GraphNode(graph, first), GraphNode(graph, second)
    testing.expect(t, !a.selected && !b.selected)
    title: ui.Vec2 = a.position + {30, 10}
    coveredGraphFrame(harness, graph, &view, th.pointerAt(title))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(title, true, true))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(title, false, false, true))
    coveredGraphFrame(harness, graph, &view, th.pointerAt({-50, -50}))
    testing.expect(t, a.selected && !b.selected, "a press on the title selects the node")
    body: ui.Vec2 = b.position + {8, b.size.y - 6}
    coveredGraphFrame(harness, graph, &view, th.pointerAt(body))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(body, true, true))
    coveredGraphFrame(harness, graph, &view, th.pointerAt(body, false, false, true))
    coveredGraphFrame(harness, graph, &view, th.pointerAt({-50, -50}))
    testing.expect(t, !a.selected && b.selected, "a press on the body of another node selects only that one")
}

// The whole graph in one call declares what the parts do, in the same places
@(test)
test_the_canvas_in_one_call_is_the_one_made_of_its_parts :: proc(t: ^testing.T) {
    content :: proc(ctx: ^ui.Context, graph: ^Graph, node: NodeHandle, user: rawptr) {
        (cast(^int)user)^ += 1
        ui.UiLabel(ctx, "of the program")
    }
    parts, whole: ^th.Harness = new(th.Harness), new(th.Harness)
    graph: ^Graph = new(Graph)
    defer { free(parts); free(whole); free(graph) }
    th.harnessInit(parts)
    th.harnessInit(whole)
    GraphInit(graph)
    a, _ := GraphNodeAdd(graph, "A", {10, 10})
    b, _ := GraphNodeAdd(graph, "B", {220, 60})
    out, _ := GraphPortAdd(graph, a, "out", .OUTPUT, 1)
    into, _ := GraphPortAdd(graph, b, "in", .INPUT, 1)
    GraphConnect(graph, out, into)
    views: [2]GraphView
    frame_whole :: proc(harness: ^th.Harness, graph: ^Graph, view: ^GraphView, content: GraphNodeContentProc, user: rawptr) {
        th.frame(harness, {})
        UiGraphCanvas(&harness.ctx, "g", graph, view, {ui.Fixed(400), ui.Fixed(300)}, content, user)
        ui.UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 {
        coveredGraphFrame(parts, graph, &views[0], {})
        frame_whole(whole, graph, &views[1], nil, nil)
    }
    testing.expect_value(t, whole.ctx.problems, ui.Problems{})
    testing.expect_value(t, whole.ctx.element_count, parts.ctx.element_count)
    for i in 0 ..< min(whole.ctx.element_count, parts.ctx.element_count) {
        testing.expect_value(t, whole.ctx.elements[i].id, parts.ctx.elements[i].id)
        testing.expect_value(t, whole.ctx.elements[i].rect, parts.ctx.elements[i].rect)
    }
    // the program adds to every node, except to one that shows only its title
    calls: int
    frame_whole(whole, graph, &views[1], content, &calls)
    testing.expect_value(t, calls, 2)
    GraphNodeCollapse(graph, b)
    frame_whole(whole, graph, &views[1], content, &calls)
    testing.expect_value(t, calls, 3)
}
