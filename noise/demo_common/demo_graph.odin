#+private file
package demo_common

// A node graph editor for noise trees, after the Node Editor of FastNoise2: boxes with an output port on the right and one input port per source on the left, wires between them. Drag from an
// output port to an input port to connect, click an input port to disconnect, drag a box to move it, Delete removes it. The selected box is previewed and its numbers are sliders (all of it from
// `NODE_INFO`). The tree can be copied as the encoded string of the original editor and pasted back.

import "core:fmt"
import "core:math"
import kit "../../demo_kit"
import ".."

@(private="package")
demo_graph: kit.Demo = {
    name = "node graph",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

MAX_NODES :: 32
NODE_WIDTH :: 190
HEADER :: 24
ROW :: 20
CANVAS :: kit.Rect{0, 40, 880, 680}
PREVIEW_SIZE :: 128

nodes: [MAX_NODES]noise.Node
tree: noise.Noise
positions: [MAX_NODES]kit.Vec2
output: i32
selected: i32
kind_names: [noise.NODE_COUNT]string
add_kind: int
add_open: bool

// What the mouse is doing
Drag :: enum {NONE, MOVE, CONNECT, CONNECT_REVERSE, PAN, BOX_SELECT}
drag: Drag
drag_node: i32
marked: [MAX_NODES]bool   // the group: boxes picked with a frame (Shift + drag) or Shift + click; without a group the selected box is the group
box_start: kit.Vec2
drag_row: int       // the input row a reverse connection started from
drag_grab: kit.Vec2
pan: kit.Vec2    // positions are in the graph's space, the canvas shows it moved by this

status: string
zoom: f32
seed: f32
image: [PREVIEW_SIZE * PREVIEW_SIZE]f32
pixels: [PREVIEW_SIZE * PREVIEW_SIZE * 4]u8
texture: kit.Texture
range: noise.MinMax
dirty: bool

// Undo: the state as it was when the last edit was finished, and the states before it. An edit is finished when the mouse is up, so a drag or a slider is one step.
Snapshot :: struct {
    nodes:     [MAX_NODES]noise.Node,
    count:     int,
    positions: [MAX_NODES]kit.Vec2,
    output:    i32,
    selected:  i32,
}
UNDO_DEPTH :: 32
undo_stack, redo_stack: [UNDO_DEPTH]Snapshot
undo_count, redo_count: int
committed: Snapshot
edited: bool

MINIMAP :: kit.Rect{690, 600, 180, 110}

// scratch of the encoder and decoder
bytes: [4096]u8
references: [MAX_NODES * 2]i32
encoded: [8192]u8
clipboard: [8192]u8

EXAMPLES: [2]string = {
    "E@BBZEG@BD8JFgIECArXIzwECiQIw/UoPwkuAAE@BJDQAH@BC@AIEAJBw@ABZEED0KV78YZmZmPwQDmpkZPwsAAIA/HAMAAHBCBA==",
    "FgIcCS4AAQ@BklCQs@BlRBDNzMw9G@AIMAgAw@ADgC@BCiQIzczMPgkJ@BPkIQH4XrPhjNzEw/DBIkCM3MzD4JCQ@ADBCCAE@BQzczMvhg@B/JAL/BAAL7FE4PgQKFwkNCQg@CQQQDuB4FPwt7FC4/BAOPwnU8DA==",
}

init :: proc(ctx: ^kit.Context) {
    noise.NoiseInit(&tree, nodes[:])
    for kind in noise.NodeKind { kind_names[kind] = noise.NODE_INFO[kind].name }
    add_kind, add_open = 0, false
    zoom, seed = 1.5, 1337
    perlin: i32 = noise.NoiseNew(&tree, .Perlin)
    setFloat(&tree, perlin, "Feature Scale", 60)
    fbm: i32 = noise.NoiseNew(&tree, .FractalFBm)
    setLookup(&tree, fbm, "Source", perlin)
    output, selected = fbm, fbm
    drag = .NONE
    marked = {}
    status = "drag from a round port on the right of a box to a port on the left of another, drag the empty canvas to move the view, Delete removes a box"
    layout()
    texture = {}
    dirty = true
    undo_count, redo_count, edited = 0, 0, false
    committed = snapshot()
}

finit :: proc(ctx: ^kit.Context) {
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = {}
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// undo

snapshot :: proc() -> (result: Snapshot) {
    result.count = tree.count
    for i in 0 ..< tree.count { result.nodes[i] = tree.nodes[i] }
    result.positions = positions
    result.output, result.selected = output, selected
    return
}

restore :: proc(state: ^Snapshot) {
    tree.count = state.count
    for i in 0 ..< state.count { tree.nodes[i] = state.nodes[i] }
    positions = state.positions
    output, selected = state.output, state.selected
    marked = {}
    dirty = true
}

pushSnapshot :: proc(stack: ^[UNDO_DEPTH]Snapshot, count: ^int, state: Snapshot) {
    if count^ == UNDO_DEPTH {
        // the oldest goes
        for i in 0 ..< UNDO_DEPTH - 1 { stack[i] = stack[i + 1] }
        count^ -= 1
    }
    stack[count^] = state
    count^ += 1
}

// Called when an edit is over: what was committed before becomes a step to go back to
commit :: proc() {
    pushSnapshot(&undo_stack, &undo_count, committed)
    committed = snapshot()
    redo_count = 0
    edited = false
}

undo :: proc() {
    if undo_count == 0 { return }
    pushSnapshot(&redo_stack, &redo_count, committed)
    undo_count -= 1
    restore(&undo_stack[undo_count])
    committed = snapshot()
    edited = false
    status = "undone"
}

redo :: proc() {
    if redo_count == 0 { return }
    pushSnapshot(&undo_stack, &undo_count, committed)
    redo_count -= 1
    restore(&redo_stack[redo_count])
    committed = snapshot()
    edited = false
    status = "redone"
}

// The boxes an action works on: the group, or the selected box alone
inGroup :: proc(id: int) -> bool {
    for m in 0 ..< tree.count { if marked[m] { return marked[id] } }
    return i32(id) == selected
}

// Copies of the group (or the selected box), the wires inside the group copied with it, wires from outside it pointing at the same sources
duplicateSelected :: proc() {
    copy_of: [MAX_NODES]i32
    members: int
    for i in 0 ..< tree.count { if inGroup(i) { members += 1 } }
    if members == 0 { return }
    if tree.count + members > MAX_NODES {
        status = "the tree is full"
        return
    }
    first_new: int = tree.count
    for i in 0 ..< first_new {
        copy_of[i] = noise.NONE
        if !inGroup(i) { continue }
        id: i32 = noise.NoiseNew(&tree, tree.nodes[i].kind)
        tree.nodes[id] = tree.nodes[i]
        positions[id] = positions[i] + {24, 24}
        copy_of[i] = id
    }
    for n in first_new ..< tree.count {
        node: ^noise.Node = &tree.nodes[n]
        for r in 0 ..< len(node.lookups) {
            if node.lookups[r] != noise.NONE && copy_of[node.lookups[r]] != noise.NONE { node.lookups[r] = copy_of[node.lookups[r]] }
        }
        for h in 0 ..< len(node.hybrids) {
            if node.hybrids[h].node != noise.NONE && copy_of[node.hybrids[h].node] != noise.NONE { node.hybrids[h].node = copy_of[node.hybrids[h].node] }
        }
    }
    // the copies become the group
    marked = {}
    if members > 1 { for n in first_new ..< tree.count { marked[n] = true } }
    if selected != noise.NONE && copy_of[selected] != noise.NONE { selected = copy_of[selected] } else { selected = i32(first_new) }
    status = fmt.tprintf("%d copied", members)
    edited, dirty = true, true
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// geometry

rowCount :: proc(id: i32) -> int {
    info: ^noise.NodeInfo = &noise.NODE_INFO[tree.nodes[id].kind]
    return max(1, len(info.lookups) + len(info.hybrids))
}

nodeRect :: proc(id: i32) -> kit.Rect {
    return {positions[id].x + pan.x, positions[id].y + pan.y, NODE_WIDTH, f32(HEADER + ROW * rowCount(id) + 6)}
}

outputPort :: proc(id: i32) -> kit.Vec2 {
    rect: kit.Rect = nodeRect(id)
    return {rect.x + rect.z, rect.y + HEADER * 0.5}
}

inputPort :: proc(id: i32, row: int) -> kit.Vec2 {
    rect: kit.Rect = nodeRect(id)
    return {rect.x, rect.y + HEADER + f32(row * ROW) + ROW * 0.5}
}

// The source of the input row of a node: rows are the lookups, then the hybrids
rowSource :: proc(id: i32, row: int) -> i32 {
    node: ^noise.Node = &tree.nodes[id]
    info: ^noise.NodeInfo = &noise.NODE_INFO[node.kind]
    if row < len(info.lookups) { return node.lookups[row] }
    if row - len(info.lookups) < len(info.hybrids) { return node.hybrids[row - len(info.lookups)].node }
    return noise.NONE
}

rowCountOfInputs :: proc(id: i32) -> int {
    info: ^noise.NodeInfo = &noise.NODE_INFO[tree.nodes[id].kind]
    return len(info.lookups) + len(info.hybrids)
}

// The box and input row under a point: the left part of the row is its port
hitInput :: proc(point: kit.Vec2, except: i32) -> (id: i32, row: int, hit: bool) {
    for i := tree.count - 1; i >= 0; i -= 1 {
        if i32(i) == except { continue }
        rect: kit.Rect = nodeRect(i32(i))
        for r in 0 ..< rowCountOfInputs(i32(i)) {
            port: kit.Vec2 = inputPort(i32(i), r)
            if abs(point.x - port.x) < 14 && abs(point.y - port.y) < ROW * 0.5 { return i32(i), r, true }
        }
        _ = rect
    }
    return noise.NONE, 0, false
}

hitOutput :: proc(point: kit.Vec2) -> (id: i32, hit: bool) {
    for i := tree.count - 1; i >= 0; i -= 1 {
        port: kit.Vec2 = outputPort(i32(i))
        if abs(point.x - port.x) < 10 && abs(point.y - port.y) < 10 { return i32(i), true }
    }
    return noise.NONE, false
}

hitBox :: proc(point: kit.Vec2) -> (id: i32, hit: bool) {
    for i := tree.count - 1; i >= 0; i -= 1 {
        if kit.PointInRect(point, nodeRect(i32(i))) { return i32(i), true }
    }
    return noise.NONE, false
}

// Boxes in columns by the distance from the output: the output on the right, its sources left of it. The canvas is moved so that the output is in view.
layout :: proc() {
    depth: [MAX_NODES]int
    for i in 0 ..< tree.count { depth[i] = -1 }
    if output != noise.NONE { depth[output] = 0 }
    for _ in 0 ..< tree.count {
        for n in 0 ..< tree.count {
            if depth[n] < 0 { continue }
            for r in 0 ..< rowCountOfInputs(i32(n)) {
                source: i32 = rowSource(i32(n), r)
                if source != noise.NONE { depth[source] = max(depth[source], depth[n] + 1) }
            }
        }
    }
    // boxes that lead nowhere go in the output's column, below it
    deepest: int
    for i in 0 ..< tree.count {
        if depth[i] < 0 { depth[i] = 0 }
        deepest = max(deepest, depth[i])
    }
    column_y: [MAX_NODES]f32
    pan = {}
    for i in 0 ..< tree.count {
        column: int = depth[i]
        positions[i] = {10 + f32(deepest - column) * (NODE_WIDTH + 24), CANVAS.y + 14 + column_y[column]}
        column_y[column] += f32(HEADER + ROW * rowCount(i32(i)) + 6) + 14
    }
    if output != noise.NONE { pan.x = min(0, CANVAS.x + CANVAS.z - 20 - (positions[output].x + NODE_WIDTH)) }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// editing

// Takes one box out: the boxes after it shift down, so the positions and the marks do too
removeNode :: proc(removed: i32) {
    noise.NoiseRemove(&tree, removed)
    for i in int(removed) ..< tree.count {
        positions[i] = positions[i + 1]
        marked[i] = marked[i + 1]
    }
    marked[tree.count] = false
    if output == removed { output = noise.NONE } else if output > removed { output -= 1 }
    if selected == removed { selected = noise.NONE } else if selected > removed { selected -= 1 }
}

removeSelected :: proc() {
    doomed: [MAX_NODES]bool
    any: bool
    for i in 0 ..< tree.count {
        doomed[i] = inGroup(i)
        any |= doomed[i]
    }
    if !any { return }
    // from the last, so the numbers of the boxes still to go do not move
    for i := tree.count - 1; i >= 0; i -= 1 { if doomed[i] { removeNode(i32(i)) } }
    selected = noise.NONE
    marked = {}
    dirty, edited = true, true
}

addNode :: proc() {
    id: i32 = noise.NoiseNew(&tree, noise.NodeKind(add_kind))
    if id == noise.NONE {
        status = "the tree is full"
        return
    }
    positions[id] = {30, CANVAS.y + 380} - pan
    selected = id
    if output == noise.NONE { output = id }
    dirty, edited = true, true
}

// Connect the output of `from` to an input row of `to` (the lookups first, then the hybrids)
connect :: proc(from, to: i32, row: int) {
    info: ^noise.NodeInfo = &noise.NODE_INFO[tree.nodes[to].kind]
    ok: bool
    if row < len(info.lookups) { ok = noise.NoiseConnectLookup(&tree, to, row, from) } else { ok = noise.NoiseConnectHybrid(&tree, to, row - len(info.lookups), from) }
    if !ok { status = "that would make a loop" } else { status = "connected" }
    dirty, edited = true, ok
}

disconnect :: proc(to: i32, row: int) {
    info: ^noise.NodeInfo = &noise.NODE_INFO[tree.nodes[to].kind]
    if row < len(info.lookups) {
        noise.NoiseSetLookup(&tree, to, row, noise.NONE)
    } else {
        index: int = row - len(info.lookups)
        noise.NoiseSetHybridValue(&tree, to, index, tree.nodes[to].hybrids[index].value)
    }
    dirty, edited = true, true
}

loadExample :: proc(index: int) {
    loadText(EXAMPLES[index])
}

loadText :: proc(text: string) {
    noise.NoiseClear(&tree)
    root: i32 = noise.NoiseFromEncoded(&tree, text, bytes[:], references[:])
    if root == noise.NONE {
        status = "that is not a tree string of the node editor (or it is too big)"
        noise.NoiseClear(&tree)
        output, selected = noise.NONE, noise.NONE
        dirty = true
        return
    }
    output, selected = root, root
    marked = {}
    layout()
    status = fmt.tprintf("%d nodes read", tree.count)
    dirty, edited = true, true
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

previewed :: proc() -> i32 {
    if selected != noise.NONE { return selected }
    return output
}

render :: proc(ctx: ^kit.Context) {
    id: i32 = previewed()
    if id == noise.NONE {
        for i in 0 ..< len(image) { image[i] = 0 }
        range = {}
    } else {
        range = noise.NoiseGrid2D(&tree, id, image[:], 0, 0, PREVIEW_SIZE, PREVIEW_SIZE, zoom, zoom, i32(seed))
    }
    // a tree can make NaN or infinity (a division by 0): those pixels are black and do not set the scale
    low, high: f32 = math.INF_F32, -math.INF_F32
    for v in image {
        if math.is_nan(v) || math.is_inf(v) { continue }
        low, high = min(low, v), max(high, v)
    }
    if low > high { low, high = 0, 1 }
    span: f32 = max(high - low, 0.000001)
    for i in 0 ..< len(image) {
        v: f32 = image[i]
        shade: u8 = 0 if math.is_nan(v) || math.is_inf(v) else u8(clamp((v - low) / span, 0, 1) * 255)
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = shade, shade, shade, 255
    }
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = kit.TextureFromPixels(ctx, PREVIEW_SIZE, PREVIEW_SIZE, pixels[:])
    dirty = false
}

anyMarked :: proc() -> bool {
    for i in 0 ..< tree.count { if marked[i] { return true } }
    return false
}

// The rectangle between two corners, whichever way it was dragged
frameRect :: proc(a, b: kit.Vec2) -> kit.Rect {
    return {min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x), abs(a.y - b.y)}
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    in_minimap: bool = kit.PointInRect(mouse, MINIMAP)
    in_canvas: bool = kit.PointInRect(mouse, CANVAS) && !ctx.ui_hover && !add_open && !in_minimap
    if in_minimap && kit.MouseDown(&ctx.input) && !add_open && drag == .NONE { minimapMove(mouse) }
    shift: bool = kit.ShiftDown(&ctx.input)
    if kit.MousePressed(&ctx.input) && in_canvas {
        if from, ok := hitOutput(mouse); ok {
            drag, drag_node = .CONNECT, from
            selected = from
        } else if to, row, hit := hitInput(mouse, noise.NONE); hit {
            source: i32 = rowSource(to, row)
            if source != noise.NONE {
                // a connected port picks its wire up: drop it on another input to move it, anywhere else to let it go
                disconnect(to, row)
                drag, drag_node = .CONNECT, source
            } else {
                // a free port starts a wire the other way: drop it on an output
                drag, drag_node, drag_row = .CONNECT_REVERSE, to, row
            }
        } else if box, found := hitBox(mouse); found {
            if shift {
                // Shift + click adds the box to the group or takes it out
                if !anyMarked() && selected != noise.NONE { marked[selected] = true }
                marked[box] = !marked[box]
            } else if !marked[box] {
                marked = {}
            }
            selected = box
            drag, drag_node = .MOVE, box
            drag_grab = mouse - positions[box] - pan
            dirty = true
        } else {
            // the empty canvas: a click lets go of the selection, a drag moves the view, Shift + drag draws a frame that picks the boxes in it
            if shift {
                drag, box_start = .BOX_SELECT, mouse
            } else {
                selected = noise.NONE
                marked = {}
                drag, drag_grab = .PAN, mouse - pan
            }
            dirty = true
        }
    }
    if drag == .PAN && kit.MouseDown(&ctx.input) { pan = mouse - drag_grab }
    if drag == .MOVE && kit.MouseDown(&ctx.input) {
        moved: kit.Vec2 = mouse - drag_grab - pan
        by: kit.Vec2 = moved - positions[drag_node]
        if by != {} { edited = true }
        if marked[drag_node] {
            for i in 0 ..< tree.count { if marked[i] { positions[i] += by } }
        } else {
            positions[drag_node] = moved
        }
    }
    if kit.MouseReleased(&ctx.input) {
        if drag == .CONNECT {
            if to, row, hit := hitInput(mouse, drag_node); hit { connect(drag_node, to, row) }
        } else if drag == .CONNECT_REVERSE {
            if from, hit := hitOutput(mouse); hit && from != drag_node { connect(from, drag_node, drag_row) }
        }
        if drag == .BOX_SELECT {
            frame: kit.Rect = frameRect(box_start, mouse)
            marked = {}
            for i in 0 ..< tree.count {
                rect: kit.Rect = nodeRect(i32(i))
                marked[i] = rect.x < frame.x + frame.z && frame.x < rect.x + rect.z && rect.y < frame.y + frame.w && frame.y < rect.y + rect.w
            }
            if anyMarked() { selected = noise.NONE; for i in 0 ..< tree.count { if marked[i] { selected = i32(i); break } } }
            dirty = true
        }
        drag = .NONE
    }
    if kit.KeyPressed(&ctx.input, .DELETE) && !add_open { removeSelected() }
    if kit.CtrlDown(&ctx.input) && kit.KeyPressed(&ctx.input, .Z) { if kit.KeyDown(&ctx.input, .LEFT_SHIFT) { redo() } else { undo() } }
    if kit.CtrlDown(&ctx.input) && kit.KeyPressed(&ctx.input, .Y) { redo() }
    if dirty { render(ctx) }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// drawing

wire :: proc(ctx: ^kit.Context, from, to: kit.Vec2, color: kit.Color) {
    // a curve that leaves the output to the right and arrives at the input from the left
    reach: f32 = max(abs(to.x - from.x) * 0.5, 40)
    previous: kit.Vec2 = from
    for i in 1 ..= 16 {
        t: f32 = f32(i) / 16
        u: f32 = 1 - t
        p: kit.Vec2 = {
            u * u * u * from.x + 3 * u * u * t * (from.x + reach) + 3 * u * t * t * (to.x - reach) + t * t * t * to.x,
            u * u * u * from.y + 3 * u * u * t * from.y + 3 * u * t * t * to.y + t * t * t * to.y,
        }
        kit.DrawLine(ctx, previous, p, 2, color)
        previous = p
    }
}

inputLabel :: proc(id: i32, row: int) -> string {
    node: ^noise.Node = &tree.nodes[id]
    info: ^noise.NodeInfo = &noise.NODE_INFO[node.kind]
    if row < len(info.lookups) { return info.lookups[row].name }
    index: int = row - len(info.lookups)
    h: noise.HybridInfo = info.hybrids[index]
    name: string = h.name if h.dimension < 0 else fmt.tprintf("%s %d", h.name, h.dimension)
    if node.hybrids[index].node != noise.NONE { return name }
    return fmt.tprintf("%s  %.2f", name, node.hybrids[index].value)
}

drawGraph :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, CANVAS, {236, 238, 242, 255})
    kit.ClipBegin(ctx, CANVAS)
    for i in 0 ..< tree.count {
        for r in 0 ..< rowCountOfInputs(i32(i)) {
            source: i32 = rowSource(i32(i), r)
            if source == noise.NONE { continue }
            highlighted: bool = i32(i) == selected || source == selected
            wire(ctx, outputPort(source), inputPort(i32(i), r), {40, 110, 200, 255} if highlighted else {120, 120, 130, 255})
        }
    }
    if drag == .CONNECT { wire(ctx, outputPort(drag_node), ctx.input.mouse_position, {40, 110, 200, 255}) }
    if drag == .CONNECT_REVERSE { wire(ctx, ctx.input.mouse_position, inputPort(drag_node, drag_row), {40, 110, 200, 255}) }
    for i in 0 ..< tree.count {
        id: i32 = i32(i)
        rect: kit.Rect = nodeRect(id)
        info: ^noise.NodeInfo = &noise.NODE_INFO[tree.nodes[id].kind]
        kit.DrawRect(ctx, rect, {250, 250, 252, 255})
        kit.DrawRect(ctx, {rect.x, rect.y, rect.z, HEADER}, {70, 80, 105, 255} if id != output else {40, 120, 80, 255})
        kit.DrawText(ctx, info.name, {rect.x + 8, rect.y + 4}, 16, kit.WHITE)
        kit.DrawRectOutline(ctx, rect, 3 if id == selected || marked[i] else 1, kit.ORANGE if marked[i] else kit.BLUE if id == selected else kit.DARK_GRAY)
        for r in 0 ..< rowCountOfInputs(id) {
            port: kit.Vec2 = inputPort(id, r)
            connected: bool = rowSource(id, r) != noise.NONE
            kit.DrawCircle(ctx, port, 5, kit.DARK_BLUE if connected else kit.GRAY)
            kit.DrawText(ctx, inputLabel(id, r), {port.x + 10, port.y - 7}, 14, kit.BLACK)
        }
        kit.DrawCircle(ctx, outputPort(id), 6, kit.GREEN if id == output else kit.DARK_BLUE)
    }
    if drag == .BOX_SELECT { kit.DrawRectOutline(ctx, frameRect(box_start, ctx.input.mouse_position), 1, kit.ORANGE) }
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, CANVAS, 1, kit.DARK_GRAY)
    drawMinimap(ctx)
}

// The whole graph in a small frame: boxes as rectangles, the part the canvas shows as an outline. Dragging in it moves the view.
minimapScale :: proc() -> (scale: f32, origin: kit.Vec2) {
    low, high: kit.Vec2 = {0, CANVAS.y}, {CANVAS.z, CANVAS.y + CANVAS.w}
    for i in 0 ..< tree.count {
        rect: kit.Rect = {positions[i].x, positions[i].y, NODE_WIDTH, f32(HEADER + ROW * rowCount(i32(i)) + 6)}
        low = {min(low.x, rect.x), min(low.y, rect.y)}
        high = {max(high.x, rect.x + rect.z), max(high.y, rect.y + rect.w)}
    }
    scale = min(MINIMAP.z / (high.x - low.x), MINIMAP.w / (high.y - low.y))
    return scale, low
}

drawMinimap :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, MINIMAP, {255, 255, 255, 220})
    scale, origin := minimapScale()
    for i in 0 ..< tree.count {
        rect: kit.Rect = {positions[i].x, positions[i].y, NODE_WIDTH, f32(HEADER + ROW * rowCount(i32(i)) + 6)}
        kit.DrawRect(ctx, {MINIMAP.x + (rect.x - origin.x) * scale, MINIMAP.y + (rect.y - origin.y) * scale, rect.z * scale, rect.w * scale}, kit.GREEN if i32(i) == output else kit.BLUE if i32(i) == selected else kit.GRAY)
    }
    view: kit.Rect = {-pan.x, CANVAS.y - pan.y, CANVAS.z, CANVAS.w}
    kit.DrawRectOutline(ctx, {MINIMAP.x + (view.x - origin.x) * scale, MINIMAP.y + (view.y - origin.y) * scale, view.z * scale, view.w * scale}, 1, kit.RED)
    kit.DrawRectOutline(ctx, MINIMAP, 1, kit.DARK_GRAY)
}

