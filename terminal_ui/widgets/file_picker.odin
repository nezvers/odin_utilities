#+build !js
package widgets

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"
import tui ".."

// A directory browser built on `List`: the path on the top row, then "../", the directories (with a trailing "/") and the files. The one widget
// that reads the file system, so it is left out of the web build. Memory is yours and fixed: a directory with more entries than the buffers
// hold is shown a page at a time, in the same order, with a "↑ N more" and a "↓ N more" row that load the page before and after when the
// selection reaches them. A page is read by one pass over the directory that keeps the entries of the page sorted in the buffers, so any size
// works in fixed memory; the filter and the extensions narrow the page shown.

FILE_PATH_MAX :: 1024                                    // bytes of the path of the directory shown (a longer one is refused)
FILE_NAME_ERROR_MAX :: 64
FILE_HINT_MAX :: 40                                      // bytes of the size and time text of a row
FILE_HINT_ROWS :: 64                                     // rows around the view that get one

FileEntry :: struct {
    name: string,                                        // in the names buffer of the picker
    display: string,                                     // the same with a "/" after a directory's name
    is_dir: bool,                                        // a directory, or a link to one
    is_link: bool,                                       // a symbolic link (size and time are its target's)
    size: i64,
    modified: time.Time,
}

FileColumn :: enum u8 {
    SIZE,                                                // "4.2 K"; nothing for directories
    MODIFIED,                                            // "2026-11-30 14:02", local time
}

FilePickerOptions :: struct {
    extensions: []string,                                // only the files ending in one of these (".odin"), case ignored; directories always
    columns: bit_set[FileColumn],
    filter: bool,                                        // typing narrows the entries, as in `List`
}

// The memory a picker lives in. `FilePickerStorage` below makes all of it as one struct.
FilePickerBuffers :: struct {
    entries: []FileEntry,                                // the most files and directories of a listing
    names: []u8,                                         // their names (about 24 bytes an entry)
    scratch: []u8,                                       // for the calls to the system, reset by every listing (the path, links: 4 KiB is plenty)
    rows: []int,                                         // three more than entries: what each row shows (FILE_ROW_UP, FILE_ROW_BEFORE, FILE_ROW_AFTER, or an entry)
    matches: []int,                                      // three more than entries: the rows the filter keeps
    items: []string,                                     // three more than entries: the text of each row
    hints: []string,                                     // three more than entries: the size and time of each row
}

// All the buffers in one struct of fixed capacities:
//
//   storage: FilePickerStorage(256, 8192, 65536)
//   picker: FilePickerState
//   FilePickerInit(&picker, FilePickerBuffersOf(&storage))
FilePickerStorage :: struct($Entries: int, $Names: int, $Scratch: int) {
    entries: [Entries]FileEntry,
    names: [Names]u8,
    scratch: [Scratch]u8,
    rows: [Entries + 3]int,
    matches: [Entries + 3]int,
    items: [Entries + 3]string,
    hints: [Entries + 3]string,
}

FilePickerBuffersOf :: proc(storage: ^FilePickerStorage($Entries, $Names, $Scratch)) -> FilePickerBuffers {
    return {storage.entries[:], storage.names[:], storage.scratch[:], storage.rows[:], storage.matches[:], storage.items[:], storage.hints[:]}
}

FilePickerState :: struct {
    using list: ListState,                               // first: the address of the picker is the list's, `UiFocus(&ui, &picker)` focuses it
    dir: [FILE_PATH_MAX]u8,
    dir_length: int,
    show_hidden: bool,                                   // list the dotfiles too; Alt+H toggles it
    truncated: bool,                                     // the directory has more entries than the buffers hold: it is shown a page at a time
    before: int,                                         // entries of the directory that sort before the page shown
    after: int,                                          //   and after it (hidden files not counted unless shown)
    more_text: [2][32]u8,                                // the texts of the "↑ N more" and "↓ N more" rows
    more_length: [2]int,
    err: os.Error,                                       // why the last move failed (shown in place of the path until the next one)
    err_name: [FILE_NAME_ERROR_MAX]u8,
    err_name_length: int,
    buffers: FilePickerBuffers,
    entry_count: int,
    names_used: int,
    row_count: int,                                      // the rows of the last frame
    want: [256]u8,                                       // the name to select once listed
    want_length: int,
    hint_text: [FILE_HINT_ROWS * FILE_HINT_MAX]u8,
    offset_known: bool,
    utc_offset: time.Duration,                           // for the Modified column
    path: [FILE_PATH_MAX]u8,                             // the path FilePicker and FilePickerSelected return
    path_length: int,
}

// Takes the memory. The first `FilePicker` call lists the working directory unless `FilePickerOpen` picked another one.
FilePickerInit :: proc(state: ^FilePickerState, buffers: FilePickerBuffers) {
    assert(len(buffers.entries) > 0)
    assert(len(buffers.rows) >= len(buffers.entries) + 3 && len(buffers.matches) >= len(buffers.entries) + 3)
    assert(len(buffers.items) >= len(buffers.entries) + 3 && len(buffers.hints) >= len(buffers.entries) + 3)
    state^ = {buffers = buffers}
    state.shown = buffers.matches
}

// The directory shown (absolute).
FilePickerDir :: proc(state: ^FilePickerState) -> string {
    return string(state.dir[:state.dir_length])
}

