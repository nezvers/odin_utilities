package ui_editor

// A theme gets another name, or goes away: everything in its package that names it changes with it. What cannot be changed here (a file of the program that is not open, code that is no section)
// is looked for first, and named to the person instead of being broken.

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:strings"

// The places of a name in a source, not in comments and texts. `dotted`: the ones behind a name and a dot (`themes.NightTheme`), else the ones that stand alone.
@(private)
wordsOf :: proc(source: string, name: string, dotted: bool = false) -> []Span {
    words: [dynamic]Span = make([dynamic]Span, context.temp_allocator)
    if !strings.contains(source, name) { return words[:] }
    scanner: tokenizer.Tokenizer
    tokenizer.init(&scanner, source, "", proc(pos: tokenizer.Pos, msg: string, args: ..any) {})
    last: [2]tokenizer.Token_Kind
    for {
        token: tokenizer.Token = tokenizer.scan(&scanner)
        if token.kind == .EOF { break }
        behind: bool = last[1] == .Period
        if token.kind == .Ident && token.text == name && behind == dotted && (!dotted || last[0] == .Ident) { append(&words, Span{token.pos.offset, token.pos.offset + len(token.text)}) }
        last = {last[1], token.kind}
    }
    return words[:]
}

@(private)
sectionNames :: proc(document: ^Document, node: ^Node, name: string) -> bool {
    if sectionName(node) != name { return false }
    _, alone := node.call.args[1].derived_expr.(^ast.Ident)
    return alone
}

// What stands in the way of a new name (`deleting` false) or of the end of a theme: the first use of it that would stay. `holder` is its file.
@(private)
ThemeHeldBy :: proc(project: ^Project, program: []ProgramFile, holder: ^Document, name: string, deleting: bool) -> (path: string, line: int, held: bool) {
    for document in project.documents {
        same: bool = samePackage(document.path, holder.path)
        search: for word in wordsOf(document.source, name, !same) {
            if same && !document.failed {
                if !deleting { continue }
                if theme := ThemeFind(document, name); theme != nil && word.end == theme.name_end { continue }
                for &node in document.nodes { if sectionNames(document, &node, name) && spanOf(node.call.args[1].expr_base) == word { continue search } }
            }
            return document.path, lineOf(document.source, word.start), true
        }
    }
    for file in program {
        for word in wordsOf(file.source, name, !samePackage(file.path, holder.path)) { return file.path, lineOf(file.source, word.start), true }
    }
    return
}

// The new name in one file: the theme itself, the sections, the default of the program
ThemeRename :: proc(document: ^Document, history: ^History, name: string, wanted: string) -> StructureError {
    changes: [dynamic]Change = make([dynamic]Change, context.temp_allocator)
    for word in wordsOf(document.source, name) { append(&changes, Change{word, wanted}) }
    return .NONE if ChangesApply(document, history, changes[:]) else .SOURCE
}

// Takes a theme out of one file: its sections go and their elements stay, with the theme around them. One step of the undo.
ThemeDelete :: proc(document: ^Document, history: ^History, name: string) -> (sections: int, error: StructureError) {
    from: int = history.done
    used: []string = importsUsed(document)
    next: for {
        for &node, i in document.nodes {
            if !sectionNames(document, &node, name) { continue }
            error = NodeUnwrap(document, history, i)
            if error != .NONE { break next }
            sections += 1
            continue next
        }
        break
    }
    if theme := ThemeFind(document, name); theme != nil && error == .NONE {
        span: Span = lineSpan(document, {theme.docs_start, theme.span.end})
        // one of the two empty lines around it
        rest: string = document.source[span.end:]
        if strings.has_prefix(rest, "\r\n") { span.end += 2 } else if strings.has_prefix(rest, "\n") { span.end += 1 } else if rest == "" {
            before: string = document.source[:span.start]
            if strings.has_suffix(before, "\r\n\r\n") { span.start -= 2 } else if strings.has_suffix(before, "\n\n") { span.start -= 1 }
        }
        if !SourceReplace(document, history, span, "") { error = .SOURCE }
    }
    if error == .NONE && history.done > from && !importsDrop(document, history, used) { error = .SOURCE }
    if error != .NONE {
        for history.done > from { Undo(document, history) }
        return 0, error
    }
    stepJoin(history, from)
    return
}

// ------------------------------------------------------------------------------------------------------------------------
// Imports: one that nothing uses any more is an error with -vet

@(private)
importName :: proc(declaration: ^ast.Import_Decl) -> string {
    if declaration.name.text != "" { return declaration.name.text }
    path: string = strings.trim(declaration.relpath.text, "\"`")
    return path[max(strings.last_index_byte(path, '/'), strings.last_index_byte(path, ':')) + 1:]
}

// Is an import used outside of its own line?
@(private)
importUsed :: proc(document: ^Document, declaration: ^ast.Import_Decl) -> bool {
    own: Span = spanOf(declaration.node)
    for word in wordsOf(document.source, importName(declaration)) { if word.start < own.start || word.start >= own.end { return true } }
    return false
}

