package ui_editor

// A list of texts that is written out in a call (`{"New", "Open..."}`): a row for each text, with its place in the list, and one more. What belongs to a button goes where its text goes: its
// icon (`icons`) and which one is the dangerous one (`danger` of UiConfirm).

import ui ".."
import "core:fmt"
import "core:odin/ast"
import "core:strings"

@(private, rodata)
TEXT_BUTTON := ui.ButtonStyle{box = {fill = {role = .NONE}, padding = {left = 3, right = 3}, radius = 6}}

// The list as it is written, when it is a plain one: no `0 = "New"`
@(private)
textLiteral :: proc(about: Argument, value: ^ast.Expr) -> ^ast.Comp_Lit {
    if about.type != []string || value == nil { return nil }
    literal, is_literal := value.derived_expr.(^ast.Comp_Lit)
    if !is_literal { return nil }
    for element in literal.elems { if _, is_pair := element.derived_expr.(^ast.Field_Value); is_pair { return nil } }
    return literal
}

// The rows under the one of the argument
@(private)
textRows :: proc(editor: ^Editor, ctx: ^ui.Context, about: Argument, literal: ^ast.Comp_Lit) {
    document: ^Document = editor.interpreter.document
    for element, i in literal.elems {
        source: string = SpanText(document, spanOf(element.expr_base))
        basic, is_basic := element.derived_expr.(^ast.Basic_Lit)
        plain: bool = is_basic && basic.tok.kind == .String && len(source) >= 2
        if row(ctx, ui.UiFormat(ctx, "  %d", i + 1)) {
            id: string = ui.UiFormat(ctx, "##text_%s_%d", about.name, i)
            shown: string = source[1:len(source) - 1] if plain else source
            text, changed, submitted := textEntry(editor, ctx, id, shown, {ui.Grow(), {}})
            if plain && changed {
                // written while it is typed
                raw: bool = source[0] == '`' && !strings.contains(text, "`")
                RequestTexts(editor, .TEXT_SET, about, i, text = fmt.tprintf("`%s`", text) if raw else textSource(text))
            } else if !plain && submitted && strings.trim_space(text) != "" && text != source {
                RequestTexts(editor, .TEXT_SET, about, i, text = text)
            }
            if textButton(ctx, ui.UiFormat(ctx, "##up_%s_%d", about.name, i), .CHEVRON_UP, i == 0, "Before the one above it") { RequestTexts(editor, .TEXT_MOVE, about, i, i - 1) }
            if textButton(ctx, ui.UiFormat(ctx, "##down_%s_%d", about.name, i), .CHEVRON_DOWN, i == len(literal.elems) - 1, "Behind the one under it") { RequestTexts(editor, .TEXT_MOVE, about, i, i + 1) }
            if textButton(ctx, ui.UiFormat(ctx, "##out_%s_%d", about.name, i), .CLOSE, false, "Take it out of the list") { RequestTexts(editor, .TEXT_REMOVE, about, i) }
        }
    }
    if row(ctx, "") {
        if ui.UiButton(ctx, ui.UiFormat(ctx, "Add a text##add_%s", about.name)) { RequestTexts(editor, .TEXT_ADD, about, len(literal.elems)) }
    }
}

@(private)
textButton :: proc(ctx: ^ui.Context, name: string, icon: ui.Icon, disabled: bool, help: string) -> bool {
    clicked: bool = ui.UiButton(ctx, name, {ui.Fixed(20), ui.Fixed(20)}, disabled, icon, style = &TEXT_BUTTON)
    ui.UiTooltip(ctx, help)
    return clicked
}

@(private)
RequestTexts :: proc(editor: ^Editor, kind: EditKind, about: Argument, index: int, to: int = 0, text: string = "") {
    editor.edit = {kind = kind, field = strings.clone(about.name, context.temp_allocator), place = index, parent = to, text = strings.clone(text, context.temp_allocator)}
}

// What the list at a place of the state says now, written out; a first text when there is none
@(private)
textsPlain :: proc(interpreter: ^Interpreter, path: string) -> string {
    list, _ := interpreter.state[path].(SampleList)
    if list.count == 0 { return `{"Text"}` }
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< list.count {
        text, _ := interpreter.state[elementPath(path, i)].(string)
        fmt.sbprintf(&builder, "%s%q", "{" if i == 0 else ", ", text)
    }
    strings.write_byte(&builder, '}')
    return strings.to_string(builder)
}

