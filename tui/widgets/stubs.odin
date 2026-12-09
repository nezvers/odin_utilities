package widgets

import tui ".."

// Placeholders for the state that the toast, tooltip and modal widgets keep inside the Ui. The agent that writes each of those files replaces
// its stub (and deletes it from here).

Toasts :: struct {}
TooltipMemory :: struct {}
ModalFade :: struct {}

ToastsBegin :: proc(ui: ^Ui, events: []tui.Event) {}
ToastsDraw :: proc(ui: ^Ui) {}
ToastAt :: proc(ui: ^Ui, x: int, y: int) -> bool {
    return false
}
TooltipBegin :: proc(ui: ^Ui, events: []tui.Event) {}
TooltipDraw :: proc(ui: ^Ui) {}