// A directory browser. Every key of `List` works; Enter or a double click opens a directory or chooses a file, Backspace (on an empty filter)
// goes up, Alt+H shows or hides the dotfiles. Returns the path of the file chosen this frame (valid until the next call). A directory that
// cannot be read leaves the picker where it was, with the error on the top row. The entries are read when the directory changes; `FilePickerReload`
// reads them again.
//
//   if path, ok := FilePicker(&ui, inner, &picker, {columns = {.SIZE}}); ok { OpenFile(path) }
FilePicker :: proc(ui: ^Ui, area: tui.Rect, state: ^FilePickerState, options: FilePickerOptions = {}) -> (path: string, ok: bool) {
    if state.dir_length == 0 {
        FilePickerOpen(state, ".")
    }
    if area.width <= 0 || area.height <= 0 {
        return
    }
    body: tui.Rect = area
    top: tui.Rect
    top, body = tui.TuiRectCutTop(area, 1)
    FilePickerDrawDir(ui, top, state)

    count: int = FilePickerRows(state, options)
    if state.want_length > 0 {
        want: string = string(state.want[:state.want_length])
        for row in 0 ..< count {
            if index: int = state.buffers.rows[row]; index >= 0 && state.buffers.entries[index].name == want {
                state.selected = row
                state.offset = max(row - body.height / 2, 0)              // in the middle; the list clamps it
                break
            }
        }
        state.want_length = 0
    }
    FilePickerHints(state, options)
    items: []string = state.buffers.items[:count]
    listed: int = ui.access_count
    List(ui, body, items, &state.list, {scrollbar = true, filter = options.filter, hints = state.buffers.hints[:count]})
    if ui.access_count == listed {                       // `List` lists its own rows once it does; not twice
        FilePickerAccess(ui, body, state, items)
    }

    moved: bool
    // the selection reached the edge of the page: the next page comes, with the entry beside the edge selected
    if state.selected >= 0 && state.selected < count {
        switch state.buffers.rows[state.selected] {
        case FILE_ROW_BEFORE:
            FilePickerTurn(state, .BEFORE)
            moved = true
        case FILE_ROW_AFTER:
            FilePickerTurn(state, .AFTER)
            moved = true
        }
    }
    if !moved && state.activated && state.selected < count {
        index: int = state.buffers.rows[state.selected]
        switch {
        case index == FILE_ROW_UP:
            FilePickerUp(state)
            moved = true
        case index < 0:
        case state.buffers.entries[index].is_dir:
            FilePickerEnter(state, state.buffers.entries[index].name)
            moved = true
        case:
            path = FilePickerPathOf(state, state.buffers.entries[index].name)
            ok = path != ""
        }
    }

    // What the list left: Backspace on an empty filter, Alt+H.
    if UiFocused(ui, state) {
        for event, event_index in ui.events {
            if ui.handled[event_index] {
                continue
            }
            key, is_key := event.(tui.Key)
            if !is_key {
                continue
            }
            switch {
            case key.code == .BACKSPACE && key.modifiers == {}:
                FilePickerUp(state)
            case key.code == .CHARACTER && key.modifiers == {.ALT} && (key.character == 'h' || key.character == 'H'):
                // hidden files are left out while reading, so the pages fill with what is shown: read again from the top
                state.show_hidden = !state.show_hidden
                if FilePickerLoad(state, FilePickerDir(state), .START, {}) == nil {
                    state.selected, state.offset = 0, 0
                } else {
                    state.show_hidden = !state.show_hidden
                }
            case:
                continue
            }
            UiConsume(ui, event_index)
            moved = true
        }
    }
    if moved {
        ui.animating = true                              // the next frame shows where it went
    }
    return
}

// Shows `dir` (relative to the working directory, or absolute) from its top, with an empty filter. When it cannot be read the picker stays
// where it was and the error is returned (and shown). A directory that does not fit the buffers is shown a page at a time (`state.truncated`).
FilePickerOpen :: proc(state: ^FilePickerState, dir: string) -> os.Error {
    if err := FilePickerLoad(state, dir, .START, {}); err != nil {
        state.err = err
        base: string = FilePickerBase(dir)
        state.err_name_length = min(len(base), FILE_NAME_ERROR_MAX)
        copy(state.err_name[:], base[:state.err_name_length])
        return err
    }
    state.selected, state.offset = 0, 0
    state.want_length = 0                                // a name a page turn wanted is not in this listing
    ListSetQuery(&state.list, "")
    return nil
}

// Reads the directory again (after files changed), keeping the selection on the same name where it can.
FilePickerReload :: proc(state: ^FilePickerState) -> os.Error {
    if state.dir_length == 0 {
        return FilePickerOpen(state, ".")
    }
    name: [256]u8
    name_length: int
    if state.selected >= 0 && state.selected < state.row_count && state.buffers.rows[state.selected] >= 0 {
        entry: FileEntry = state.buffers.entries[state.buffers.rows[state.selected]]
        name_length = min(len(entry.name), len(name))
        copy(name[:], entry.name[:name_length])
    }
    // the same page: from its first entry on (a new file before it moves it by one)
    first: FileKey
    if state.before > 0 && state.entry_count > 0 {
        FileKeyCopy(&first, state.buffers.entries[0])
    }
    dir: [FILE_PATH_MAX]u8
    dir_length: int = state.dir_length
    copy(dir[:], state.dir[:dir_length])
    if err := FilePickerLoad(state, string(dir[:dir_length]), .FROM if first.length > 0 else .START, first); err != nil {
        state.err = err
        return err
    }
    FilePickerWant(state, string(name[:name_length]))
    return nil
}

// The highlighted entry and its path (valid until the next call), for a preview say; not ok on "../" or when nothing is listed. As of the last
// frame drawn.
FilePickerSelected :: proc(state: ^FilePickerState) -> (entry: FileEntry, path: string, ok: bool) {
    if state.selected < 0 || state.selected >= state.row_count || state.buffers.rows[state.selected] < 0 {
        return
    }
    entry = state.buffers.entries[state.buffers.rows[state.selected]]
    path = FilePickerPathOf(state, entry.name)
    return entry, path, path != ""
}

// ---- listing --------------------------------------------------------------------------------------------------------------------------------------------------------

// What a row shows besides an entry.
FILE_ROW_UP :: -1                                        // "../"
FILE_ROW_BEFORE :: -2                                    // "↑ N more": the page before
FILE_ROW_AFTER :: -3                                     // "↓ N more": the page after

// Where a page starts, by the order of the listing.
@(private)
FileLoadMode :: enum u8 {
    START,                                               // the first entries
    FROM,                                                // from the key on
    AFTER,                                               // after the key
    BEFORE,                                              // the last entries before the key
}

// A name and its kind, copied out of the buffers that a listing rewrites.
@(private)
FileKey :: struct {
    name: [256]u8,
    length: int,
    is_dir: bool,
}

@(private)
FileKeyCopy :: proc(key: ^FileKey, entry: FileEntry) {
    key.length = min(len(entry.name), len(key.name))
    copy(key.name[:], entry.name[:key.length])
    key.is_dir = entry.is_dir
}

// The order of the listing: directories first, then by name ignoring case, then by the bytes.
@(private)
FileOrder :: proc(a_dir: bool, a: string, b_dir: bool, b: string) -> int {
    if a_dir != b_dir {
        return -1 if a_dir else 1
    }
    if order: int = FileFoldCompare(a, b); order != 0 {
        return order
    }
    return -1 if a < b else 1 if a > b else 0
}

