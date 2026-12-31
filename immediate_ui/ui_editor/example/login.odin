package ui_editor_example

// A layout function as a project writes it: compiled into the program like any other code, and opened by the editor. The tests of ui_editor run both and compare.

import ui "../.."

LoginState :: struct {
    title: string,
    busy: bool,
    failed: bool,
    login: bool,        // the button was clicked in this frame
    cancel: bool,
}

//ui:style
@(rodata)
CARD := ui.BoxStyle{
    padding = {16, 16, 12, 12},
    gap = 8,
    fill = {role = .SURFACE},
    border = {role = .BORDER_SOFT},
    shadow = 1,
}

//ui:style
@(rodata)
ACTIONS := ui.BoxStyle{direction = .HORIZONTAL, gap = 6}

//ui:style
@(rodata)
TITLE := ui.TextStyle{face = .STRONG, size = 20, margin = {bottom = 4}}

//ui:style
@(rodata)
ERROR := ui.TextStyle{ink = {role = .DANGER}}

//ui:style
@(rodata)
LOGIN := ui.ButtonStyle{
    box = {fill = {role = .ACCENT}, wash = {role = .ACCENT_TEXT}, width = {kind = .FIXED, min = 120, max = 120}},      // wider than its text
    label = {ink = {role = .ACCENT_TEXT}},
}

//ui:layout
LoginLayout :: proc(ctx: ^ui.Context, s: ^LoginState) {
    if ui.UiContainer(ctx, "card", &CARD) {
        ui.UiText(ctx, "title", s.title, &TITLE)
        // only after a refused try
        if s.failed && !s.busy {
            ui.UiText(ctx, "error", "Wrong name or password", &ERROR)
        } else {
            ui.UiText(ctx, "hint", "Use your account")
        }
        if ui.UiContainer(ctx, "actions", &ACTIONS) {
            s.login = ui.UiButton(ctx, "login", text = "Log in", disabled = s.busy, style = &LOGIN)
            s.cancel = ui.UiButton(ctx, "cancel", text = "Cancel")
        }
    }
}
