package widgets

import "core:fmt"
import "core:math"
import tui ".."

// Pieces the data displays (gauge, sparkline, bar chart, graph, heatmap) share.

// Left fractions of a cell in eighths, index 0 is blank: the leading edge of a horizontal bar.
@(rodata)
PARTIAL_BLOCK := [8]rune{' ', '▏', '▎', '▍', '▌', '▋', '▊', '▉'}

// Bottom fractions of a cell in eighths, index 0 is blank, 8 is full: the tip of a vertical bar.
@(rodata)
SPARK_LEVEL := [9]rune{' ', '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'}

// The color at `t` (0..1) along `stops`. RGB stops are blended; a stop that is not RGB cannot be, so the nearer stop is taken whole. No stops:
// the default color (a widget then falls back to its theme color).
ChartGradient :: proc(stops: []tui.Color, t: f64) -> tui.Color {
    if len(stops) == 0 {
        return {}
    }
    if len(stops) == 1 {
        return stops[0]
    }
    position: f64 = clamp(t, 0, 1) * f64(len(stops) - 1)
    index: int = min(int(position), len(stops) - 2)
    fraction: f64 = position - f64(index)
    a: tui.Color = stops[index]
    b: tui.Color = stops[index + 1]
    if a.kind != .RGB || b.kind != .RGB {
        return b if fraction >= 0.5 else a
    }
    mix :: proc(x: u8, y: u8, f: f64) -> u8 {
        return u8(math.round(f64(x) + (f64(y) - f64(x)) * f))
    }
    return tui.TuiColorRgb(mix(a.r, b.r, fraction), mix(a.g, b.g, fraction), mix(a.b, b.b, fraction))
}

// `value` as text in `buffer`: through `format` (a fmt format taking one f64, "%.0f%%") or, without one, "42" for a whole number and "3.5" else.
// The text lives in `buffer` and is cut when the buffer is too small.
ChartNumber :: proc(buffer: []byte, value: f64, format: string = "") -> string {
    if format != "" {
        return fmt.bprintf(buffer, format, value)
    }
    if value == math.trunc(value) && abs(value) < 1e15 {
        return fmt.bprintf(buffer, "%d", i64(value))
    }
    return fmt.bprintf(buffer, "%.1f", value)
}
