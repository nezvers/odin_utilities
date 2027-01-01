package ui_editor

// One style for several elements, as a class of a web page: they are changed together from then on, also when only one of them is selected. And the way back: a style of their own for some of the
// elements that share one.

import "core:fmt"
import "core:odin/tokenizer"
import "core:strings"

// The selected elements that can have the same style as the one that is shown
@(private)
StyleGroup :: struct {
    nodes: []int,               // the shown one first
    style_name: string,         // the one they would all get: of the shown one, else of the first that has one. "": none of them has one, a new one is made
    same: bool,                 // they have it already
    alike: []int,               // the ones that have the style of the shown one now, with it
}

// False when nothing of that kind is selected. Memory of the frame.
@(private)
styleGroup :: proc(editor: ^Editor) -> (group: StyleGroup, ok: bool) {
    document: ^Document = editor.interpreter.document
    shown: int = SelectionNode(editor)
    if document == nil || shown == NODE_NONE { return }
    entry: ^Procedure = ProcedureOf(&document.nodes[shown])
    if entry == nil || entry.style == nil || !styleIsOurs(&editor.project, document, shown) { return }
    mine: string = CallStyleName(&document.nodes[shown])
    nodes: [dynamic]int = make([dynamic]int, context.temp_allocator)
    alike: [dynamic]int = make([dynamic]int, context.temp_allocator)
    append(&nodes, shown)
    append(&alike, shown)
    group.style_name, group.same = mine, mine != ""
    for node in selectionAll(editor) {
        other: ^Procedure = ProcedureOf(&document.nodes[node])
        if node == shown || other == nil || other.style != entry.style || !styleIsOurs(&editor.project, document, node) { continue }
        append(&nodes, node)
        theirs: string = CallStyleName(&document.nodes[node])
        if theirs == mine { append(&alike, node) } else { group.same = false }
        if group.style_name == "" { group.style_name = theirs }
    }
    group.nodes, group.alike = nodes[:], alike[:]
    return group, true
}

// Has the call no style, or one that is a constant of the source? What the program decides (`&s.look`) is not taken away.
@(private)
styleIsOurs :: proc(project: ^Project, document: ^Document, node: int) -> bool {
    entry: ^Procedure = ProcedureOf(&document.nodes[node])
    if ArgumentFind(document.nodes[node].call, entry.style_argument, "style") == nil { return true }
    _, style := StyleIn(project, document, CallStyleName(&document.nodes[node]))
    return style != nil
}

// Gives all of them the style `style_name`, "": a new one that is empty. With `drop` the styles they had go when nothing names them any more. One step in each file.
@(private)
StyleShare :: proc(editor: ^Editor, document: ^Document, layout_name: string, nodes: []int, style_name: string, drop: bool = true) -> StructureError {
    starts: []int = historiesTake(editor)
    history: ^History = &editor.files[fileOf(editor, document)].history
    given: string = strings.clone(style_name, context.temp_allocator)       // the edits free the names of the source
    had: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for node in nodes { if name := CallStyleName(&document.nodes[node]); name != "" && name != given { append(&had, strings.clone(name, context.temp_allocator)) } }
    error: StructureError
    if given == "" {
        // not the name of one of them: it is of all
        given, error = NodeStyleOwn(document, history, LayoutFind(document, layout_name), nodes[0], called = styleNameApart(editor, document, strings.trim_prefix(ProcedureOf(&document.nodes[nodes[0]]).name, "Ui")))
    }
    if error == .NONE { error = styleGive(document, history, nodes, given) }
    if error == .NONE && drop { for name in had { styleDropUnused(editor, document, name) } }
    historiesEnd(editor, starts, error)
    return error
}

// Gives them one new style, a copy of the one they have now
@(private)
StyleSplit :: proc(editor: ^Editor, document: ^Document, layout_name: string, nodes: []int) -> StructureError {
    starts: []int = historiesTake(editor)
    history: ^History = &editor.files[fileOf(editor, document)].history
    fields: string
    holder, now := StyleIn(&editor.project, document, CallStyleName(&document.nodes[nodes[0]]))
    if now != nil && holder != document {
        // what it says is written with the name the library has in that file
        if libraryName(holder) != libraryName(document) { return .OTHER_FILE }
        fields = strings.clone(holder.source[now.literal.open.offset + 1:now.literal.close.offset], context.temp_allocator)
    }
    first: ^Node = &document.nodes[nodes[0]]
    called: string = styleNameApart(editor, document, first.name if first.name != "" else strings.trim_prefix(ProcedureOf(first).name, "Ui"))
    style_name, error := NodeStyleOwn(document, history, LayoutFind(document, layout_name), nodes[0], fields, called = called)
    if error == .NONE && len(nodes) > 1 { error = styleGive(document, history, nodes[1:], style_name) }
    historiesEnd(editor, starts, error)
    return error
}