// Replaces the entries with a page of `dir` chosen by `mode` and `key`; on an error nothing changes. One pass over the directory: every entry
// is counted, the ones of the page are kept sorted in the buffers (the last one, or the first for BEFORE, is dropped when a better one comes
// and the page is full), so memory stays what the buffers are whatever the size of the directory.
@(private)
FilePickerLoad :: proc(state: ^FilePickerState, dir: string, mode: FileLoadMode, key: FileKey) -> os.Error {
    key: FileKey = key                                   // a copy: the caller's may point into what is rewritten
    arena: mem.Arena
    mem.arena_init(&arena, state.buffers.scratch)
    allocator: mem.Allocator = mem.arena_allocator(&arena)
    absolute: string = os.get_absolute_path(dir, allocator) or_return
    if len(absolute) > FILE_PATH_MAX {
        return os.General_Error.Invalid_Path
    }
    handle: ^os.File = os.open(absolute) or_return
    defer os.close(handle)
    iterator: os.Read_Directory_Iterator = os.read_directory_iterator_create(handle)
    defer os.read_directory_iterator_destroy(&iterator)
    if _, err := os.read_directory_iterator_error(&iterator); err != nil {
        return err
    }

    bound: string = string(key.name[:key.length])
    capacity: int = len(state.buffers.entries)
    state.entry_count, state.names_used, state.before, state.after = 0, 0, 0, 0
    kept: int = arena.offset
    for info in os.read_directory_iterator(&iterator) {
        if info.name == "" || info.name == "." || info.name == ".." || (!state.show_hidden && strings.has_prefix(info.name, ".")) {
            continue
        }
        entry: FileEntry = {
            is_dir = info.type == .Directory,
            is_link = info.type == .Symlink,
            size = info.size,
            modified = info.modification_time,
        }
        if entry.is_link {
            if target, err := os.stat(info.fullpath, allocator); err == nil {
                entry.is_dir, entry.size, entry.modified = target.type == .Directory, target.size, target.modification_time
            }
            arena.offset = kept                          // what stat took is not needed after this entry
        }
        // outside the page: counted on its side
        switch mode {
        case .START:
        case .FROM:
            if FileOrder(entry.is_dir, info.name, key.is_dir, bound) < 0 {
                state.before += 1
                continue
            }
        case .AFTER:
            if FileOrder(entry.is_dir, info.name, key.is_dir, bound) <= 0 {
                state.before += 1
                continue
            }
        case .BEFORE:
            if FileOrder(entry.is_dir, info.name, key.is_dir, bound) >= 0 {
                state.after += 1
                continue
            }
        }
        FilePickerKeep(state, entry, info.name, mode == .BEFORE, capacity)
    }
    state.truncated = state.before + state.after > 0
    copy(state.dir[:], absolute)
    state.dir_length = len(absolute)
    state.err = nil
    return nil
}

// Puts an entry into the sorted page, or counts it on the side it falls off. `from_end`: the page is the last entries (BEFORE), so the first
// ones fall off.
@(private)
FilePickerKeep :: proc(state: ^FilePickerState, entry: FileEntry, name: string, from_end: bool, capacity: int) {
    entries: []FileEntry = state.buffers.entries
    // where it goes, by binary search
    low: int = 0
    high: int = state.entry_count
    for low < high {
        middle: int = (low + high) / 2
        if FileOrder(entries[middle].is_dir, entries[middle].name, entry.is_dir, name) < 0 {
            low = middle + 1
        } else {
            high = middle
        }
    }
    at: int = low
    need: int = len(name) + 1
    for state.entry_count >= capacity || state.names_used + need > len(state.buffers.names) {
        if state.names_used + need > len(state.buffers.names) && state.entry_count < capacity && FilePickerCompact(state) && state.names_used + need <= len(state.buffers.names) {
            break
        }
        if state.entry_count == 0 {
            // a name longer than all the name bytes: it cannot be shown
            if from_end { state.before += 1 } else { state.after += 1 }
            return
        }
        // full: the entry at the far end goes, unless the new one is farther out still
        if from_end {
            if at == 0 {
                state.before += 1
                return
            }
            copy(entries[0:], entries[1:state.entry_count])
            state.entry_count -= 1
            at -= 1
            state.before += 1
        } else {
            if at >= state.entry_count {
                state.after += 1
                return
            }
            state.entry_count -= 1
            state.after += 1
        }
        if state.names_used + need > len(state.buffers.names) {
            FilePickerCompact(state)
        }
    }
    start: int = state.names_used
    names: []u8 = state.buffers.names
    copy(names[start:], name)
    if entry.is_dir {
        names[start + len(name)] = '/'
    }
    stored: FileEntry = entry
    stored.name = string(names[start:start + len(name)])
    stored.display = string(names[start:start + len(name) + (1 if entry.is_dir else 0)])
    state.names_used += need
    copy(entries[at + 1:], entries[at:state.entry_count])
    entries[at] = stored
    state.entry_count += 1
}

// Moves the names of the kept entries together at the start of the name bytes (dropped entries leave holes). True when it freed bytes.
@(private)
FilePickerCompact :: proc(state: ^FilePickerState) -> bool {
    names: []u8 = state.buffers.names
    base: uintptr = uintptr(raw_data(names))
    order: []int = state.buffers.rows[:state.entry_count] // free until the rows of the next frame are built
    for index in 0 ..< state.entry_count {
        order[index] = index
    }
    // by where the names sit, so each one moves toward the start without running over one not moved yet
    Offset :: proc(state: ^FilePickerState, index: int, base: uintptr) -> uintptr {
        return uintptr(raw_data(state.buffers.entries[index].name)) - base
    }
    for index in 1 ..< len(order) {
        moving: int = order[index]
        place: int = index
        for place > 0 && Offset(state, order[place - 1], base) > Offset(state, moving, base) {
            order[place] = order[place - 1]
            place -= 1
        }
        order[place] = moving
    }
    used: int = 0
    for index in order {
        entry: ^FileEntry = &state.buffers.entries[index]
        length: int = len(entry.name)
        from: int = int(Offset(state, index, base))
        copy(names[used:], names[from:from + length + 1])
        entry.name = string(names[used:used + length])
        entry.display = string(names[used:used + length + (1 if entry.is_dir else 0)])
        used += length + 1
    }
    freed: bool = used < state.names_used
    state.names_used = used
    return freed
}

// Loads the page before or after the one shown and selects the entry next to where the selection left.
@(private)
FilePickerTurn :: proc(state: ^FilePickerState, mode: FileLoadMode) {
    if state.entry_count == 0 {
        return
    }
    edge: FileKey
    FileKeyCopy(&edge, state.buffers.entries[0] if mode == .BEFORE else state.buffers.entries[state.entry_count - 1])
    if FilePickerLoad(state, FilePickerDir(state), mode, edge) != nil || state.entry_count == 0 {
        return
    }
    ListSetQuery(&state.list, "")
    FilePickerWant(state, state.buffers.entries[state.entry_count - 1 if mode == .BEFORE else 0].name)
}

// Compares ignoring case, rune by rune.
@(private)
FileFoldCompare :: proc(a: string, b: string) -> int {
    i: int
    j: int
    for i < len(a) && j < len(b) {
        left, left_size := utf8.decode_rune_in_string(a[i:])
        right, right_size := utf8.decode_rune_in_string(b[j:])
        left, right = unicode.to_lower(left), unicode.to_lower(right)
        if left != right {
            return -1 if left < right else 1
        }
        i, j = i + left_size, j + right_size
    }
    return (len(a) - i) - (len(b) - j)
}

