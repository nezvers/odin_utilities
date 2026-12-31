package ui_editor_example

// A layout with what the other one has not: widgets that change the state, a list, and a layout that is used in another one.

import ui "../.."
import ui_default "../../default_style"

Track :: struct {
    name: string,
    mute: bool,
    volume: f32,
}

MixerState :: struct {
    master: f32,
    tracks: []Track,
}

SettingsState :: struct {
    page: int,
    pages: []string,
    dark: bool,
    quality: int,
    qualities: []string,
    mixer: MixerState,
    apply: bool,
}

//ui:style
@(rodata)
PAGE := ui.BoxStyle{padding = {14, 14, 14, 14}, gap = 10, width = {kind = .GROW}, height = {kind = .GROW}}

//ui:style
@(rodata)
TRACK := ui.BoxStyle{direction = .HORIZONTAL, align_y = .CENTER, gap = 8, padding = {8, 8, 4, 4}, fill = {role = .SURFACE}, border = {role = .BORDER_SOFT}}

//ui:style
@(rodata)
APPLY := ui.ButtonStyle{box = {fill = {role = .ACCENT}, wash = {role = .ACCENT_TEXT}}, label = {ink = {role = .ACCENT_TEXT}}}

//ui:layout
SettingsLayout :: proc(ctx: ^ui.Context, s: ^SettingsState) {
    if ui.UiContainer(ctx, "page", &PAGE) {
        ui.UiTabBar(ctx, "pages", s.pages, &s.page)
        if s.page == 0 {
            ui.UiToggle(ctx, "dark", &s.dark, text = "Dark theme")
            ui.UiDropdown(ctx, "quality", s.qualities, &s.quality)
        } else {
            MixerLayout(ctx, &s.mixer)
        }
        ui.UiSeparator(ctx)
        s.apply = ui.UiButton(ctx, "apply", text = "Apply", style = &APPLY)
    }
}

//ui:layout
MixerLayout :: proc(ctx: ^ui.Context, s: ^MixerState) {
    if ui_default.UiThemed(ctx, MixerTheme) {
        ui.UiSlider(ctx, "master", &s.master, 0, 1, text = "Master")
        for &track, i in s.tracks {
            if ui.UiContainer(ctx, ui.UiFormat(ctx, "track%d", i), &TRACK) {
                ui.UiText(ctx, "name", track.name)
                ui.UiToggle(ctx, "mute", &track.mute, text = "Mute")
                ui.UiProgress(ctx, "volume", track.volume, size = {ui.Fixed(120), {}})
            }
        }
    }
}
