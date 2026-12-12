package mux

// Several status lines (`set -g status 2` to `5`) and `status-format[n]`. Line 0 without a format of its own is drawn as before (`StatusParts`, which
// the mouse knows); a line with one, and the lines under it, are drawn from their formats. tmux's default formats of lines 1 and 2 need more of the
// format language than is here, so shorter ones stand in: the panes of the window, and the sessions.

import "core:strings"
import tui "../tui"

@(private)
STATUS_FORMAT_PANES :: "#[align=left]#{P:#{pane_index}[#{pane_width}x#{pane_height}] ,#[reverse]#{pane_index}[#{pane_width}x#{pane_height}]#[default] }"
@(private)
STATUS_FORMAT_SESSIONS :: "#[align=left]#{S:#{session_name} ,#[reverse]#{session_name}#[default] }"

// `status-format[line]`: what was set, else the stand-in for tmux's default; "" for line 0 (`StatusParts`) and the lines with nothing on them.
StatusFormat :: proc(s: ^Session, line: int) -> string {
    rest: string = OptionText(&s.options, "status-format")
    at: int
    for item in strings.split_iterator(&rest, ARRAY_SEPARATOR) {
        if at == line {
            if item != "" {
                return item
            }
            break
        }
        at += 1
    }
    switch line {
    case 1:
        return STATUS_FORMAT_PANES
    case 2:
        return STATUS_FORMAT_SESSIONS
    }
    return ""
}

// One line from its format: what follows `#[align=left]` from the left edge, `right` up to the right edge, `centre` in the room between them.
@(private)
StatusFormatDraw :: proc(s: ^Session, t: ^tui.Tui, format: string, y: int, base: tui.Style) {
    segments: []Segment = StyleSegments(FormatExpandTime({s, s.current, -1}, format), base)
    widths: [Align]int
    for segment in segments {
        widths[segment.align] += tui.TuiTextWidth(segment.text)
    }
    left: int = min(widths[.LEFT], t.columns)
    right: int = max(t.columns - widths[.RIGHT], left)
    x: [Align]int
    x[.RIGHT] = right
    x[.CENTRE] = left + max(right - left - widths[.CENTRE], 0) / 2
    ends: [Align]int = {.LEFT = t.columns, .CENTRE = right, .RIGHT = t.columns}
    for segment in segments {
        a: Align = segment.align
        if x[a] < ends[a] {
            tui.TuiClip(t, tui.TuiRect(x[a], y, ends[a] - x[a], 1))
            tui.TuiText(t, x[a], y, segment.text, segment.style)
            tui.TuiClipEnd(t)
        }
        x[a] += tui.TuiTextWidth(segment.text)
    }
}
