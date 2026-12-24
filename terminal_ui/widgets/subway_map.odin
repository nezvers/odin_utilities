package widgets

import "core:strings"
import "core:testing"
import tui ".."

// The history of a git project as a subway map, from cli-kit (see progress_art.odin): branches are lines, commits are stations, merges are
// transfers (ringed stations), the newest commit on top as in `git log`. The widget draws commits the program read; it runs no git itself:
//
//   git log --topo-order -n 20 --format=%h%x1f%p%x1f%s%x1f%D       (SUBWAY_GIT_ARGUMENTS)
//   count := SubwayParseLog(output, commits[:])
//   if !SubwayMap(ui, area, commits[:count]) { ... more than 8 lines side by side: show git's own `git log --graph` }
SUBWAY_GIT_ARGUMENTS :: []string{"log", "--topo-order", "-n", "20", "--format=%h%x1f%p%x1f%s%x1f%D"}

SUBWAY_PARENTS_MAX :: 4                                  // an octopus merge with more is cut there
SUBWAY_LINES_MAX :: 8                                    // more lines side by side than this is not drawn

SubwayCommit :: struct {
    hash: string,                                        // short hash
    parents: [SUBWAY_PARENTS_MAX]string,
    parent_count: int,
    subject: string,
    refs: string,                                        // git's %D: "HEAD -> main, origin/main, tag: v1"
}

@(private = "file")
SUBWAY_COLORS := [6]u8{220, 203, 75, 114, 141, 215}

// The box character for the ways a cell's line goes: up 1, down 2, left 4, right 8.
@(private = "file")
SUBWAY_BOX := [16]rune{' ', '│', '│', '│', '─', '╯', '╮', '┤', '─', '╰', '╭', '├', '─', '┴', '┬', '┼'}

@(private = "file")
SUBWAY_LANES :: 32                                       // lanes while laying out, before the check against SUBWAY_LINES_MAX
@(private = "file")
SUBWAY_CELLS :: 3 * SUBWAY_LANES + 2
@(private = "file")
SUBWAY_TAKEN :: "\x00taken"

@(private = "file")
SubwayCell :: struct {
    bits: u8,
    lane: int,
    set: bool,
}

@(private = "file")
SubwayStation :: struct {
    lane: int,
    merge: bool,
    commit: int,
}

@(private = "file")
SubwayName :: struct {
    lane: int,
    text: string,
}

@(private = "file")
Subway :: struct {
    lanes: [SUBWAY_LANES]string,                         // the commit each lane waits for, "" for a free lane
    lane_count: int,
    most: int,
    full: bool,                                          // more lanes than SUBWAY_LANES: not drawn
    names: [6]SubwayName,
    name_count: int,
}

// Reads the output of `git log` with the format of SUBWAY_GIT_ARGUMENTS into `commits` (slices of `text`); returns how many. Lines that are
// not commits are skipped; what does not fit is dropped.
SubwayParseLog :: proc(text: string, commits: []SubwayCommit) -> int {
    count: int = 0
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        if count >= len(commits) {
            break
        }
        fields: [4]string
        field_count: int = 0
        part: string = strings.trim_right(line, "\r")
        for field_count < 4 {
            at: int = strings.index_byte(part, 0x1f)
            if at < 0 {
                fields[field_count] = part
                field_count += 1
                break
            }
            if field_count == 3 {
                field_count = 5                          // a fifth field: not a commit line
                break
            }
            fields[field_count] = part[:at]
            field_count += 1
            part = part[at + 1:]
        }
        if field_count != 4 {
            continue
        }
        commit: SubwayCommit = {hash = fields[0], subject = fields[2], refs = fields[3]}
        parents: string = fields[1]
        for parent in strings.fields_iterator(&parents) {
            if commit.parent_count < SUBWAY_PARENTS_MAX {
                commit.parents[commit.parent_count] = parent
                commit.parent_count += 1
            }
        }
        commits[count] = commit
        count += 1
    }
    return count
}

@(private = "file")
SubwayLocal :: proc(name: string) -> string {
    return strings.trim_prefix(name, "origin/")
}