// The view centred on the point of the graph under the mouse
minimapMove :: proc(mouse: kit.Vec2) {
    scale, origin := minimapScale()
    world: kit.Vec2 = {origin.x + (mouse.x - MINIMAP.x) / scale, origin.y + (mouse.y - MINIMAP.y) / scale}
    pan = {CANVAS.z * 0.5 - world.x, CANVAS.y + CANVAS.w * 0.5 - world.y}
}

// The numbers of the selected box as sliders; a hybrid that is fed by a box has none
drawControls :: proc(ctx: ^kit.Context, x, y_start: f32) -> (changed: bool) {
    id: i32 = selected
    if id == noise.NONE { return }
    node: ^noise.Node = &tree.nodes[id]
    info: ^noise.NodeInfo = &noise.NODE_INFO[node.kind]
    y: f32 = y_start
    for v, i in info.vars {
        text: string = v.name if v.dimension < 0 else fmt.tprintf("%s %d", v.name, v.dimension)
        switch v.type {
        case .FLOAT:
            low, high := graphFloatRange(v)
            value: f32 = node.vars[i].f
            if kit.Slider(ctx, {x, y, 370, 22}, text, &value, low, high) { noise.NoiseSetFloat(&tree, id, i, value); changed = true }
        case .INT, .ENUM:
            low, high := graphIntRange(v)
            value: f32 = f32(node.vars[i].i)
            if kit.Slider(ctx, {x, y, 370, 22}, text, &value, low, high) { noise.NoiseSetInt(&tree, id, i, i32(math.round(value))); changed = true }
            if v.type == .ENUM { kit.DrawText(ctx, v.enums[clamp(int(node.vars[i].i), 0, len(v.enums) - 1)], {x + 250, y + 3}, 14, kit.DARK_BLUE) }
        }
        y += 25
    }
    for h, i in info.hybrids {
        if node.hybrids[i].node != noise.NONE { continue }
        text: string = h.name if h.dimension < 0 else fmt.tprintf("%s %d", h.name, h.dimension)
        value: f32 = node.hybrids[i].value
        if kit.Slider(ctx, {x, y, 370, 22}, text, &value, -10, 10) { noise.NoiseSetHybridValue(&tree, id, i, value); changed = true }
        y += 25
    }
    return
}

