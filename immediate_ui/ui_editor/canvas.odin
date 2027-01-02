package ui_editor

// The canvas: the layout runs in a ui.Context of its own (its ids, its focus and its theme are not the ones of the editor) and is drawn by the painter of the host, moved and zoomed.
// It is drawn before the editor, whose panels cover what sticks out. The marks over it (the selection, where a drop goes) are an element of the editor.

import ui ".."
import ui_default "../default_style"
import ui_tree "../widgets/tree"
import "core:fmt"
import "core:math"
import "core:odin/ast"

DragKind :: enum u8 { NONE, PENDING, MOVE, WIDTH, HEIGHT, SIZE, PAN, FRAME, ADD }

CanvasDrag :: struct {
    kind: DragKind,
    start: ui.Vec2,             // the pointer at the press, in the window
    rect: ui.Rect,              // the element at the press, on the canvas
    pan: ui.Vec2,
    parent, before: int,        // MOVE, ADD: where a drop would put it; parent NODE_NONE: nowhere
    line: ui.Rect,              // and the mark of it, on the canvas
    several: bool,              // PENDING: pressed on one of several selected elements, which stay selected when it becomes a drag
    marking: bool,              // PENDING: with Ctrl or Shift, a click takes one element in or out; FRAME: what was selected before stays
}

ADD_DRAG :: "ui_editor add"     // what is dragged from the list of what can be added; its name is in Editor.adding
DRAG_START :: 5                 // pixels before a press is a drag
HANDLE :: 8
WIDGET_ZOOM :: 4                // the most a widget is blown up when its layout is opened

// The window position of the corner of the canvas
@(private)
canvasOrigin :: proc(editor: ^Editor) -> ui.Vec2 {
    origin: ui.Vec2 = rectCenter(editor.canvas_view) + editor.pan - editor.canvas_size * editor.zoom * 0.5
    return {math.round(origin.x), math.round(origin.y)}
}

@(private)
toCanvas :: proc(editor: ^Editor, point: ui.Vec2) -> ui.Vec2 { return (point - canvasOrigin(editor)) / editor.zoom }

CanvasToWindow :: proc(editor: ^Editor, rect: ui.Rect) -> ui.Rect {
    origin: ui.Vec2 = canvasOrigin(editor)
    return {origin.x + rect.x * editor.zoom, origin.y + rect.y * editor.zoom, rect.z * editor.zoom, rect.w * editor.zoom}
}

// Zooms and keeps the point under the pointer where it is
@(private)
zoomSet :: proc(editor: ^Editor, zoom: f32, around: ui.Vec2) {
    wanted: f32 = clamp(zoom, ZOOM_LEAST, ZOOM_MOST)
    if abs(wanted - 1) < 0.04 { wanted = 1 }
    center: ui.Vec2 = rectCenter(editor.canvas_view)
    offset: ui.Vec2 = around - center - editor.pan
    editor.pan = around - center - offset * (wanted / editor.zoom)
    editor.zoom = wanted
    editor.fitted = false
}

// Where the canvas is, after the layout of the editor said it
@(private)
canvasPlace :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if rect, found := ui.UiElementRect(ctx, ui.UiIdPath("editor", "##canvas")); found { editor.canvas_view = rect }
    if editor.widget_near && editor.canvas_view.z > 0 {
        // one widget is small: big enough to take hold of its parts, in the middle. Only once, else it would move while its size is dragged
        layout: ^LayoutFunction = layoutNow(editor)
        if rect, found := NodeRect(editor, editor.interpreter.document.nodes[layout.root].first_child if layout != nil else NODE_NONE); found && rect.z > 0 && rect.w > 0 {
            editor.zoom = clamp(min(editor.canvas_view.z * 0.7 / rect.z, editor.canvas_view.w * 0.7 / rect.w), 1, WIDGET_ZOOM)
            editor.pan = (editor.canvas_size * 0.5 - rectCenter(rect)) * editor.zoom
            editor.fitted, editor.widget_near = false, false
        }
    }
    if editor.fitted && editor.canvas_view.z > 0 {
        // never bigger than it is: a small layout is not blown up
        room: ui.Vec2 = {editor.canvas_view.z - 48, editor.canvas_view.w - 48}
        editor.zoom, editor.pan = clamp(min(room.x / editor.canvas_size.x, room.y / editor.canvas_size.y), ZOOM_LEAST, 1), {}
    }
}

