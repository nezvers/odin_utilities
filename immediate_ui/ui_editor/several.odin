package ui_editor

// A change in the inspector while several elements are selected: it is one of all that have such a value, as one step. Each keeps what the change is not about: when one side of a padding is
// changed, the other three stay as they are in every element.

import ui ".."
import ui_tree "../widgets/tree"
import "base:runtime"
import "core:reflect"
import "core:strings"

// The parts of another selected element that a change of the selected part is for
@(private)
OtherPart :: struct {
    alike: PartRef,             // the part of the same kind: the label of the other button
    outer: PartRef,             // its outer box: what a margin is for, whatever the element is
    has_alike, has_outer: bool,
}

// What one of the others gets. Made before the edit that goes on is taken back: then the canvas names styles that are gone.
@(private)
OtherEdit :: struct {
    node: int,
    part: PartRef,
    field: string,
    type: typeid,               // nil: the value is taken out
    bytes: [96]u8,
}

// Everything that is marked, also what is inside of another marked element. Memory of the frame.
@(private)
selectionAll :: proc(editor: ^Editor) -> []int {
    node: int = SelectionNode(editor)
    if node == NODE_NONE { return nil }
    found: [dynamic]int = make([dynamic]int, context.temp_allocator)
    // the rows of a source that changed in this frame name nodes that are gone
    if !editor.changed {
        marks: []ui_tree.TreeHandle = make([]ui_tree.TreeHandle, ui_tree.TREE_NODES, context.temp_allocator)
        for mark in marks[:ui_tree.TreeMarked(&editor.tree, marks)] {
            place: int = treeNodeOf(ui_tree.TreeGet(&editor.tree, mark))
            if place >= 0 && place < len(editor.interpreter.document.nodes) { append(&found, place) }
        }
    }
    if len(found) < 2 || !nodesHave(found[:], node) {
        clear(&found)
        append(&found, node)
    }
    return found[:]
}

// The tree is made anew after a change of the source: these rows are marked again then. Only for a change that leaves the elements where they are.
@(private)
marksKeep :: proc(editor: ^Editor) {
    // the rows are older than the source: what was noted before counts
    if editor.changed || editor.interpreter.document == nil { return }
    clear(&editor.marks_kept)
    nodes: []int = selectionAll(editor)
    if len(nodes) < 2 { return }
    for node in nodes { append(&editor.marks_kept, treeKey(editor.interpreter.document, node)) }
}

