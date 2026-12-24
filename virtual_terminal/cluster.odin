package vt

import "core:fmt"
import "core:testing"
import "core:unicode/utf8"
import tui "../terminal_ui"

// Characters of several code points (a letter and its accent, a flag, an emoji with a skin tone, a family joined by zero width joiners) and hyperlinks
// (OSC 8). A cell holds an index into a table of the emulator (`VtConfig.clusters`, `VtConfig.links`, the same entry types as `tui`'s); `VtDraw`
// puts them into the tables of the `Tui` it draws into. Without a table only the first code point is kept and links are ignored.

// Does the next code point come right after the last printed character (the cursor did not go anywhere else since)?
@(private)
RunContinues :: proc(v: ^Vt) -> bool {
    if v.cursor.y != v.run_y || v.run_x + v.run_width > v.columns {
        return false
    }
    after: int = v.run_x + v.run_width
    if v.cursor.pending_wrap {
        if v.cursor.x != v.columns - 1 || after != v.columns {
            return false
        }
    } else if v.cursor.x != after {
        return false
    }
    return VtRow(v, v.run_y)[v.run_x].character == v.run[0]
}

// The code point `c` belongs to the character at the run: it joins the cluster of that cell, which may become two cells wide.
@(private)
RunExtend :: proc(v: ^Vt, c: rune) {
    if v.run_count >= tui.CLUSTER_RUNES {
        return
    }
    v.run[v.run_count] = c
    v.run_count += 1
    row: []tui.Cell = VtRow(v, v.run_y)
    width: int = tui.TuiClusterWidth(v.run[:v.run_count])
    if width == 2 && v.run_width == 1 && v.run_x + 1 < v.columns && !v.cursor.pending_wrap {
        DetachAt(v, row, v.run_x + 1)
        row[v.run_x].part = .HEAD
        row[v.run_x + 1] = {style = row[v.run_x].style, part = .TAIL, link = row[v.run_x].link}
        v.run_width = 2
        if v.run_x + 2 >= v.columns {
            v.cursor.x = v.columns - 1
            v.cursor.pending_wrap = true
        } else {
            v.cursor.x = v.run_x + 2
        }
    }
    if v.run_count > 1 {
        row[v.run_x].cluster = ClusterIntern(v, v.run[:v.run_count])
    }
}

@(private)
ClusterIntern :: proc(v: ^Vt, runes: []rune) -> u16 {
    for index in 0 ..< v.cluster_count {
        entry: ^tui.Cluster = &v.clusters[index]
        if int(entry.count) != len(runes) {
            continue
        }
        same: bool = true
        for position in 0 ..< len(runes) {
            same &&= entry.runes[position] == runes[position]
        }
        if same {
            return u16(index + 1)
        }
    }
    if v.cluster_count >= len(v.clusters) {
        ClusterCompact(v)
        if v.cluster_count >= len(v.clusters) {
            return 0
        }
    }
    entry: ^tui.Cluster = &v.clusters[v.cluster_count]
    entry^ = {}
    copy(entry.runes[:], runes)
    entry.count = u8(len(runes))
    v.cluster_count += 1
    return u16(v.cluster_count)
}

// Every cell the emulator holds (both screens and the history).
@(private)
EachCell :: proc(v: ^Vt, visit: proc(cell: ^tui.Cell, data: rawptr), data: rawptr) {
    for &cell in v.main {
        visit(&cell, data)
    }
    for &cell in v.alt {
        visit(&cell, data)
    }
    for &cell in v.history {
        visit(&cell, data)
    }
    for cells in v.kept[:v.kept_count] {
        for &cell in cells {
            visit(&cell, data)
        }
    }
}

// Cells copied out of the emulator that are still shown (the copy mode of `terminal_multiplexer`, any other view of a pane's history): when the cluster or
// link table is full the entries they use stay and their indexes are renumbered with the others', else they would show another cluster or link. Each holder
// keeps its own slice and gives it back with `VtForgetCells` before freeing it. False when `VT_KEPT_MAX` slices are kept already: the copy would not be
// renumbered, so the caller must not show it (fixed storage, no growing). An empty slice needs nothing and is not counted.
VtKeepCells :: proc(v: ^Vt, cells: []tui.Cell) -> bool {
    if len(cells) == 0 {
        return true
    }
    for kept in v.kept[:v.kept_count] {
        if raw_data(kept) == raw_data(cells) && len(kept) == len(cells) {
            return true                                  // the same copy twice is one holder
        }
    }
    if v.kept_count == VT_KEPT_MAX {
        return false
    }
    v.kept[v.kept_count] = cells
    v.kept_count += 1
    return true
}