// The input of the layout: of the frame while it is used, none while it is edited
@(private)
canvasInput :: proc(editor: ^Editor, ctx: ^ui.Context) -> ui.Input {
    input: ui.Input = {mouse_position = {-10000, -10000}}
    if editor.interact {
        input = ctx.input
        input.mouse_position = toCanvas(editor, ctx.input.mouse_position)
        if !ui.UiIsHovered(ctx, ui.UiIdPath("editor", "##canvas")) && editor.canvas.active == 0 {
            input.mouse_position = {-10000, -10000}
            input.mouse_pressed = false
            input.wheel = {}
        }
    }
    return input
}

@(private)
canvasLayout :: proc(editor: ^Editor, input: ui.Input, delta_time: f32) {
    if editor.interpreter.document == nil { return }
    ui.UiMeasureCacheScale(&editor.canvas, ui_default.PainterScale(&editor.canvas_painter), ui_default.MeasureFontsNumber(&editor.canvas_painter))
    ui.UiBegin(&editor.canvas, input, delta_time, editor.canvas_size, &editor.canvas_style)
    editor.interpreter.forced = NODE_NONE
    if editor.show_hidden && !editor.interact {
        // a condition itself has no style to look at
        if node := SelectionNode(editor); node != NODE_NONE && editor.interpreter.document.nodes[node].call != nil { editor.interpreter.forced = node }
    }
    InterpreterRun(&editor.interpreter, &editor.canvas)
    ui.UiEnd(&editor.canvas)
}

// Before the layout, which measures with it, and for the drawing
@(private)
canvasPainter :: proc(editor: ^Editor, painter: ^ui_default.Painter) {
    canvas: ^ui_default.Painter = &editor.canvas_painter
    canvas^ = painter^
    canvas.theme = canvasTheme(editor)^
    scale: f32 = ui_default.PainterScale(painter)
    origin: ui.Vec2 = canvasOrigin(editor)
    canvas.scale = scale * editor.zoom
    canvas.density, canvas.theme.scale = 0, 1       // the density is in `scale` already; the scale of the theme that is edited is left out: the canvas has the sizes of the source, its zoom is the editor's
    canvas.draw_texture = nil                       // a picture of the program is an empty box here (argumentImage): its number is none of the editor's
    canvas.offset = painter.offset + origin * scale
}

@(private)
canvasDraw :: proc(editor: ^Editor) {
    if editor.interpreter.document == nil { return }
    canvas: ^ui_default.Painter = &editor.canvas_painter
    canvas.fill_rect(canvas, {0, 0, editor.canvas_size.x, editor.canvas_size.y}, canvas.theme.background)
    ui.UiRender(&editor.canvas)
    ui_default.PainterFlush(canvas)
}

// The element under a point of the canvas, NODE_NONE for none: the one drawn last, but not a part of a widget that draws nothing
CanvasPick :: proc(editor: ^Editor, point: ui.Vec2) -> int {
    picked: int = NODE_NONE
    layer: i16 = min(i16)
    // in the layout of a widget a box over all of it, for what sits at its end, is in the way of the rest
    _, of_widget := WidgetKindOf(layoutNow(editor))
    for i in 0 ..< min(editor.canvas.element_count, len(editor.interpreter.element_nodes)) {
        if editor.interpreter.element_owners[i] == NODE_NONE { continue }
        element: ^ui.Element = &editor.canvas.elements[i]
        if !ui.RectContains(element.rect, point) || !ui.RectContains(element.clip_rect, point) { continue }
        ref: NodeRef = editor.interpreter.element_nodes[i]
        if (ref.document.nodes[ref.node].kind == .WIDGET || of_widget) && !element.is_text && ui.UiPartIsEmpty(&element.decl.draw) { continue }
        depth: i16 = elementLayer(&editor.canvas, i)
        if depth < layer { continue }
        picked, layer = i, depth
    }
    return picked
}

// How high above the others the floating element is that an element is in
@(private)
elementLayer :: proc(ctx: ^ui.Context, element: int) -> i16 {
    layer: i16
    for at := element; at > 0; at = int(ctx.elements[at].parent) {
        if ctx.elements[at].decl.floating.attach_to != .NONE { layer = max(layer, ctx.elements[at].decl.floating.z_index + 1) }
        if int(ctx.elements[at].parent) >= at { break }
    }
    return layer
}

// The first element of a node, NODE_NONE when it is not on the screen (a branch that is not taken)
@(private)
elementOf :: proc(editor: ^Editor, node: int) -> int {
    for owner, i in editor.interpreter.element_owners {
        if owner == node && i < editor.canvas.element_count { return i }
    }
    return NODE_NONE
}