// The branch a line is named after: the one HEAD points to, else the first that is not a tag or a HEAD.
@(private = "file")
SubwayRef :: proc(refs: string) -> string {
    rest: string = refs
    for part in strings.split_iterator(&rest, ",") {
        name: string = strings.trim_space(part)
        if strings.has_prefix(name, "HEAD -> ") {
            return name[len("HEAD -> "):]
        }
    }
    rest = refs
    for part in strings.split_iterator(&rest, ",") {
        name: string = strings.trim_space(part)
        if name != "" && !strings.has_prefix(name, "tag: ") && name != "HEAD" && !strings.has_suffix(name, "/HEAD") {
            return SubwayLocal(name)
        }
    }
    return ""
}

// The branch the k-th extra parent of a merge came from, by its message: "Merge branch 'a' into 'b'", "Merge pull request #1 from user/branch".
@(private = "file")
SubwayMerged :: proc(subject: string, k: int) -> string {
    if strings.has_prefix(subject, "Merge branch") || strings.has_prefix(subject, "Merge remote-tracking branch") {
        rest: string = subject
        found: int = 0
        for {
            open: int = strings.index_byte(rest, '\'')
            if open < 0 {
                break
            }
            close: int = strings.index_byte(rest[open + 1:], '\'')
            if close < 0 {
                break
            }
            if found == k {
                return SubwayLocal(rest[open + 1:open + 1 + close])
            }
            found += 1
            rest = rest[open + 1 + close + 1:]
        }
        if found > 0 {
            return ""
        }
    }
    marker: string = "Merge pull request #"
    at: int = strings.index(subject, marker)
    if at < 0 || k != 0 {
        return ""
    }
    rest: string = subject[at + len(marker):]
    digits: int = 0
    for digits < len(rest) && rest[digits] >= '0' && rest[digits] <= '9' {
        digits += 1
    }
    if digits == 0 || !strings.has_prefix(rest[digits:], " from ") {
        return ""
    }
    rest = rest[digits + len(" from "):]
    slash: int = strings.index_byte(rest, '/')
    if slash <= 0 || strings.index_any(rest[:slash], " \t") >= 0 {
        return ""
    }
    rest = rest[slash + 1:]
    end: int = strings.index_any(rest, " \t")
    branch: string = rest if end < 0 else rest[:end]
    return SubwayLocal(branch)
}

@(private = "file")
SubwayFree :: proc(s: ^Subway) -> int {
    for index in 0 ..< s.lane_count {
        if s.lanes[index] == "" {
            return index
        }
    }
    if s.lane_count == SUBWAY_LANES {
        s.full = true
        return SUBWAY_LANES - 1
    }
    s.lanes[s.lane_count] = ""
    s.lane_count += 1
    return s.lane_count - 1
}

@(private = "file")
SubwayPut :: proc(cells: ^[SUBWAY_CELLS]SubwayCell, x: int, bits: u8, lane: int) {
    if x < 0 || x >= SUBWAY_CELLS {
        return
    }
    cell: ^SubwayCell = &cells[x]
    if !cell.set {
        cell^ = {lane = lane, set = true}
    }
    cell.bits |= bits
    if bits & 12 != 0 {
        cell.lane = lane
    }
}

@(private = "file")
SubwayAcross :: proc(cells: ^[SUBWAY_CELLS]SubwayCell, a: int, b: int, lane: int) {
    low: int = 1 + 3 * min(a, b)
    high: int = 1 + 3 * max(a, b)
    SubwayPut(cells, low, 8, lane)
    SubwayPut(cells, high, 4, lane)
    for x in low + 1 ..< high {
        SubwayPut(cells, x, 12, lane)
    }
}

@(private = "file")
SubwayCall :: proc(s: ^Subway, lane: int, text: string) {
    if text == "" || s.name_count == len(s.names) {
        return
    }
    for name in s.names[:s.name_count] {
        if name.text == text {
            return
        }
    }
    s.names[s.name_count] = {lane, text}
    s.name_count += 1
}

// What draws a laid out row; nil while only counting the lanes.
@(private = "file")
SubwayRowProc :: #type proc(data: rawptr, cells: ^[SUBWAY_CELLS]SubwayCell, station: Maybe(SubwayStation))

