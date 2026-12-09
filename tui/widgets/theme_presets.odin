package widgets

import "core:testing"
import tui ".."

// Preset themes. All of them fill the frame with their background, so they look the same whatever the colors of the terminal are: pass one to
// `UiInit(&ui, &screen, THEME_XEZER)` or assign `ui.theme`. The first three are truecolor (a terminal with fewer colors gets them downsampled by
// the renderer), THEME_HIGH_CONTRAST uses only the 16 named colors.
//
// The three palette themes are built from a few colors by `ThemeFromPalette`, so they cannot drift apart in what each slot means.

ThemePalette :: struct {
    background, track, frame, dim, text, accent: tui.Color,
    soft: tui.Color,                                     // fill of buttons and of the selected row without focus
    info, success, warning, error: tui.Color,
    code_type, code_string, code_number: tui.Color,
    underline_selected_tab: bool,
}

// A whole theme from a palette: `track` is the dark fill of inputs and empty gauges, `frame` the border and button color, `dim` secondary text.
ThemeFromPalette :: proc "contextless" (p: ThemePalette) -> Theme {
    tab_attrs: tui.Attrs = {.BOLD, .UNDERLINE} if p.underline_selected_tab else {.BOLD}
    return Theme{
        background = {fg = p.text, bg = p.background},
        text = {fg = p.text},
        muted = {fg = p.dim},
        accent = {fg = p.accent},

        border_kind = .ROUNDED,
        border = {fg = p.frame},
        border_focused = {fg = p.accent},
        title = {fg = p.text, attrs = {.BOLD}},

        selected = {fg = p.background, bg = p.accent, attrs = {.BOLD}},
        selected_unfocused = {bg = p.soft},
        header = {fg = p.accent, attrs = {.BOLD}},

        gauge_filled = {fg = p.accent},
        gauge_empty = {bg = p.track},

        tab = {fg = p.dim},
        tab_selected = {fg = p.accent, attrs = tab_attrs},

        input = {fg = p.text, bg = p.track},
        check = {fg = p.accent, attrs = {.BOLD}},
        button = {fg = p.text, bg = p.soft},
        button_focused = {fg = p.background, bg = p.accent, attrs = {.BOLD}},
        button_pressed = {fg = p.background, bg = p.text, attrs = {.BOLD}},
        hover = {fg = p.accent},
        modal = {fg = p.text, bg = p.background},
        tooltip = {fg = p.background, bg = p.text},
        status_bar = {fg = p.text, bg = p.track},
        scrollbar_track = {fg = p.frame},
        scrollbar_thumb = {fg = p.accent},
        key = {fg = p.accent, attrs = {.BOLD}},
        match = {fg = p.accent, attrs = {.BOLD, .UNDERLINE}},

        info = {fg = p.info},
        success = {fg = p.success},
        warning = {fg = p.warning, attrs = {.BOLD}},
        error = {fg = p.error, attrs = {.BOLD}},
        invalid = {fg = p.error},

        line_number = {fg = p.dim},
        current_line = {bg = p.track},
        code_keyword = {fg = p.accent, attrs = {.BOLD}},
        code_type = {fg = p.code_type},
        code_string = {fg = p.code_string},
        code_number = {fg = p.code_number},
        code_comment = {fg = p.dim, attrs = {.ITALIC}},
        diff_add = {fg = p.success},
        diff_remove = {fg = p.error},
    }
}