// The rect of a node on the canvas; a branch or a loop has the rect around its children
NodeRect :: proc(editor: ^Editor, node: int) -> (rect: ui.Rect, found: bool) {
    document: ^Document = editor.interpreter.document
    if node == NODE_NONE { return }
    if document.nodes[node].kind == .ROOT { return {0, 0, editor.canvas_size.x, editor.canvas_size.y}, true }
    if element := elementOf(editor, node); element != NODE_NONE { return editor.canvas.elements[element].rect, true }
    for child := document.nodes[node].first_child; child != NODE_NONE; child = document.nodes[child].next {
        inner, has := NodeRect(editor, child)
        if !has { continue }
        if !found { rect, found = inner, true; continue }
        left, top: f32 = min(rect.x, inner.x), min(rect.y, inner.y)
        rect = {left, top, max(rect.x + rect.z, inner.x + inner.z) - left, max(rect.y + rect.w, inner.y + inner.w) - top}
    }
    return
}

// The rect of the selected part
@(private)
selectionRect :: proc(editor: ^Editor) -> (rect: ui.Rect, found: bool) {
    node: int = SelectionNode(editor)
    wanted: string = SelectionPart(editor)
    if wanted != "" {
        for ref, i in editor.interpreter.element_nodes {
            if ref.node != node || ref.document != editor.interpreter.document { continue }
            part, _ := PartOf(&editor.interpreter, &editor.canvas, i)
            if part.path == wanted { return editor.canvas.elements[i].rect, true }
        }
    }
    return NodeRect(editor, node)
}

// Selects what is at a point: the part of the widget under it
CanvasSelect :: proc(editor: ^Editor, point: ui.Vec2) {
    ui_tree.TreeMarkClear(&editor.tree)
    element: int = CanvasPick(editor, point)
    if element == NODE_NONE {
        if layout := layoutNow(editor); layout != nil { SelectNode(editor, layout.root) }
        return
    }
    owner: int = editor.interpreter.element_owners[element]
    part: PartRef
    if editor.interpreter.element_nodes[element].document == editor.interpreter.document && editor.interpreter.element_nodes[element].node == owner { part, _ = PartOf(&editor.interpreter, &editor.canvas, element) }
    // the outer box of a widget is the widget
    SelectNode(editor, owner, part.path if element != elementOf(editor, owner) else "")
}

// Ctrl or Shift and a click: takes the element at a point into the selection or out of it. The marks of the layers are the selection of several, so they are set here too
CanvasMark :: proc(editor: ^Editor, point: ui.Vec2) {
    element: int = CanvasPick(editor, point)
    if element == NODE_NONE { return }
    owner: int = editor.interpreter.element_owners[element]
    clicked: ui_tree.TreeHandle = treeHandleOf(editor, owner)
    row: ^ui_tree.TreeNode = ui_tree.TreeGet(&editor.tree, clicked)
    if row == nil { return }
    first: [1]ui_tree.TreeHandle
    node: int = SelectionNode(editor)
    if ui_tree.TreeMarked(&editor.tree, first[:]) == 0 {
        if node == owner { return }         // the only one stays
        // the selected one is the first of several, but not the whole layout, which has all the others inside
        if before := ui_tree.TreeGet(&editor.tree, treeHandleOf(editor, node)); before != nil && editor.selection.depth > 0 { before.marked = true }
    }
    row.marked = !row.marked
    if !row.marked {
        if ui_tree.TreeMarked(&editor.tree, first[:]) == 0 { return }
        clicked = first[0]
    }
    SelectNode(editor, treeNodeOf(ui_tree.TreeGet(&editor.tree, clicked)))
    treeSelect(editor, clicked)
}

// Selects these, the first one is the one the inspector shows. None: the layout itself.
@(private)
selectSeveral :: proc(editor: ^Editor, nodes: []int) {
    for node in nodes { if node >= len(editor.interpreter.document.nodes) { return } }      // the file was read again meanwhile
    if editor.selection.depth > 0 && editor.selection.part_length == 0 {
        selected: []int = selectionAll(editor)
        same: bool = len(selected) == len(nodes)
        for node in nodes { same &&= nodesHave(selected, node) }
        if same { return }
    }
    ui_tree.TreeMarkClear(&editor.tree)
    if len(nodes) == 0 {
        if layout := layoutNow(editor); layout != nil { SelectNode(editor, layout.root) }
        return
    }
    first: ui_tree.TreeHandle = treeHandleOf(editor, nodes[0])
    if first == {} { return }
    SelectNode(editor, nodes[0])
    if editor.tree_view.selected != first { treeSelect(editor, first) }
    if len(nodes) == 1 { return }
    for node in nodes { if row := ui_tree.TreeGet(&editor.tree, treeHandleOf(editor, node)); row != nil { row.marked = true } }
}