// Lays the commits out row by row: a row of connections before every commit but the first, then the commit's own row.
@(private = "file")
SubwayLayout :: proc(s: ^Subway, commits: []SubwayCommit, row: SubwayRowProc, data: rawptr) {
    for &commit, at in commits {
        waiting: [SUBWAY_LANES]int
        waiting_count: int = 0
        for index in 0 ..< s.lane_count {
            if s.lanes[index] == commit.hash {
                waiting[waiting_count] = index
                waiting_count += 1
            }
        }
        if at > 0 {
            cells: [SUBWAY_CELLS]SubwayCell
            for index in 0 ..< s.lane_count {
                if s.lanes[index] == "" {
                    continue
                }
                ending: bool = false
                for w in waiting[1:max(waiting_count, 1)] {
                    ending = ending || w == index
                }
                SubwayPut(&cells, 1 + 3 * index, 1 if ending else 3, index)
            }
            for w := waiting_count - 1; w >= 1; w -= 1 {
                SubwayAcross(&cells, waiting[0], waiting[w], waiting[w])
                s.lanes[waiting[w]] = ""
            }
            if waiting_count > 1 {
                cells[1 + 3 * waiting[0]].lane = waiting[0]
            }
            if row != nil {
                row(data, &cells, nil)
            }
        }
        column: int = waiting[0] if waiting_count > 0 else SubwayFree(s)
        if waiting_count == 0 {
            SubwayCall(s, column, SubwayRef(commit.refs))
        }
        cells: [SUBWAY_CELLS]SubwayCell
        for index in 0 ..< s.lane_count {
            if s.lanes[index] != "" && index != column {
                SubwayPut(&cells, 1 + 3 * index, 3, index)
            }
        }
        s.lanes[column] = commit.parents[0] if commit.parent_count > 0 else ""
        for k in 0 ..< max(commit.parent_count - 1, 0) {
            parent: string = commit.parents[k + 1]
            j: int = -1
            for index in 0 ..< s.lane_count {
                if s.lanes[index] == parent && index != column {
                    j = index
                    break
                }
            }
            if j < 0 {
                keep: string = s.lanes[column]
                s.lanes[column] = SUBWAY_TAKEN
                j = SubwayFree(s)
                s.lanes[column] = keep
                s.lanes[j] = parent
                SubwayPut(&cells, 1 + 3 * j, 2, j)
                SubwayCall(s, j, SubwayMerged(commit.subject, k))
            }
            SubwayAcross(&cells, column, j, j)
        }
        s.most = max(s.most, s.lane_count)
        if row != nil {
            row(data, &cells, SubwayStation{column, commit.parent_count > 1, at})
        }
        for s.lane_count > 0 && s.lanes[s.lane_count - 1] == "" {
            s.lane_count -= 1
        }
    }
}

@(private = "file")
SubwayDraw :: struct {
    ui: ^Ui,
    area: tui.Rect,
    commits: []SubwayCommit,
    y: int,
    tx: int,                                             // where the text starts
    code: bool,                                          // room for the short hash on the right
    room: int,                                           // cells for the subject and "you are here"
}

@(private = "file")
SubwayTone :: proc(lane: int) -> tui.Style {
    return {fg = tui.TuiColorIndexed(SUBWAY_COLORS[lane % len(SUBWAY_COLORS)])}
}