// A name that no file has: the files of a package share their names
@(private)
styleNameApart :: proc(editor: ^Editor, document: ^Document, wanted: string) -> string {
    first: string = styleNameFree(document, wanted)
    candidate: string = first
    taken :: proc(editor: ^Editor, name: string) -> bool {
        for document in editor.project.documents { if wordIn(document.source, name) { return true } }
        for file in editor.program { if wordIn(file.source, name) { return true } }
        return false
    }
    for i := 2; taken(editor, candidate); i += 1 { candidate = fmt.tprintf("%s_%d", first, i) }
    return candidate
}

@(private)
styleGive :: proc(document: ^Document, history: ^History, nodes: []int, style_name: string) -> StructureError {
    changes: [dynamic]Change = make([dynamic]Change, context.temp_allocator)
    use: string = strings.concatenate({"&", style_name}, context.temp_allocator)
    for node in nodes {
        if CallStyleName(&document.nodes[node]) == style_name { continue }
        change, ok := argumentChange(document, node, ProcedureOf(&document.nodes[node]).style_argument, "style", use)
        if !ok { return .NOT_POSSIBLE }
        append(&changes, change)
    }
    if len(changes) == 0 { return .NONE }
    return .NONE if ChangesApply(document, history, changes[:]) else .SOURCE
}

// Takes a style out of the source when no call has it and no other code names it, the program included
@(private)
styleDropUnused :: proc(editor: ^Editor, near: ^Document, style_name: string) {
    holder, style := StyleIn(&editor.project, near, style_name)
    if style == nil { return }
    qualified: string = strings.concatenate({".", style_name}, context.temp_allocator)      // from another package
    named :: proc(source: string, name: string, qualified: string) -> bool { return wordIn(source, name) || strings.contains(source, qualified) }
    if named(holder.source[:style.span.start], style_name, qualified) || named(holder.source[style.span.end:], style_name, qualified) { return }
    for document in editor.project.documents { if document != holder && named(document.source, style_name, qualified) { return } }
    for file in editor.program { if named(file.source, style_name, qualified) { return } }
    styleTakeAway(editor, holder, style_name)
}

// The style, and an import that only it used
@(private)
styleTakeAway :: proc(editor: ^Editor, holder: ^Document, style_name: string) -> StructureError {
    history: ^History = &editor.files[fileOf(editor, holder)].history
    used: []string = importsUsed(holder)
    if error := StyleRemove(holder, history, style_name); error != .NONE { return error }
    return .NONE if importsDrop(holder, history, used) else .SOURCE
}

// Does nothing name the style but its declaration: no element, no other style or code of its package, the program included, and no other package (`login.CARD`)? A comment does not count.
@(private)
styleUnused :: proc(editor: ^Editor, holder: ^Document, style: ^StyleValue) -> bool {
    if holder.failed { return false }
    for document in editor.project.documents {
        for word in wordsOf(document.source, style.name, !samePackage(document.path, holder.path)) {
            if document != holder || word.start != style.span.start { return false }
        }
    }
    for file in editor.program { if len(wordsOf(file.source, style.name, !samePackage(file.path, holder.path))) > 0 { return false } }
    return true
}

// The styles of the package that nothing uses, of one kind or (nil) of all. Memory of the frame. It reads every source: for a list that is open, not for every frame.
@(private)
stylesUnused :: proc(editor: ^Editor, near: ^Document, type: typeid) -> []string {
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    wanted: string = fmt.tprint(type)
    for document in editor.project.documents {
        if !samePackage(document.path, near.path) { continue }
        for &style in document.styles { if (type == nil || style.type == wanted) && styleUnused(editor, document, &style) { append(&names, style.name) } }
    }
    return names[:]
}

// Deletes styles that nothing uses, `names` with spaces between them: one step of the undo. One that is used by now stays.
@(private)
styleDeleteRun :: proc(editor: ^Editor, names: string) {
    near: ^Document = editor.interpreter.document
    if near == nil { return }
    marksKeep(editor)
    first_step: int = editor.steps_done
    before: []int = stepsTake(editor)
    starts: []int = historiesTake(editor)
    error: StructureError
    count: int
    last: string
    for name in strings.fields(names, context.temp_allocator) {
        holder, style := StyleIn(&editor.project, near, name)
        if style == nil || !samePackage(holder.path, near.path) || !styleUnused(editor, holder, style) { continue }
        error = styleTakeAway(editor, holder, name)
        if error != .NONE { break }
        count += 1
        last = name
    }
    historiesEnd(editor, starts, error)
    stepsNote(editor, before)
    sayError(editor, error)
    if error != .NONE || count == 0 { return }
    for &step in editor.steps[first_step:editor.steps_done] { step.kept = true }
    if count == 1 { say(editor, "%s is deleted", last) } else { say(editor, "%d styles are deleted", count) }
}

// ------------------------------------------------------------------------------------------------------------------------
// Chosen by its name, and given another one

// The styles an element can have: the ones of its kind in the package of its file, the file itself first. Memory of the frame.
@(private)
stylesFor :: proc(editor: ^Editor, near: ^Document, type: typeid) -> []string {
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    wanted: string = fmt.tprint(type)
    take :: proc(names: ^[dynamic]string, document: ^Document, type: string) { for style in document.styles { if style.type == type { append(names, style.name) } } }
    take(&names, near, wanted)
    for document in editor.project.documents { if document != near && samePackage(document.path, near.path) { take(&names, document, wanted) } }
    return names[:]
}

