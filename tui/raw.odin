package tui

import "core:testing"

// Raw output inside a frame: bytes that are not cells, for graphics (sixel, the kitty graphics protocol). The program says "this rectangle shows
// these bytes": `TuiRaw`. `TuiPresent` writes them after the cells, at the top left of the rectangle, only when they are new (another rectangle
// or version than the frame before), and takes care of what the cells do to them:
// - the rectangle is blanked (the picture is the content of those cells); when anything else is drawn over a cell of it in the same frame (a popup,
//   a toast) the picture is not shown at all that frame, so it never covers what is drawn on top of it;
// - when a picture is no longer there (moved, covered, not registered) its cells are written again and its `erase` bytes are sent (the kitty
//   protocol keeps an image until it is deleted, sixel is overwritten by the cells).
// No allocation: `data` and the encoding of it are the caller's memory until `TuiPresent` returns. Limits: RAW_MAX pictures a frame; keep a
// picture off the last row and column (a terminal scrolls when the picture reaches them); the terminal must understand the bytes (ask it first).

RAW_MAX :: 8
RAW_ERASE_MAX :: 32
RAW_MARK :: rune(0xF8FF)                                 // what the blanked cells hold until `TuiPresent` (a private use character nothing else draws)

Raw :: struct {
    rect: Rect,
    version: u64,                                        // same rectangle and version as before: nothing is sent
    data: []byte,
    erase: [RAW_ERASE_MAX]u8,
    erase_length: int,
    send: bool,
}

// Registers a picture for this frame. `data` may be empty when `TuiRawKept` said the same picture is shown already (so nothing has to be
// encoded); `erase` is what takes the picture away again (at most RAW_ERASE_MAX bytes). False when the rectangle is not inside the clip or the
// frame has RAW_MAX pictures already.
TuiRaw :: proc(t: ^Tui, rect: Rect, version: u64, data: []byte, erase: string = "") -> bool {
    clip: Rect = TuiClipRect(t)
    if rect.width <= 0 || rect.height <= 0 || TuiRectIntersect(rect, clip) != rect || t.raw_count >= RAW_MAX {
        return false
    }
    for y in rect.y ..< rect.y + rect.height {
        for x in rect.x ..< rect.x + rect.width {
            t.back[y * t.columns + x] = {character = RAW_MARK}
        }
    }
    raw: Raw = {rect = rect, version = version, data = data}
    raw.erase_length = min(len(erase), RAW_ERASE_MAX)
    copy(raw.erase[:], erase[:raw.erase_length])
    t.raws[t.raw_count] = raw
    t.raw_count += 1
    return true
}

// Is this picture (rectangle and version) what the terminal shows now? Then `TuiRaw` needs no data.
TuiRawKept :: proc(t: ^Tui, rect: Rect, version: u64) -> bool {
    for index in 0 ..< t.raw_shown_count {
        shown: ^Raw = &t.raws_shown[index]
        if shown.rect == rect && shown.version == version {
            return true
        }
    }
    return false
}

// Before the cells are compared: finds which pictures show, blanks their cells, takes the removed ones away.
@(private)
RawPrepare :: proc(t: ^Tui) {
    showing: [RAW_MAX]Raw
    count: int
    screen: Rect = TuiScreenRect(t)
    for index in 0 ..< t.raw_count {
        raw: Raw = t.raws[index]
        area: Rect = TuiRectIntersect(raw.rect, screen)
        covered: bool = area != raw.rect
        for y in area.y ..< area.y + area.height {
            for x in area.x ..< area.x + area.width {
                cell: ^Cell = &t.back[y * t.columns + x]
                if cell.character == RAW_MARK && cell.cluster == 0 {
                    cell^ = {character = ' '}
                } else {
                    covered = true
                }
            }
        }
        if covered {
            continue
        }
        raw.send = !TuiRawKept(t, raw.rect, raw.version)
        if raw.send && len(raw.data) == 0 {
            continue
        }
        showing[count] = raw
        count += 1
    }
    for index in 0 ..< t.raw_shown_count {
        old: Raw = t.raws_shown[index]
        still: bool
        for new_index in 0 ..< count {
            still ||= showing[new_index].rect == old.rect && showing[new_index].version == old.version
        }
        if still {
            continue
        }
        if old.erase_length > 0 {
            TuiWrite(t, string(old.erase[:old.erase_length]))
        }
        area: Rect = TuiRectIntersect(old.rect, screen)
        for y in area.y ..< area.y + area.height {
            for x in area.x ..< area.x + area.width {
                t.front[y * t.columns + x] = CELL_UNKNOWN    // written again
            }
        }
    }
    t.raws = showing
    t.raw_count = count
}

