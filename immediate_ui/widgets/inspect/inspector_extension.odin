package ui_inspect

// The inspector keeps its state in an extension slot of the core (extension.odin), so the core has no inspector fields.


import "core:time"
import ui "../.."

// The inspector's state is the Inspector itself (an extension, see extension.odin). Its capture runs after the hooks of the other
// widgets, since it looks at what the frame holds.
@(private)
inspectorState :: proc(ctx: ^ui.Context) -> ^Inspector {
    return ui.UiExtension(ctx, Inspector, {init = inspectorInit, begin = inspectorBegin, after_layout = inspectorAfterLayout, order = 100})
}

@(private)
inspectorInit :: proc(ctx: ^ui.Context, state: rawptr) {
    inspector: ^Inspector = cast(^Inspector)state
    inspector.command_list.selected = ui.VIRTUAL_NONE
    inspector.begin = time.tick_now()
}

@(private)
inspectorBegin :: proc(ctx: ^ui.Context, state: rawptr) {
    (cast(^Inspector)state).begin = time.tick_now()
    inspectorFilterInput(ctx)
}

@(private)
inspectorAfterLayout :: proc(ctx: ^ui.Context, state: rawptr) {
    inspectorCapture(ctx)
}
