package mux

// Several status lines (`set -g status 2` to `5`) and `status-format[n]`. Line 0 without a format of its own is drawn as before (`StatusParts`, which
// the mouse knows); a line with one, and the lines under it, are drawn from their formats. tmux's default formats of lines 1 and 2 need more of the
// format language than is here, so shorter ones stand in: the panes of the window, and the sessions.

import "core:strings"
import tui "../terminal_ui"

// tmux's defaults without what is not here (`push-default`, the list markers): clickable ranges and the styles of the two lines, the current one reversed
// unless its style says otherwise.
@(private)
STATUS_FORMAT_PANES :: "#[align=left]#{P:" +
    "#[range=pane|#{pane_id} #{E:pane-status-style}]#{pane_index}[#{pane_width}x#{pane_height}]#[norange default] ," +
    "#[range=pane|#{pane_id} #{?#{!=:#{E:pane-status-current-style},default},#{E:pane-status-current-style},reverse}]" +
    "#{pane_index}[#{pane_width}x#{pane_height}]#[norange default] }"
@(private)
STATUS_FORMAT_SESSIONS :: "#[align=left]#{S:" +
    "#[range=session|#{session_id} #{E:session-status-style}]#{session_name}#[norange default] ," +
    "#[range=session|#{session_id} #{?#{!=:#{E:session-status-current-style},default},#{E:session-status-current-style},reverse}]" +
    "#{session_name}#[norange default] }"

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

// A segment of a status line and its first column; it shows up to `end`.
@(private)
PlacedSegment :: struct {
    using segment: Segment,
    x, end: int,
}

// A line of a format on `columns` cells: what follows `#[align=left]` from the left edge, `right` up to the right edge, `centre` in the room between
// them. Temp memory.
@(private)
StatusFormatPlace :: proc(s: ^Session, format: string, columns: int, base: tui.Style) -> []PlacedSegment {
    segments: []Segment = StyleSegments(FormatExpandTime({s, s.current, -1}, format), base)
    widths: [Align]int
    for segment in segments {
        widths[segment.align] += tui.TuiTextWidth(segment.text)
    }
    left: int = min(widths[.LEFT], columns)
    right: int = max(columns - widths[.RIGHT], left)
    x: [Align]int
    x[.RIGHT] = right
    x[.CENTRE] = left + max(right - left - widths[.CENTRE], 0) / 2
    ends: [Align]int = {.LEFT = columns, .CENTRE = right, .RIGHT = columns}
    placed: [dynamic]PlacedSegment = make([dynamic]PlacedSegment, context.temp_allocator)
    for segment in segments {
        a: Align = segment.align
        width: int = tui.TuiTextWidth(segment.text)
        if x[a] < ends[a] {
            append(&placed, PlacedSegment{segment, x[a], min(x[a] + width, ends[a])})
        }
        x[a] += width
    }
    return placed[:]
}

@(private)
StatusFormatDraw :: proc(s: ^Session, t: ^tui.Tui, format: string, y: int, base: tui.Style) {
    for part in StatusFormatPlace(s, format, t.columns, base) {
        tui.TuiClip(t, tui.TuiRect(part.x, y, part.end - part.x, 1))
        tui.TuiText(t, part.x, y, part.text, part.style)
        tui.TuiClipEnd(t)
    }
}

// The range under column `x` of a line drawn from a format.
@(private)
StatusRangeAt :: proc(s: ^Session, format: string, x: int, columns: int) -> StatusRange {
    for part in StatusFormatPlace(s, format, columns, {}) {
        if x >= part.x && x < part.end {
            return part.range
        }
    }
    return {}
}