// The copy is no longer shown (it is freed next): its entries go at the next sweep. A slice that was not kept is ignored.
VtForgetCells :: proc(v: ^Vt, cells: []tui.Cell) {
    for index in 0 ..< v.kept_count {
        if raw_data(v.kept[index]) == raw_data(cells) && len(v.kept[index]) == len(cells) {
            v.kept_count -= 1
            v.kept[index] = v.kept[v.kept_count]         // swap back: the order of holders does not matter
            v.kept[v.kept_count] = nil
            return
        }
    }
}

@(private)
ClusterCompact :: proc(v: ^Vt) {
    used: [tui.CLUSTER_POOL_MAX + 1]bool
    EachCell(v, proc(cell: ^tui.Cell, data: rawptr) {(^[tui.CLUSTER_POOL_MAX + 1]bool)(data)[cell.cluster] = true}, &used)
    remap: [tui.CLUSTER_POOL_MAX + 1]u16
    kept: int
    for index in 1 ..= v.cluster_count {
        if used[index] {
            v.clusters[kept] = v.clusters[index - 1]
            kept += 1
            remap[index] = u16(kept)
        }
    }
    EachCell(v, proc(cell: ^tui.Cell, data: rawptr) {cell.cluster = (^[tui.CLUSTER_POOL_MAX + 1]u16)(data)[cell.cluster]}, &remap)
    v.cluster_count = kept
}

// The entry of the table for `url` (0: none, too long, with control characters, or no room); "" is no link.
@(private)
LinkIntern :: proc(v: ^Vt, url: string) -> u16 {
    if url == "" || len(url) > tui.LINK_URL_MAX {
        return 0
    }
    for b in transmute([]u8)url {
        if b < 0x20 || b == 0x7f {
            return 0
        }
    }
    for index in 0 ..< v.link_count {
        entry: ^tui.Link = &v.links[index]
        if string(entry.url[:entry.length]) == url {
            return u16(index + 1)
        }
    }
    if v.link_count >= len(v.links) {
        LinkCompact(v)
        if v.link_count >= len(v.links) {
            return 0
        }
    }
    entry: ^tui.Link = &v.links[v.link_count]
    entry^ = {}
    copy(entry.url[:], url)
    entry.length = u8(len(url))
    v.link_count += 1
    return u16(v.link_count)
}

@(private)
LinkCompact :: proc(v: ^Vt) {
    used: [tui.LINK_POOL_MAX + 1]bool
    used[v.link] = true
    EachCell(v, proc(cell: ^tui.Cell, data: rawptr) {(^[tui.LINK_POOL_MAX + 1]bool)(data)[LinkIndex(cell^)] = true}, &used)
    remap: [tui.LINK_POOL_MAX + 1]u16
    kept: int
    for index in 1 ..= v.link_count {
        if used[index] {
            v.links[kept] = v.links[index - 1]
            kept += 1
            remap[index] = u16(kept)
        }
    }
    EachCell(v, proc(cell: ^tui.Cell, data: rawptr) {cell.link = (^[tui.LINK_POOL_MAX + 1]u16)(data)[LinkIndex(cell^)] | (cell.link & WRAP_BIT)}, &remap)
    v.link = remap[v.link]
    v.link_count = kept
}

// The url a cell links to ("" for none).
VtLinkOf :: proc(v: ^Vt, cell: tui.Cell) -> string {
    index: u16 = LinkIndex(cell)
    if index == 0 || int(index) > v.link_count {
        return ""
    }
    entry: ^tui.Link = &v.links[index - 1]
    return string(entry.url[:entry.length])
}

// All the text of a cell (the whole cluster), into `buffer`.
VtCellText :: proc(v: ^Vt, cell: tui.Cell, buffer: []byte) -> string {
    runes: [tui.CLUSTER_RUNES]rune
    count: int = 1
    runes[0] = cell.character if cell.character != 0 else ' '
    if cell.cluster != 0 && int(cell.cluster) <= v.cluster_count {
        entry: tui.Cluster = v.clusters[cell.cluster - 1]
        runes, count = entry.runes, int(entry.count)
    }
    length: int
    for index in 0 ..< count {
        encoded, size := utf8.encode_rune(runes[index])
        if length + size > len(buffer) {
            break
        }
        copy(buffer[length:], encoded[:size])
        length += size
    }
    return string(buffer[:length])
}