// "Odlar Yurdu", the Land of Fire: embers on a dark brown.
THEME_ODLAR_YURDU: Theme = ThemeFromPalette(ThemePalette{
    background = {kind = .RGB, r = 0x14, g = 0x09, b = 0x06},
    track = {kind = .RGB, r = 0x3a, g = 0x1d, b = 0x14},
    frame = {kind = .RGB, r = 0x6b, g = 0x30, b = 0x20},
    soft = {kind = .RGB, r = 0x6b, g = 0x30, b = 0x20},
    dim = {kind = .RGB, r = 0x9a, g = 0x6a, b = 0x55},
    text = {kind = .RGB, r = 0xf6, g = 0xe3, b = 0xd4},
    accent = {kind = .RGB, r = 0xff, g = 0x8c, b = 0x42},
    info = {kind = .RGB, r = 0x8e, g = 0xca, b = 0xe6},
    success = {kind = .RGB, r = 0x95, g = 0xd5, b = 0xb2},
    warning = {kind = .RGB, r = 0xff, g = 0xd1, b = 0x66},
    error = {kind = .RGB, r = 0xe6, g = 0x39, b = 0x46},
    code_type = {kind = .RGB, r = 0xff, g = 0xd1, b = 0x66},
    code_string = {kind = .RGB, r = 0x95, g = 0xd5, b = 0xb2},
    code_number = {kind = .RGB, r = 0x8e, g = 0xca, b = 0xe6},
})

// "Xezer", the Caspian: shallow teal on deep blue.
THEME_XEZER: Theme = ThemeFromPalette(ThemePalette{
    background = {kind = .RGB, r = 0x06, g = 0x14, b = 0x1f},
    track = {kind = .RGB, r = 0x12, g = 0x30, b = 0x3f},
    frame = {kind = .RGB, r = 0x1f, g = 0x51, b = 0x68},
    soft = {kind = .RGB, r = 0x1f, g = 0x51, b = 0x68},
    dim = {kind = .RGB, r = 0x5f, g = 0x8a, b = 0xa0},
    text = {kind = .RGB, r = 0xdf, g = 0xf3, b = 0xfb},
    accent = {kind = .RGB, r = 0x4c, g = 0xc9, b = 0xf0},
    info = {kind = .RGB, r = 0x4c, g = 0xc9, b = 0xf0},
    success = {kind = .RGB, r = 0x80, g = 0xff, b = 0xdb},
    warning = {kind = .RGB, r = 0xff, g = 0xd1, b = 0x66},
    error = {kind = .RGB, r = 0xff, g = 0x6b, b = 0x6b},
    code_type = {kind = .RGB, r = 0x80, g = 0xff, b = 0xdb},
    code_string = {kind = .RGB, r = 0xff, g = 0xd1, b = 0x66},
    code_number = {kind = .RGB, r = 0xc3, g = 0xa6, b = 0xff},
})

// Dark text on near-white, with a blue accent.
THEME_LIGHT: Theme = ThemeFromPalette(ThemePalette{
    background = {kind = .RGB, r = 0xfa, g = 0xfa, b = 0xf7},
    track = {kind = .RGB, r = 0xe6, g = 0xe8, b = 0xeb},
    frame = {kind = .RGB, r = 0xc4, g = 0xc9, b = 0xd0},
    soft = {kind = .RGB, r = 0xe6, g = 0xe8, b = 0xeb},
    dim = {kind = .RGB, r = 0x6a, g = 0x73, b = 0x7d},
    text = {kind = .RGB, r = 0x1f, g = 0x23, b = 0x28},
    accent = {kind = .RGB, r = 0x0a, g = 0x5f, b = 0xc2},
    info = {kind = .RGB, r = 0x0a, g = 0x5f, b = 0xc2},
    success = {kind = .RGB, r = 0x1a, g = 0x7f, b = 0x37},
    warning = {kind = .RGB, r = 0x9a, g = 0x67, b = 0x00},
    error = {kind = .RGB, r = 0xcf, g = 0x22, b = 0x2e},
    code_type = {kind = .RGB, r = 0x82, g = 0x50, b = 0xdf},
    code_string = {kind = .RGB, r = 0x1a, g = 0x7f, b = 0x37},
    code_number = {kind = .RGB, r = 0x9a, g = 0x67, b = 0x00},
    underline_selected_tab = true,
})

