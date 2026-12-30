#+build !js

package ui_graph

import hm "core:container/handle_map"
import "core:testing"
import ui "../.."

// The graphs are big (fixed storage): on the heap, one per test.
@(private = "file")
newGraph :: proc() -> ^Graph {
    graph: ^Graph = new(Graph)
    GraphInit(graph)
    return graph
}

// A node with `inputs` input ports and `outputs` output ports of data type 1.
@(private = "file")
makeNode :: proc(graph: ^Graph, name: string, inputs: int, outputs: int, position: ui.Vec2 = {}) -> (node: NodeHandle, in_ports: [4]PortHandle, out_ports: [4]PortHandle) {
    node, _ = GraphNodeAdd(graph, name, position)
    for i in 0 ..< inputs { in_ports[i], _ = GraphPortAdd(graph, node, "in", .INPUT, 1) }
    for i in 0 ..< outputs { out_ports[i], _ = GraphPortAdd(graph, node, "out", .OUTPUT, 1) }
    return
}

@(private = "file")
drain :: proc(graph: ^Graph) {
    for {
        _, has := GraphPollEvent(graph)
        if !has { break }
    }
}

@(test)
test_graph_connects_and_disconnects_and_tells_who_did_what :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    channel_a: int = 11
    channel_b: int = 22
    node_user: int = 33
    program: int = 44
    graph.user = &program
    source, _ := GraphNodeAdd(graph, "Oscillator", {10, 20}, &node_user)
    out, _ := GraphPortAdd(graph, source, "out", .OUTPUT, 1, user = &channel_a)
    sink, _ := GraphNodeAdd(graph, "Gain", {200, 20})
    input, _ := GraphPortAdd(graph, sink, "in", .INPUT, 1, user = &channel_b)

    added, _ := GraphPollEvent(graph)
    testing.expect_value(t, added.kind, GraphEventKind.NODE_ADDED)
    drain(graph)
    link, result := GraphConnect(graph, out, input)
    testing.expect_value(t, result, ConnectResult.OK)
    testing.expect(t, GraphLink(graph, link) != nil)
    event, has_event := GraphPollEvent(graph)
    testing.expect(t, has_event)
    testing.expect_value(t, event.kind, GraphEventKind.CONNECTED)
    testing.expect_value(t, event.link, link)
    testing.expect(t, event.from == out && event.to == input)
    testing.expect(t, event.from_user == &channel_a && event.to_user == &channel_b, "the pointers of the ports come with the event")
    testing.expect(t, event.from_node_user == &node_user && event.graph_user == &program, "and those of the node and of the graph")
    testing.expect(t, event.from_node == source && event.to_node == sink)

    testing.expect(t, GraphDisconnect(graph, link))
    testing.expect(t, GraphLink(graph, link) == nil, "the handle of a removed link is refused")
    testing.expect(t, !GraphDisconnect(graph, link), "twice is nothing")
    gone, _ := GraphPollEvent(graph)
    testing.expect_value(t, gone.kind, GraphEventKind.DISCONNECTED)
    testing.expect_value(t, gone.reason, DisconnectReason.REQUEST)
    testing.expect(t, gone.from_user == &channel_a && gone.to_user == &channel_b, "a disconnect has them too")
    testing.expect_value(t, GraphPort(graph, out).link_count, 0)
    testing.expect_value(t, GraphLinkCount(graph), 0)
    // a new link takes the place of the removed one: the old handle still means nothing
    again, _ := GraphConnect(graph, input, out)                                    // either order
    testing.expect(t, again != link && GraphLink(graph, link) == nil && GraphLink(graph, again) != nil)
}

@(private = "file")
callback_events: int
@(private = "file")
callback_last: GraphEventKind

@(test)
test_the_program_can_be_called_when_something_changes :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    callback_events = 0
    graph.on_event = proc(graph: ^Graph, event: ^GraphEvent) {
        callback_events += 1
        callback_last = event.kind
    }
    _, _, outs := makeNode(graph, "a", 0, 1)
    _, ins, _ := makeNode(graph, "b", 1, 0)
    before: int = callback_events
    link, _ := GraphConnect(graph, outs[0], ins[0])
    testing.expect_value(t, callback_events, before + 1)
    testing.expect_value(t, callback_last, GraphEventKind.CONNECTED)
    GraphDisconnect(graph, link)
    testing.expect_value(t, callback_last, GraphEventKind.DISCONNECTED)
}

@(test)
test_events_that_nobody_reads_do_not_pile_up :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    for i in 0 ..< GRAPH_EVENTS + 20 {
        // nodes that are removed again: every one is two events
        node, _ := GraphNodeAdd(graph, "n", {f32(i), 0})
        GraphNodeRemove(graph, node)
    }
    testing.expect(t, graph.event_count == GRAPH_EVENTS, "the queue has its size")
    testing.expect(t, graph.events_lost > 0, "and counts what it threw away")
}