@(private)
ClusterVt :: struct {
    v: Vt,
    cells: [2 * 20 * 5]tui.Cell,
    history: [10 * 20]tui.Cell,
    replies: [256]byte,
}

@(private)
W :: proc(v: ^Vt, text: string) {
    VtWrite(v, transmute([]byte)text)
}

// A full table renumbers its entries: cells copied out keep theirs only when they were handed to `VtKeepCells`.
@(test)
KeptCellsTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    clusters: [3]tui.Cluster
    links: [3]tui.Link
    testing.expect(t, VtInit(&s.v, {columns = 20, rows = 5, cells = s.cells[:], history = s.history[:], replies = s.replies[:], clusters = clusters[:], links = links[:]}))
    v: ^Vt = &s.v
    buffer: [64]byte
    // three links and three clusters fill the tables; row 0 is copied out with the last of each
    W(v, "\x1b]8;;a\x1b\\1\x1b]8;;b\x1b\\2\x1b]8;;\x1b\\e\u0301o\u0301\r\n\x1b]8;;c\x1b\\3\x1b]8;;\x1b\\u\u0301")
    kept: [20]tui.Cell
    copy(kept[:], VtRow(v, 1))
    testing.expect(t, VtKeepCells(v, kept[:]))
    // the screen and history are cleared: only the kept copy still uses `c` and `ú`
    W(v, "\x1b[2J\x1b[3J\x1b[H")
    // a new link and cluster each need a place: the table is swept
    W(v, "\x1b]8;;d\x1b\\4\x1b]8;;\x1b\\a\u0301")
    testing.expect_value(t, VtLinkOf(v, VtCell(v, 0, 0)), "d")
    testing.expect_value(t, VtCellText(v, VtCell(v, 1, 0), buffer[:]), "a\u0301")
    testing.expect_value(t, VtLinkOf(v, kept[0]), "c")
    testing.expect_value(t, VtCellText(v, kept[1], buffer[:]), "u\u0301")
    testing.expect_value(t, v.link_count, 2)
    testing.expect_value(t, v.cluster_count, 2)
    // without it, the copy is not looked at: its entries go
    VtForgetCells(v, kept[:])
    testing.expect_value(t, v.kept_count, 0)
    W(v, "\x1b[2J\x1b[H\x1b]8;;e\x1b\\5\x1b]8;;f\x1b\\6\x1b]8;;g\x1b\\7\x1b]8;;\x1b\\")
    testing.expect(t, VtLinkOf(v, kept[0]) != "c", "the copy was not kept")
}

// Two holders at once: each copy keeps its entries through a sweep, and one that is given back no longer holds the other's.
@(test)
KeptCellsTwoHoldersTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    clusters: [3]tui.Cluster
    links: [3]tui.Link
    testing.expect(t, VtInit(&s.v, {columns = 20, rows = 5, cells = s.cells[:], history = s.history[:], replies = s.replies[:], clusters = clusters[:], links = links[:]}))
    v: ^Vt = &s.v
    buffer: [64]byte
    first, second: [20]tui.Cell
    W(v, "\x1b]8;;a\x1b\\1\x1b]8;;\x1b\\e\u0301")
    copy(first[:], VtRow(v, 0))
    testing.expect(t, VtKeepCells(v, first[:]))
    testing.expect(t, VtKeepCells(v, first[:]), "the same copy again")
    W(v, "\x1b[2J\x1b[3J\x1b[H\x1b]8;;b\x1b\\2\x1b]8;;\x1b\\o\u0301")
    copy(second[:], VtRow(v, 0))
    testing.expect(t, VtKeepCells(v, second[:]))
    testing.expect_value(t, v.kept_count, 2)
    // 3 places, 2 kept: one new link and cluster take the last, cleared away; the next ones make the tables sweep, and both copies are swept with the screen
    W(v, "\x1b[2J\x1b[3J\x1b[H\x1b]8;;c\x1b\\3\x1b]8;;\x1b\\u\u0301\x1b[2J\x1b[3J\x1b[H\x1b]8;;d\x1b\\4\x1b]8;;\x1b\\i\u0301")
    testing.expect_value(t, VtLinkOf(v, first[0]), "a")
    testing.expect_value(t, VtCellText(v, first[1], buffer[:]), "e\u0301")
    testing.expect_value(t, VtLinkOf(v, second[0]), "b")
    testing.expect_value(t, VtCellText(v, second[1], buffer[:]), "o\u0301")
    testing.expect_value(t, VtLinkOf(v, VtCell(v, 0, 0)), "d")
    testing.expect_value(t, VtCellText(v, VtCell(v, 1, 0), buffer[:]), "i\u0301")
    // the first goes: its entries are free at the next sweep, the second's stay
    VtForgetCells(v, first[:])
    testing.expect_value(t, v.kept_count, 1)
    W(v, "\x1b[2J\x1b[3J\x1b[H\x1b]8;;e\x1b\\5\x1b]8;;f\x1b\\6\x1b]8;;\x1b\\")
    testing.expect_value(t, VtLinkOf(v, second[0]), "b")
    testing.expect_value(t, VtLinkOf(v, VtCell(v, 1, 0)), "f")
    testing.expect(t, VtLinkOf(v, first[0]) != "a", "the copy given back was not kept")
    VtForgetCells(v, first[:])                           // given back twice: nothing happens
    testing.expect_value(t, v.kept_count, 1)
    // the list is fixed: past VT_KEPT_MAX a copy is refused
    more: [VT_KEPT_MAX][1]tui.Cell
    for index in 0 ..< VT_KEPT_MAX - 1 {
        testing.expect(t, VtKeepCells(v, more[index][:]))
    }
    testing.expect(t, !VtKeepCells(v, more[VT_KEPT_MAX - 1][:]), "full")
    testing.expect(t, VtKeepCells(v, nil), "an empty copy needs no place")
}

