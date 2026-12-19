package widgets

import tui ".."

BoxOptions :: struct {
    border: Maybe(Border),                               // default: theme.border_kind
    focused: bool,                                       // draw with theme.border_focused
    invalid: bool,                                       // ...and theme.invalid over it: the field failed its check
    align: Align,                                        // the title
    style: tui.Style,                                    // patched over the border style
    fill: Maybe(tui.Style),                              // blank the inside with this style first
}

@(rodata)
BORDER_KINDS := [Border]tui.BoxKind {
    .NONE = .SINGLE,
    .PLAIN = .SINGLE,
    .ROUNDED = .ROUNDED,
    .DOUBLE = .DOUBLE,
    .THICK = .HEAVY,
}

// A border with an optional title (markup is understood). Returns the area inside it.
//
//   inner := Box(ui, area, "[b]Processes[/] (42)")
Box :: proc(ui: ^Ui, area: tui.Rect, title: string = "", options: BoxOptions = {}) -> tui.Rect {
    if area.width <= 0 || area.height <= 0 {
        return {area.x, area.y, 0, 0}
    }
    if fill, ok := options.fill.?; ok {
        tui.TuiFill(ui.t, area, ' ', fill)
    }
    if title != "" {
        UiAccess(ui, {role = .GROUP, name = MarkupPlain(title), rect = area})
    }
    kind: Border = options.border.? or_else ui.theme.border_kind
    if kind == .NONE {
        BoxTitle(ui, {area.x, area.y, area.width, 1}, title, options.align)
        pad: int = 1 if title != "" else 0
        return {area.x, area.y + pad, area.width, max(area.height - pad, 0)}
    }
    style: tui.Style = ui.theme.border_focused if options.focused else ui.theme.border
    if options.invalid {
        style = StylePatch(style, ui.theme.invalid)
    }
    style = StylePatch(style, options.style)
    tui.TuiBox(ui.t, area, BORDER_KINDS[kind], style)
    BoxTitle(ui, {area.x + 1, area.y, area.width - 2, 1}, title, options.align)
    return {area.x + 1, area.y + 1, max(area.width - 2, 0), max(area.height - 2, 0)}
}

// The title sits on the top border with a space either side: ╭ Title ───╮. It is cut with an ellipsis when it does not fit.
@(private)
BoxTitle :: proc(ui: ^Ui, row: tui.Rect, title: string, align: Align) {
    if title == "" || row.width < 3 {
        return
    }
    width: int = min(MarkupWidth(ui.glyphs[:], title), row.width - 2)
    x: int = row.x
    switch align {
    case .LEFT:
    case .CENTER:
        x += (row.width - width - 2) / 2
    case .RIGHT:
        x += row.width - width - 2
    }
    tui.TuiPut(ui.t, x, row.y, ' ', ui.theme.title)
    pen: Pen = PenBegin(ui.t, {x + 1, row.y, width, 1}, ui.glyphs[:], .ELLIPSIS)
    PenMarkup(&pen, title, ui.theme.title)
    PenFinish(&pen)
    tui.TuiPut(ui.t, x + 1 + width, row.y, ' ', ui.theme.title)
}
