package ui_editor_example

// A widget with a layout of the program: every check box is a switch, its name on the left. What it does is the library's; ui.ToggleState is all it knows.
// The program gives it to its style once: SharedStyles(&style.parts)

import ui "../.."

//ui:style
@(rodata)
SWITCH_TRACK := ui.BoxStyle{
    direction = .HORIZONTAL, align_y = .CENTER, width = {kind = .FIXED, min = 34, max = 34}, height = {kind = .FIXED, min = 18, max = 18}, padding = {2, 2, 2, 2}, radius = 9,
    fill = {role = .TRACK_STRONG}, states = #partial {.ON = {fill = {role = .ACCENT}}},
}

//ui:style
@(rodata)
SWITCH_ROOM := ui.BoxStyle{width = {kind = .GROW}, zero = {.PADDING}}

//ui:style
@(rodata)
SWITCH_KNOB := ui.BoxStyle{width = {kind = .FIXED, min = 14, max = 14}, height = {kind = .FIXED, min = 14, max = 14}, radius = 7, fill = {role = .SURFACE_HIGH}}

//ui:layout
SwitchLayout :: proc(ctx: ^ui.Context, s: ^ui.ToggleState) {
    if ui.UiWidget(ctx, &s.widget, s.box) {
        if s.text != "" { ui.UiText(ctx, "label", s.text, s.label.own, s.label.base) }
        if ui.UiContainer(ctx, "track", &SWITCH_TRACK) {
            // the knob is pushed to the right
            if s.on {
                if ui.UiContainer(ctx, "room", &SWITCH_ROOM) {}
            }
            if ui.UiContainer(ctx, "knob", &SWITCH_KNOB) {}
        }
    }
}

//ui:shared
SharedStyles :: proc(parts: ^ui.PartStyles) {
    parts.layouts.toggle = SwitchLayout
}
