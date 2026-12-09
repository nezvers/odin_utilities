package tui

import "core:testing"

// Hyperlinks (OSC 8): a cell can carry a link, a terminal makes the text clickable (Ctrl+click and the like). Like clusters the urls are interned in a
// table the program gives `TuiConfig.links` (up to LINK_POOL_MAX entries, urls up to LINK_URL_MAX bytes) and a cell holds the index, so the diff
// compares cells as before. Without a table, or for a url that is too long or holds control characters, nothing is linked. Drawing over a cell
// removes its link; `TuiLinkRect` marks what is drawn already.

LINK_URL_MAX :: 128
LINK_POOL_MAX :: 1024

Link :: struct {
    url: [LINK_URL_MAX]u8,
    length: u8,
}

// The url a cell links to ("" for none).
TuiLinkOf :: proc(t: ^Tui, cell: Cell) -> string {
    if cell.link == 0 || int(cell.link) > t.link_count {
        return ""
    }
    entry: ^Link = &t.links[cell.link - 1]
    return string(entry.url[:entry.length])
}

// The cells of `rect` (inside the clip) link to `url`; an empty url takes the links away. False when the url cannot be a link.
TuiLinkRect :: proc(t: ^Tui, rect: Rect, url: string) -> bool {
    id: u16
    if url != "" {
        id = LinkIntern(t, url)
        if id == 0 {
            return false
        }
    }
    area: Rect = TuiRectIntersect(rect, TuiClipRect(t))
    for y in area.y ..< area.y + area.height {
        for x in area.x ..< area.x + area.width {
            t.back[y * t.columns + x].link = id
        }
    }
    return true
}

// Text that links to `url`: drawn like `TuiText`, then marked. Returns the column after it.
TuiTextLink :: proc(t: ^Tui, x: int, y: int, text: string, url: string, style: Style = {}) -> int {
    end: int = TuiText(t, x, y, text, style)
    TuiLinkRect(t, {x, y, end - x, 1}, url)
    return end
}

@(private)
LinkIntern :: proc(t: ^Tui, url: string) -> u16 {
    if len(url) > LINK_URL_MAX {
        return 0
    }
    for b in transmute([]u8)url {
        if b < 0x20 || b == 0x7f {
            return 0                                     // would end the escape sequence early
        }
    }
    for index in 0 ..< t.link_count {
        entry: ^Link = &t.links[index]
        if string(entry.url[:entry.length]) == url {
            return u16(index + 1)
        }
    }
    if t.link_count >= len(t.links) {
        LinkCompact(t, true)
        if t.link_count >= len(t.links) {
            return 0
        }
    }
    entry: ^Link = &t.links[t.link_count]
    entry^ = {}
    copy(entry.url[:], url)
    entry.length = u8(len(url))
    t.link_count += 1
    return u16(t.link_count)
}

// Drops the urls no cell uses (done when the table is nearly full, `force`: when it is full).
@(private)
LinkCompact :: proc(t: ^Tui, force: bool = false) {
    if !force && t.link_count * 4 < len(t.links) * 3 {
        return
    }
    used: [LINK_POOL_MAX + 1]bool
    for cell in t.back {
        used[cell.link] = true
    }
    for cell in t.front {
        if cell.link != 0 && int(cell.link) <= len(t.links) {
            used[cell.link] = true
        }
    }
    remap: [LINK_POOL_MAX + 1]u16
    kept: int
    for index in 1 ..= t.link_count {
        if used[index] {
            t.links[kept] = t.links[index - 1]
            kept += 1
            remap[index] = u16(kept)
        }
    }
    for &cell in t.back {
        cell.link = remap[cell.link]
    }
    for &cell in t.front {
        if cell.link != 0 && int(cell.link) <= t.link_count {
            cell.link = remap[cell.link]
        }
    }
    t.link_count = kept
    t.shown.link = remap[t.shown.link] if t.shown.link != 0 else 0
}

@(test)
LinkTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 2]Cell
    output: [512]byte
    events: [4]Event
    paste: [8]byte
    links: [4]Link
    memory: MemoryBackend
    MemoryBackendInit(&memory, 10, 2)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = {}, cells = cells[:], output = output[:], events = events[:], paste = paste[:], links = links[:]})
    testing.expect(t, ok)
    count :: proc(m: ^MemoryBackend, text: string) -> int {
        found: int
        data: string = string(m.written[:])
        for index in 0 ..< len(data) - len(text) + 1 {
            found += 1 if data[index:index + len(text)] == text else 0
        }
        return found
    }
    TuiClear(&screen)
    TuiTextLink(&screen, 1, 0, "docs", "https://example.org/a")
    TuiText(&screen, 5, 0, "x", {})
    testing.expect_value(t, TuiLinkOf(&screen, TuiCellAt(&screen, 2, 0)), "https://example.org/a")
    testing.expect_value(t, TuiLinkOf(&screen, TuiCellAt(&screen, 5, 0)), "")
    TuiPresent(&screen)
    // opened once for the run of four cells, closed before the text that follows and at the end of the frame
    testing.expect_value(t, count(&memory, "\x1b]8;;https://example.org/a\x1b\\"), 1)
    testing.expect_value(t, count(&memory, "\x1b]8;;\x1b\\"), 1)
    testing.expect_value(t, screen.shown.link, u16(0))

    // nothing changed: nothing is sent; drawing over a linked cell removes its link
    length: int = len(memory.written)
    TuiPresent(&screen)
    testing.expect_value(t, len(memory.written), length)
    TuiPut(&screen, 2, 0, 'o', {})
    testing.expect_value(t, TuiLinkOf(&screen, TuiCellAt(&screen, 2, 0)), "")

    // a url with a control character, or a longer one than fits, is refused
    testing.expect(t, !TuiLinkRect(&screen, {0, 1, 2, 1}, "http://x\x1b[31m"))
    long: [LINK_URL_MAX + 1]u8
    for &b in long {
        b = 'a'
    }
    testing.expect(t, !TuiLinkRect(&screen, {0, 1, 2, 1}, string(long[:])))

    // a full table is swept of the urls no cell shows
    for name in ([?]string{"a", "b", "c", "d"}) {
        testing.expect(t, TuiLinkRect(&screen, {0, 1, 1, 1}, name))
    }
    testing.expect(t, TuiLinkRect(&screen, {0, 1, 1, 1}, "e"))
    testing.expect_value(t, TuiLinkOf(&screen, TuiCellAt(&screen, 0, 1)), "e")
    testing.expect_value(t, TuiLinkOf(&screen, TuiCellAt(&screen, 1, 0)), "https://example.org/a")     // still there after the sweep
    testing.expect_value(t, screen.link_count, 4)
}