@(test)
test_the_rules_say_what_may_be_connected :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    _, a_in, a_out := makeNode(graph, "a", 1, 2)
    _, b_in, b_out := makeNode(graph, "b", 1, 1)
    c, c_in, _ := makeNode(graph, "c", 1, 1)
    testing.expect_value(t, GraphCanConnect(graph, a_out[0], a_in[0]), ConnectResult.SAME_NODE)
    testing.expect_value(t, GraphCanConnect(graph, a_out[0], a_out[1]), ConnectResult.SAME_KIND)
    testing.expect_value(t, GraphCanConnect(graph, a_in[0], b_in[0]), ConnectResult.SAME_KIND)
    testing.expect_value(t, GraphCanConnect(graph, a_out[0], PortHandle{}), ConnectResult.INVALID)
    other_type, _ := GraphPortAdd(graph, c, "mismatch", .INPUT, 2)
    testing.expect_value(t, GraphCanConnect(graph, a_out[0], other_type), ConnectResult.TYPE)
    anything, _ := GraphPortAdd(graph, c, "any", .INPUT, 0)
    testing.expect_value(t, GraphCanConnect(graph, a_out[0], anything), ConnectResult.OK)         // type 0 takes everything

    // a single input: the second link replaces the first, with the reason
    first, _ := GraphConnect(graph, a_out[0], b_in[0])
    testing.expect_value(t, GraphCanConnect(graph, a_out[1], b_in[0]), ConnectResult.REPLACES)
    drain(graph)
    second, result := GraphConnect(graph, a_out[1], b_in[0])
    testing.expect_value(t, result, ConnectResult.REPLACES)
    testing.expect(t, GraphLink(graph, first) == nil && GraphLink(graph, second) != nil)
    replaced, _ := GraphPollEvent(graph)
    testing.expect_value(t, replaced.kind, GraphEventKind.DISCONNECTED)
    testing.expect_value(t, replaced.reason, DisconnectReason.REPLACED)
    connected, _ := GraphPollEvent(graph)
    testing.expect_value(t, connected.kind, GraphEventKind.CONNECTED)
    // refused instead, when the rules say so
    graph.rules.refuse_when_full = true
    testing.expect_value(t, GraphCanConnect(graph, a_out[0], b_in[0]), ConnectResult.FULL)
    _, refused := GraphConnect(graph, a_out[0], b_in[0])
    testing.expect_value(t, refused, ConnectResult.FULL)
    testing.expect_value(t, GraphLinkCount(graph), 1)
    // twice
    testing.expect_value(t, GraphCanConnect(graph, a_out[1], b_in[0]), ConnectResult.DUPLICATE)

    // an output splits to any number of inputs
    _, split_one := GraphConnect(graph, b_out[0], c_in[0])
    _, split_two := GraphConnect(graph, b_out[0], anything)
    _, split_bad := GraphConnect(graph, b_out[0], other_type)
    testing.expect(t, split_one == .OK && split_two == .OK && split_bad == .TYPE)
    testing.expect_value(t, GraphPort(graph, b_out[0]).link_count, 2)
    // an input with MERGE takes any number of outputs
    mixer, _ := GraphNodeAdd(graph, "mixer", {})
    merging, _ := GraphPortAdd(graph, mixer, "sum", .INPUT, 1, {.MERGE})
    _, r1 := GraphConnect(graph, a_out[0], merging)
    _, r2 := GraphConnect(graph, a_out[1], merging)
    _, r3 := GraphConnect(graph, b_out[0], merging)
    testing.expect(t, r1 == .OK && r2 == .OK && r3 == .OK, "a merging input takes them all")
    testing.expect_value(t, GraphPort(graph, merging).link_count, 3)
    // an output with SINGLE takes one
    single_node, _ := GraphNodeAdd(graph, "single", {})
    single_out, _ := GraphPortAdd(graph, single_node, "out", .OUTPUT, 1, {.SINGLE})
    _, s1 := GraphConnect(graph, single_out, merging)
    _, s2 := GraphConnect(graph, single_out, c_in[0])
    testing.expect_value(t, s1, ConnectResult.OK)
    testing.expect_value(t, s2, ConnectResult.FULL)
}

@(test)
test_loops_are_refused_unless_the_rules_allow_feedback :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    _, a_in, a_out := makeNode(graph, "a", 1, 1)
    _, b_in, b_out := makeNode(graph, "b", 1, 1)
    _, c_in, c_out := makeNode(graph, "c", 1, 1)
    _, _ = GraphConnect(graph, a_out[0], b_in[0])
    _, _ = GraphConnect(graph, b_out[0], c_in[0])
    testing.expect_value(t, GraphCanConnect(graph, c_out[0], a_in[0]), ConnectResult.CYCLE)
    testing.expect_value(t, GraphCanConnect(graph, b_out[0], a_in[0]), ConnectResult.CYCLE)
    graph.rules.allow_cycles = true
    testing.expect_value(t, GraphCanConnect(graph, c_out[0], a_in[0]), ConnectResult.OK)
    // the program's own rules can add to the default: here nothing may leave a node called "c"
    graph.rules.allow_cycles = false
    graph.rules.can_connect = proc(graph: ^Graph, from: ^Port, to: ^Port, user: rawptr) -> ConnectResult {
        if GraphNodeName(GraphNode(graph, from.node)) == "c" { return .TYPE }
        return DefaultCanConnect(graph, from, to)
    }
    testing.expect_value(t, GraphCanConnect(graph, c_out[0], a_in[0]), ConnectResult.TYPE)
    testing.expect_value(t, GraphCanConnect(graph, b_out[0], a_in[0]), ConnectResult.CYCLE)       // the default is still behind it
    // and the data types fit by the program's rule: here an output of type n fits an input of type n + 1
    graph.rules = {types_fit = proc(from_type: u32, to_type: u32, user: rawptr) -> bool { return from_type + 1 == to_type }}
    x, _ := GraphNodeAdd(graph, "x", {})
    y, _ := GraphNodeAdd(graph, "y", {})
    x_out, _ := GraphPortAdd(graph, x, "o", .OUTPUT, 1)
    y_one, _ := GraphPortAdd(graph, y, "i1", .INPUT, 1)
    y_two, _ := GraphPortAdd(graph, y, "i2", .INPUT, 2)
    testing.expect_value(t, GraphCanConnect(graph, x_out, y_one), ConnectResult.TYPE)
    testing.expect_value(t, GraphCanConnect(graph, x_out, y_two), ConnectResult.OK)
}

