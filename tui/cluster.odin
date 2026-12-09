package tui

import "core:testing"
import "core:unicode/utf8"
import unicode "../unicode_data"

// Grapheme clusters. What a person calls one character can be several code points: a letter and its accent, a flag (two regional indicators), an
// emoji with a skin tone, a family joined by zero width joiners. A cell shows the first code point in `Cell.character`; when there are more, `Cell.cluster`
// names an entry of the table the program gave the Tui (`TuiConfig.clusters`), which holds all of them. Entries are interned (one per distinct
// cluster, so two cells show the same cluster when their indexes are equal and the diff renderer needs no more than a compare of the cells),
// and the table is swept when it is nearly full (`ClusterCompact`, called by `TuiPresent`). Without a table, or when it is full of clusters in use,
// the cluster is drawn as its first code point.

CLUSTER_RUNES :: 12                                      // code points kept of a cluster (a family of four joined people is 7)
CLUSTER_POOL_MAX :: 4096

Cluster :: struct {
    runes: [CLUSTER_RUNES]rune,
    count: u8,
}

// The code points of a cluster that was drawn into a cell (the first only for a cell without a cluster entry).
TuiClusterRunes :: proc(t: ^Tui, cell: Cell, into: ^[CLUSTER_RUNES]rune) -> int {
    if cell.cluster != 0 && int(cell.cluster) <= len(t.clusters) {
        entry: Cluster = t.clusters[cell.cluster - 1]
        into^ = entry.runes
        return int(entry.count)
    }
    into[0] = TuiCharacter(cell)
    return 1
}

// The text of the cell at (x, y) of the back buffer, the whole cluster, into `buffer`. A tail cell of a wide character gives "".
TuiClusterAt :: proc(t: ^Tui, x: int, y: int, buffer: []byte) -> string {
    if x < 0 || y < 0 || x >= t.columns || y >= t.rows {
        return ""
    }
    return ClusterText(t, t.back[y * t.columns + x], buffer)
}