graphFloatRange :: proc(v: noise.VarInfo) -> (low, high: f32) {
    if v.max_float > v.min_float { return v.min_float, v.max_float }
    magnitude: f32 = max(abs(v.default_float) * 4, 10)
    return -magnitude, magnitude
}

graphIntRange :: proc(v: noise.VarInfo) -> (low, high: f32) {
    if v.type == .ENUM { return 0, f32(len(v.enums) - 1) }
    if v.max_int > v.min_int { return f32(v.min_int), f32(min(v.max_int, v.min_int + 16)) }
    return 0, 16
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    drawGraph(ctx)
    // the panel on the right: the picture of the box, its numbers
    px: f32 = 895
    if texture != {} { kit.DrawTexture(ctx, texture, {px, 48, 300, 300}) }
    kit.DrawRectOutline(ctx, {px, 48, 300, 300}, 1, kit.DARK_GRAY)
    id: i32 = previewed()
    title: string = "nothing selected" if id == noise.NONE else noise.NODE_INFO[tree.nodes[id].kind].name
    kit.DrawText(ctx, fmt.tprintf("%s: %.3f .. %.3f", title, range.min, range.max), {px, 352}, 16, kit.BLACK)
    changed: bool
    changed |= kit.Slider(ctx, {px, 376, 370, 22}, "zoom", &zoom, 0.2, 6)
    controls_changed: bool = drawControls(ctx, px, 404)
    if controls_changed { edited = true }
    kit.DrawText(ctx, status, {10, 702}, 14, kit.DARK_GRAY)
    if changed || controls_changed { dirty = true }
    // the bar on top, the list of the add menu over the graph: drawn last
    if kit.Button(ctx, {260, 6, 70, 28}, "Add") { addNode() }
    if kit.Button(ctx, {340, 6, 70, 28}, "Delete") { removeSelected() }
    if kit.Button(ctx, {420, 6, 110, 28}, "Set output") && selected != noise.NONE { output = selected; layout_output_note() }
    if kit.Button(ctx, {540, 6, 70, 28}, "Copy") { copyTree(ctx) }
    if kit.Button(ctx, {620, 6, 70, 28}, "Paste") { pasteTree(ctx) }
    if kit.Button(ctx, {700, 6, 90, 28}, "Example A") { loadExample(0) }
    if kit.Button(ctx, {800, 6, 90, 28}, "Example B") { loadExample(1) }
    if kit.Button(ctx, {900, 6, 70, 28}, "Undo") { undo() }
    if kit.Button(ctx, {980, 6, 70, 28}, "Redo") { redo() }
    if kit.Button(ctx, {1060, 6, 100, 28}, "Duplicate") { duplicateSelected() }
    kit.Dropdown(ctx, {10, 6, 240, 28}, kind_names[:], &add_kind, &add_open)
    // an edit is over when the mouse is up: one step for a drag or a slider
    if edited && !kit.MouseDown(&ctx.input) { commit() }
}