// What a frame on the canvas is around, in the order of the source: a widget it touches, a container that is in it as a whole. Of a container it only covers a part of it is what is inside: a page
// is one container in another, and nobody means the outer one. Memory of the frame.
FrameNodes :: proc(editor: ^Editor, frame: ui.Rect) -> []int {
    document: ^Document = editor.interpreter.document
    found: [dynamic]int = make([dynamic]int, context.temp_allocator)
    layout: ^LayoutFunction = layoutNow(editor)
    if layout == nil { return nil }
    touched: []bool = make([]bool, len(document.nodes), context.temp_allocator)
    whole: []bool = make([]bool, len(document.nodes), context.temp_allocator)
    for owner, i in editor.interpreter.element_owners {
        if owner == NODE_NONE || i >= editor.canvas.element_count { continue }
        rect: ui.Rect = editor.canvas.elements[i].rect
        seen: ui.Rect = ui.RectIntersect(rect, editor.canvas.elements[i].clip_rect)
        if seen.x >= frame.x + frame.z || seen.y >= frame.y + frame.w || seen.x + seen.z <= frame.x || seen.y + seen.w <= frame.y || seen.z <= 0 || seen.w <= 0 { continue }
        touched[owner] = true
        if rect.x >= frame.x && rect.y >= frame.y && rect.x + rect.z <= frame.x + frame.z && rect.y + rect.w <= frame.y + frame.w { whole[owner] = true }
    }
    walk :: proc(document: ^Document, parent: int, touched: []bool, whole: []bool, found: ^[dynamic]int) {
        for child := document.nodes[parent].first_child; child != NODE_NONE; child = document.nodes[child].next {
            #partial switch document.nodes[child].kind {
            case .WIDGET, .LAYOUT: if touched[child] { append(found, child) }
            case .CONTAINER:
                // an empty one has nothing else to take hold of
                if whole[child] || (touched[child] && document.nodes[child].first_child == NODE_NONE) { append(found, child) } else { walk(document, child, touched, whole, found) }
            case: walk(document, child, touched, whole, found)
            }
        }
    }
    walk(document, layout.root, touched, whole, &found)
    return found[:]
}

// The frame from the press to the pointer, in the window
@(private)
frameRect :: proc(from: ui.Vec2, to: ui.Vec2) -> ui.Rect { return {min(from.x, to.x), min(from.y, to.y), abs(to.x - from.x), abs(to.y - from.y)} }

@(private)
frameSelect :: proc(editor: ^Editor, mouse: ui.Vec2) {
    window: ui.Rect = frameRect(editor.drag.start, mouse)
    corner: ui.Vec2 = toCanvas(editor, {window.x, window.y})
    nodes: [dynamic]int = make([dynamic]int, context.temp_allocator)
    append(&nodes, ..editor.frame_before[:])
    for node in FrameNodes(editor, {corner.x, corner.y, window.z / editor.zoom, window.w / editor.zoom}) { if !nodesHave(nodes[:], node) { append(&nodes, node) } }
    selectSeveral(editor, nodes[:])
}

// Is a point on one of several selected elements?
@(private)
canvasOnSeveral :: proc(editor: ^Editor, point: ui.Vec2) -> bool {
    nodes: []int = SelectionNodes(editor)
    element: int = CanvasPick(editor, point)
    if len(nodes) < 2 || element == NODE_NONE { return false }
    return nodesHold(editor.interpreter.document, nodes, editor.interpreter.element_owners[element])
}