@(test)
test_nodes_are_ordered_so_that_every_node_follows_what_feeds_it :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    // a diamond: source -> left, right -> mixer -> out, and one node nobody is connected to
    source, _, source_out := makeNode(graph, "source", 0, 1)
    left, left_in, left_out := makeNode(graph, "left", 1, 1)
    right, right_in, right_out := makeNode(graph, "right", 1, 1)
    mixer, _, mixer_out := makeNode(graph, "mixer", 0, 1)
    merging, _ := GraphPortAdd(graph, mixer, "sum", .INPUT, 1, {.MERGE})
    out, out_in, _ := makeNode(graph, "out", 1, 0)
    lonely, _, _ := makeNode(graph, "lonely", 0, 0)
    _, _ = GraphConnect(graph, source_out[0], left_in[0])
    _, _ = GraphConnect(graph, source_out[0], right_in[0])
    _, _ = GraphConnect(graph, left_out[0], merging)
    _, _ = GraphConnect(graph, right_out[0], merging)
    _, _ = GraphConnect(graph, mixer_out[0], out_in[0])
    order: [16]NodeHandle
    count, result := GraphOrder(graph, order[:])
    testing.expect_value(t, result, OrderResult.OK)
    testing.expect_value(t, count, 6)
    position :: proc(order: []NodeHandle, node: NodeHandle) -> int {
        for n, i in order { if n == node { return i } }
        return -1
    }
    testing.expect(t, position(order[:count], source) < position(order[:count], left))
    testing.expect(t, position(order[:count], source) < position(order[:count], right))
    testing.expect(t, position(order[:count], left) < position(order[:count], mixer))
    testing.expect(t, position(order[:count], right) < position(order[:count], mixer))
    testing.expect(t, position(order[:count], mixer) < position(order[:count], out))
    testing.expect(t, position(order[:count], lonely) >= 0)
    // the same every time
    again: [16]NodeHandle
    _, _ = GraphOrder(graph, again[:])
    testing.expect(t, order == again)
    // too small
    _, small := GraphOrder(graph, order[:3])
    testing.expect_value(t, small, OrderResult.SMALL)
    // feedback (allowed by the rules) is a loop: the nodes that are not in it are ordered, the plan is refused
    graph.rules.allow_cycles = true
    _, _ = GraphConnect(graph, out_in[0], out_in[0])                              // not possible (two inputs), nothing changes
    _, back_in, back_out := makeNode(graph, "back", 1, 1)
    _, _ = GraphConnect(graph, mixer_out[0], back_in[0])
    _, loop := GraphConnect(graph, back_out[0], GraphPort(graph, left_in[0]).handle)
    testing.expect(t, ConnectOk(loop))
    ordered, cycle := GraphOrder(graph, order[:7])
    testing.expect_value(t, cycle, OrderResult.CYCLE)
    testing.expect(t, ordered < 7)
    steps: [16]GraphStep
    bindings: [64]GraphBinding
    _, plan_result := GraphCompile(graph, steps[:], bindings[:])
    testing.expect_value(t, plan_result, PlanResult.CYCLE)
}

@(test)
test_a_plan_gives_every_port_a_buffer_and_reuses_them :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    // a chain: oscillator -> gain -> filter -> out. Every port needs a buffer, but only two are ever alive at once.
    osc, _, osc_out := makeNode(graph, "osc", 0, 1)
    gain, gain_in, gain_out := makeNode(graph, "gain", 1, 1)
    filter, filter_in, filter_out := makeNode(graph, "filter", 1, 1)
    out, out_in, _ := makeNode(graph, "out", 1, 0)
    _, _ = GraphConnect(graph, osc_out[0], gain_in[0])
    _, _ = GraphConnect(graph, gain_out[0], filter_in[0])
    _, _ = GraphConnect(graph, filter_out[0], out_in[0])
    steps: [16]GraphStep
    bindings: [64]GraphBinding
    plan, result := GraphCompile(graph, steps[:], bindings[:])
    testing.expect_value(t, result, PlanResult.OK)
    testing.expect_value(t, plan.steps, 4)
    testing.expect_value(t, plan.buffers, 2)
    testing.expect(t, steps[0].node == osc && steps[1].node == gain && steps[2].node == filter && steps[3].node == out)
    // the first step writes, the second reads what it wrote and writes somewhere else (not in place)
    first: GraphStep = steps[0]
    testing.expect(t, first.inputs == 0 && first.outputs == 1)
    written: u32 = bindings[first.first].buffer
    second: GraphStep = steps[1]
    testing.expect(t, second.inputs == 1 && second.outputs == 1)
    testing.expect_value(t, bindings[second.first].buffer, written)
    testing.expect(t, bindings[second.first + 1].buffer != written, "not in place: the buffer that is read is still in use while the step writes")
    // the third step reuses the first buffer (nobody reads it any more)
    testing.expect_value(t, bindings[steps[2].first + 1].buffer, written)
    _, _, _ = gain, filter, out

    // a split and a merge: an output read by two (one buffer for both), an input that merges two (two bindings in a row on one port)
    other: ^Graph = newGraph()
    defer free(other)
    _, _, source_out := makeNode(other, "source", 0, 1)
    left, left_in, left_out := makeNode(other, "left", 1, 1)
    right, right_in, right_out := makeNode(other, "right", 1, 1)
    mixer, _ := GraphNodeAdd(other, "mixer", {})
    merging, _ := GraphPortAdd(other, mixer, "sum", .INPUT, 1, {.MERGE})
    mixed, _ := GraphPortAdd(other, mixer, "out", .OUTPUT, 1)
    _, _ = GraphConnect(other, source_out[0], left_in[0])
    _, _ = GraphConnect(other, source_out[0], right_in[0])
    _, _ = GraphConnect(other, left_out[0], merging)
    _, _ = GraphConnect(other, right_out[0], merging)
    plan2, result2 := GraphCompile(other, steps[:], bindings[:])
    testing.expect_value(t, result2, PlanResult.OK)
    testing.expect_value(t, plan2.steps, 4)
    // the source wrote one buffer that both branches read
    source_buffer: u32 = bindings[steps[0].first].buffer
    reads: int
    for step in steps[1:3] {
        testing.expect_value(t, bindings[step.first].buffer, source_buffer)
        reads += 1
    }
    testing.expect_value(t, reads, 2)
    // the mixer's merging input has two bindings on one port, from two different buffers
    mix_step: GraphStep = steps[3]
    testing.expect_value(t, mix_step.node, mixer)
    testing.expect_value(t, mix_step.inputs, 2)
    testing.expect(t, bindings[mix_step.first].port == merging && bindings[mix_step.first + 1].port == merging)
    testing.expect(t, bindings[mix_step.first].buffer != bindings[mix_step.first + 1].buffer)
    testing.expect_value(t, bindings[mix_step.first + 2].port, mixed)
    testing.expect(t, plan2.buffers <= 3, "three buffers are enough for a split and a merge")
    _, _ = left, right

    // refused in words when the plan does not fit
    _, small := GraphCompile(other, steps[:2], bindings[:])
    testing.expect_value(t, small, PlanResult.STEPS_FULL)
    _, tiny := GraphCompile(other, steps[:], bindings[:3])
    testing.expect_value(t, tiny, PlanResult.BINDINGS_FULL)
}

