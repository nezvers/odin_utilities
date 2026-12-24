package vt

import "core:testing"
import tui "../terminal_ui"

// A second opinion on what a `tui` program put on the screen: a backend that hands everything to the real one and also plays the bytes it
// writes through this emulator. Comparing the emulator's screen with the program's last frame checks the renderer (its diff, cursor moves,
// SGR deltas, wide characters, the alternate screen) on any platform, also where the terminal cannot be read back (a pty on Linux).
// A legacy Windows console writes no bytes (`Backend.draw`): nothing is mirrored there.
//
//   mirror: VtMirror
//   cells: [2 * 200 * 60]tui.Cell
//   TuiInit(&screen, {backend = VtMirrorBackend(&mirror, TuiNativeBackend(&native), cells[:]), ...})
//   ... frames ...
//   differ, x, y, shown, want := VtMirrorCompare(&mirror, &screen)

VtMirror :: struct {
    inner: tui.Backend,
    vt: Vt,
    cells: []tui.Cell,                                   // twice the largest screen: the main and the alternate one
    replies: [256]byte,                                  // the emulator's answers to the program's questions (dropped: the real terminal answers)
    clusters: [1024]tui.Cluster,                         // so characters of several code points and links are compared whole
    links: [256]tui.Link,
    started: bool,
}

// Wraps `inner`. `cells` holds at least 2 * columns * rows of the largest size the terminal will have; a bigger screen is not mirrored.
VtMirrorBackend :: proc(mirror: ^VtMirror, inner: tui.Backend, cells: []tui.Cell) -> tui.Backend {
    mirror.inner, mirror.cells = inner, cells
    return {
        state = mirror,
        reports_keys = inner.reports_keys,
        open = proc(state: rawptr, options: tui.OptionSet) -> (string, bool) {
            m: ^VtMirror = cast(^VtMirror)state
            reason, ok := m.inner.open(m.inner.state, options)
            if ok {
                columns, rows := m.inner.size(m.inner.state)
                m.started = VtInit(&m.vt, {columns = columns, rows = rows, cells = m.cells, replies = m.replies[:], clusters = m.clusters[:], links = m.links[:]})
            }
            return reason, ok
        },
        close = proc(state: rawptr) {
            m: ^VtMirror = cast(^VtMirror)state
            m.inner.close(m.inner.state)
        },
        size = proc(state: rawptr) -> (int, int) {
            m: ^VtMirror = cast(^VtMirror)state
            columns, rows := m.inner.size(m.inner.state)
            // the program asks for the size when it changed and draws at the new one: the emulator follows (a terminal keeps what fits)
            if m.started && (columns != m.vt.columns || rows != m.vt.rows) {
                m.started = VtResize(&m.vt, columns, rows, m.cells)
            }
            return columns, rows
        },
        read = proc(state: rawptr, t: ^tui.Tui, timeout_ms: int) -> int {
            m: ^VtMirror = cast(^VtMirror)state
            return m.inner.read(m.inner.state, t, timeout_ms)
        },
        write = proc(state: rawptr, bytes: []byte) {
            m: ^VtMirror = cast(^VtMirror)state
            m.inner.write(m.inner.state, bytes)
            if m.started {
                VtWrite(&m.vt, bytes)
                VtTakeReplies(&m.vt)
            }
        },
        suspend = proc(state: rawptr) {
            m: ^VtMirror = cast(^VtMirror)state
            m.inner.suspend(m.inner.state)
        },
        resumed = proc(state: rawptr) -> bool {
            m: ^VtMirror = cast(^VtMirror)state
            return m.inner.resumed(m.inner.state)
        },
        legacy = proc(state: rawptr) -> bool {
            m: ^VtMirror = cast(^VtMirror)state
            return m.inner.legacy(m.inner.state)
        },
        draw = proc(state: rawptr, t: ^tui.Tui) -> bool {
            m: ^VtMirror = cast(^VtMirror)state
            return m.inner.draw(m.inner.state, t)
        },
        mouse = proc(state: rawptr, on: bool) {
            m: ^VtMirror = cast(^VtMirror)state
            m.inner.mouse(m.inner.state, on)
        },
        glyphs = proc(state: rawptr) -> tui.GlyphSupport {
            m: ^VtMirror = cast(^VtMirror)state
            return m.inner.glyphs(m.inner.state)
        },
    }
}