// After the cells: the new pictures; then what is shown is what was just registered.
@(private)
RawSend :: proc(t: ^Tui, begin: proc(t: ^Tui, begun: ^bool), begun: ^bool) {
    for index in 0 ..< t.raw_count {
        raw: ^Raw = &t.raws[index]
        if !raw.send {
            continue
        }
        begin(t, begun)
        MoveTo(t, raw.rect.x, raw.rect.y)
        TuiWrite(t, string(raw.data))
        t.shown.position_known = false
        t.shown.style_known = false
    }
    for index in 0 ..< t.raw_count {
        t.raws[index].data = nil
    }
    t.raws_shown = t.raws
    t.raw_shown_count = t.raw_count
    t.raw_count = 0
}

// The erase bytes of what is shown (the way out).
@(private)
RawEraseAll :: proc(t: ^Tui) {
    for index in 0 ..< t.raw_shown_count {
        shown: ^Raw = &t.raws_shown[index]
        if shown.erase_length > 0 {
            TuiWrite(t, string(shown.erase[:shown.erase_length]))
        }
    }
    t.raw_shown_count = 0
}

@(test)
RawTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 4]Cell
    output: [256]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 10, 4)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = {}, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    count :: proc(m: ^MemoryBackend, text: string) -> int {
        found: int
        data: string = string(m.written[:])
        for index in 0 ..< len(data) - len(text) + 1 {
            if data[index:index + len(text)] == text {
                found += 1
            }
        }
        return found
    }
    frame :: proc(screen: ^Tui, rect: Rect, version: u64, data: string, cover: bool = false) {
        TuiClear(screen)
        if !TuiRawKept(screen, rect, version) {
            TuiRaw(screen, rect, version, transmute([]byte)data, "<gone>")
        } else {
            TuiRaw(screen, rect, version, nil, "<gone>")
        }
        if cover {
            TuiPut(screen, rect.x, rect.y, 'x', {})      // something drawn over the picture
        }
        TuiPresent(screen)
    }
    area: Rect = {2, 1, 3, 2}

    // sent once: the same picture again sends nothing
    frame(&screen, area, 1, "<pic1>")
    testing.expect_value(t, count(&memory, "<pic1>"), 1)
    testing.expect_value(t, count(&memory, "\x1b[2;3H<pic1>"), 1)
    frame(&screen, area, 1, "<pic1>")
    frame(&screen, area, 1, "<pic1>")
    testing.expect_value(t, count(&memory, "<pic1>"), 1)
    testing.expect_value(t, TuiCellAt(&screen, 2, 1).character, ' ')     // the cells under it are blank, not the mark

    // a new version is sent again, the old one is erased first
    frame(&screen, area, 2, "<pic2>")
    testing.expect_value(t, count(&memory, "<pic2>"), 1)
    testing.expect_value(t, count(&memory, "<gone>"), 1)

    // something drawn over it: not shown, and taken away
    frame(&screen, area, 2, "<pic2>", cover = true)
    testing.expect_value(t, count(&memory, "<pic2>"), 1)
    testing.expect_value(t, count(&memory, "<gone>"), 2)
    testing.expect_value(t, TuiCellAt(&screen, 2, 1).character, 'x')

    // uncovered it comes back (sent again, as the terminal lost it)
    frame(&screen, area, 2, "<pic2>")
    testing.expect_value(t, count(&memory, "<pic2>"), 2)

    // moved: the old place is taken away and its cells are written again
    frame(&screen, {5, 1, 3, 2}, 2, "<pic2>")
    testing.expect_value(t, count(&memory, "<pic2>"), 3)
    testing.expect_value(t, count(&memory, "<gone>"), 3)

    // not registered any more: taken away; the way out takes away the rest
    TuiClear(&screen)
    TuiPresent(&screen)
    testing.expect_value(t, count(&memory, "<gone>"), 4)
    frame(&screen, area, 3, "<pic3>")
    TuiClose(&screen)
    testing.expect_value(t, count(&memory, "<gone>"), 5)

    // outside the clip or the screen: refused
    testing.expect(t, !TuiRaw(&screen, {8, 1, 5, 2}, 1, nil))
}