// The names of the imports that are used, before an edit that may leave some without a use
@(private)
importsUsed :: proc(document: ^Document) -> []string {
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for statement in document.file.decls {
        if declaration, is_import := statement.derived_stmt.(^ast.Import_Decl); is_import && importUsed(document, declaration) { append(&names, strings.clone(importName(declaration), context.temp_allocator)) }
    }
    return names[:]
}

// Takes out the ones of `used` that lost their last use; the ones that had none before are the person's
@(private)
importsDrop :: proc(document: ^Document, history: ^History, used: []string) -> bool {
    for name in used {
        for statement in document.file.decls {
            declaration, is_import := statement.derived_stmt.(^ast.Import_Decl)
            if !is_import || importName(declaration) != name || importUsed(document, declaration) { continue }
            if !SourceReplace(document, history, lineSpan(document, spanOf(declaration.node)), "") { return false }
            break
        }
    }
    return true
}

// ------------------------------------------------------------------------------------------------------------------------
// What the buttons of the panel do, at the end of the frame: over all files, one step of the undo

@(private)
ThemeNaming :: enum u8 { NONE, COPY, RENAME }

// Is a name free in the package of a file? Says so when not.
@(private)
themeNameFree :: proc(editor: ^Editor, holder: ^Document, name: string) -> bool {
    for document in editor.project.documents {
        if samePackage(document.path, holder.path) && declared(document.source, name) { say(editor, "%s has a %s already", fileName(document.path), name, bad = true); return false }
    }
    for file in editor.program {
        if samePackage(file.path, holder.path) && declared(file.source, name) { say(editor, "%s has a %s already", fileName(file.path), name, bad = true); return false }
    }
    return true
}

@(private)
themeRenameRun :: proc(editor: ^Editor, wanted: string) {
    draft: ^ThemeDraft = &editor.project.draft
    holder, theme := ThemeIn(&editor.project, nil, draft.name)
    if theme == nil || themeChanged(editor) { return }
    if wanted == draft.name {
        editor.theme_naming = .NONE
        return
    }
    if !themeNameFree(editor, holder, wanted) { return }
    if path, line, held := ThemeHeldBy(&editor.project, editor.program[:], holder, draft.name, false); held {
        say(editor, "%s:%d names %s and is not changed from here: change it there first", fileName(path), line, draft.name, bad = true)
        return
    }
    if _, ok := themeEverywhere(editor, holder, draft.name, wanted); !ok { return }
    say(editor, "%s is %s now", draft.name, wanted)
    delete(draft.name)
    draft.name = strings.clone(wanted)
    editor.theme_naming = .NONE
}

@(private)
themeDeleteRun :: proc(editor: ^Editor) {
    draft: ^ThemeDraft = &editor.project.draft
    holder, theme := ThemeIn(&editor.project, nil, draft.name)
    if theme == nil || themeChanged(editor) || draft.name == ThemeDefaultName(&editor.project) { return }
    if path, line, held := ThemeHeldBy(&editor.project, editor.program[:], holder, draft.name, true); held {
        say(editor, "%s:%d still uses %s: change it there first", fileName(path), line, draft.name, bad = true)
        return
    }
    // the selection stays on its element: the sections go, the order of the rest is the same
    place: int = -1
    part: string
    if at := SelectionNode(editor); at != NODE_NONE {
        place = 0
        for &node in editor.interpreter.document.nodes[:at] { if !sectionNames(editor.interpreter.document, &node, draft.name) { place += 1 } }
        part = strings.clone(SelectionPart(editor), context.temp_allocator)
    }
    sections, ok := themeEverywhere(editor, holder, draft.name, "")
    if !ok { return }
    if place >= 0 {
        // the panel stays, with the theme of the program
        open: bool = editor.theme_open
        editor.theme_open = false
        SelectNode(editor, place, part)
        editor.theme_open = open
    }
    if sections == 0 { say(editor, "%s is deleted", draft.name) } else { say(editor, "%s is deleted, and %s got the theme around it", draft.name, counted(sections, "section")) }
    editor.theme_naming = .NONE
}

// A new name, or the end of the theme (""), in every file of its package. All of them or none.
@(private)
themeEverywhere :: proc(editor: ^Editor, holder: ^Document, name: string, wanted: string) -> (sections: int, ok: bool) {
    before: []int = stepsTake(editor)
    from: []int = make([]int, len(editor.files), context.temp_allocator)
    for &file, i in editor.files { from[i] = file.history.done }
    error: StructureError
    for document, i in editor.project.documents {
        if document.failed || !samePackage(document.path, holder.path) { continue }
        count: int
        if wanted != "" { error = ThemeRename(document, &editor.files[i].history, name, wanted) } else { count, error = ThemeDelete(document, &editor.files[i].history, name) }
        sections += count
        if error != .NONE { break }
    }
    if error != .NONE {
        for document, i in editor.project.documents { for editor.files[i].history.done > from[i] { Undo(document, &editor.files[i].history) } }
    }
    stepsNote(editor, before)
    sayError(editor, error)
    return sections, error == .NONE
}