// The elements have no style of their own any more: they look as all of their kind
@(private)
StyleTakeOut :: proc(document: ^Document, history: ^History, nodes: []int) -> StructureError {
    start: int = history.done
    error: StructureError
    for node in nodes {
        if CallStyleName(&document.nodes[node]) == "" { continue }
        error = ArgumentTakeOut(document, history, node, "style")
        if error != .NONE { break }
    }
    if error == .NONE { stepJoin(history, start) } else { for history.done > start { Undo(document, history) } }
    return error
}

// The name a typed text means: "primary button" is PRIMARY_BUTTON, a word with letters of both sizes stays as it is. "" when it cannot be a name.
StyleNameOf :: proc(text: string) -> string {
    trimmed: string = strings.trim_space(text)
    if trimmed == "" || (trimmed[0] >= '0' && trimmed[0] <= '9') { return "" }
    name: []u8 = make([]u8, len(trimmed), context.temp_allocator)
    upper, apart: bool
    for letter, i in transmute([]u8)trimmed {
        switch letter {
        case 'A' ..= 'Z': upper = true
        case 'a' ..= 'z', '0' ..= '9', '_':
        case ' ', '-': apart = true
        case: return ""
        }
        name[i] = '_' if letter == ' ' || letter == '-' else letter
    }
    return string(name) if upper && !apart else strings.to_upper(string(name), context.temp_allocator)
}

// The first place that has the name of a style and is none of the forms a style is used in (`&CARD`, `CARD.gap`, its declaration): a field or a choice of an enum may have the same name
@(private)
styleWordApart :: proc(document: ^Document, name: string) -> (at: int, found: bool) {
    last, word: tokenizer.Token
    scanner: tokenizer.Tokenizer
    tokenizer.init(&scanner, document.source, "", proc(pos: tokenizer.Pos, msg: string, args: ..any) {})
    style: ^StyleValue = StyleFind(document, name)
    for {
        token: tokenizer.Token = tokenizer.scan(&scanner)
        if word.text != "" && token.kind != .Period { return word.pos.offset, true }
        if token.kind == .EOF { return }
        word = {}
        declaration: bool = style != nil && token.pos.offset == style.span.start
        if token.kind == .Ident && token.text == name && last.kind != .And && last.kind != .Period && !declaration { word = token }
        last = token
    }
}

@(private)
styleRenameRun :: proc(editor: ^Editor, typed: string) {
    node: int = SelectionNode(editor)
    if node == NODE_NONE { return }
    name: string = strings.clone(CallStyleName(&editor.interpreter.document.nodes[node]), context.temp_allocator)
    holder, style := StyleIn(&editor.project, editor.interpreter.document, name)
    wanted: string = StyleNameOf(typed)
    if style == nil || wanted == "" { return }
    if wanted == name {
        editor.style_naming = 0
        return
    }
    // also as the name of something inside of a proc: it would hide the style there
    for document in editor.project.documents { if samePackage(document.path, holder.path) && len(wordsOf(document.source, wanted)) > 0 { say(editor, "%s has a %s already", fileName(document.path), wanted, bad = true); return } }
    for file in editor.program { if samePackage(file.path, holder.path) && len(wordsOf(file.source, wanted)) > 0 { say(editor, "%s has a %s already", fileName(file.path), wanted, bad = true); return } }
    path, line, held := ThemeHeldBy(&editor.project, editor.program[:], holder, name, false)
    if !held {
        for document in editor.project.documents {
            if document.failed || !samePackage(document.path, holder.path) { continue }
            if at, apart := styleWordApart(document, name); apart { path, line, held = document.path, lineOf(document.source, at), true; break }
        }
    }
    if held {
        say(editor, "%s:%d names %s and is not changed from here: change it there first", fileName(path), line, name, bad = true)
        return
    }
    marksKeep(editor)
    first_step: int = editor.steps_done
    if _, ok := themeEverywhere(editor, holder, name, wanted); !ok { return }
    for &step in editor.steps[first_step:editor.steps_done] { step.kept = true }
    say(editor, "%s is %s now", name, wanted)
    editor.style_naming = 0
}

// ------------------------------------------------------------------------------------------------------------------------
// An edit that reaches into several files, all or nothing

@(private)
historiesTake :: proc(editor: ^Editor) -> []int {
    starts: []int = make([]int, len(editor.files), context.temp_allocator)
    for &file, i in editor.files { starts[i] = file.history.done }
    return starts
}

@(private)
historiesEnd :: proc(editor: ^Editor, starts: []int, error: StructureError) {
    for &file, i in editor.files {
        if error == .NONE {
            stepJoin(&file.history, starts[i])
        } else {
            for file.history.done > starts[i] { Undo(editor.project.documents[i], &file.history) }
        }
    }
}