// Builds the rows of the frame: "../", then the entries that pass the hidden and extension filters. Returns how many.
@(private)
FilePickerRows :: proc(state: ^FilePickerState, options: FilePickerOptions) -> int {
    count: int
    if !FilePickerIsRoot(FilePickerDir(state)) {
        state.buffers.rows[0], state.buffers.items[0] = FILE_ROW_UP, "../"
        count = 1
    }
    if state.before > 0 {
        state.buffers.rows[count], state.buffers.items[count] = FILE_ROW_BEFORE, FilePickerMore(state, 0, "↑", state.before)
        count += 1
    }
    outer: for entry, index in state.buffers.entries[:state.entry_count] {
        if !entry.is_dir && len(options.extensions) > 0 {
            matches: bool
            for extension in options.extensions {
                if len(entry.name) > len(extension) && strings.equal_fold(entry.name[len(entry.name) - len(extension):], extension) {
                    matches = true
                    break
                }
            }
            if !matches {
                continue outer
            }
        }
        state.buffers.rows[count], state.buffers.items[count] = index, entry.display
        count += 1
    }
    if state.after > 0 {
        state.buffers.rows[count], state.buffers.items[count] = FILE_ROW_AFTER, FilePickerMore(state, 1, "↓", state.after)
        count += 1
    }
    state.row_count = count
    return count
}

@(private)
FilePickerMore :: proc(state: ^FilePickerState, which: int, arrow: string, count: int) -> string {
    text: []u8 = state.more_text[which][:]
    length: int = copy(text, arrow)
    length += copy(text[length:], " ")
    length += len(strconv.write_int(text[length:], i64(count), 10))
    length += copy(text[length:], " more")
    state.more_length[which] = length
    return string(text[:length])
}

// The size and time texts of the rows in and around the view (the others have none).
@(private)
FilePickerHints :: proc(state: ^FilePickerState, options: FilePickerOptions) {
    for &hint in state.buffers.hints[:state.row_count] {
        hint = ""
    }
    if options.columns == {} {
        return
    }
    if .MODIFIED in options.columns && !state.offset_known {
        state.utc_offset, state.offset_known = DateLocalOffset(time.now()), true
    }
    first: int = max(state.offset - FILE_HINT_ROWS / 4, 0)
    for row in first ..< min(first + FILE_HINT_ROWS, state.row_count) {
        index: int = state.buffers.rows[row]
        if index < 0 {
            continue
        }
        entry: FileEntry = state.buffers.entries[index]
        text: []u8 = state.hint_text[(row - first) * FILE_HINT_MAX:][:FILE_HINT_MAX]
        length: int
        if .SIZE in options.columns && !entry.is_dir {
            length = len(FileFormatSize(text, entry.size))
        }
        if .MODIFIED in options.columns {
            if .SIZE in options.columns {
                for length < 6 {                         // "1023 K" is the longest size: the times line up on the right
                    text[length] = ' '
                    length += 1
                }
                text[length], text[length + 1] = ' ', ' '
                length += 2
            }
            length += len(FileFormatTime(text[length:], entry.modified, state.utc_offset))
        }
        state.buffers.hints[row] = string(text[:length])
    }
}

// "812 B", "4.2 K", "12 M", "1.0 G": at most 5 cells. `into` holds 40 bytes.
@(private)
FileFormatSize :: proc(into: []u8, size: i64) -> string {
    length: int
    if size < 1024 {
        number: string = strconv.write_int(into, size, 10)
        length = len(number)
        into[length], into[length + 1] = ' ', 'B'
        return string(into[:length + 2])
    }
    units: string = "KMGTPE"
    value: f64 = f64(size) / 1024
    unit: int
    for value >= 1023.95 && unit < len(units) - 1 {
        value /= 1024
        unit += 1
    }
    if value < 9.95 {
        number: string = strconv.write_float(into, value, 'f', 1, 64)
        length = len(number)
        if length > 0 && into[0] == '+' {
            copy(into[:], into[1:length])                // the sign of a positive number is not wanted
            length -= 1
        }
    } else {
        number: string = strconv.write_int(into, i64(value + 0.5), 10)
        length = len(number)
    }
    into[length], into[length + 1] = ' ', units[unit]
    return string(into[:length + 2])
}

// "2026-11-30 14:02" for `moment` shifted by `offset` (UTC when it is 0 or the date does not convert); `into` holds 16 bytes.
@(private)
FileFormatTime :: proc(into: []u8, moment: time.Time, offset: time.Duration) -> string {
    stamp, ok := time.time_to_datetime(time.time_add(moment, offset))
    if !ok || stamp.year < 0 || stamp.year > 9999 {
        into[0] = '?'
        return string(into[:1])
    }
    DateDigits(into[0:4], int(stamp.year))
    into[4] = '-'
    DateDigits(into[5:7], int(stamp.month))
    into[7] = '-'
    DateDigits(into[8:10], int(stamp.day))
    into[10] = ' '
    DateDigits(into[11:13], int(stamp.hour))
    into[13] = ':'
    DateDigits(into[14:16], int(stamp.minute))
    return string(into[:16])
}

// ---- moving ---------------------------------------------------------------------------------------------------------------------------------------------------------

@(private)
FilePickerWant :: proc(state: ^FilePickerState, name: string) {
    state.want_length = min(len(name), len(state.want))
    copy(state.want[:], name[:state.want_length])
}

@(private)
FilePickerIsSeparator :: proc(character: u8) -> bool {
    when ODIN_OS == .Windows {
        return character == '/' || character == '\\'
    } else {
        return character == '/'
    }
}

// The parent directory as a slice of `path` (`path` itself at the root).
@(private)
FilePickerParent :: proc(path: string) -> string {
    end: int = len(path)
    for end > 1 && FilePickerIsSeparator(path[end - 1]) && !(end == 3 && path[1] == ':') {
        end -= 1
    }
    index: int = end - 1
    for index >= 0 && !FilePickerIsSeparator(path[index]) {
        index -= 1
    }
    if index < 0 {
        return path
    }
    parent: string = path[:index]
    switch {
    case len(parent) == 0:
        return path[:1]
    case len(parent) == 2 && parent[1] == ':':
        return path[:3]
    }
    return parent
}

@(private)
FilePickerIsRoot :: proc(path: string) -> bool {
    return len(FilePickerParent(path)) == len(path)
}

// The last part of a path.
@(private)
FilePickerBase :: proc(path: string) -> string {
    end: int = len(path)
    for end > 1 && FilePickerIsSeparator(path[end - 1]) {
        end -= 1
    }
    start: int = end
    for start > 0 && !FilePickerIsSeparator(path[start - 1]) {
        start -= 1
    }
    return path[start:end]
}