@(private)
ClusterText :: proc(t: ^Tui, cell: Cell, buffer: []byte) -> string {
    if cell.part == .TAIL {
        return ""
    }
    runes: [CLUSTER_RUNES]rune
    count: int = TuiClusterRunes(t, cell, &runes)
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

// How many cells a cluster takes, one or two. The width of its first code point, but two for a text style emoji followed by the emoji
// variation selector (U+FE0F), for a flag, for an emoji with a skin tone and for a sequence joined with zero width joiners.
TuiClusterWidth :: proc(runes: []rune) -> int {
    if len(runes) == 0 {
        return 0
    }
    first: rune = runes[0]
    variation: rune
    if len(runes) > 1 && (runes[1] == 0xFE0F || runes[1] == 0xFE0E) {
        variation = runes[1]
    }
    width: int = unicode.ClusterWidth(first, variation)
    if width == 0 || len(runes) == 1 {
        return width
    }
    if first >= 0x1F1E6 && first <= 0x1F1FF && runes[1] >= 0x1F1E6 && runes[1] <= 0x1F1FF {
        return 2                                         // a flag
    }
    if unicode.RuneExtendedPictographic(first) && variation != 0xFE0E {
        for character in runes[1:] {
            if character == 0x200D || (character >= 0x1F3FB && character <= 0x1F3FF) {
                return 2                                 // joined with others, or with a skin tone
            }
        }
    }
    return width
}

// The text is one cluster (the caller cut it at a break). Returns its code points; more than CLUSTER_RUNES are dropped.
@(private)
ClusterDecode :: proc(text: string, runes: ^[CLUSTER_RUNES]rune) -> int {
    count: int
    for character in text {
        if count == CLUSTER_RUNES {
            break
        }
        runes[count] = character
        count += 1
    }
    return count
}

// The table entry for these code points (added when it is new); 0 when there is no table or no room.
@(private)
ClusterIntern :: proc(t: ^Tui, runes: []rune) -> u16 {
    for index in 0 ..< t.cluster_count {
        entry: ^Cluster = &t.clusters[index]
        if int(entry.count) != len(runes) {
            continue
        }
        same: bool = true
        for position in 0 ..< len(runes) {
            if entry.runes[position] != runes[position] {
                same = false
                break
            }
        }
        if same {
            return u16(index + 1)
        }
    }
    if t.cluster_count >= len(t.clusters) {
        return 0
    }
    entry: ^Cluster = &t.clusters[t.cluster_count]
    entry^ = {}
    copy(entry.runes[:], runes)
    entry.count = u8(len(runes))
    t.cluster_count += 1
    return u16(t.cluster_count)
}

// Frees the entries that no cell of the screen or of the back buffer uses, when the table is more than three quarters full.
@(private)
ClusterCompact :: proc(t: ^Tui) {
    if t.cluster_count * 4 < len(t.clusters) * 3 {
        return
    }
    used: [CLUSTER_POOL_MAX + 1]bool
    for cell in t.back {
        used[cell.cluster] = true
    }
    for cell in t.front {
        if cell.cluster != 0 && int(cell.cluster) <= len(t.clusters) {
            used[cell.cluster] = true
        }
    }
    remap: [CLUSTER_POOL_MAX + 1]u16
    kept: int
    for index in 1 ..= t.cluster_count {
        if used[index] {
            t.clusters[kept] = t.clusters[index - 1]
            kept += 1
            remap[index] = u16(kept)
        }
    }
    for &cell in t.back {
        cell.cluster = remap[cell.cluster]
    }
    for &cell in t.front {
        if cell.cluster != 0 && int(cell.cluster) <= t.cluster_count {
            cell.cluster = remap[cell.cluster]
        }
    }
    t.cluster_count = kept
}

@(test)
ClusterTest :: proc(t: ^testing.T) {
    testing.expect_value(t, TuiClusterWidth({'e', 0x301}), 1)                       // e and a combining acute
    testing.expect_value(t, TuiClusterWidth({0x1F1E9, 0x1F1EA}), 2)                  // a flag
    testing.expect_value(t, TuiClusterWidth({0x1F44D, 0x1F3FD}), 2)                  // thumbs up with a skin tone
    testing.expect_value(t, TuiClusterWidth({0x1F468, 0x200D, 0x1F469, 0x200D, 0x1F467}), 2)   // a family
    testing.expect_value(t, TuiClusterWidth({0x2764, 0xFE0F}), 2)                    // a red heart
    testing.expect_value(t, TuiClusterWidth({0x4E16}), 2)
    testing.expect_value(t, TuiClusterWidth({}), 0)
}

@(test)
ClusterDrawTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 2]Cell
    output: [128]byte
    events: [4]Event
    paste: [8]byte
    clusters: [8]Cluster
    memory: MemoryBackend
    MemoryBackendInit(&memory, 10, 2)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = {}, cells = cells[:], output = output[:], events = events[:], paste = paste[:], clusters = clusters[:]})
    testing.expect(t, ok)
    buffer: [64]byte

    // an accent stays with its letter in one cell; a flag is two cells; the text width counts clusters
    TuiClear(&screen)
    column: int = TuiText(&screen, 0, 0, "éx🇩🇪y", {})
    testing.expect_value(t, column, 5)
    testing.expect_value(t, TuiRowText(&screen, 0, buffer[:]), "éx🇩🇪y     ")
    testing.expect_value(t, TuiCellAt(&screen, 0, 0).part, CellPart.NARROW)
    testing.expect_value(t, TuiCellAt(&screen, 2, 0).part, CellPart.HEAD)
    testing.expect_value(t, TuiCellAt(&screen, 3, 0).part, CellPart.TAIL)
    testing.expect_value(t, TuiTextWidth("éx🇩🇪y"), 5)

    // the same cluster twice is one entry of the table
    TuiPutCluster(&screen, 0, 1, "é", {})
    TuiPutCluster(&screen, 1, 1, "é", {})
    testing.expect_value(t, TuiCellAt(&screen, 0, 1).cluster, TuiCellAt(&screen, 1, 1).cluster)
    testing.expect_value(t, screen.cluster_count, 2)

    // a wide cluster at the last column of the clip does not show half: a blank keeps the place
    TuiClip(&screen, TuiRect(0, 0, 5, 2))
    testing.expect_value(t, TuiPutCluster(&screen, 4, 0, "🇩🇪", {}), 1)
    testing.expect_value(t, TuiCellAt(&screen, 4, 0).character, ' ')
    TuiClipEnd(&screen)

    // drawing over half of a wide cluster blanks the other half
    TuiPutCluster(&screen, 2, 1, "👍🏽", {})
    TuiPut(&screen, 3, 1, 'z', {})
    testing.expect_value(t, TuiCellAt(&screen, 2, 1).character, ' ')

    // a long family keeps its code points (up to CLUSTER_RUNES), one wide cell pair
    TuiPutCluster(&screen, 5, 1, "👨‍👩‍👧‍👦", {})
    runes: [CLUSTER_RUNES]rune
    testing.expect_value(t, TuiClusterRunes(&screen, TuiCellAt(&screen, 5, 1), &runes), 7)
    testing.expect_value(t, TuiCellAt(&screen, 5, 1).part, CellPart.HEAD)

    // without a table only the first code point is drawn, and the cell takes the width of it
    plain: Tui
    plain_cells: [2 * 10 * 2]Cell
    _, ok = TuiInit(&plain, {backend = TuiMemoryBackend(&memory), options = {}, cells = plain_cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    TuiClear(&plain)
    TuiPutCluster(&plain, 0, 0, "é", {})
    testing.expect_value(t, TuiRowText(&plain, 0, buffer[:]), "e         ")
}
