package ui_editor

// Edits of the source: a range of bytes replaced by a text, so comments and the form of everything else stay as the person wrote them. Every edit is kept with what it replaced.

import "core:odin/ast"
import "core:strings"

Patch :: struct {
    start: int,
    removed: string,
    added: string,
    joined: bool,           // one step with the patch before it
}

History :: struct {
    patches: [dynamic]Patch,
    done: int,                  // how many of them are in the source; the rest were undone
    place: int,                 // where the last edit of the structure put its statements: what the editor selects
}

HistoryFree :: proc(history: ^History) {
    for patch in history.patches {
        delete(patch.removed)
        delete(patch.added)
    }
    delete(history.patches)
    history^ = {}
}

// Replaces the bytes of a span. An edit that leaves a source that does not parse is taken back: false, and nothing changed.
SourceReplace :: proc(document: ^Document, history: ^History, span: Span, text: string) -> bool {
    patch: Patch = {start = span.start, removed = strings.clone(document.source[span.start:span.end]), added = strings.clone(text)}
    if !sourceApply(document, patch.start, len(patch.removed), patch.added) {
        sourceApply(document, patch.start, len(patch.added), patch.removed)
        delete(patch.removed)
        delete(patch.added)
        return false
    }
    // what was undone cannot be done again after a new edit
    for undone in history.patches[history.done:] {
        delete(undone.removed)
        delete(undone.added)
    }
    resize(&history.patches, history.done)
    append(&history.patches, patch)
    history.done += 1
    return true
}

Undo :: proc(document: ^Document, history: ^History) -> bool {
    if history.done == 0 { return false }
    for {
        history.done -= 1
        patch: Patch = history.patches[history.done]
        if !sourceApply(document, patch.start, len(patch.added), patch.removed) { return false }
        if !patch.joined || history.done == 0 { return true }
    }
}

Redo :: proc(document: ^Document, history: ^History) -> bool {
    if history.done == len(history.patches) { return false }
    for {
        patch: Patch = history.patches[history.done]
        history.done += 1
        if !sourceApply(document, patch.start, len(patch.removed), patch.added) { return false }
        if history.done == len(history.patches) || !history.patches[history.done].joined { return true }
    }
}

@(private)
sourceApply :: proc(document: ^Document, start: int, length: int, text: string) -> bool {
    changed: string = strings.concatenate({document.source[:start], text, document.source[start + length:]})
    path: string = strings.clone(document.path)
    defer {
        delete(changed)
        delete(path)
    }
    return DocumentRead(document, path, changed)
}

// ------------------------------------------------------------------------------------------------------------------------
// Fields of a style: a path is "gap", "box.fill" or "box.states.HOVER.fill"

// The expression a style gives a field, nil when it does not set it (the value is inherited). The deepest literal on the way and how much of the path it covers come with it.
StyleField :: proc(style: ^StyleValue, path: string) -> (value: ^ast.Expr, inside: ^ast.Comp_Lit, rest: string) {
    inside, rest = style.literal, path
    for {
        head: string = rest
        tail: string
        if dot := strings.index_byte(rest, '.'); dot >= 0 { head, tail = rest[:dot], rest[dot + 1:] }
        pair: ^ast.Field_Value = literalField(inside, head)
        if pair == nil { return nil, inside, rest }
        if tail == "" { return pair.value, inside, "" }
        next, is_literal := pair.value.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return nil, inside, rest }
        inside, rest = next, tail
    }
}

@(private)
literalField :: proc(literal: ^ast.Comp_Lit, name: string) -> ^ast.Field_Value {
    for element in literal.elems {
        pair, is_pair := element.derived_expr.(^ast.Field_Value)
        if !is_pair { continue }
        if lastName(pair.field) == name { return pair }
        if implicit, is_implicit := pair.field.derived_expr.(^ast.Implicit_Selector_Expr); is_implicit && implicit.field.name == name { return pair }
    }
    return nil
}