// Writes `directory` and `name` joined into the path buffer of the picker; "" when it does not fit.
@(private)
FilePickerPathOf :: proc(state: ^FilePickerState, name: string) -> string {
    directory: string = FilePickerDir(state)
    separator: int = 0 if len(directory) > 0 && FilePickerIsSeparator(directory[len(directory) - 1]) else 1
    if len(directory) + separator + len(name) > FILE_PATH_MAX {
        return ""
    }
    copy(state.path[:], directory)
    if separator == 1 {
        state.path[len(directory)] = os.Path_Separator
    }
    copy(state.path[len(directory) + separator:], name)
    state.path_length = len(directory) + separator + len(name)
    return string(state.path[:state.path_length])
}

@(private)
FilePickerEnter :: proc(state: ^FilePickerState, name: string) {
    // A copy: the name lives in the buffers that the new listing overwrites.
    child: [FILE_PATH_MAX]u8
    directory: string = FilePickerDir(state)
    separator: int = 0 if len(directory) > 0 && FilePickerIsSeparator(directory[len(directory) - 1]) else 1
    if len(directory) + separator + len(name) > FILE_PATH_MAX {
        state.err = os.General_Error.Invalid_Path
        return
    }
    copy(child[:], directory)
    if separator == 1 {
        child[len(directory)] = os.Path_Separator
    }
    copy(child[len(directory) + separator:], name)
    FilePickerOpen(state, string(child[:len(directory) + separator + len(name)]))
}

// Goes to the parent directory, with the one it came from selected.
@(private)
FilePickerUp :: proc(state: ^FilePickerState) {
    directory: string = FilePickerDir(state)
    parent: string = FilePickerParent(directory)
    if len(parent) == len(directory) {
        return
    }
    from: [256]u8
    name: string = FilePickerBase(directory)
    length: int = min(len(name), len(from))
    copy(from[:], name[:length])
    parent_copy: [FILE_PATH_MAX]u8
    copy(parent_copy[:], parent)
    if FilePickerOpen(state, string(parent_copy[:len(parent)])) != nil {
        return
    }
    // a parent of more than one page: the page that has the directory it came from
    if state.after > 0 {
        child: FileKey = {length = length, is_dir = true}
        copy(child.name[:], from[:length])
        FilePickerLoad(state, string(parent_copy[:len(parent)]), .FROM, child)
    }
    FilePickerWant(state, string(from[:length]))
}

// The list and the rows in view, named by the file (`../` for the way up). The rows follow `List`: from `offset`, one cell high, while
// filtering the positions of `shown` and the query on the bottom row.
@(private)
FilePickerAccess :: proc(ui: ^Ui, body: tui.Rect, state: ^FilePickerState, items: []string) {
    UiAccess(ui, {role = .LIST, name = FilePickerDir(state), rect = body, focusable = true, focused = UiFocused(ui, state)})
    filtering: bool = state.query_length > 0 && len(state.shown) > 0
    rows: int = state.shown_count if filtering else len(items)
    visible: int = body.height - (1 if filtering else 0)
    for position in state.offset ..< min(rows, state.offset + visible) {
        index: int = state.shown[position] if filtering else position
        row: int = state.buffers.rows[index]
        name: string = items[index]                     // "../", "↑ 12 more", "↓ 300 more"
        if row >= 0 {
            name = state.buffers.entries[row].name
        }
        UiAccess(ui, {role = .LIST_ITEM, name = name, rect = {body.x, body.y + position - state.offset, body.width, 1}, selected = index == state.selected, focused = index == state.selected && UiFocused(ui, state)})
    }
}

// The directory, its start cut off with "…" when it does not fit; or the error.
@(private)
FilePickerDrawDir :: proc(ui: ^Ui, row: tui.Rect, state: ^FilePickerState) {
    if row.width <= 0 {
        return
    }
    if state.err != nil {
        pen: Pen = PenBegin(ui.t, row, ui.glyphs[:], .ELLIPSIS, .LEFT, ui.theme.error)
        PenWrite(&pen, string(state.err_name[:state.err_name_length]))
        PenWrite(&pen, ": ")
        PenWrite(&pen, os.error_string(state.err))
        PenFinish(&pen)
        return
    }
    text: string = FilePickerDir(state)
    if TextCells(text) > row.width && row.width > 1 {
        for TextCells(text) > row.width - 1 {
            _, size := utf8.decode_rune_in_string(text)
            text = text[size:]
        }
        tui.TuiPut(ui.t, row.x, row.y, '…', ui.theme.muted)
        TextDraw(ui.t, row.x + 1, row.y, text, ui.theme.title, row.width - 1)
        return
    }
    TextDraw(ui.t, row.x, row.y, text, ui.theme.title, row.width)
}

@(test)
FilePickerPathTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        testing.expect_value(t, FilePickerParent("C:\\Users\\me"), "C:\\Users")
        testing.expect_value(t, FilePickerParent("C:\\Users"), "C:\\")
        testing.expect_value(t, FilePickerParent("C:\\"), "C:\\")
        testing.expect(t, FilePickerIsRoot("C:\\"))
        testing.expect(t, !FilePickerIsRoot("C:\\Users"))
        testing.expect_value(t, FilePickerBase("C:\\Users\\me\\"), "me")
    }
    testing.expect_value(t, FilePickerParent("/home/me"), "/home")
    testing.expect_value(t, FilePickerParent("/home"), "/")
    testing.expect_value(t, FilePickerParent("/"), "/")
    testing.expect_value(t, FilePickerParent("/home/me/"), "/home")
    testing.expect(t, FilePickerIsRoot("/"))
    testing.expect_value(t, FilePickerBase("/home/me"), "me")
    testing.expect_value(t, FilePickerBase("/"), "")

    buffer: [40]u8
    testing.expect_value(t, FileFormatSize(buffer[:], 0), "0 B")
    testing.expect_value(t, FileFormatSize(buffer[:], 812), "812 B")
    testing.expect_value(t, FileFormatSize(buffer[:], 1024), "1.0 K")
    testing.expect_value(t, FileFormatSize(buffer[:], 4300), "4.2 K")
    testing.expect_value(t, FileFormatSize(buffer[:], 20 * 1024), "20 K")
    testing.expect_value(t, FileFormatSize(buffer[:], 1023 * 1024), "1023 K")
    testing.expect_value(t, FileFormatSize(buffer[:], 5 * 1024 * 1024), "5.0 M")
    testing.expect_value(t, FileFormatSize(buffer[:], 3 * 1024 * 1024 * 1024), "3.0 G")
    moment: time.Time = time.unix(1_765_000_000, 0)                                // 2025-12-06 05:46:40 UTC
    testing.expect_value(t, FileFormatTime(buffer[:], moment, 0), "2025-12-06 05:46")
    testing.expect_value(t, FileFormatTime(buffer[:], moment, 3 * time.Hour), "2025-12-06 08:46")
    testing.expect_value(t, FileFormatTime(buffer[:], moment, -6 * time.Hour), "2025-12-05 23:46")

    testing.expect(t, FileFoldCompare("apple", "Banana") < 0)
    testing.expect(t, FileFoldCompare("Zed", "alpha") > 0)
    testing.expect(t, FileFoldCompare("same", "SAME") == 0)
    testing.expect(t, FileFoldCompare("ab", "abc") < 0)
}