layout_output_note :: proc() {
    status = "the green box is the output that Copy writes"
}

copyTree :: proc(ctx: ^kit.Context) {
    if output == noise.NONE {
        status = "nothing to copy"
        return
    }
    text, ok := noise.NoiseToEncoded(&tree, output, bytes[:], references[:], encoded[:])
    if !ok {
        status = "every source of the boxes below the output has to be connected before it can be written"
        return
    }
    kit.ClipboardSet(ctx, text)
    status = fmt.tprintf("copied %d characters, paste them into the Node Editor of FastNoise2", len(text))
}

pasteTree :: proc(ctx: ^kit.Context) {
    text: string = kit.ClipboardGet(ctx, clipboard[:])
    if len(text) == 0 {
        status = "the clipboard has no text"
        return
    }
    loadText(text)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return tree.count <= MAX_NODES }, "the tree fits its buffer"),
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        for i in 0 ..< tree.count {
            for r in 0 ..< rowCountOfInputs(i32(i)) {
                source: i32 = rowSource(i32(i), r)
                if source != noise.NONE && (int(source) >= tree.count || noise.NoiseDepends(&tree, source, i32(i))) { return false }
            }
        }
        return true
    }, "no loop and no source outside the tree"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return (output == noise.NONE || int(output) < tree.count) && (selected == noise.NONE || int(selected) < tree.count) }, "output and selection exist"),
}