@(test)
ClusterTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    clusters: [16]tui.Cluster
    links: [4]tui.Link
    ok: bool = VtInit(&s.v, {columns = 20, rows = 5, cells = s.cells[:], history = s.history[:], replies = s.replies[:], clusters = clusters[:], links = links[:]})
    testing.expect(t, ok)
    v: ^Vt = &s.v
    buffer: [64]byte
    // a letter and its accent are one cell
    W(v, "éx")
    testing.expect_value(t, v.cursor.x, 2)
    testing.expect_value(t, VtCellText(v, VtCell(v, 0, 0), buffer[:]), "é")
    testing.expect_value(t, VtCell(v, 1, 0).character, 'x')
    // a flag takes two cells and is one cluster
    W(v, "\r\n\U0001F1E9\U0001F1EA!")
    testing.expect_value(t, VtCell(v, 0, 1).part, tui.CellPart.HEAD)
    testing.expect_value(t, VtCell(v, 1, 1).part, tui.CellPart.TAIL)
    testing.expect_value(t, VtCellText(v, VtCell(v, 0, 1), buffer[:]), "\U0001F1E9\U0001F1EA")
    testing.expect_value(t, VtCell(v, 2, 1).character, '!')
    // an emoji with a skin tone and a text emoji with the variation selector
    W(v, "\r\n\U0001F44D\U0001F3FD.❤️.")
    testing.expect_value(t, VtCell(v, 0, 2).part, tui.CellPart.HEAD)
    testing.expect_value(t, VtCell(v, 2, 2).character, '.')
    testing.expect_value(t, VtCell(v, 3, 2).part, tui.CellPart.HEAD)
    testing.expect_value(t, VtCell(v, 5, 2).character, '.')
    // a mark after a cursor move does not belong to the character before
    W(v, "\x1b[4;1Hab\x1b[4;1H́")
    testing.expect_value(t, VtCell(v, 0, 3).cluster, 0)
    // a link is on the cells written while it is on
    W(v, "\x1b[5;1Hx\x1b]8;;https://example.org/a\x1b\\link\x1b]8;;\x1b\\y")
    testing.expect_value(t, VtLinkOf(v, VtCell(v, 0, 4)), "")
    testing.expect_value(t, VtLinkOf(v, VtCell(v, 1, 4)), "https://example.org/a")
    testing.expect_value(t, VtLinkOf(v, VtCell(v, 4, 4)), "https://example.org/a")
    testing.expect_value(t, VtLinkOf(v, VtCell(v, 5, 4)), "")
    testing.expect_value(t, v.link_count, 1)
    // a full table is swept: entries nothing shows are reused
    for i in 0 ..< 12 {
        W(v, "\x1b[1;1H\x1b[2J")
        W(v, fmt.tprintf("\x1b]8;;http://h/%d\x1b\\z\x1b]8;;\x1b\\", i))
    }
    testing.expect(t, v.link_count <= len(links))
}