// The emulator's screen against the last frame presented (`t.front`): the character (all code points of a cluster), the colors, the
// attributes and the url of the link of every cell. Returns how many cells differ and the first of them; `mirrored` is false when nothing could be compared (a legacy console,
// the emulator did not start, another size).
VtMirrorCompare :: proc(mirror: ^VtMirror, t: ^tui.Tui) -> (differ: int, x: int, y: int, shown: tui.Cell, want: tui.Cell, mirrored: bool) {
    if !mirror.started || t.legacy || mirror.vt.columns != t.columns || mirror.vt.rows != t.rows {
        return
    }
    for line in 0 ..< t.rows {
        for column in 0 ..< t.columns {
            frame: tui.Cell = t.front[line * t.columns + column]
            screen: tui.Cell = VtCell(&mirror.vt, column, line)
            if VtMirrorSame(mirror, t, frame, screen) {
                continue
            }
            if differ == 0 {
                x, y, shown, want = column, line, screen, frame
            }
            differ += 1
        }
    }
    return differ, x, y, shown, want, true
}

// Character (with its cluster), colors, attributes and link url; the indexes themselves belong to two different tables. A blank never
// written by either side equals a space.
@(private)
VtMirrorSame :: proc(mirror: ^VtMirror, t: ^tui.Tui, frame: tui.Cell, screen: tui.Cell) -> bool {
    if frame.part != screen.part {
        return false
    }
    if frame.part == .TAIL {
        return true                                      // the head says it all
    }
    if frame.style.fg != screen.style.fg || frame.style.bg != screen.style.bg || frame.style.attrs != screen.style.attrs {
        return false
    }
    if tui.TuiLinkOf(t, frame) != VtLinkOf(&mirror.vt, screen) {
        return false
    }
    want: [tui.CLUSTER_RUNES]rune
    want_count: int = tui.TuiClusterRunes(t, frame, &want)
    shown: [tui.CLUSTER_RUNES]rune
    shown_count: int = 1
    shown[0] = screen.character
    if index: int = int(screen.cluster); index != 0 && index <= mirror.vt.cluster_count {
        shown, shown_count = mirror.vt.clusters[index - 1].runes, int(mirror.vt.clusters[index - 1].count)
    }
    if want_count != shown_count {
        return false
    }
    for index in 0 ..< want_count {
        a: rune = ' ' if want[index] == 0 else want[index]
        b: rune = ' ' if shown[index] == 0 else shown[index]
        if a != b {
            return false
        }
    }
    return true
}

@(test)
VtMirrorTest :: proc(t: ^testing.T) {
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 30, 6)
    defer tui.MemoryBackendDestroy(&memory)
    mirror: VtMirror
    mirror_cells: [2 * 30 * 6]tui.Cell
    cells: [2 * 30 * 6]tui.Cell
    output: [8192]byte
    events: [8]tui.Event
    paste: [8]byte
    screen: tui.Tui
    _, ok := tui.TuiInit(&screen, {backend = VtMirrorBackend(&mirror, tui.TuiMemoryBackend(&memory), mirror_cells[:]), options = tui.OPTIONS_DEFAULT, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    defer tui.TuiClose(&screen)

    // frames that change a little each time: the diff of the renderer has to land every cell where the frame has it
    for frame in 0 ..< 12 {
        tui.TuiClear(&screen)
        tui.TuiBox(&screen, {0, 0, 30, 6}, .ROUNDED, {fg = tui.COLOR_CYAN})
        tui.TuiText(&screen, 2 + frame % 5, 1, "hello 世界", {attrs = {.BOLD}})
        tui.TuiText(&screen, 1, 2 + frame % 3, "moving", {fg = tui.TuiColorRgb(u8(frame * 20), 80, 200), bg = tui.TuiColorIndexed(u8(frame))})
        tui.TuiPresent(&screen)
        differ, x, y, shown, want, mirrored := VtMirrorCompare(&mirror, &screen)
        testing.expect(t, mirrored)
        testing.expectf(t, differ == 0, "frame %d: %d cells differ, first at %d,%d: %v, not %v", frame, differ, x, y, shown, want)
    }

    // characters of several code points and a link come through whole
    clusters: [64]tui.Cluster
    links: [8]tui.Link
    screen.clusters, screen.links = clusters[:], links[:]
    tui.TuiClear(&screen)
    tui.TuiText(&screen, 1, 1, "flag 🇩🇪 thumb 👍🏽", {})
    tui.TuiTextLink(&screen, 1, 3, "odin", "https://odin-lang.org", {attrs = {.UNDERLINE}})
    tui.TuiPresent(&screen)
    {
        differ, x, y, shown, want, _ := VtMirrorCompare(&mirror, &screen)
        testing.expectf(t, differ == 0, "clusters and links: %d cells differ, first at %d,%d: %v, not %v", differ, x, y, shown, want)
        testing.expect_value(t, VtLinkOf(&mirror.vt, VtCell(&mirror.vt, 2, 3)), "https://odin-lang.org")
    }

    // a change the renderer did not send would be found: put a cell in the emulator that the frame does not have
    VtWrite(&mirror.vt, transmute([]byte)string("\x1b[3;3HX"))
    differ, _, _, _, _, _ := VtMirrorCompare(&mirror, &screen)
    testing.expect_value(t, differ, 1)
}