// The pointer on the canvas, with what the element of it says
@(private)
canvasPanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    id: ui.Id = ui.UiIdPath("editor", "##canvas")
    interaction: ui.Interaction = ui.UiInteract(ctx, id)
    mouse: ui.Vec2 = ctx.input.mouse_position
    document: ^Document = editor.interpreter.document
    drag: ^CanvasDrag = &editor.drag
    editor.hover_element = NODE_NONE
    if interaction.hovered && ctx.input.wheel.y != 0 {
        if .CTRL in ctx.input.modifiers || !editor.interact { zoomSet(editor, editor.zoom * math.pow(f32(1.15), ctx.input.wheel.y), mouse) }
    }
    // the middle button moves the canvas, also while the layout is used and wherever the pointer goes with it
    if interaction.hovered && ctx.input.middle_pressed && drag.kind == .NONE { editor.panning, editor.pan_from = true, editor.pan - mouse }
    if !ctx.input.middle_down { editor.panning = false }
    if editor.panning && editor.pan != editor.pan_from + mouse { editor.pan, editor.fitted = editor.pan_from + mouse, false }
    if document != nil && !editor.interact && layoutNow(editor) != nil {
        point: ui.Vec2 = toCanvas(editor, mouse)
        if interaction.hovered && drag.kind == .NONE { editor.hover_element = CanvasPick(editor, point) }
        // Escape takes a drag back while the button is still held
        adding: bool = ctx.drag.active && ctx.drag.kind == ui.IdFromString(ADD_DRAG)
        if (.ESCAPE in ctx.input.keys || .CANCEL in ctx.input.actions) && (drag.kind == .FRAME || drag.kind == .MOVE || adding) {
            if drag.kind == .FRAME { selectSeveral(editor, editor.frame_before[:]) }
            if adding { ctx.active = 0 }        // else the row, which is still pressed, starts the next drag
            drag^, ctx.drag = {}, {}
            editor.drag_left = true
        }
        if interaction.hovered && ctx.input.mouse_pressed && !editor.panning {
            handle: DragKind = handleAt(editor, mouse)
            rect, _ := selectionRect(editor)
            if .ALT in ctx.input.modifiers {
                drag^ = {kind = .PAN, start = mouse, pan = editor.pan}
            } else if handle != .NONE {
                drag^ = {kind = handle, start = mouse, rect = rect}
            } else if .CTRL in ctx.input.modifiers || .SHIFT in ctx.input.modifiers {
                drag^ = {kind = .PENDING, start = mouse, parent = NODE_NONE, before = NODE_NONE, marking = true}
            } else {
                several: bool = canvasOnSeveral(editor, point)
                if !several { CanvasSelect(editor, point) }
                drag^ = {kind = .PENDING, start = mouse, parent = NODE_NONE, before = NODE_NONE, several = several}
                // the layout it is a part of opens with a second press
                node: int = SelectionNode(editor)
                if interaction.double_clicked && document.nodes[node].kind == .LAYOUT { editor.layout_wanted = clone(document.nodes[node].procedure) }
            }
        }
        if interaction.hovered && ctx.input.right_pressed && drag.kind == .NONE && !editor.panning {
            if !canvasOnSeveral(editor, point) { CanvasSelect(editor, point) }
            editor.element_menu, editor.element_menu_at = true, mouse
        }
        moved: ui.Vec2 = mouse - drag.start
        switch drag.kind {
        case .NONE:
        case .PENDING:
            if abs(moved.x) + abs(moved.y) <= DRAG_START { break }
            // from where nothing is, or with Ctrl or Shift from anywhere
            if editor.selection.depth > 0 && !drag.marking {
                drag.kind = .MOVE
                break
            }
            drag.kind = .FRAME
            clear(&editor.frame_before)
            if editor.selection.depth > 0 { append(&editor.frame_before, ..selectionAll(editor)) }
            frameSelect(editor, mouse)
        case .FRAME: frameSelect(editor, mouse)
        case .ADD:              // below: the canvas has to be declared first
        case .MOVE: dropFind(editor, point, SelectionNodes(editor))
        case .PAN: editor.pan, editor.fitted = drag.pan + moved, false
        case .WIDTH, .SIZE, .HEIGHT:
            size: ui.Vec2 = {max(math.round(drag.rect.z + moved.x / editor.zoom), 1), max(math.round(drag.rect.w + moved.y / editor.zoom), 1)}
            if moved != {} {
                // one property is one edit: the corner takes the axis that moves more
                wide: bool = drag.kind == .WIDTH || (drag.kind == .SIZE && abs(moved.x) >= abs(moved.y))
                if about, now, given := sizeArgument(editor); given {
                    if wide { now.width = ui.Fixed(size.x) } else { now.height = ui.Fixed(size.y) }
                    argumentSizeGive(editor, about, now, 1 if wide else 2)
                } else if wide { RequestProperty(editor, "width", ui.Fixed(size.x)) } else { RequestProperty(editor, "height", ui.Fixed(size.y)) }
            }
        }
        if !ctx.input.mouse_down {
            if drag.kind == .MOVE && drag.parent != NODE_NONE { RequestMove(editor, drag.parent, drag.before) }
            if drag.kind == .PENDING && drag.several { CanvasSelect(editor, point) }       // a click, no drag: only that one
            if drag.kind == .PENDING && drag.marking { CanvasMark(editor, point) }
            drag^ = {}
        }
    } else {
        drag^ = {}
    }
    ui.ElementOpen(ctx, {
        id = id, layout = {size = {ui.Grow(), ui.Grow()}}, hit = {.INTERACTIVE}, clip = {horizontal = true, vertical = true},
        draw = {kind = .CUSTOM, custom = canvasMarks, user = editor},
    })
    if document == nil {
        ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), ui.Grow()}, align = {.CENTER, .CENTER}, direction = .TOP_TO_BOTTOM, gap = 10}})
        ui.UiTitle(ctx, "No layout is open")
        ui.UiLabelDim(ctx, "Open a source file of a project: its folder is searched for //ui:layout")
        if ui.UiButton(ctx, "Open...##start", {ui.Fixed(140), {}}) { RequestCommand(editor, .OPEN) }
        ui.ElementClose(ctx)
    }
    ui.ElementClose(ctx)
    ctx.last_id = id
    if document == nil || editor.interact || layoutNow(editor) == nil { return }
    if ui.UiDropHover(ctx, ADD_DRAG) {
        drag^ = {kind = .ADD}
        dropFind(editor, toCanvas(editor, mouse), nil)
        if _, dropped := ui.UiDropTarget(ctx, ADD_DRAG); dropped {
            if drag.parent != NODE_NONE { RequestInsertAt(editor, string(editor.adding[:]), drag.parent, drag.before) }
            drag^ = {}
        }
    } else if drag.kind == .ADD {
        drag^ = {}
    }
}