// One change of the list, with what goes with it, as one step. `index`: which text, `to`: TEXT_MOVE, the one beside it that it changes places with.
TextsEdit :: proc(document: ^Document, history: ^History, node: int, name: string, kind: EditKind, index: int, to: int = 0, text: string = "") -> StructureError {
    about, known := argumentNamed(ProcedureOf(&document.nodes[node]), name)
    call: ^ast.Call_Expr = document.nodes[node].call
    if !known || call == nil { return .NOT_POSSIBLE }
    literal: ^ast.Comp_Lit = textLiteral(about, ArgumentFind(call, about.place, name))
    if literal == nil { return .NOT_POSSIBLE }
    count: int = len(literal.elems)
    if kind != .TEXT_ADD && (index < 0 || index >= count) { return .NOT_POSSIBLE }
    start: int = history.done
    done: bool
    #partial switch kind {
    case .TEXT_SET: done = SourceReplace(document, history, spanOf(literal.elems[index].expr_base), text)
    case .TEXT_ADD:
        // one that is not there yet: the buttons of a window are known by their texts
        fresh: string = `"Text"`
        for i := 2; textIn(document, literal, fresh); i += 1 { fresh = fmt.tprintf(`"Text %d"`, i) }
        done = literalAppend(document, history, literal, fresh)
    case .TEXT_REMOVE: done = literalElementOut(document, history, literal, index)
    case .TEXT_MOVE:
        if to < 0 || to >= count { return .NOT_POSSIBLE }
        one, other: Span = spanOf(literal.elems[index].expr_base), spanOf(literal.elems[to].expr_base)
        done = ChangesApply(document, history, {{one, strings.clone(SpanText(document, other), context.temp_allocator)}, {other, strings.clone(SpanText(document, one), context.temp_allocator)}})
    }
    error: StructureError = .NONE if done else .SOURCE
    if error == .NONE && (kind == .TEXT_REMOVE || kind == .TEXT_MOVE) && textsAreButtons(name) { error = buttonFollow(document, history, node, kind, index, to) }
    if error != .NONE { for history.done > start { Undo(document, history) } } else { stepJoin(history, start) }
    return error
}

@(private)
textIn :: proc(document: ^Document, literal: ^ast.Comp_Lit, source: string) -> bool {
    for element in literal.elems { if SpanText(document, spanOf(element.expr_base)) == source { return true } }
    return false
}

// Are these the texts `icons` is about? Those of a struct only when they are its actions (buttonsOf).
@(private)
textsAreButtons :: proc(name: string) -> bool { return !strings.contains(name, ".") || shortName(name) == "actions" }

// The icon and the danger of a button that was moved or taken out
@(private)
buttonFollow :: proc(document: ^Document, history: ^History, node: int, kind: EditKind, index: int, to: int) -> StructureError {
    if about, has := argumentNamed(ProcedureOf(&document.nodes[node]), "icons"); has && about.type == []ui.Icon {
        if value := ArgumentFind(document.nodes[node].call, about.place, about.name); value != nil {
            if literal, is_literal := value.derived_expr.(^ast.Comp_Lit); is_literal {
                sources: [dynamic]string = make([dynamic]string, context.temp_allocator)
                for element in literal.elems { append(&sources, strings.clone(SpanText(document, spanOf(element.expr_base)), context.temp_allocator)) }
                for len(sources) <= max(index, to) { append(&sources, ".NONE") }
                if kind == .TEXT_REMOVE { ordered_remove(&sources, index) } else { sources[index], sources[to] = sources[to], sources[index] }
                text: string = iconsText(sources[:])
                error: StructureError = ArgumentSet(document, history, node, about.place, about.name, text) if text != "" else ArgumentTakeOut(document, history, node, about.name)
                if error != .NONE { return error }
            }
        }
    }
    about, has := argumentNamed(ProcedureOf(&document.nodes[node]), "danger")
    if !has { return .NONE }
    value: ^ast.Expr = ArgumentFind(document.nodes[node].call, about.place, about.name)
    danger: int
    if value == nil || !LiteralInto(danger, value) || danger < 0 { return .NONE }
    after: int = danger
    if kind == .TEXT_REMOVE {
        if danger == index { return ArgumentTakeOut(document, history, node, about.name) }
        if danger > index { after = danger - 1 }
    } else if danger == index { after = to } else if danger == to { after = index }
    return ArgumentSet(document, history, node, about.place, about.name, fmt.tprintf("%d", after)) if after != danger else .NONE
}