@(private)
marksBack :: proc(editor: ^Editor) {
    if len(editor.marks_kept) == 0 { return }
    document: ^Document = editor.interpreter.document
    marks: map[ui.Id]bool = make(map[ui.Id]bool, len(editor.marks_kept), context.temp_allocator)
    for key in editor.marks_kept { marks[key] = true }
    clear(&editor.marks_kept)
    for at := editor.tree.first; at != {}; {
        row: ^ui_tree.TreeNode = ui_tree.TreeGet(&editor.tree, at)
        if marks[treeKey(document, treeNodeOf(row))] { row.marked = true }
        // in the order of the rows
        next: ui_tree.TreeHandle = row.first_child
        for next == {} && row != nil {
            next = row.next
            if next == {} { row = ui_tree.TreeGet(&editor.tree, row.parent) }
        }
        at = next
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The parts of the others

// The others of the selection that have a part a change of `part` can be for. None while a shared style is what is changed: that is one of all anyway.
@(private)
othersOf :: proc(editor: ^Editor, part: ^PartRef) -> []OtherPart {
    if editor.shared { return nil }
    nodes: []int = selectionAll(editor)
    if len(nodes) < 2 { return nil }
    selected: int = SelectionNode(editor)
    others: [dynamic]OtherPart = make([dynamic]OtherPart, 0, len(nodes), context.temp_allocator)
    for node in nodes {
        if node == selected { continue }
        other: OtherPart
        other.outer, other.has_outer = nodePart(editor, node, "")
        if !other.has_outer { other.outer, other.has_outer = nodePartUnseen(editor, node) }
        if !other.has_outer { continue }
        // the same part of a widget of the same kind, else the first one of the type: a text and the label of a button
        path, has := "", other.outer.type == part.type
        if !has || other.outer.widget_type == part.widget_type {
            paths: [dynamic]string = make([dynamic]string, context.temp_allocator)
            partPaths(type_info_of(other.outer.widget_type), "", &paths)
            first: bool = true
            for candidate in paths {
                if partType(other.outer.widget_type, candidate) != part.type { continue }
                if first || candidate == part.path { path, has, first = candidate, true, false }
            }
        }
        if has {
            other.alike = other.outer
            if path != other.outer.path || other.outer.type != part.type {
                found: bool
                other.alike, found = nodePart(editor, node, path)
                if !found || other.alike.path != path { other.alike = {from = other.outer.from, element = NODE_NONE, type = part.type, path = path, widget_type = other.outer.widget_type, style_name = other.outer.style_name} }
            }
            other.has_alike = true
        }
        append(&others, other)
    }
    return others[:]
}

@(private)
partType :: proc(widget_type: typeid, path: string) -> typeid {
    if path == "" { return widget_type }
    at: ^runtime.Type_Info = type_info_of(widget_type)
    rest: string = path
    for name in strings.split_iterator(&rest, ".") {
        field: reflect.Struct_Field = reflect.struct_field_by_name(at.id, name)
        if field.type == nil { return nil }
        at = field.type
    }
    return at.id
}

// An element that is not on the canvas now (its condition is false): what its call says
@(private)
nodePartUnseen :: proc(editor: ^Editor, node: int) -> (part: PartRef, ok: bool) {
    called: ^Node = &editor.interpreter.document.nodes[node]
    entry: ^Procedure = ProcedureOf(called)
    if entry == nil || entry.style == nil { return }
    part = {from = {editor.interpreter.document, node}, element = NODE_NONE, type = entry.style, widget_type = entry.style, style_name = CallStyleName(called)}
    paths: [dynamic]string = make([dynamic]string, context.temp_allocator)
    partPaths(type_info_of(entry.style), "", &paths)
    if len(paths) == 0 { return }
    part.path, part.type = paths[0], partType(entry.style, paths[0])
    if style, has := editor.interpreter.styles[part.style_name]; has { part.own = ValueAt(style, part.path).data }
    return part, true
}

// Which part of another element a field is for. nil when it has none with such a field.
@(private)
otherFor :: proc(editor: ^Editor, other: ^OtherPart, part: ^PartRef, field: string) -> ^PartRef {
    switch field {
    case "margin", "auto_margin", "align_self", "width", "height", "opacity":
        // what is said about the place of a whole element is for the whole of the others
        own, found := nodePart(editor, SelectionNode(editor), "")
        if found && own.path == part.path && own.type == part.type { return &other.outer if other.has_outer && partHas(other.outer.type, field) else nil }
    }
    return &other.alike if other.has_alike else nil
}

@(private)
partHas :: proc(type: typeid, field: string) -> bool { return reflect.struct_field_by_name(type, field).type != nil }

// How the others have a field: is it set in one of them, and is it the same in all? What nobody set is the same.
@(private)
othersRead :: proc(editor: ^Editor, part: ^PartRef, field: string) -> (own: bool, mixed: bool) {
    all: string = fourField(field)
    mine, origin := PropertyRead(part, field)
    mine_four: [4]f32
    if all != "" { mine_four, _, origin = PropertyReadFour(part, all) }
    own = origin == .OWN
    for &other in editor.others {
        theirs: ^PartRef = otherFor(editor, &other, part, field)
        if theirs == nil { continue }
        if all != "" {
            four, _, from := PropertyReadFour(theirs, all)
            if from == .OWN { own = true }
            if four != mine_four || (from == .DEFAULT) != (origin == .DEFAULT) { mixed = true }
            continue
        }
        value, from := PropertyRead(theirs, field)
        if from == .OWN { own = true }
        if value.id != mine.id || (from == .DEFAULT) != (origin == .DEFAULT) || runtime.memory_compare(value.data, mine.data, type_info_of(mine.id).size) != 0 { mixed = true }
    }
    return
}

// "radius" for both of the fields a radius can be in, "" for a field that has no twin
@(private)
fourField :: proc(field: string) -> string {
    switch field {
    case "radius", "radii": return "radius"
    case "border_width", "border_widths": return "border_width"
    }
    return ""
}

// ------------------------------------------------------------------------------------------------------------------------
// The edit

// What each of the others gets of an edit of the selected part
@(private)
othersEdit :: proc(editor: ^Editor, edit: ^Edit, part: ^PartRef) -> []OtherEdit {
    others: []OtherPart = othersOf(editor, part)
    edits: [dynamic]OtherEdit = make([dynamic]OtherEdit, 0, len(others), context.temp_allocator)
    for &other in others {
        theirs: ^PartRef = otherFor(editor, &other, part, "align_x" if edit.field == "align_both" else edit.field)
        if theirs == nil { continue }
        wanted: OtherEdit = {node = theirs.from.node, part = theirs^, field = edit.field, type = edit.type if edit.kind == .PROPERTY else nil, bytes = edit.bytes}
        if edit.side > 0 { sideTake(editor, edit, &wanted) }
        if wanted.type == nil {
            // only where it is set: a row would become a box for nothing
            style: any = {theirs.own, theirs.type}
            if !setIn(style, wanted.field) {
                twin: string = twinField(wanted.field)
                if twin == "" || !setIn(style, twin) { continue }
                wanted.field = twin
            }
        }
        append(&edits, wanted)
    }
    return edits[:]
}

// One side (or corner) was changed: the others keep the rest of theirs
@(private)
sideTake :: proc(editor: ^Editor, edit: ^Edit, wanted: ^OtherEdit) {
    side: int = edit.side - 1
    if edit.field == "auto_margin" {
        held, _ := PropertyRead(&wanted.part, "auto_margin")
        edges: ui.PartEdges = held.(ui.PartEdges) or_else {}
        given: ui.PartEdges = (cast(^ui.PartEdges)&edit.bytes)^ if edit.kind == .PROPERTY else {}
        one: ui.PartEdges = {AUTO_SIDES[side]}
        edges = edges - one + (given & one)
        wanted.type = nil
        if edges != {} { otherGive(wanted, edges) }
        return
    }
    number: f32
    switch edit.type {
    case f32: number = (cast(^f32)&edit.bytes)^
    case ui.Padding, ui.PartCorners: number = (cast(^[4]f32)&edit.bytes)[side]
    case: return
    }
    all: string = fourField(edit.field)
    if all == "" {
        sides, _, _ := sidesShown(editor, &wanted.part, edit.field)
        numbers: [4]f32 = transmute([4]f32)sides
        numbers[side] = number
        otherGive(wanted, transmute(ui.Padding)numbers)
        return
    }
    numbers, _, _, _ := fourShown(editor, &wanted.part, all)
    numbers[side] = number
    if numbers == numbers[0] {
        wanted.field = all
        otherGive(wanted, numbers[0])
    } else if all == "radius" {
        wanted.field = "radii"
        otherGive(wanted, transmute(ui.PartCorners)numbers)
    } else {
        wanted.field = "border_widths"
        otherGive(wanted, transmute(ui.Padding)numbers)
    }
}

@(private)
otherGive :: proc(wanted: ^OtherEdit, value: any) {
    wanted.type = value.id
    wanted.bytes = {}
    runtime.mem_copy(&wanted.bytes, value.data, type_info_of(value.id).size)
}

// Sets or takes out a property of the selected part and of the others, all or nothing
@(private)
propertyApplyAll :: proc(editor: ^Editor, layout_name: string, node: int, part: PartRef, field: string, value: any, others: []OtherEdit) -> StructureError {
    if len(others) == 0 { return propertyApply(editor, layout_name, node, part, field, value) }
    document: ^Document = editor.interpreter.document
    starts: []int = make([]int, len(editor.files), context.temp_allocator)
    for &file, i in editor.files { starts[i] = file.history.done }
    // a style that several of them share is changed once
    Changed :: struct { style_name, path: string }
    changed: [dynamic]Changed = make([dynamic]Changed, context.temp_allocator)
    note :: proc(document: ^Document, changed: ^[dynamic]Changed, node: int, path: string) -> bool {
        style_name: string = CallStyleName(&document.nodes[node])
        if style_name == "" { return true }
        for one in changed { if one.style_name == style_name && one.path == path { return false } }
        append(changed, Changed{strings.clone(style_name, context.temp_allocator), path})
        return true
    }
    error: StructureError
    // the one that is shown may have nothing to take out while another has
    if value != nil || setIn({part.own, part.type}, field) {
        note(document, &changed, node, part.path)
        error = propertyApply(editor, layout_name, node, part, field, value)
    }
    for &other in others {
        if error != .NONE { break }
        if !note(document, &changed, other.node, other.part.path) { continue }
        given: any = {&other.bytes, other.type} if other.type != nil else nil
        error = propertyApply(editor, layout_name, other.node, other.part, other.field, given)
    }
    for &file, i in editor.files {
        if error != .NONE {
            for file.history.done > starts[i] { Undo(editor.project.documents[i], &file.history) }
        } else {
            stepJoin(&file.history, starts[i])
        }
    }
    return error
}

// ------------------------------------------------------------------------------------------------------------------------
// Arguments

// Is a change of an argument one of all? Not of what tells an element apart: its name, its text, its field of the state, which choice of several it is.
@(private)
argumentForAll :: proc(about: Argument) -> bool {
    switch about.type {
    case bool, f32, ui.Size: return true
    case int: return about.name != "option"
    case string: return about.name == "format"
    }
    return reflect.is_enum(type_info_of(about.type))
}

// The same argument of another element. False when its proc has none.
@(private)
argumentAlike :: proc(node: ^Node, about: Argument) -> (Argument, bool) {
    entry: ^Procedure = ProcedureOf(node)
    for place in 1 ..< ArgumentCount(entry) {
        other: Argument = ArgumentAt(entry, place)
        if other.name == about.name && other.type == about.type && !other.ignored { return other, true }
    }
    return {}, false
}

// Is the argument the same in all selected elements, as it is written?
@(private)
argumentMixed :: proc(editor: ^Editor, about: Argument) -> bool {
    if !argumentForAll(about) { return false }
    document: ^Document = editor.interpreter.document
    nodes: []int = selectionAll(editor)
    if len(nodes) < 2 { return false }
    text :: proc(document: ^Document, node: int, about: Argument) -> string {
        value := ArgumentFind(document.nodes[node].call, about.place, about.name)
        return SpanText(document, spanOf(value.expr_base)) if value != nil else about.default
    }
    mine: string = text(document, SelectionNode(editor), about)
    for node in nodes {
        if other, has := argumentAlike(&document.nodes[node], about); has && text(document, node, other) != mine { return true }
    }
    return false
}

// Gives an argument to all selected elements that have it (`text` nil: takes it out), as one step. `size`, `side`: only the width (1) or the height (2) is changed.
@(private)
argumentApplyAll :: proc(editor: ^Editor, document: ^Document, history: ^History, node: int, nodes: []int, edit: ^Edit) -> StructureError {
    remove: bool = edit.kind == .ARGUMENT_RESET
    about, known := Argument{}, false
    entry: ^Procedure = ProcedureOf(&document.nodes[node])
    for place in 1 ..< ArgumentCount(entry) { if one := ArgumentAt(entry, place); one.name == edit.field { about, known = one, true } }
    start: int = history.done
    // the one that is shown may leave out what another has
    has_mine: bool = document.nodes[node].call != nil && ArgumentFind(document.nodes[node].call, about.place if known else edit.place, edit.field) != nil
    several: bool = known && len(nodes) > 1 && argumentForAll(about)
    error: StructureError
    if !remove { error = ArgumentSet(document, history, node, edit.place, edit.field, edit.text) } else if has_mine || !several { error = ArgumentTakeOut(document, history, node, edit.field) }
    if several {
        for one in nodes {
            if error != .NONE { break }
            other, has := argumentAlike(&document.nodes[one], about)
            if one == node || !has { continue }
            value := ArgumentFind(document.nodes[one].call, other.place, other.name)
            text: string = edit.text
            out: bool = remove
            if edit.side > 0 {
                theirs: ui.Size
                if value == nil || LiteralInto(theirs, value) {
                    given: ^ui.Size = cast(^ui.Size)&edit.bytes
                    if edit.side == 1 { theirs.width = given.width } else { theirs.height = given.height }
                    text, out = sizeSource(theirs, libraryName(document)), other.optional && theirs == {}
                }
            }
            if !out { error = ArgumentSet(document, history, one, other.place, other.name, text) } else if value != nil { error = ArgumentTakeOut(document, history, one, other.name) }
        }
    }
    if error != .NONE { for history.done > start { Undo(document, history) } } else { stepJoin(history, start) }
    return error
}