@(test)
FilePickerTest :: proc(t: ^testing.T) {
    // A folder of our own in the temporary one of the system.
    temp, temp_error := os.temp_dir(context.allocator)
    testing.expect_value(t, temp_error, nil)
    defer delete(temp)
    root, join_error := os.join_path({temp, "tui_widgets_file_picker_test"}, context.allocator)
    testing.expect_value(t, join_error, nil)
    defer delete(root)
    os.remove_all(root)
    defer os.remove_all(root)
    if makeTestFolders(root) != nil && !os.exists(root) {
        testing.fail_now(t, "cannot make the test folder")
    }
    MakeFile :: proc(root: string, name: string, content: string) {
        path, _ := os.join_path({root, name}, context.allocator)
        defer delete(path)
        _ = os.write_entire_file(path, content)
    }
    MakeDir :: proc(root: string, name: string) {
        path, _ := os.join_path({root, name}, context.allocator)
        defer delete(path)
        if !os.exists(path) {
            makeTestFolders(path)
        }
    }
    MakeFile(root, "b.txt", "hello")
    MakeFile(root, "A.odin", "package a\n")
    MakeFile(root, "readme.md", "# read\n")
    MakeFile(root, ".hidden", "x")
    MakeDir(root, "zeta")
    MakeDir(root, "Alpha")
    MakeFile(root, "Alpha/inner.txt", "inside")

    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 80, 12)
    defer UiRigDestroy(rig)

    storage: ^FilePickerStorage(16, 1024, 32768) = new(FilePickerStorage(16, 1024, 32768))
    defer free(storage)
    picker: ^FilePickerState = new(FilePickerState)
    defer free(picker)
    FilePickerInit(picker, FilePickerBuffersOf(storage))
    testing.expect_value(t, FilePickerOpen(picker, root), nil)
    testing.expect_value(t, picker.entry_count, 5)        // the dotfile is not read while hidden files are hidden
    testing.expect(t, !picker.truncated)

    frame :: proc(rig: ^UiRig, picker: ^FilePickerState, options: FilePickerOptions = {}) -> (string, bool) {
        UiRigBegin(rig)
        path, ok := FilePicker(&rig.ui, {0, 0, 80, 10}, picker, options)
        UiRigEnd(rig)
        return path, ok
    }
    UiFocus(&rig.ui, picker)

    // directories first, then the files by name ignoring case; the dotfile is hidden; "../" on top
    frame(rig, picker)
    testing.expect_value(t, UiRigRow(rig, 0), FilePickerDir(picker))
    testing.expect_value(t, UiRigRow(rig, 1), "› ../")
    testing.expect_value(t, UiRigRow(rig, 2), "  Alpha/")
    testing.expect_value(t, UiRigRow(rig, 3), "  zeta/")
    testing.expect_value(t, UiRigRow(rig, 4), "  A.odin")
    testing.expect_value(t, UiRigRow(rig, 5), "  b.txt")
    testing.expect_value(t, UiRigRow(rig, 6), "  readme.md")
    testing.expect_value(t, UiRigRow(rig, 7), "")

    // Alt+H shows the dotfile (it sorts among the files)
    UiRigKey(rig, .CHARACTER, 'h', {.ALT})
    frame(rig, picker)
    frame(rig, picker)
    testing.expect(t, picker.show_hidden)
    testing.expect_value(t, UiRigRow(rig, 4), "  .hidden")
    UiRigKey(rig, .CHARACTER, 'h', {.ALT})
    frame(rig, picker)
    frame(rig, picker)
    testing.expect(t, !picker.show_hidden)

    // extensions keep the matching files and every directory; the sizes go in the hints
    frame(rig, picker, {extensions = {".TXT", ".md"}, columns = {.SIZE}})
    testing.expect(t, strings.has_prefix(UiRigRow(rig, 4), "  b.txt  ") && strings.has_suffix(UiRigRow(rig, 4), " 5 B"))
    testing.expect(t, strings.has_prefix(UiRigRow(rig, 5), "  readme.md  ") && strings.has_suffix(UiRigRow(rig, 5), " 7 B"))
    testing.expect_value(t, len(UiRigRow(rig, 4)), 80)
    testing.expect_value(t, UiRigRow(rig, 6), "")
    testing.expect_value(t, UiRigRow(rig, 2), "  Alpha/")
    // the Modified column writes a date and a time (16 characters), after the size
    frame(rig, picker, {columns = {.SIZE, .MODIFIED}})
    testing.expect_value(t, len(UiRigRow(rig, 4)), 80)
    modified: string = UiRigRow(rig, 4)[80 - 16:]
    testing.expect(t, modified[4] == '-' && modified[7] == '-' && modified[10] == ' ' && modified[13] == ':')
    testing.expect(t, strings.has_prefix(modified, "20"))

    // a directory: Down Down Enter goes into Alpha, shows its file; Backspace goes back with Alpha selected
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .ENTER)
    frame(rig, picker)
    testing.expect(t, strings.has_suffix(FilePickerDir(picker), "Alpha"))
    testing.expect(t, rig.ui.animating)
    frame(rig, picker)
    testing.expect_value(t, UiRigRow(rig, 1), "› ../")
    testing.expect_value(t, UiRigRow(rig, 2), "  inner.txt")
    UiRigKey(rig, .BACKSPACE)
    frame(rig, picker)
    frame(rig, picker)
    testing.expect_value(t, FilePickerDir(picker), root)
    testing.expect_value(t, picker.selected, 1)
    testing.expect_value(t, UiRigRow(rig, 2), "› Alpha/")

    // Enter on a file chooses it, with the full path
    UiRigKey(rig, .END)
    frame(rig, picker)
    UiRigKey(rig, .ENTER)
    path, ok := frame(rig, picker)
    testing.expect(t, ok)
    testing.expect(t, strings.has_suffix(path, "readme.md"))
    testing.expect(t, strings.has_prefix(path, root))
    entry, selected_path, found := FilePickerSelected(picker)
    testing.expect(t, found)
    testing.expect_value(t, entry.name, "readme.md")
    testing.expect_value(t, entry.size, 7)
    testing.expect_value(t, selected_path, path)

    // the filter narrows the entries as in a list
    UiFocus(&rig.ui, picker)
    UiRigType(rig, "txt")
    frame(rig, picker, {filter = true})
    testing.expect_value(t, UiRigRow(rig, 1), "› b.txt")
    testing.expect_value(t, UiRigRow(rig, 2), "")

    // a click on a row selects it, a double click on a directory opens it
    ListSetQuery(&picker.list, "")
    frame(rig, picker)
    UiRigMouse(rig, .PRESS, 4, 3)
    UiRigMouse(rig, .PRESS, 4, 3)
    frame(rig, picker)
    testing.expect(t, strings.has_suffix(FilePickerDir(picker), "zeta"))

    // an empty directory shows "../" only; a missing one leaves the listing and says why
    frame(rig, picker)
    testing.expect_value(t, UiRigRow(rig, 1), "› ../")
    testing.expect_value(t, UiRigRow(rig, 2), "")
    missing, _ := os.join_path({root, "nope"}, context.allocator)
    defer delete(missing)
    testing.expect(t, FilePickerOpen(picker, missing) != nil)
    frame(rig, picker)
    testing.expect(t, strings.has_prefix(UiRigRow(rig, 0), "nope: "))
    testing.expect(t, strings.has_suffix(FilePickerDir(picker), "zeta"))
    UiRigKey(rig, .BACKSPACE)
    frame(rig, picker)
    frame(rig, picker)
    testing.expect_value(t, FilePickerDir(picker), root)
    testing.expect_value(t, UiRigRow(rig, 0), root)

    // reload sees a new file and keeps the selection by name
    MakeFile(root, "c.txt", "new")
    picker.selected = 4                                  // b.txt
    frame(rig, picker)
    testing.expect_value(t, FilePickerReload(picker), nil)
    frame(rig, picker)
    testing.expect_value(t, UiRigRow(rig, 5), "› b.txt")
    testing.expect_value(t, UiRigRow(rig, 6), "  c.txt")

    // a path too long for the top row loses its start; no area, no drawing
    UiRigBegin(rig)
    FilePicker(&rig.ui, {0, 0, 14, 4}, picker)
    UiRigEnd(rig)
    testing.expect(t, strings.has_prefix(UiRigRow(rig, 0), "…"))
    UiRigBegin(rig)
    _, shown := FilePicker(&rig.ui, {0, 0, 0, 4}, picker)
    UiRigEnd(rig)
    testing.expect(t, !shown)
}