@(test)
test_removing_a_node_removes_its_links_and_tells_about_each :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    source, _, source_out := makeNode(graph, "source", 0, 1)
    middle, middle_in, middle_out := makeNode(graph, "middle", 1, 1)
    sink, sink_in, _ := makeNode(graph, "sink", 1, 0)
    first, _ := GraphConnect(graph, source_out[0], middle_in[0])
    second, _ := GraphConnect(graph, middle_out[0], sink_in[0])
    drain(graph)
    testing.expect(t, GraphNodeRemove(graph, middle))
    testing.expect(t, GraphNode(graph, middle) == nil && GraphPort(graph, middle_in[0]) == nil, "the ports go with the node")
    testing.expect(t, GraphLink(graph, first) == nil && GraphLink(graph, second) == nil)
    testing.expect_value(t, GraphPort(graph, source_out[0]).link_count, 0)
    testing.expect_value(t, GraphPort(graph, sink_in[0]).link_count, 0)
    disconnects, removed: int
    for {
        event, has := GraphPollEvent(graph)
        if !has { break }
        if event.kind == .DISCONNECTED {
            disconnects += 1
            testing.expect_value(t, event.reason, DisconnectReason.NODE_REMOVED)
        }
        if event.kind == .NODE_REMOVED { removed += 1 }
    }
    testing.expect_value(t, disconnects, 2)
    testing.expect_value(t, removed, 1)
    _, _ = source, sink
}

@(test)
test_the_links_of_a_port_are_a_list_in_the_order_they_were_made :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    _, _, out := makeNode(graph, "splitter", 0, 1)
    sinks: [3]PortHandle
    links: [3]LinkHandle
    for i in 0 ..< 3 {
        _, ins, _ := makeNode(graph, "sink", 1, 0)
        sinks[i] = ins[0]
        links[i], _ = GraphConnect(graph, out[0], ins[0])
    }
    walked: [3]LinkHandle
    count: int
    for link := GraphPortFirstLink(graph, out[0]); link != {}; link = GraphLinkNext(graph, link, out[0]) {
        walked[count] = link
        count += 1
    }
    testing.expect_value(t, count, 3)
    testing.expect(t, walked == links)
    // the middle one goes: the list closes up, both ways
    GraphDisconnect(graph, links[1])
    testing.expect_value(t, GraphLinkNext(graph, links[0], out[0]), links[2])
    testing.expect_value(t, GraphLink(graph, links[2]).prev_from, links[0])
    testing.expect_value(t, GraphLinkOther(graph, links[2], out[0]), sinks[2])
    testing.expect_value(t, GraphPort(graph, out[0]).link_count, 2)
    GraphDisconnect(graph, links[0])
    GraphDisconnect(graph, links[2])
    testing.expect(t, GraphPort(graph, out[0]).first_link == {} && GraphPort(graph, out[0]).last_link == {})
}

@(test)
test_a_zip_tie_gathers_links_into_lanes_and_lets_go_of_them :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    _, _, a := makeNode(graph, "a", 0, 3)
    _, b, _ := makeNode(graph, "b", 3, 0)
    links: [3]LinkHandle
    for i in 0 ..< 3 { links[i], _ = GraphConnect(graph, a[i], b[i]) }
    drain(graph)
    tie, ok := GraphTieAdd(graph, {100, 50}, 0, links[:])
    testing.expect(t, ok)
    event, _ := GraphPollEvent(graph)
    testing.expect_value(t, event.kind, GraphEventKind.TIE_ADDED)
    testing.expect_value(t, GraphTie(graph, tie).member_count, 3)
    testing.expect_value(t, GraphTieLane(graph, tie, links[0]), 0)
    testing.expect_value(t, GraphTieLane(graph, tie, links[2]), 2)
    for link in links { testing.expect_value(t, GraphLink(graph, link).tie_count, 1) }
    // a second tie across two of them keeps their order in the first, whatever the order they are given in
    second, _ := GraphTieAdd(graph, {200, 50}, 0, {links[2], links[0]})
    testing.expect_value(t, GraphTieLane(graph, second, links[0]), 0)
    testing.expect_value(t, GraphTieLane(graph, second, links[2]), 1)
    testing.expect_value(t, GraphLink(graph, links[0]).tie_count, 2)
    // one link goes: it leaves its ties, a tie that holds nothing goes with it
    GraphDisconnect(graph, links[1])
    testing.expect_value(t, GraphTie(graph, tie).member_count, 2)
    GraphDisconnect(graph, links[0])
    GraphDisconnect(graph, links[2])
    testing.expect(t, GraphTie(graph, tie) == nil && GraphTie(graph, second) == nil, "no links, no tie")
    testing.expect_value(t, GraphTieCount(graph), 0)
    removed: int
    for {
        e, has := GraphPollEvent(graph)
        if !has { break }
        if e.kind == .TIE_REMOVED { removed += 1 }
    }
    testing.expect_value(t, removed, 2)
}