@(private = "file")
SubwayRow :: proc(data: rawptr, cells: ^[SUBWAY_CELLS]SubwayCell, station: Maybe(SubwayStation)) {
    d: ^SubwayDraw = cast(^SubwayDraw)data
    t: ^tui.Tui = d.ui.t
    base: tui.Style = d.ui.theme.text
    y: int = d.area.y + d.y
    d.y += 1
    stop, is_station := station.?
    for x in 0 ..< min(d.tx, d.area.width, SUBWAY_CELLS) {
        if is_station && x == 1 + 3 * stop.lane {
            if stop.merge {
                tui.TuiPut(t, d.area.x + x, y, '◉', base)
            } else {
                tui.TuiPut(t, d.area.x + x, y, '●', SubwayTone(stop.lane))
            }
        } else if cells[x].set {
            tui.TuiPut(t, d.area.x + x, y, SUBWAY_BOX[cells[x].bits & 15], SubwayTone(cells[x].lane))
        }
    }
    if !is_station || d.room < 2 {
        return
    }
    commit: ^SubwayCommit = &d.commits[stop.commit]
    here: string = ""
    rest: string = commit.refs
    for part in strings.split_iterator(&rest, ",") {
        name: string = strings.trim_space(part)
        space: int = strings.index_byte(name, ' ')
        if (name if space < 0 else name[:space]) == "HEAD" {
            here = "  ← you are here"
        }
    }
    subject: string = commit.subject
    width: int = TextCells(subject)
    here_width: int = TextCells(here)
    if width + here_width > d.room && d.room - here_width < 12 {
        here, here_width = "", 0
    }
    cut: bool = width + here_width > d.room
    if cut {
        // whole characters while they fit in room - 1, then the ellipsis
        limit: int = d.room - 1 - here_width
        used: int = 0
        bytes: int = 0
        for bytes < len(subject) {
            size, cells_of := TextCluster(subject[bytes:])
            if used + cells_of > limit {
                break
            }
            used += cells_of
            bytes += max(size, 1)
        }
        subject, width = subject[:bytes], used + 1
    }
    column: int = d.area.x + d.tx
    tui.TuiClip(t, d.area)
    defer tui.TuiClipEnd(t)
    subject_style: tui.Style = ArtStyle(base, .DIM) if stop.merge else base
    column = tui.TuiText(t, column, y, subject, subject_style)
    if cut {
        column = d.area.x + d.tx + width - 1
        tui.TuiPut(t, column, y, '…', subject_style)
        column += 1
    }
    column = d.area.x + d.tx + width
    tui.TuiText(t, column, y, here, SubwayTone(stop.lane))
    if d.code {
        gap: int = max(2, d.area.width - 7 - d.tx - width - here_width)
        hash: string = commit.hash[:min(7, len(commit.hash))]
        tui.TuiText(t, column + here_width + gap, y, hash, ArtStyle(base, .DIM))
    }
}

// Draws the commits (newest first, as `git log` gives them) from the top of `area`: a blank row, the map, a blank row and the names of the
// lines. Returns false and draws nothing when more than SUBWAY_LINES_MAX lines run side by side. A narrow area loses the short hash first, then
// the end of the subjects, then the right side of the map.
SubwayMap :: proc(ui: ^Ui, area: tui.Rect, commits: []SubwayCommit) -> (drawn: bool) {
    if area.width <= 0 || area.height <= 0 {
        return true
    }
    counting: Subway
    SubwayLayout(&counting, commits, nil, nil)
    if counting.full || counting.most > SUBWAY_LINES_MAX {
        return false
    }
    UiAccess(ui, {role = .CHART, name = "Subway map", rect = area})
    d: SubwayDraw = {ui = ui, area = area, commits = commits, y = 1}
    d.tx = max(10, 3 * counting.most + 1)
    d.code = area.width - 9 - d.tx >= 12
    d.room = max(0, area.width - 9 - d.tx if d.code else area.width - d.tx)
    tui.TuiClip(ui.t, area)
    defer tui.TuiClipEnd(ui.t)
    drawing: Subway
    SubwayLayout(&drawing, commits, SubwayRow, &d)

    // the names of the lines, as many as fit
    y: int = area.y + d.y + 1
    used: int = 0
    column: int = area.x
    for name in drawing.names[:drawing.name_count] {
        width: int = TextCells(name.text)
        if used + 3 + width + (2 if used > 0 else 0) > area.width {
            break
        }
        column += 3 if used > 0 else 1
        tui.TuiPut(ui.t, column, y, '●', SubwayTone(name.lane))
        column = tui.TuiText(ui.t, column + 2, y, name.text, ui.theme.text)
        used += 3 + width + (2 if used > 0 else 0)
    }
    return true
}