// Can the selected part be made wider or higher by hand?
@(private)
handlesShown :: proc(editor: ^Editor) -> (width: bool, height: bool) {
    part, ok := SelectedPart(editor)
    if !ok || editor.interact || part.type != ui.BoxStyle || editor.selection.depth == 0 || len(SelectionNodes(editor)) > 1 { return }
    if styleless(&editor.interpreter.document.nodes[SelectionNode(editor)]) {
        _, _, given := sizeArgument(editor)
        return given, given
    }
    return true, true
}

// The size of a widget without a style of its own is an argument of the call. False when it has none, or the program decides it.
@(private)
sizeArgument :: proc(editor: ^Editor) -> (about: Argument, size: ui.Size, ok: bool) {
    node: ^Node = &editor.interpreter.document.nodes[SelectionNode(editor)]
    if !styleless(node) { return }
    entry: ^Procedure = ProcedureOf(node)
    for place in 1 ..< ArgumentCount(entry) {
        about = ArgumentAt(entry, place)
        if about.type != ui.Size { continue }
        given: ^ast.Expr = ArgumentFind(node.call, place, about.name)
        ok = given == nil || LiteralInto(size, given)
        return
    }
    return
}

@(private)
handleRects :: proc(rect: ui.Rect) -> [3]ui.Rect {
    right, bottom: f32 = rect.x + rect.z, rect.y + rect.w
    half: f32 = HANDLE * 0.5
    return {{right - half, rect.y + rect.w * 0.5 - half, HANDLE, HANDLE}, {rect.x + rect.z * 0.5 - half, bottom - half, HANDLE, HANDLE}, {right - half, bottom - half, HANDLE, HANDLE}}
}

@(private)
handleAt :: proc(editor: ^Editor, mouse: ui.Vec2) -> DragKind {
    width, height := handlesShown(editor)
    rect, found := selectionRect(editor)
    if !found || (!width && !height) { return .NONE }
    kinds: [3]DragKind = {.WIDTH, .HEIGHT, .SIZE}
    #reverse for handle, i in handleRects(CanvasToWindow(editor, rect)) {
        if ui.RectContains({handle.x - 2, handle.y - 2, handle.z + 4, handle.w + 4}, mouse) { return kinds[i] }
    }
    return .NONE
}