@(test)
test_the_ties_of_a_link_are_ordered_along_it_and_a_link_is_in_a_few_ties_at_most :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    _, _, a := makeNode(graph, "a", 0, 1)
    _, b, _ := makeNode(graph, "b", 1, 0)
    GraphPort(graph, a[0]).anchor, GraphPort(graph, a[0]).anchor_known = {0, 0}, true
    GraphPort(graph, b[0]).anchor, GraphPort(graph, b[0]).anchor_known = {1000, 0}, true
    link, _ := GraphConnect(graph, a[0], b[0])
    far, _ := GraphTieAdd(graph, {800, 0}, 0, {link})
    near, _ := GraphTieAdd(graph, {200, 0}, 0, {link})
    middle, _ := GraphTieAdd(graph, {500, 0}, 0, {link})
    ties: [GRAPH_LINK_TIES]TieHandle = GraphLink(graph, link).ties
    testing.expect(t, ties[0] == near && ties[1] == middle && ties[2] == far, "from the output to the input, whatever the order they were added in")
    // move the near one beyond the middle one: the order follows after the ties are ordered again
    GraphTie(graph, near).position = {900, 0}
    GraphTieOrderLinks(graph, near)
    testing.expect_value(t, GraphLink(graph, link).ties[2], near)
    testing.expect_value(t, GraphLink(graph, link).ties[0], middle)
    // the fifth tie is refused: a link passes through GRAPH_LINK_TIES ties at most
    _, fourth := GraphTieAdd(graph, {950, 0}, 0, {link})
    testing.expect(t, fourth)
    _, fifth := GraphTieAdd(graph, {960, 0}, 0, {link})
    testing.expect(t, !fifth)
    testing.expect_value(t, GraphLink(graph, link).tie_count, GRAPH_LINK_TIES)
    // removing a tie straightens the link at that place only
    GraphTieRemove(graph, middle)
    testing.expect_value(t, GraphLink(graph, link).tie_count, GRAPH_LINK_TIES - 1)
    testing.expect(t, GraphTie(graph, middle) == nil)
}

@(test)
test_raising_a_node_puts_it_in_front_and_the_numbers_do_not_run_out :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    first, _ := GraphNodeAdd(graph, "first", {})
    second, _ := GraphNodeAdd(graph, "second", {})
    testing.expect(t, GraphNode(graph, second).z > GraphNode(graph, first).z)
    GraphNodeRaise(graph, first)
    testing.expect(t, GraphNode(graph, first).z > GraphNode(graph, second).z)
    // after very many raises the numbers are renumbered and the order is kept
    graph.z_counter = 32000
    GraphNode(graph, first).z = 32000
    GraphNode(graph, second).z = 31000
    GraphNodeRaise(graph, second)
    testing.expect(t, GraphNode(graph, second).z > GraphNode(graph, first).z)
    testing.expect(t, graph.z_counter < 100)
}

@(test)
test_a_cable_has_bounds_a_distance_and_crossings :: proc(t: ^testing.T) {
    input: CableRouteInput = {from = {0, 0}, to = {200, 100}}
    route: CableRoute
    CableRouteDefault(&input, &route)
    testing.expect_value(t, route.count, 1)
    bounds: ui.Rect = CableBoundsDefault(&route, 4)
    // the rectangle holds the whole cable, so a point outside of it is never on the cable (the broad phase may skip it)
    for i in 0 ..= 20 {
        point: ui.Vec2 = CableSegmentPoint(&route.segments[0], f32(i) / 20)
        testing.expect(t, ui.RectContains(bounds, point))
        testing.expect(t, CableDistanceDefault(&route, point) < 0.5, "a point of the cable is on it")
    }
    testing.expect(t, CableDistanceDefault(&route, {100, 400}) > 100)
    // a cable through a zip tie is a segment more, and passes the tie going the way of the tie
    input.waypoints[0] = {{100, 80}, {1, 0}}
    input.waypoint_count = 1
    CableRouteDefault(&input, &route)
    testing.expect_value(t, route.count, 2)
    testing.expect(t, CableDistanceDefault(&route, {100, 80}) < 0.5, "it passes through the tie")
    // a cut across it
    t_cut, point, direction, crossed := CableCrossing(&route, {100, 0}, {100, 200})
    testing.expect(t, crossed)
    testing.expect(t, abs(point.x - 100) < 0.01 && t_cut > 0 && t_cut < 1)
    testing.expect(t, direction.x > 0.9, "the cable goes right where it passes the tie")
    _, _, _, missed := CableCrossing(&route, {-50, -50}, {-50, 500})
    testing.expect(t, !missed)
    // a flat copy for a style that draws lines
    points: [CABLE_MAX_SEGMENTS * CABLE_PIECES + 1]ui.Vec2
    flat: []ui.Vec2 = CableFlatten(&route, points[:])
    testing.expect_value(t, len(flat), 2 * CABLE_PIECES + 1)
    testing.expect(t, flat[0] == ui.Vec2{0, 0} && flat[len(flat) - 1] == ui.Vec2{200, 100})
}

@(test)
test_a_zip_tie_is_a_strap_across_the_cables :: proc(t: ^testing.T) {
    tie: Tie = {position = {100, 100}, angle = 0, scale = 1, member_count = 3}
    // angle 0: the cables go along x, the lanes are side by side along y
    testing.expect_value(t, TieLanePoint(&tie, 0, 10), ui.Vec2{100, 90})
    testing.expect_value(t, TieLanePoint(&tie, 2, 10), ui.Vec2{100, 110})
    testing.expect(t, TieContains(&tie, 10, 8, {100, 100}, 0))
    testing.expect(t, !TieContains(&tie, 10, 8, {140, 100}, 0))
    testing.expect(t, TieCrossedBy(&tie, 10, 8, {60, 100}, {140, 100}), "a stroke across it")
    testing.expect(t, !TieCrossedBy(&tie, 10, 8, {60, 160}, {140, 160}), "a stroke beside it")
}

@(test)
test_moving_a_node_moves_its_pins_and_selection_is_kept_in_the_nodes :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    node, _, out := makeNode(graph, "a", 0, 1, {100, 100})
    port: ^Port = GraphPort(graph, out[0])
    port.anchor, port.offset, port.anchor_known = {270, 130}, {170, 30}, true
    GraphNodeMove(graph, node, {10, 20})
    testing.expect_value(t, GraphNode(graph, node).position, ui.Vec2{10, 20})
    testing.expect_value(t, port.anchor, ui.Vec2{180, 50})                 // it followed, without a frame of layout
    other, _, _ := makeNode(graph, "b", 0, 0)
    GraphNodeSelect(graph, node)
    GraphNodeSelect(graph, other)
    testing.expect_value(t, GraphSelectedCount(graph), 2)
    GraphSelectClear(graph)
    testing.expect_value(t, GraphSelectedCount(graph), 0)
}

