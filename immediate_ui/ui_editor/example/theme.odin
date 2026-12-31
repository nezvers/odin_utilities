package ui_editor_example

// The themes of the example: the one of the whole program, and one that a section of a layout has (MixerLayout, in settings.odin)

import ui "../.."
import ui_default "../../default_style"

//ui:theme
MainTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {
    theme.max_radius = 8
}

//ui:theme
MixerTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {
    theme.max_radius = 2
    metrics.control_height = 24
    if theme.dark { theme.accent = {70, 180, 130, 255} }
    if !theme.dark { theme.accent = {20, 130, 85, 255} }
}

// The program calls it for its whole ui: DefaultTheme(&painter.theme, &style.metrics)
//ui:theme_default
DefaultTheme :: MainTheme