@(test)
FilePickerSmallBuffersTest :: proc(t: ^testing.T) {
    temp, _ := os.temp_dir(context.allocator)
    defer delete(temp)
    root, _ := os.join_path({temp, "tui_widgets_file_picker_small_test"}, context.allocator)
    defer delete(root)
    os.remove_all(root)
    defer os.remove_all(root)
    if makeTestFolders(root) != nil && !os.exists(root) {
        testing.fail_now(t, "cannot make the test folder")
    }
    for name in ([]string{"one.txt", "two.txt", "three.txt", "four.txt"}) {
        path, _ := os.join_path({root, name}, context.allocator)
        _ = os.write_entire_file(path, "x")
        delete(path)
    }

    // too few entries: the listing is cut and says so
    storage: ^FilePickerStorage(2, 256, 16384) = new(FilePickerStorage(2, 256, 16384))
    defer free(storage)
    picker: ^FilePickerState = new(FilePickerState)
    defer free(picker)
    FilePickerInit(picker, FilePickerBuffersOf(storage))
    testing.expect_value(t, FilePickerOpen(picker, root), nil)
    testing.expect_value(t, picker.entry_count, 2)
    testing.expect(t, picker.truncated)

    // too few name bytes: the same
    names: ^FilePickerStorage(8, 12, 16384) = new(FilePickerStorage(8, 12, 16384))
    defer free(names)
    FilePickerInit(picker, FilePickerBuffersOf(names))
    testing.expect_value(t, FilePickerOpen(picker, root), nil)
    testing.expect(t, picker.truncated)
    testing.expect(t, picker.entry_count < 4)

    // too little scratch for the system calls: an error, and an earlier listing stays
    FilePickerInit(picker, FilePickerBuffersOf(storage))
    testing.expect_value(t, FilePickerOpen(picker, root), nil)
    count: int = picker.entry_count
    tiny: ^FilePickerStorage(8, 256, 16) = new(FilePickerStorage(8, 256, 16))
    defer free(tiny)
    FilePickerInit(picker, FilePickerBuffersOf(tiny))
    testing.expect(t, FilePickerOpen(picker, root) != nil)
    testing.expect_value(t, picker.entry_count, 0)
    testing.expect_value(t, count, 2)

    // the error shows on the top row of a frame
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 6)
    defer UiRigDestroy(rig)
    UiRigBegin(rig)
    FilePicker(&rig.ui, {0, 0, 40, 4}, picker)
    UiRigEnd(rig)
    testing.expect(t, strings.contains(UiRigRow(rig, 0), "out of memory"))
}

@(test)
FilePickerScriptTest :: proc(t: ^testing.T) {
    temp, _ := os.temp_dir(context.allocator)
    defer delete(temp)
    root, _ := os.join_path({temp, "tui_widgets_file_picker_script_test"}, context.allocator)
    defer delete(root)
    os.remove_all(root)
    defer os.remove_all(root)
    if makeTestFolders(root) != nil && !os.exists(root) {
        testing.fail_now(t, "cannot make the test folder")
    }
    for name in ([]string{"b.txt", "readme.md"}) {
        path, _ := os.join_path({root, name}, context.allocator)
        _ = os.write_entire_file(path, "x")
        delete(path)
    }
    sub, _ := os.join_path({root, "Alpha"}, context.allocator)
    makeTestFolders(sub)
    delete(sub)

    Program :: struct {
        storage: FilePickerStorage(16, 1024, 32768),
        picker: FilePickerState,
        chosen: [FILE_PATH_MAX]u8,
        chosen_length: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    FilePickerInit(&program.picker, FilePickerBuffersOf(&program.storage))
    testing.expect_value(t, FilePickerOpen(&program.picker, root), nil)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if path, ok := FilePicker(ui, {0, 0, 50, 10}, &program.picker); ok {
            program.chosen_length = copy(program.chosen[:], path)
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 50, 12)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .LIST, "") && ThingShown(c, .LIST_ITEM, "b.txt") && ThingShown(c, .LIST_ITEM, "Alpha") }, "the entries list themselves"),
        ClickOn(.LIST_ITEM, "readme.md"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { node, _ := UiAccessFind(c.ui, .LIST_ITEM, "readme.md"); return node.selected }, "a click selected the row"),
        Key(.UP),
        Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { program: ^Program = cast(^Program)c.data; return strings.has_suffix(string(program.chosen[:program.chosen_length]), "b.txt") }, "Enter on the row above chose b.txt"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