@(test)
test_nodes_outside_of_the_view_are_left_out_of_the_order_to_declare :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    near, _, _ := makeNode(graph, "near", 0, 0, {10, 10})
    far, _, _ := makeNode(graph, "far", 0, 0, {5000, 10})
    fresh, _, _ := makeNode(graph, "fresh", 0, 0, {9000, 10})            // never laid out: the size is not known, so it is declared
    GraphNode(graph, near).size = {100, 50}
    GraphNode(graph, far).size = {100, 50}
    view: GraphView = {viewport = {800, 600}}
    order: [8]NodeHandle
    count: int = GraphNodesByDepth(graph, order[:], &view)
    testing.expect_value(t, count, 2)
    testing.expect(t, order[0] == near && order[1] == fresh)
    // the whole graph without a view
    testing.expect_value(t, GraphNodesByDepth(graph, order[:]), 3)
    // a view that moved there
    view.origin = {4950, 0}
    count = GraphNodesByDepth(graph, order[:], &view)
    testing.expect_value(t, count, 2)
    testing.expect(t, order[0] == far && order[1] == fresh)
    // the node that is held stays declared wherever it is
    view.moving = near
    testing.expect_value(t, GraphNodesByDepth(graph, order[:], &view), 3)
}

@(test)
test_a_copy_of_nodes_keeps_their_ports_and_the_links_between_them :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    clipboard: ^GraphClipboard = new(GraphClipboard)
    defer { free(graph); free(clipboard) }
    a, _, a_out := makeNode(graph, "A", 0, 1, {100, 50})
    b, b_in, b_out := makeNode(graph, "B", 1, 1, {300, 80})
    c, c_in, _ := makeNode(graph, "C", 1, 0, {500, 50})
    ab, _ := GraphConnect(graph, a_out[0], b_in[0])
    GraphConnect(graph, b_out[0], c_in[0])                                           // leaves the copied part
    GraphLink(graph, ab).color = {1, 2, 3, 255}
    tie, _ := GraphTieAdd(graph, {200, 60}, 0, {ab})
    GraphNode(graph, a).size, GraphNode(graph, b).size = {80, 40}, {80, 40}
    GraphNodeSelect(graph, a)
    GraphNodeSelect(graph, b)
    testing.expect_value(t, GraphCopy(graph, clipboard), 2)
    testing.expect_value(t, clipboard.port_count, 3)
    testing.expect_value(t, clipboard.link_count, 1)                                 // only A to B
    testing.expect_value(t, clipboard.tie_count, 1)
    testing.expect(t, clipboard.size.x == 280 && clipboard.size.y == 70, "the box around the copied nodes")
    drain(graph)
    testing.expect_value(t, GraphPaste(graph, clipboard, {1000, 400}), 2)
    testing.expect_value(t, GraphNodeCount(graph), 5)
    testing.expect_value(t, GraphLinkCount(graph), 3)                                // the two before and the copy of A to B
    testing.expect_value(t, GraphTieCount(graph), 2)
    testing.expect_value(t, GraphSelectedCount(graph), 2)                            // the copies
    testing.expect(t, !GraphNode(graph, a).selected && !GraphNode(graph, b).selected)
    added: [2]GraphEvent
    count: int
    for {
        event, has := GraphPollEvent(graph)
        if !has { break }
        if event.kind == .NODE_ADDED && count < 2 {
            added[count] = event
            count += 1
        }
    }
    testing.expect(t, count == 2 && added[0].copied_from == a && added[1].copied_from == b, "the events say what they are copies of")
    testing.expect(t, added[0].position == ui.Vec2{1000, 400} && added[1].position == ui.Vec2{1200, 430}, "the top left of the copy at the position, the others around it as they were")
    // the new nodes are wired among themselves, the old ones are not touched
    copy_a, copy_b: NodeHandle = added[0].node, added[1].node
    out: ^Port = GraphPort(graph, GraphNode(graph, copy_a).first_port)
    testing.expect_value(t, out.link_count, 1)
    link: ^Link = GraphLink(graph, out.first_link)
    testing.expect(t, GraphPort(graph, link.to).node == copy_b)
    testing.expect_value(t, link.color, ui.Color{1, 2, 3, 255})
    testing.expect_value(t, GraphPort(graph, GraphNode(graph, b).first_port).link_count, 1)
    testing.expect_value(t, GraphTie(graph, tie).member_count, 1)
    // the copy outlives the nodes: cut them and paste again
    GraphNodeRemove(graph, a)
    GraphNodeRemove(graph, b)
    testing.expect_value(t, GraphPaste(graph, clipboard, {0, 0}), 2)
    testing.expect_value(t, GraphNodeCount(graph), 5)
    // nothing selected: nothing copied
    GraphSelectClear(graph)
    testing.expect_value(t, GraphCopy(graph, clipboard), 0)
    testing.expect_value(t, GraphPaste(graph, clipboard, {0, 0}), 0)
    _ = c
}

@(test)
test_a_duplicate_is_a_copy_next_to_the_originals_and_the_rules_decide_for_the_links :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    clipboard: ^GraphClipboard = new(GraphClipboard)
    defer { free(graph); free(clipboard) }
    a, _, a_out := makeNode(graph, "A", 0, 1, {10, 10})
    b, b_in, _ := makeNode(graph, "B", 1, 0, {200, 10})
    GraphConnect(graph, a_out[0], b_in[0])
    GraphNodeSelect(graph, a)
    GraphNodeSelect(graph, b)
    testing.expect_value(t, GraphDuplicate(graph, clipboard, {0, 100}), 2)
    testing.expect_value(t, GraphNodeCount(graph), 4)
    testing.expect_value(t, GraphLinkCount(graph), 2)
    it := hm.iterator_make(&graph.nodes)
    found: bool
    for node, _ in hm.iterate(&it) {
        if node.selected && GraphNodeName(node) == "A" { found = node.position == ui.Vec2{10, 110} }
    }
    testing.expect(t, found, "the copy of A is 100 below A")
    // a rule that refuses every link: the nodes come, the links do not
    graph.rules.can_connect = proc(graph: ^Graph, output: ^Port, input: ^Port, user: rawptr) -> ConnectResult { return .TYPE }
    GraphSelectClear(graph)
    GraphNodeSelect(graph, a)
    GraphNodeSelect(graph, b)
    testing.expect_value(t, GraphDuplicate(graph, clipboard), 2)
    testing.expect_value(t, GraphNodeCount(graph), 6)
    testing.expect_value(t, GraphLinkCount(graph), 2)
}