// Bright white and yellow on black, from the 16 named colors only, so it is the same in any color depth. Focus and selection do not rely on color
// alone: they are also bold.
THEME_HIGH_CONTRAST :: Theme {
    background = {fg = tui.COLOR_BRIGHT_WHITE, bg = tui.COLOR_BLACK},
    text = {fg = tui.COLOR_BRIGHT_WHITE},
    muted = {fg = tui.COLOR_WHITE},
    accent = {fg = tui.COLOR_BRIGHT_YELLOW},

    border_kind = .PLAIN,
    border = {fg = tui.COLOR_WHITE},
    border_focused = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    title = {fg = tui.COLOR_BRIGHT_WHITE, attrs = {.BOLD}},

    selected = {fg = tui.COLOR_BLACK, bg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    selected_unfocused = {fg = tui.COLOR_BLACK, bg = tui.COLOR_WHITE},
    header = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD, .UNDERLINE}},

    gauge_filled = {fg = tui.COLOR_BRIGHT_YELLOW},
    gauge_empty = {bg = tui.COLOR_GRAY},

    tab = {fg = tui.COLOR_WHITE},
    tab_selected = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD, .UNDERLINE}},

    input = {fg = tui.COLOR_BRIGHT_WHITE, attrs = {.UNDERLINE}},
    check = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    button = {fg = tui.COLOR_BRIGHT_WHITE, bg = tui.COLOR_GRAY},
    button_focused = {fg = tui.COLOR_BLACK, bg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    button_pressed = {fg = tui.COLOR_BLACK, bg = tui.COLOR_BRIGHT_WHITE, attrs = {.BOLD}},
    hover = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    modal = {fg = tui.COLOR_BRIGHT_WHITE, bg = tui.COLOR_BLACK},
    tooltip = {fg = tui.COLOR_BLACK, bg = tui.COLOR_BRIGHT_WHITE},
    status_bar = {fg = tui.COLOR_BRIGHT_WHITE, bg = tui.COLOR_GRAY},
    scrollbar_track = {fg = tui.COLOR_WHITE},
    scrollbar_thumb = {fg = tui.COLOR_BRIGHT_YELLOW},
    key = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    match = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD, .UNDERLINE}},

    info = {fg = tui.COLOR_BRIGHT_CYAN},
    success = {fg = tui.COLOR_BRIGHT_GREEN},
    warning = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    error = {fg = tui.COLOR_BRIGHT_RED, attrs = {.BOLD}},
    invalid = {fg = tui.COLOR_BRIGHT_RED, attrs = {.BOLD}},

    line_number = {fg = tui.COLOR_WHITE},
    current_line = {bg = tui.COLOR_GRAY},
    code_keyword = {fg = tui.COLOR_BRIGHT_YELLOW, attrs = {.BOLD}},
    code_type = {fg = tui.COLOR_BRIGHT_CYAN},
    code_string = {fg = tui.COLOR_BRIGHT_GREEN},
    code_number = {fg = tui.COLOR_BRIGHT_MAGENTA},
    code_comment = {fg = tui.COLOR_WHITE, attrs = {.ITALIC}},
    diff_add = {fg = tui.COLOR_BRIGHT_GREEN},
    diff_remove = {fg = tui.COLOR_BRIGHT_RED},
}

@(test)
ThemePresetsTest :: proc(t: ^testing.T) {
    // every preset paints the frame, so the screen looks the same in any terminal
    for theme, index in ([4]Theme{THEME_ODLAR_YURDU, THEME_XEZER, THEME_LIGHT, THEME_HIGH_CONTRAST}) {
        testing.expectf(t, theme.background.bg.kind != .DEFAULT, "preset %d has no background", index)
        testing.expectf(t, theme.text.fg.kind != .DEFAULT, "preset %d has no text color", index)
    }
    testing.expect_value(t, THEME_LIGHT.tab_selected.attrs, tui.Attrs{.BOLD, .UNDERLINE})
    testing.expect_value(t, THEME_XEZER.tab_selected.attrs, tui.Attrs{.BOLD})
    testing.expect_value(t, THEME_XEZER.accent.fg, tui.TuiColorRgb(0x4c, 0xc9, 0xf0))

    // a preset reaches the screen: the frame starts in its background
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 10, 3)
    defer UiRigDestroy(rig)
    rig.ui.theme = THEME_XEZER
    UiRigBegin(rig)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 4, 1).style.bg, THEME_XEZER.background.bg)
}