FilePickerPagingTest :: proc(t: ^testing.T) {
    temp, _ := os.temp_dir(context.allocator)
    defer delete(temp)
    root, _ := os.join_path({temp, "tui_widgets_file_picker_paging_test"}, context.allocator)
    defer delete(root)
    os.remove_all(root)
    defer os.remove_all(root)
    if makeTestFolders(root) != nil && !os.exists(root) {
        testing.fail_now(t, "cannot make the test folder")
    }
    // 12 directories and 25 files, made in an order that is not the listing's
    name_buffer: [64]u8
    for index in 0 ..< 25 {
        name: string = fmt.bprintf(name_buffer[:], "file_%02d.txt", (index * 7) % 25)
        path, _ := os.join_path({root, name}, context.allocator)
        _ = os.write_entire_file(path, "x")
        delete(path)
    }
    for index in 0 ..< 12 {
        name: string = fmt.bprintf(name_buffer[:], "dir_%02d", 11 - index)
        path, _ := os.join_path({root, name}, context.allocator)
        makeTestFolders(path)
        delete(path)
    }

    // 8 entries a page, and name bytes for about 5 of these names: pages are cut by both and the holes of dropped names are reused
    storage: ^FilePickerStorage(8, 64, 16384) = new(FilePickerStorage(8, 64, 16384))
    defer free(storage)
    picker: ^FilePickerState = new(FilePickerState)
    defer free(picker)
    FilePickerInit(picker, FilePickerBuffersOf(storage))
    testing.expect_value(t, FilePickerOpen(picker, root), nil)
    testing.expect(t, picker.truncated)
    testing.expect_value(t, picker.before, 0)
    testing.expect_value(t, picker.before + picker.entry_count + picker.after, 37)
    testing.expect_value(t, picker.buffers.entries[0].name, "dir_00")

    // every entry once, in order, when walking the pages forward; and back again
    seen: [37]string
    seen_text: [37][16]u8
    count: int = 0
    for {
        testing.expect_value(t, picker.before, count)
        for entry in picker.buffers.entries[:picker.entry_count] {
            if count < len(seen) {
                seen[count] = string(seen_text[count][:copy(seen_text[count][:], entry.name)])
            }
            count += 1
        }
        if picker.after == 0 {
            break
        }
        FilePickerTurn(picker, .AFTER)
    }
    testing.expect_value(t, count, 37)
    for index in 1 ..< len(seen) {
        a_dir: bool = strings.has_prefix(seen[index - 1], "dir")
        b_dir: bool = strings.has_prefix(seen[index], "dir")
        testing.expectf(t, FileOrder(a_dir, seen[index - 1], b_dir, seen[index]) < 0, "%s before %s", seen[index - 1], seen[index])
    }
    testing.expect_value(t, seen[11], "dir_11")
    testing.expect_value(t, seen[12], "file_00.txt")
    back: int = 37 - picker.entry_count
    for picker.before > 0 {
        FilePickerTurn(picker, .BEFORE)
        back -= picker.entry_count
        testing.expect_value(t, picker.before, back)
        testing.expect_value(t, picker.buffers.entries[0].name, seen[back])
    }
    testing.expect_value(t, back, 0)

    // by keys: Down to the "↓" row loads the next page with its first entry selected; Up to the "↑" row the page before with its last
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 16)
    defer UiRigDestroy(rig)
    frame :: proc(rig: ^UiRig, picker: ^FilePickerState) {
        UiRigBegin(rig)
        FilePicker(&rig.ui, {0, 0, 40, 14}, picker)
        UiRigEnd(rig)
    }
    testing.expect_value(t, FilePickerOpen(picker, root), nil)
    UiFocus(&rig.ui, picker)
    frame(rig, picker)
    first_page: int = picker.entry_count
    testing.expect_value(t, UiRigRow(rig, 1), "› ../")
    testing.expect_value(t, UiRigRow(rig, first_page + 2), fmt.tprintf("  ↓ %d more", picker.after))
    testing.expect(t, ThingShown(&ScriptContext{ui = &rig.ui}, .LIST_ITEM, fmt.tprintf("↓ %d more", picker.after)))
    UiRigKey(rig, .END)
    frame(rig, picker)
    frame(rig, picker)
    testing.expect_value(t, picker.before, first_page)
    selected, _, ok := FilePickerSelected(picker)
    testing.expect(t, ok)
    testing.expect_value(t, selected.name, seen[first_page])
    testing.expect_value(t, UiRigRow(rig, 2), fmt.tprintf("  ↑ %d more", first_page))
    UiRigKey(rig, .HOME)
    frame(rig, picker)
    UiRigKey(rig, .DOWN)
    frame(rig, picker)
    frame(rig, picker)
    testing.expect_value(t, picker.before, 0)
    selected, _, ok = FilePickerSelected(picker)
    testing.expect(t, ok)
    testing.expect_value(t, selected.name, seen[first_page - 1])

    // a drag down onto the "↓" row turns the page as the keys do
    UiRigMouse(rig, .PRESS, 4, 3)
    UiRigMouse(rig, .DRAG, 4, first_page + 2)
    frame(rig, picker)
    frame(rig, picker)
    testing.expect_value(t, picker.before, first_page)
    UiRigMouse(rig, .RELEASE, 4, 5)
    frame(rig, picker)
    testing.expect(t, rig.ui.active == nil)
    FilePickerOpen(picker, root)

    // a reload keeps the page; Backspace out of a directory on a later page shows the page that has it, with it selected
    FilePickerTurn(picker, .AFTER)
    before: int = picker.before
    testing.expect_value(t, FilePickerReload(picker), nil)
    testing.expect_value(t, picker.before, before)
    child, _ := os.join_path({root, "dir_10"}, context.allocator)
    defer delete(child)
    testing.expect_value(t, FilePickerOpen(picker, child), nil)
    UiRigKey(rig, .BACKSPACE)
    frame(rig, picker)
    frame(rig, picker)
    testing.expect_value(t, FilePickerDir(picker), root)
    testing.expect(t, picker.before > 0)
    selected, _, ok = FilePickerSelected(picker)
    testing.expect(t, ok && selected.name == "dir_10")

    // Alt+H reads again from the top
    UiRigKey(rig, .CHARACTER, 'h', {.ALT})
    frame(rig, picker)
    testing.expect_value(t, picker.before, 0)
    testing.expect_value(t, picker.before + picker.entry_count + picker.after, 37)
}

// One level at a time: `os.make_directory_all` opens every folder from `/` down, and an Android app may not open `/data` (Permission_Denied)
@(private = "file")
makeTestFolders :: proc(path: string) -> os.Error {
    for i := 1; i <= len(path); i += 1 {
        if i < len(path) && path[i] != '/' && path[i] != '\\' { continue }
        level: string = path[:i]
        if os.exists(level) { continue }
        if made := os.make_directory(level); made != nil && made != .Exist { return made }
    }
    return nil if os.exists(path) else .Not_Exist
}