// Sets a field of a style to a text of Odin source ("12", "{role = .ACCENT}", ".HORIZONTAL"). A field that was inherited is added to the literal.
StyleSet :: proc(document: ^Document, history: ^History, style_name: string, path: string, text: string) -> bool {
    style: ^StyleValue = StyleFind(document, style_name)
    if style == nil { return false }
    value, inside, rest := StyleField(style, path)
    if value != nil { return SourceReplace(document, history, spanOf(value.expr_base), text) }

    // "box.fill" with no "box" yet becomes "box = {fill = ...}"
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    depth: int
    for part in strings.split(rest, ".", context.temp_allocator) {
        if depth > 0 { strings.write_string(&builder, "{") }
        // the states are a list by the names of an enum: `states = #partial {.HOVER = {...}}`
        if stateName(part) { strings.write_string(&builder, ".") }
        strings.write_string(&builder, part)
        strings.write_string(&builder, " = ")
        if part == "states" { strings.write_string(&builder, "#partial ") }
        depth += 1
    }
    strings.write_string(&builder, text)
    for _ in 1 ..< depth { strings.write_string(&builder, "}") }
    return literalAppend(document, history, inside, strings.to_string(builder))
}

// Is this part of a path a state (HOVER)? Fields are written in small letters
@(private)
stateName :: proc(part: string) -> bool {
    return part != "" && part[0] >= 'A' && part[0] <= 'Z'
}

// Adds a field at the end of a literal: on a line of its own when the literal has one field per line
@(private)
literalAppend :: proc(document: ^Document, history: ^History, literal: ^ast.Comp_Lit, field: string) -> bool {
    open, close: int = literal.open.offset + 1, literal.close.offset
    if len(literal.elems) == 0 { return SourceReplace(document, history, {open, close}, field) }
    last: int = literal.elems[len(literal.elems) - 1].end.offset
    if literal.close.line == literal.elems[len(literal.elems) - 1].end.line {
        return SourceReplace(document, history, {last, last}, strings.concatenate({", ", field}, context.temp_allocator))
    }
    first: int = literal.elems[0].pos.offset
    line: int = strings.last_index_byte(document.source[:first], '\n') + 1
    indent: string = document.source[line:first]
    // the line of the closing brace starts after the last line break: the field goes before it, so a comment after the last field stays with it
    end: int = strings.last_index_byte(document.source[:close], '\n') + 1
    ending: string = "\r\n" if end >= 2 && document.source[end - 2] == '\r' else "\n"
    return SourceReplace(document, history, {end, end}, strings.concatenate({indent, field, ",", ending}, context.temp_allocator))
}

// Takes a field out of a style, so its value is inherited again. False when the style did not set it.
StyleReset :: proc(document: ^Document, history: ^History, style_name: string, path: string) -> bool {
    style: ^StyleValue = StyleFind(document, style_name)
    if style == nil { return false }
    value, inside, _ := StyleField(style, path)
    return value != nil && literalTakeOut(document, history, inside, value)
}

// Takes the field with this value out of a literal
@(private)
literalTakeOut :: proc(document: ^Document, history: ^History, inside: ^ast.Comp_Lit, value: ^ast.Expr) -> bool {
    for element, i in inside.elems {
        pair, is_pair := element.derived_expr.(^ast.Field_Value)
        if is_pair && pair.value == value { return literalElementOut(document, history, inside, i) }
    }
    return false
}

// Takes one element out of a literal, with its line when it is alone there
@(private)
literalElementOut :: proc(document: ^Document, history: ^History, inside: ^ast.Comp_Lit, i: int) -> bool {
    element: ^ast.Expr = inside.elems[i]
    span: Span = spanOf(element.expr_base)
    if i + 1 < len(inside.elems) && inside.elems[i + 1].pos.line == element.end.line {
        span.end = inside.elems[i + 1].pos.offset
    } else if i > 0 && inside.elems[i - 1].end.line == element.pos.line {
        span.start = inside.elems[i - 1].end.offset
    } else if i + 1 == len(inside.elems) && inside.close.line == element.end.line {
        if i > 0 { span.start = inside.elems[i - 1].end.offset }
    } else {
        span = lineSpan(document, span)
    }
    return SourceReplace(document, history, span, "")
}

// The whole lines a span is on
@(private)
lineSpan :: proc(document: ^Document, span: Span) -> Span {
    start: int = strings.last_index_byte(document.source[:span.start], '\n') + 1
    end: int = strings.index_byte(document.source[span.end:], '\n')
    return {start, span.end + end + 1 if end >= 0 else len(document.source)}
}