@(test)
SubwayMapTest :: proc(t: ^testing.T) {
    // main with a branch that left and came back, newest first
    log: string = "m4\x1fm3 f2\x1fMerge branch 'feature' into main\x1fHEAD -> main, origin/main\n" +
        "f2\x1ff1\x1fAdd the second part\x1ffeature\n" +
        "m3\x1fm2\x1fFix the build\x1f\n" +
        "f1\x1fm2\x1fStart the feature\x1f\n" +
        "m2\x1fm1\x1fSecond commit\x1ftag: v1\n" +
        "m1\x1f\x1fFirst commit\x1f\n" +
        "not a commit line\n"
    commits: [8]SubwayCommit
    count: int = SubwayParseLog(log, commits[:])
    testing.expect_value(t, count, 6)
    testing.expect_value(t, commits[0].parent_count, 2)
    testing.expect_value(t, commits[0].parents[1], "f2")
    testing.expect_value(t, commits[5].parent_count, 0)

    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 72, 16)
    defer UiRigDestroy(rig)
    UiRigBegin(rig)
    drawn: bool = SubwayMap(&rig.ui, {0, 0, 72, 16}, commits[:count])
    UiRigEnd(rig)
    testing.expect(t, drawn)
    testing.expect_value(t, UiRigRow(rig, 0), "")
    testing.expect_value(t, UiRigRow(rig, 1), " ◉──╮     Merge branch 'feature' into main  ← you are here       m4")
    testing.expect_value(t, UiRigRow(rig, 2), " │  │")
    testing.expect_value(t, UiRigRow(rig, 3), " │  ●     Add the second part                                    f2")
    testing.expect_value(t, UiRigRow(rig, 5), " ●  │     Fix the build                                          m3")
    testing.expect_value(t, UiRigRow(rig, 7), " │  ●     Start the feature                                      f1")
    testing.expect_value(t, UiRigRow(rig, 8), " ├──╯")
    testing.expect_value(t, UiRigRow(rig, 9), " ●        Second commit                                          m2")
    testing.expect_value(t, UiRigRow(rig, 11), " ●        First commit                                           m1")
    testing.expect_value(t, UiRigRow(rig, 13), " ● main   ● feature")
    testing.expect_value(t, UiRigCell(rig, 1, 5).style.fg, tui.TuiColorIndexed(220))
    testing.expect_value(t, UiRigCell(rig, 4, 3).style.fg, tui.TuiColorIndexed(203))
    testing.expect(t, .DIM in UiRigCell(rig, 11, 1).style.attrs)

    // narrow: the hash goes first, then the subject is cut with an ellipsis and "you are here" is dropped
    UiRigBegin(rig)
    SubwayMap(&rig.ui, {0, 0, 24, 16}, commits[:count])
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), " ◉──╮     Merge branch …")
    testing.expect_value(t, UiRigRow(rig, 3), " │  ●     Add the secon…")

    // the merge message names the branch of a pull request, refs name lines
    testing.expect_value(t, SubwayMerged("Merge pull request #12 from someone/fix-it", 0), "fix-it")
    testing.expect_value(t, SubwayMerged("Merge remote-tracking branch 'origin/dev'", 0), "dev")
    testing.expect_value(t, SubwayMerged("Merge branch 'a' into 'b'", 1), "b")
    testing.expect_value(t, SubwayMerged("Fix", 0), "")
    testing.expect_value(t, SubwayRef("tag: v1, origin/HEAD, origin/dev"), "dev")
    testing.expect_value(t, SubwayRef("origin/main, HEAD -> work"), "work")

    // nine lines side by side are not drawn
    wide: [10]SubwayCommit
    wide[0] = {hash = "top", parent_count = 4, parents = {"a", "b", "c", "d"}, subject = "octopus"}
    wide[1] = {hash = "x", parent_count = 4, parents = {"e", "f", "g", "h"}, subject = "octopus"}
    wide[2] = {hash = "y", parent_count = 3, parents = {"i", "j", "k", ""}, subject = "octopus"}
    UiRigBegin(rig)
    testing.expect(t, !SubwayMap(&rig.ui, {0, 0, 72, 16}, wide[:3]))
    UiRigEnd(rig)
}