@(test)
test_a_node_collapses_a_cable_has_a_label_and_a_reroute_point_splits_a_cable :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    a, _, a_out := makeNode(graph, "A", 0, 1, {0, 0})
    b, b_in, _ := makeNode(graph, "B", 1, 0, {300, 0})
    link, _ := GraphConnect(graph, a_out[0], b_in[0])
    drain(graph)
    // collapse: one event, the same state is nothing
    testing.expect(t, GraphNodeCollapse(graph, a))
    event, _ := GraphPollEvent(graph)
    testing.expect(t, event.kind == .NODE_COLLAPSED && event.node == a && event.collapsed)
    testing.expect(t, GraphNodeCollapse(graph, a) && graph.event_count == 0)
    testing.expect(t, GraphNodeCollapse(graph, a, false) && !GraphNode(graph, a).collapsed)
    testing.expect(t, !GraphNodeCollapse(graph, NodeHandle{}))
    drain(graph)
    // the label
    testing.expect(t, GraphLinkLabel(graph, link, "left channel"))
    testing.expect(t, GraphLinkLabelText(GraphLink(graph, link)) == "left channel")
    event, _ = GraphPollEvent(graph)
    testing.expect(t, event.kind == .LINK_LABELED && event.link == link)
    testing.expect(t, GraphLinkLabel(graph, link, "left channel") && graph.event_count == 0)
    GraphLink(graph, link).color = {9, 8, 7, 255}
    // the reroute point: A to B becomes A to R to B, the color and the label are on both halves
    drain(graph)
    node, ok := GraphRerouteAdd(graph, link, {150, 40})
    testing.expect(t, ok)
    testing.expect(t, GraphLink(graph, link) == nil, "the old cable is gone")
    testing.expect_value(t, GraphNodeCount(graph), 3)
    testing.expect_value(t, GraphLinkCount(graph), 2)
    reroute: ^Node = GraphNode(graph, node)
    testing.expect(t, reroute.reroute && reroute.port_count == 2)
    input: ^Port = GraphPort(graph, reroute.first_port)
    output: ^Port = GraphPort(graph, reroute.last_port)
    testing.expect(t, input.kind == .INPUT && output.kind == .OUTPUT && input.link_count == 1 && output.link_count == 1)
    first: ^Link = GraphLink(graph, input.first_link)
    second: ^Link = GraphLink(graph, output.first_link)
    testing.expect(t, first.from == a_out[0] && second.to == b_in[0])
    testing.expect(t, first.color == ui.Color{9, 8, 7, 255} && second.color == ui.Color{9, 8, 7, 255})
    testing.expect(t, GraphLinkLabelText(first) == "left channel" && GraphLinkLabelText(second) == "left channel")
    _, order_result := GraphOrder(graph, make([]NodeHandle, 8, context.temp_allocator))
    testing.expect_value(t, order_result, OrderResult.OK)
    // a rule that refuses the halves: the graph is as it was
    graph.rules.can_connect = proc(graph: ^Graph, output: ^Port, input: ^Port, user: rawptr) -> ConnectResult {
        return .TYPE if GraphNode(graph, output.node).reroute || GraphNode(graph, input.node).reroute else DefaultCanConnect(graph, output, input)
    }
    again, again_ok := GraphRerouteAdd(graph, input.first_link, {100, 100})
    testing.expect(t, !again_ok && again == NodeHandle{})
    testing.expect_value(t, GraphNodeCount(graph), 3)
    testing.expect_value(t, GraphLinkCount(graph), 2)
    _ = b
}

@(test)
test_a_graph_history_goes_back_and_forth_and_keeps_the_handles :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    states: []GraphState = make([]GraphState, 4)
    defer delete(states)
    history: GraphHistory
    a, _, a_out := makeNode(graph, "a", 0, 1)
    GraphHistoryInit(&history, states, graph)
    testing.expect(t, !GraphHistoryCommit(&history, graph), "nothing changed: no step")
    b, b_in, _ := makeNode(graph, "b", 1, 0)
    link, _ := GraphConnect(graph, a_out[0], b_in[0])
    testing.expect(t, GraphHistoryCommit(&history, graph))
    GraphNodeRemove(graph, b)
    testing.expect(t, GraphHistoryCommit(&history, graph))
    testing.expect_value(t, GraphNodeCount(graph), 1)

    testing.expect(t, GraphHistoryUndo(&history, graph))
    testing.expect_value(t, GraphNodeCount(graph), 2)
    testing.expect(t, GraphLink(graph, link) != nil, "the old handle of the link is valid again")
    testing.expect(t, GraphNode(graph, b) != nil && GraphNode(graph, a) != nil)
    testing.expect(t, GraphHistoryUndo(&history, graph))
    testing.expect_value(t, GraphNodeCount(graph), 1)
    testing.expect(t, !GraphHistoryUndo(&history, graph), "the oldest step")
    testing.expect(t, GraphHistoryRedo(&history, graph) && GraphHistoryRedo(&history, graph))
    testing.expect_value(t, GraphNodeCount(graph), 1)
    testing.expect(t, !GraphHistoryRedo(&history, graph))

    GraphHistoryUndo(&history, graph)
    GraphNodeAdd(graph, "c", {})
    testing.expect(t, GraphHistoryCommit(&history, graph))
    testing.expect(t, !GraphHistoryCanRedo(&history), "a new edit drops what a redo would bring")
    restored: bool
    for {
        event, has := GraphPollEvent(graph)
        if !has { break }
        if event.kind == .RESTORED { restored = true }
    }
    testing.expect(t, restored, "an undo tells RESTORED")
}

@(test)
test_the_oldest_step_of_a_full_graph_history_is_dropped :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    states: []GraphState = make([]GraphState, 3)
    defer delete(states)
    history: GraphHistory
    GraphHistoryInit(&history, states, graph)
    for _ in 0 ..< 5 {
        GraphNodeAdd(graph, "n", {})
        GraphHistoryCommit(&history, graph)
    }
    testing.expect_value(t, history.count, 3)
    GraphHistoryUndo(&history, graph)
    GraphHistoryUndo(&history, graph)
    testing.expect(t, !GraphHistoryUndo(&history, graph))
    testing.expect_value(t, GraphNodeCount(graph), 3)
}

