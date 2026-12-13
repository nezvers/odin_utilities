package widgets

import tui ".."

Border :: enum u8 {
    NONE,
    PLAIN,
    ROUNDED,
    DOUBLE,
    THICK,
}

// Every color a widget uses comes from here, so restyling an app is swapping one value: `ui.theme = MyTheme`.
// A style is a patch: a default color leaves what is under it alone (see `StylePatch`).
Theme :: struct {
    background: tui.Style,                               // fills the frame before any widget, if set (light themes need it)
    text: tui.Style,
    muted: tui.Style,                                    // secondary text, placeholders, empty tracks
    accent: tui.Style,                                   // bars, sparklines, highlights

    border_kind: Border,
    border: tui.Style,
    border_focused: tui.Style,
    title: tui.Style,

    selected: tui.Style,                                 // selected row of a focused list or table
    selected_unfocused: tui.Style,
    header: tui.Style,                                   // table header row

    gauge_filled: tui.Style,                             // fg = the bar color
    gauge_empty: tui.Style,                              // bg = the track color

    tab: tui.Style,
    tab_selected: tui.Style,

    input: tui.Style,
    check: tui.Style,                                    // the mark of a checked box, an on toggle, the chosen radio
    button: tui.Style,
    button_focused: tui.Style,
    button_pressed: tui.Style,                           // held down with the mouse
    hover: tui.Style,                                    // patched over what the pointer is on: a button, a row, a tab, a choice
    modal: tui.Style,                                    // the inside of a modal (its border is border_focused)
    tooltip: tui.Style,
    status_bar: tui.Style,                               // the background row of the status bar; its mode badge uses selected
    scrollbar_track: tui.Style,
    scrollbar_thumb: tui.Style,
    key: tui.Style,                                      // a key in key hints
    match: tui.Style,                                    // the characters a filtered list matched

    // What a message is about: toasts color their border and icon with these.
    info: tui.Style,
    success: tui.Style,
    warning: tui.Style,
    error: tui.Style,                                    // also the message under an invalid field
    invalid: tui.Style,                                  // patched over the border of an invalid field

    // code view
    line_number: tui.Style,                              // the gutter (the current line's number is in text)
    current_line: tui.Style,                             // filled under the current line
    code_keyword: tui.Style,
    code_type: tui.Style,                                // built-in types and constants
    code_string: tui.Style,
    code_number: tui.Style,
    code_comment: tui.Style,
    diff_add: tui.Style,                                 // + lines of a diff
    diff_remove: tui.Style,                              // - lines
}

THEME_DEFAULT :: Theme {
    muted = {fg = tui.COLOR_GRAY},
    accent = {fg = tui.COLOR_CYAN},

    border_kind = .ROUNDED,
    border = {fg = tui.COLOR_GRAY},
    border_focused = {fg = tui.COLOR_CYAN},
    title = {attrs = {.BOLD}},

    selected = {fg = tui.COLOR_BLACK, bg = tui.COLOR_CYAN, attrs = {.BOLD}},
    selected_unfocused = {bg = tui.COLOR_GRAY},
    header = {fg = tui.COLOR_CYAN, attrs = {.BOLD}},

    gauge_filled = {fg = tui.COLOR_CYAN},
    gauge_empty = {bg = tui.COLOR_GRAY},

    tab = {fg = tui.COLOR_GRAY},
    tab_selected = {fg = tui.COLOR_CYAN, attrs = {.BOLD, .UNDERLINE}},

    check = {fg = tui.COLOR_CYAN, attrs = {.BOLD}},
    button = {bg = tui.COLOR_GRAY},
    button_focused = {fg = tui.COLOR_BLACK, bg = tui.COLOR_CYAN, attrs = {.BOLD}},
    button_pressed = {fg = tui.COLOR_BLACK, bg = tui.COLOR_WHITE, attrs = {.BOLD}},
    hover = {fg = tui.COLOR_CYAN},
    tooltip = {fg = tui.COLOR_BLACK, bg = tui.COLOR_WHITE},
    status_bar = {fg = tui.COLOR_BLACK, bg = tui.COLOR_WHITE},
    scrollbar_track = {fg = tui.COLOR_GRAY},
    scrollbar_thumb = {fg = tui.COLOR_CYAN},
    key = {fg = tui.COLOR_CYAN, attrs = {.BOLD}},
    match = {attrs = {.BOLD, .UNDERLINE}},

    info = {fg = tui.COLOR_BLUE},
    success = {fg = tui.COLOR_GREEN},
    warning = {fg = tui.COLOR_YELLOW, attrs = {.BOLD}},
    error = {fg = tui.COLOR_RED, attrs = {.BOLD}},
    invalid = {fg = tui.COLOR_RED},

    line_number = {fg = tui.COLOR_GRAY},
    current_line = {bg = tui.COLOR_GRAY},
    code_keyword = {fg = tui.COLOR_MAGENTA, attrs = {.BOLD}},
    code_type = {fg = tui.COLOR_CYAN},
    code_string = {fg = tui.COLOR_GREEN},
    code_number = {fg = tui.COLOR_YELLOW},
    code_comment = {fg = tui.COLOR_GRAY, attrs = {.ITALIC}},
    diff_add = {fg = tui.COLOR_GREEN},
    diff_remove = {fg = tui.COLOR_RED},
}

// `over` on top of `base`: a color that is not the default replaces, attributes are added.
StylePatch :: proc(base: tui.Style, over: tui.Style) -> tui.Style {
    result: tui.Style = base
    if over.fg.kind != .DEFAULT {
        result.fg = over.fg
    }
    if over.bg.kind != .DEFAULT {
        result.bg = over.bg
    }
    result.attrs += over.attrs
    return result
}