// Where what is dragged (`dragged`: the elements that move, none for a new one) would go: the container under the pointer, and before which of its children
@(private)
dropFind :: proc(editor: ^Editor, point: ui.Vec2, dragged: []int) {
    document: ^Document = editor.interpreter.document
    drag: ^CanvasDrag = &editor.drag
    drag.parent, drag.before = NODE_NONE, NODE_NONE
    parent: int = LayoutFind(document, editor.interpreter.layout).root
    layer: i16 = min(i16)
    // the deepest container that is not dragged or inside of what is
    for owner, i in editor.interpreter.element_owners {
        if owner == NODE_NONE || i >= editor.canvas.element_count || document.nodes[owner].kind != .CONTAINER || elementOf(editor, owner) != i { continue }
        if nodesHold(document, dragged, owner) || !ui.RectContains(editor.canvas.elements[i].rect, point) { continue }
        // a window is over what comes after it
        if depth: i16 = elementLayer(&editor.canvas, i); depth >= layer { parent, layer = owner, depth }
    }
    horizontal: bool
    if element := elementOf(editor, parent); element != NODE_NONE { horizontal = editor.canvas.elements[element].decl.layout.direction == .LEFT_TO_RIGHT }
    drag.parent = parent
    children: [dynamic]DropChild = make([dynamic]DropChild, context.temp_allocator)
    for child := document.nodes[parent].first_child; child != NODE_NONE; child = document.nodes[child].next {
        if nodesHave(dragged, child) || document.nodes[child].kind == .OTHERWISE { continue }
        if rect, has := NodeRect(editor, child); has { append(&children, DropChild{child, rect}) }
    }
    if len(children) == 0 {
        outer, _ := NodeRect(editor, parent)
        drag.line = {outer.x + 4, outer.y + 4, 0, outer.w - 8} if horizontal else {outer.x + 4, outer.y + 4, outer.z - 8, 0}
        return
    }
    place, after := dropPlace(children[:], horizontal, point)
    if place < len(children) { drag.before = children[place].node }
    // behind the last one of a line the mark stays in that line
    rect: ui.Rect = children[place - 1 if after else place].rect
    if horizontal { drag.line = {rect.x + rect.z + 3 if after else rect.x - 3, rect.y, 0, rect.w} } else { drag.line = {rect.x, rect.y + rect.w + 3 if after else rect.y - 3, rect.z, 0} }
}

@(private)
DropChild :: struct { node: int, rect: ui.Rect }

// Before which of the children a point is (their count: behind all of them), and if that is behind the last one of its line. A container that wraps has several lines: in a row one
// starts where a child is not right of the one before it and under it, in a column where it is not under the one before it and right of it.
@(private)
dropPlace :: proc(children: []DropChild, horizontal: bool, point: ui.Vec2) -> (place: int, after: bool) {
    along, across: int = 0 if horizontal else 1, 1 if horizontal else 0
    first: int
    for first < len(children) {
        end: int = len(children)
        // where the line ends, across
        edge: f32 = children[first].rect[across] + children[first].rect[across + 2]
        for i in first + 1 ..< len(children) {
            rect, before: ui.Rect = children[i].rect, children[i - 1].rect
            if rect[along] < before[along] + before[along + 2] && rect[across] >= edge {
                end = i
                break
            }
            edge = max(edge, rect[across] + rect[across + 2])
        }
        if end == len(children) || point[across] < edge {
            for child, i in children[first:end] {
                center: ui.Vec2 = rectCenter(child.rect)
                if point[along] < center[along] { return first + i, false }
            }
            return end, true
        }
        first = end
    }
    return len(children), true
}

@(private)
outline :: proc(painter: ^ui_default.Painter, rect: ui.Rect, thickness: f32, color: ui.Color) {
    painter.fill_rect(painter, {rect.x, rect.y, rect.z, thickness}, color)
    painter.fill_rect(painter, {rect.x, rect.y + rect.w - thickness, rect.z, thickness}, color)
    painter.fill_rect(painter, {rect.x, rect.y + thickness, thickness, rect.w - 2 * thickness}, color)
    painter.fill_rect(painter, {rect.x + rect.z - thickness, rect.y + thickness, thickness, rect.w - 2 * thickness}, color)
}