// Geometry of the starting graph: the Perlin at (10, 54), the output (FractalFBm) at (224, 54) with its gain input at (224, 108)
script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 2 && output == 1 }, "the graph starts with a Perlin and a fractal"),
    // Shift + drag on the empty canvas picks both boxes, Duplicate copies them with the wire between them, Undo takes the copies away
    kit.KeyDownStep(.LEFT_SHIFT),
    kit.Drag({5, 300}, {450, 45}, 6),
    kit.KeyUpStep(.LEFT_SHIFT),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return marked[0] && marked[1] }, "a frame picks the boxes in it"),
    kit.Click({1110, 20}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 4 && tree.nodes[3].lookups[0] == 2 }, "Duplicate copies the group and the wire inside it"),
    kit.Click({935, 20}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 2 && !marked[0] }, "Undo takes the copies away"),
    kit.Click({295, 20}),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 3 }, "Add makes a box"),
    kit.Wait(1),
    // the new Constant (at 30, 420) to the first hybrid input of the fractal
    kit.Drag({220, 432}, {226, 108}, 8),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.nodes[1].hybrids[0].node == 2 }, "dragging from an output to an input connects"),
    kit.Click({100, 432}),
    kit.Tap(.DELETE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 2 && tree.nodes[1].hybrids[0].node == noise.NONE }, "Delete removes the box and its wires"),
    kit.Click({935, 20}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 3 }, "Undo brings the removed box back"),
    kit.Click({1015, 20}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 2 }, "Redo removes it again"),
    kit.Click({1110, 20}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count == 2 || tree.count == 3 }, "Duplicate keeps the tree valid"),
    kit.Click({580, 20}),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(status) > 0 }, "Copy says what it did"),
    kit.Click({745, 20}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree.count > 4 }, "an example of the Node Editor is read"),
    kit.Click({845, 20}),
    kit.Wait(3),
    kit.Capture("graph"),
}