@(test)
test_auto_layout_puts_nodes_in_columns_by_depth_without_overlap :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    a, _, a_out := makeNode(graph, "a", 0, 1)
    b, _, b_out := makeNode(graph, "b", 0, 1)
    c, c_in, c_out := makeNode(graph, "c", 2, 1)
    d, d_in, _ := makeNode(graph, "d", 1, 0)
    GraphConnect(graph, a_out[0], c_in[0])
    GraphConnect(graph, b_out[0], c_in[1])
    GraphConnect(graph, c_out[0], d_in[0])
    for handle in ([?]NodeHandle{a, b, c, d}) { GraphNode(graph, handle).size = {100, 50} }
    drain(graph)
    testing.expect(t, GraphAutoLayout(graph, {10, 20}, {40, 10}))
    na, nb, nc, nd := GraphNode(graph, a), GraphNode(graph, b), GraphNode(graph, c), GraphNode(graph, d)
    testing.expect_value(t, na.position.x, 10)
    testing.expect_value(t, nb.position.x, 10)
    testing.expect_value(t, nc.position.x, 150)
    testing.expect_value(t, nd.position.x, 290)
    testing.expect(t, abs(na.position.y - nb.position.y) >= 60, "two nodes of a column do not overlap")
    testing.expect(t, na.position.y < nb.position.y, "the order they were added in is kept when nothing says otherwise")
    mid: f32 = (na.position.y + nb.position.y + 50) * 0.5
    testing.expect(t, abs(nc.position.y + 25 - mid) < 0.01, "a column that is shorter is centered on the tallest")
    moved: int
    for {
        event, has := GraphPollEvent(graph)
        if !has { break }
        if event.kind == .NODE_MOVED { moved += 1 }
    }
    testing.expect(t, moved >= 3, "moved nodes tell it")
}

@(test)
test_auto_layout_orders_a_column_by_where_its_inputs_are :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    top, _, top_out := makeNode(graph, "top", 0, 1)
    bottom, _, bottom_out := makeNode(graph, "bottom", 0, 1)
    // added in the other order than their sources: the one fed by `bottom` comes first in the list
    from_bottom, fb_in, _ := makeNode(graph, "fb", 1, 0)
    from_top, ft_in, _ := makeNode(graph, "ft", 1, 0)
    GraphConnect(graph, bottom_out[0], fb_in[0])
    GraphConnect(graph, top_out[0], ft_in[0])
    testing.expect(t, GraphAutoLayout(graph))
    testing.expect(t, GraphNode(graph, from_top).position.y < GraphNode(graph, from_bottom).position.y, "no crossing: the node fed by the upper one is the upper one")
    testing.expect(t, GraphNode(graph, top).position.y < GraphNode(graph, bottom).position.y)
}

@(test)
test_auto_layout_leaves_a_graph_with_a_loop_alone :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    graph.rules.allow_cycles = true
    a, a_in, a_out := makeNode(graph, "a", 1, 1, {5, 6})
    b, b_in, b_out := makeNode(graph, "b", 1, 1, {7, 8})
    GraphConnect(graph, a_out[0], b_in[0])
    GraphConnect(graph, b_out[0], a_in[0])
    before: ui.Vec2 = GraphNode(graph, a).position
    if GraphLinkCount(graph) == 2 {
        testing.expect(t, !GraphAutoLayout(graph))
        testing.expect_value(t, GraphNode(graph, a).position, before)
    }
    _ = b
}

@(test)
test_a_path_of_links_is_found_and_the_content_bounds_fit_and_minimap_follow_the_nodes :: proc(t: ^testing.T) {
    graph: ^Graph = newGraph()
    defer free(graph)
    a, _, a_out := makeNode(graph, "a", 0, 1, {0, 0})
    b, b_in, b_out := makeNode(graph, "b", 1, 1, {300, 100})
    c, c_in, _ := makeNode(graph, "c", 1, 0, {600, 300})
    lonely, _, _ := makeNode(graph, "lonely", 0, 0, {-200, 500})
    GraphConnect(graph, a_out[0], b_in[0])
    GraphConnect(graph, b_out[0], c_in[0])
    testing.expect(t, GraphReaches(graph, a, c), "through b")
    testing.expect(t, !GraphReaches(graph, c, a), "links have a direction")
    testing.expect(t, !GraphReaches(graph, a, lonely))
    for handle in ([?]NodeHandle{a, b, c, lonely}) { GraphNode(graph, handle).size = {100, 50} }
    bounds, any := GraphContentBounds(graph)
    testing.expect(t, any)
    testing.expect_value(t, bounds, ui.Rect{-200, 0, 900, 550})
    empty: ^Graph = newGraph()
    defer free(empty)
    _, any = GraphContentBounds(empty)
    testing.expect(t, !any)
    view: GraphView = {viewport = {400, 300}}
    GraphViewFit(graph, &view)
    testing.expect_value(t, view.origin, ui.Vec2{250 - 200, 275 - 150})              // the middle of the content at the middle of the view
    // the node that is left of the shown part is not visible, one in it is
    view.origin = {0, 0}
    testing.expect(t, GraphNodeVisible(&view, GraphNode(graph, a)))
    testing.expect(t, !GraphNodeVisible(&view, GraphNode(graph, lonely)))
    testing.expect(t, GraphNodeVisible(&view, GraphNode(graph, lonely), 1000), "a margin brings it in")
    GraphNode(graph, lonely).size = {}
    testing.expect(t, GraphNodeVisible(&view, GraphNode(graph, lonely)), "a node that was never drawn counts as visible")
    // the minimap: the content fits the room and is centered
    scale, offset := GraphMinimapTransform({0, 0, 400, 100}, {10, 20, 200, 100})
    testing.expect(t, scale > 0 && scale * 400 <= 200)
    testing.expect(t, abs(offset.x + 400 * scale * 0.5 - 110) < 0.01 && abs(offset.y + 100 * scale * 0.5 - 70) < 0.01)
}