@(private)
canvasMarks :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    editor: ^Editor = cast(^Editor)info.user
    painter: ^ui_default.Painter = ui_default.PainterOf(ctx)
    theme: ^ui_default.Theme = &painter.theme
    if editor.interpreter.document == nil { return }
    outline(painter, CanvasToWindow(editor, {-1 / editor.zoom, -1 / editor.zoom, editor.canvas_size.x + 2 / editor.zoom, editor.canvas_size.y + 2 / editor.zoom}), 1, theme.accent if editor.interact else theme.border)
    if editor.interact { return }
    if editor.hover_element != NODE_NONE && editor.hover_element < editor.canvas.element_count {
        outline(painter, CanvasToWindow(editor, editor.canvas.elements[editor.hover_element].rect), 1, {theme.accent.r, theme.accent.g, theme.accent.b, 150})
    }
    if editor.drag.kind == .ADD {
        dropMark(editor, painter)
        return
    }
    if editor.drag.kind == .FRAME {
        for node in selectionAll(editor) {
            if editor.selection.depth == 0 { break }
            if rect, found := NodeRect(editor, node); found { outline(painter, CanvasToWindow(editor, rect), 2, theme.accent) }
        }
        frame: ui.Rect = frameRect(editor.drag.start, ctx.input.mouse_position)
        painter.fill_rect(painter, frame, {theme.accent.r, theme.accent.g, theme.accent.b, 40})
        outline(painter, frame, 1, theme.accent)
        return
    }
    // while a number is changed nothing covers what it changes: a square line hides round corners
    if editor.number_typing != 0 || (ctx.active != 0 && ctx.active == editor.number_held && editor.number_dragged) { return }
    // the container of the selection, thin: what its alignment is about
    node: int = SelectionNode(editor)
    if node != NODE_NONE && editor.selection.depth > 0 {
        // the others of a selection of several
        for other in SelectionNodes(editor) {
            if other == node { continue }
            if rect, found := NodeRect(editor, other); found { outline(painter, CanvasToWindow(editor, rect), 2, theme.accent) }
        }
        if editor.selection.part_length > 0 {
            if rect, found := NodeRect(editor, node); found { outline(painter, CanvasToWindow(editor, rect), 1, {theme.accent.r, theme.accent.g, theme.accent.b, 110}) }
        }
        if rect, found := selectionRect(editor); found {
            shown: ui.Rect = CanvasToWindow(editor, rect)
            marginMark(editor, painter, rect)
            outline(painter, {shown.x - 1, shown.y - 1, shown.z + 2, shown.w + 2}, 2, theme.accent)
            // a line of the ground around it, else it is not seen on something with the accent color
            outline(painter, {shown.x - 2, shown.y - 2, shown.z + 4, shown.w + 4}, 1, theme.background)
            if editor.drag.kind == .MOVE { dropMark(editor, painter); return }
            if width, _ := handlesShown(editor); width {
                for handle in handleRects(shown) {
                    painter.fill_rect(painter, handle, theme.accent)
                    painter.fill_rect(painter, {handle.x + 1.5, handle.y + 1.5, handle.z - 3, handle.w - 3}, {255, 255, 255, 255})
                }
            }
            // its size under it
            size: f32 = ctx.style.metrics.font_size * 0.85
            text: string = fmt.tprintf("%.0f x %.0f", rect.z, rect.w)
            width: f32 = ui_default.TextWidth(painter, text, size) + 12
            tag: ui.Rect = {shown.x + shown.z * 0.5 - width * 0.5, shown.y + shown.w + 8, width, size + 6}
            painter.fill_rect(painter, tag, theme.accent)
            ui_default.TextCentered(painter, text, tag, size, theme.accent_text)
        }
    }
}

// The free room around the selection, tinted
@(private)
marginMark :: proc(editor: ^Editor, painter: ^ui_default.Painter, rect: ui.Rect) {
    part, ok := SelectedPart(editor)
    if !ok || part.element == NODE_NONE { return }
    margin: ui.Padding = editor.canvas.elements[part.element].decl.layout.margin
    margin = {max(margin.left, 0), max(margin.right, 0), max(margin.top, 0), max(margin.bottom, 0)}
    if margin == {} { return }
    color: ui.Color = painter.theme.warning
    color.a = 70
    width: f32 = rect.z + margin.left + margin.right
    painter.fill_rect(painter, CanvasToWindow(editor, {rect.x - margin.left, rect.y - margin.top, width, margin.top}), color)
    painter.fill_rect(painter, CanvasToWindow(editor, {rect.x - margin.left, rect.y + rect.w, width, margin.bottom}), color)
    painter.fill_rect(painter, CanvasToWindow(editor, {rect.x - margin.left, rect.y, margin.left, rect.w}), color)
    painter.fill_rect(painter, CanvasToWindow(editor, {rect.x + rect.z, rect.y, margin.right, rect.w}), color)
}

// Where a drop would put the dragged element
@(private)
dropMark :: proc(editor: ^Editor, painter: ^ui_default.Painter) {
    theme: ^ui_default.Theme = &painter.theme
    if editor.drag.parent != NODE_NONE {
        if rect, found := NodeRect(editor, editor.drag.parent); found { outline(painter, CanvasToWindow(editor, rect), 1, theme.success) }
        line: ui.Rect = CanvasToWindow(editor, editor.drag.line)
        painter.fill_rect(painter, {line.x - 1, line.y - 1, max(line.z, 0) + 3, max(line.w, 0) + 3}, theme.success)
    }
}
