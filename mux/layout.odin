package mux

import "core:fmt"
import "core:strings"
import "core:testing"

// The layout tree of a window: how its panes share the screen. A port of tmux 3.6 (`layout.c`, `layout-set.c`, `layout-custom.c`) with the same
// arithmetic, so a layout string of a real tmux loads here and the same splits and resizes give the same sizes (tool/layoutdiff compares them).
//
// A node is a left-right row (`LEFT_RIGHT`, `{...}` in a layout string) or a top-bottom column (`TOP_BOTTOM`, `[...]`); a leaf holds a pane. A border
// takes one cell between two neighbours, so the children of a node and their borders add up to the size of the node. Panes are numbers of the caller
// (tmux's %N). No allocation: the cells are a slice of the caller, with a free list.

PANE_MINIMUM :: 1

LayoutKind :: enum u8 {
    PANE,                                                // a leaf: holds a pane
    LEFT_RIGHT,                                          // children side by side
    TOP_BOTTOM,                                          // children one above the other
}

NONE :: -1

LayoutCell :: struct {
    kind: LayoutKind,
    parent, first, last, prev, next: int,                // cells (indexes); `next` is also the link of the free list
    pane: int,                                           // NONE for a node
    sx, sy, xoff, yoff: int,
}

Layout :: struct {
    cells: []LayoutCell,
    free: int,
    root: int,                                           // NONE: no panes
    sx, sy: int,                                         // the size of the window
    last_preset: int,                                    // the preset that was arranged last (-1: none)
    manual: bool,                                        // the window was given a size with LayoutResizeWindow (tmux: resize-window): it goes back to it
    manual_sx, manual_sy: int,                           // after a layout string or a preset made the tree another size
    status: int,                                         // `pane-border-status`: 0 off, 1 top, 2 bottom (see LayoutHasStatus)
}

// With `pane-border-status` the cells at that edge of the window give one row to the status line of their pane (the others have a border there already).
LayoutHasStatus :: proc(l: ^Layout, index: int) -> bool {
    if l.status == 0 {
        return false
    }
    // by the place in the tree, as `layout_cell_is_top`: the offsets are not set yet while a preset is being built
    for at := index; at != l.root && l.cells[at].parent != NONE; at = l.cells[at].parent {
        parent: ^LayoutCell = &l.cells[l.cells[at].parent]
        if parent.kind == .TOP_BOTTOM && (l.status == 1 && parent.first != at || l.status == 2 && l.cells[at].next != NONE) {
            return false
        }
    }
    return true
}

// The cell whose right or bottom border is at (x, y), NONE when none is there (tmux's `layout_search_by_border`).
LayoutBorderAt :: proc(l: ^Layout, x: int, y: int) -> int {
    if l.root == NONE {
        return NONE
    }
    at: int = l.root
    descend: for {
        before: int = NONE
        for child := l.cells[at].first; child != NONE; child = l.cells[child].next {
            cell: LayoutCell = l.cells[child]
            if x >= cell.xoff && x < cell.xoff + cell.sx && y >= cell.yoff && y < cell.yoff + cell.sy {
                at = child
                continue descend
            }
            if before != NONE {
                last: LayoutCell = l.cells[before]
                if l.cells[at].kind == .LEFT_RIGHT && x < cell.xoff && x >= last.xoff + last.sx ||
                   l.cells[at].kind == .TOP_BOTTOM && y < cell.yoff && y >= last.yoff + last.sy {
                    return before
                }
            }
            before = child
        }
        return NONE
    }
}

// A layout of one pane (the whole window). `cells` should hold at least two cells per pane.
LayoutInit :: proc(l: ^Layout, cells: []LayoutCell, sx: int, sy: int, pane: int) {
    l^ = {cells = cells, root = NONE, sx = sx, sy = sy, last_preset = -1}
    LayoutFreeAll(l)
    root: int = CellNew(l, NONE)
    assert(root != NONE, "layout: no room for the first cell")
    CellSet(l, root, sx, sy, 0, 0)
    l.cells[root].pane = pane
    l.root = root
}

// Forgets every cell (the free list holds them all again).
@(private)
LayoutFreeAll :: proc(l: ^Layout) {
    l.free = NONE
    for index := len(l.cells) - 1; index >= 0; index -= 1 {
        l.cells[index].next = l.free
        l.free = index
    }
    l.root = NONE
}

// ---- cells ------------------------------------------------------------------------------------------------------------------------------------------------

// A new leaf cell without size. NONE when the cells are used up.
@(private)
CellNew :: proc(l: ^Layout, parent: int) -> int {
    index: int = l.free
    if index == NONE {
        return NONE
    }
    l.free = l.cells[index].next
    l.cells[index] = {kind = .PANE, parent = parent, first = NONE, last = NONE, prev = NONE, next = NONE, pane = NONE}
    return index
}

@(private)
CellFree :: proc(l: ^Layout, index: int) {
    child: int = l.cells[index].first
    for child != NONE {
        following: int = l.cells[child].next
        CellFree(l, child)
        child = following
    }
    l.cells[index].next = l.free
    l.free = index
}

@(private)
CellSet :: proc(l: ^Layout, index: int, sx: int, sy: int, xoff: int, yoff: int) {
    c: ^LayoutCell = &l.cells[index]
    c.sx, c.sy, c.xoff, c.yoff = sx, sy, xoff, yoff
}

@(private)
CellMakeNode :: proc(l: ^Layout, index: int, kind: LayoutKind) {
    l.cells[index].kind = kind
    l.cells[index].pane = NONE
}

@(private)
CellInsertAfter :: proc(l: ^Layout, parent: int, at: int, new: int) {
    following: int = l.cells[at].next
    l.cells[new].prev, l.cells[new].next, l.cells[new].parent = at, following, parent
    l.cells[at].next = new
    if following == NONE {
        l.cells[parent].last = new
    } else {
        l.cells[following].prev = new
    }
}

@(private)
CellInsertBefore :: proc(l: ^Layout, parent: int, at: int, new: int) {
    before: int = l.cells[at].prev
    l.cells[new].prev, l.cells[new].next, l.cells[new].parent = before, at, parent
    l.cells[at].prev = new
    if before == NONE {
        l.cells[parent].first = new
    } else {
        l.cells[before].next = new
    }
}

@(private)
CellInsertTail :: proc(l: ^Layout, parent: int, new: int) {
    last: int = l.cells[parent].last
    l.cells[new].parent = parent
    l.cells[new].prev, l.cells[new].next = last, NONE
    if last == NONE {
        l.cells[parent].first = new
    } else {
        l.cells[last].next = new
    }
    l.cells[parent].last = new
}

@(private)
CellInsertHead :: proc(l: ^Layout, parent: int, new: int) {
    first: int = l.cells[parent].first
    l.cells[new].parent = parent
    l.cells[new].prev, l.cells[new].next = NONE, first
    if first == NONE {
        l.cells[parent].last = new
    } else {
        l.cells[first].prev = new
    }
    l.cells[parent].first = new
}

// Takes the cell out of its parent's list (the cell itself stays allocated).
@(private)
CellRemove :: proc(l: ^Layout, index: int) {
    parent: int = l.cells[index].parent
    before, following: int = l.cells[index].prev, l.cells[index].next
    if before == NONE {
        l.cells[parent].first = following
    } else {
        l.cells[before].next = following
    }
    if following == NONE {
        l.cells[parent].last = before
    } else {
        l.cells[following].prev = before
    }
}

// `new` takes the place of `old` in its parent's list.
@(private)
CellReplace :: proc(l: ^Layout, parent: int, old: int, new: int) {
    before, following: int = l.cells[old].prev, l.cells[old].next
    l.cells[new].prev, l.cells[new].next, l.cells[new].parent = before, following, parent
    if before == NONE {
        l.cells[parent].first = new
    } else {
        l.cells[before].next = new
    }
    if following == NONE {
        l.cells[parent].last = new
    } else {
        l.cells[following].prev = new
    }
}

// The leaf that holds `pane` (NONE when there is none).
LayoutFind :: proc(l: ^Layout, pane: int) -> int {
    if l.root == NONE {
        return NONE
    }
    return FindIn(l, l.root, pane)
}

@(private)
FindIn :: proc(l: ^Layout, index: int, pane: int) -> int {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .PANE {
        return index if c.pane == pane else NONE
    }
    for child := c.first; child != NONE; child = l.cells[child].next {
        if found: int = FindIn(l, child, pane); found != NONE {
            return found
        }
    }
    return NONE
}

// How many panes the layout holds.
LayoutCount :: proc(l: ^Layout) -> int {
    return CountCells(l, l.root) if l.root != NONE else 0
}

@(private)
CountCells :: proc(l: ^Layout, index: int) -> int {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .PANE {
        return 1
    }
    count: int
    for child := c.first; child != NONE; child = l.cells[child].next {
        count += CountCells(l, child)
    }
    return count
}

// Where a pane is: its cell's position and size.
LayoutPaneRect :: proc(l: ^Layout, pane: int) -> (x: int, y: int, sx: int, sy: int, ok: bool) {
    index: int = LayoutFind(l, pane)
    if index == NONE {
        return
    }
    c: ^LayoutCell = &l.cells[index]
    return c.xoff, c.yoff, c.sx, c.sy, true
}

// The panes in the order of the tree (left to right, top to bottom); returns how many there are (more than fit in `into` are counted, not stored).
LayoutPanes :: proc(l: ^Layout, into: []int) -> int {
    count: int
    if l.root != NONE {
        PanesIn(l, l.root, into, &count)
    }
    return count
}

@(private)
PanesIn :: proc(l: ^Layout, index: int, into: []int, count: ^int) {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .PANE {
        if count^ < len(into) {
            into[count^] = c.pane
        }
        count^ += 1
        return
    }
    for child := c.first; child != NONE; child = l.cells[child].next {
        PanesIn(l, child, into, count)
    }
}

// ---- offsets and sizes ------------------------------------------------------------------------------------------------------------------------------------

@(private)
FixOffsets :: proc(l: ^Layout) {
    root: ^LayoutCell = &l.cells[l.root]
    root.xoff, root.yoff = 0, 0
    FixOffsetsIn(l, l.root)
}

@(private)
FixOffsetsIn :: proc(l: ^Layout, index: int) {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .LEFT_RIGHT {
        xoff: int = c.xoff
        for child := c.first; child != NONE; child = l.cells[child].next {
            l.cells[child].xoff, l.cells[child].yoff = xoff, c.yoff
            if l.cells[child].kind != .PANE {
                FixOffsetsIn(l, child)
            }
            xoff += l.cells[child].sx + 1
        }
    } else {
        yoff: int = c.yoff
        for child := c.first; child != NONE; child = l.cells[child].next {
            l.cells[child].xoff, l.cells[child].yoff = c.xoff, yoff
            if l.cells[child].kind != .PANE {
                FixOffsetsIn(l, child)
            }
            yoff += l.cells[child].sy + 1
        }
    }
}

// How much can be taken from a cell in direction `kind` (a width for LEFT_RIGHT, a height for TOP_BOTTOM) before its panes are at the minimum.
@(private)
ResizeCheck :: proc(l: ^Layout, index: int, kind: LayoutKind) -> int {
    c: ^LayoutCell = &l.cells[index]
    available: int
    switch {
    case c.kind == .PANE:
        available = c.sx if kind == .LEFT_RIGHT else c.sy
        minimum: int = PANE_MINIMUM + 1 if kind == .TOP_BOTTOM && LayoutHasStatus(l, index) else PANE_MINIMUM
        available = available - minimum if available > minimum else 0
    case c.kind == kind:
        for child := c.first; child != NONE; child = l.cells[child].next {
            available += ResizeCheck(l, child, kind)
        }
    case:
        minimum: int = max(int)
        for child := c.first; child != NONE; child = l.cells[child].next {
            minimum = min(minimum, ResizeCheck(l, child, kind))
        }
        available = minimum
    }
    return available
}

// Changes the size of a cell and of what is in it (shared evenly by the children that run the same way).
@(private)
ResizeAdjust :: proc(l: ^Layout, index: int, kind: LayoutKind, change: int) {
    c: ^LayoutCell = &l.cells[index]
    if kind == .LEFT_RIGHT {
        c.sx += change
    } else {
        c.sy += change
    }
    if c.kind == .PANE {
        return
    }
    if c.kind != kind {
        for child := c.first; child != NONE; child = l.cells[child].next {
            ResizeAdjust(l, child, kind, change)
        }
        return
    }
    left: int = change
    for left != 0 {
        for child := c.first; child != NONE; child = l.cells[child].next {
            if left == 0 {
                break
            }
            if left > 0 {
                ResizeAdjust(l, child, kind, 1)
                left -= 1
                continue
            }
            if ResizeCheck(l, child, kind) > 0 {
                ResizeAdjust(l, child, kind, -1)
                left += 1
            }
        }
    }
}

// Removes a cell and gives its space to the neighbour; a parent left with one child is replaced by it.
@(private)
DestroyCell :: proc(l: ^Layout, index: int, root: ^int) {
    parent: int = l.cells[index].parent
    if parent == NONE {
        CellFree(l, index)
        root^ = NONE
        return
    }
    other: int = l.cells[index].next if index == l.cells[parent].first else l.cells[index].prev
    if other != NONE {
        if l.cells[parent].kind == .LEFT_RIGHT {
            ResizeAdjust(l, other, l.cells[parent].kind, l.cells[index].sx + 1)
        } else {
            ResizeAdjust(l, other, l.cells[parent].kind, l.cells[index].sy + 1)
        }
    }
    CellRemove(l, index)
    CellFree(l, index)
    only: int = l.cells[parent].first
    if l.cells[only].next == NONE {
        CellRemove(l, only)
        grand: int = l.cells[parent].parent
        l.cells[only].parent = grand
        if grand == NONE {
            l.cells[only].xoff, l.cells[only].yoff = 0, 0
            root^ = only
        } else {
            CellReplace(l, grand, parent, only)
        }
        l.cells[parent].first, l.cells[parent].last = NONE, NONE      // `only` is not the parent's any more
        CellFree(l, parent)
    }
}

// ---- the window ---------------------------------------------------------------------------------------------------------------------------------------------

// The window got a new size by a command (tmux: resize-window, which makes the size fixed): the layout follows (what cannot shrink further stays).
LayoutResizeWindow :: proc(l: ^Layout, sx: int, sy: int) {
    l.manual, l.manual_sx, l.manual_sy = true, max(sx, 1), max(sy, 1)
    WindowSize(l, sx, sy)
}

// A fixed window size is taken back after the tree was made another size (a layout string, a preset).
@(private)
FollowWindow :: proc(l: ^Layout) {
    if l.manual {
        WindowSize(l, l.manual_sx, l.manual_sy)
    }
}

@(private)
WindowSize :: proc(l: ^Layout, sx: int, sy: int) {
    l.sx, l.sy = max(sx, 1), max(sy, 1)
    root: ^LayoutCell = &l.cells[l.root]
    xchange: int = l.sx - root.sx
    xlimit: int = ResizeCheck(l, l.root, .LEFT_RIGHT)
    if xchange < 0 && xchange < -xlimit {
        xchange = -xlimit
    }
    if xlimit == 0 {
        xchange = 0 if l.sx <= root.sx else l.sx - root.sx
    }
    if xchange != 0 {
        ResizeAdjust(l, l.root, .LEFT_RIGHT, xchange)
    }
    ychange: int = l.sy - root.sy
    ylimit: int = ResizeCheck(l, l.root, .TOP_BOTTOM)
    if ychange < 0 && ychange < -ylimit {
        ychange = -ylimit
    }
    if ylimit == 0 {
        ychange = 0 if l.sy <= root.sy else l.sy - root.sy
    }
    if ychange != 0 {
        ResizeAdjust(l, l.root, .TOP_BOTTOM, ychange)
    }
    FixOffsets(l)
}

// Resizes a pane to `size` columns (LEFT_RIGHT) or rows (TOP_BOTTOM).
LayoutResizePaneTo :: proc(l: ^Layout, pane: int, kind: LayoutKind, size: int) {
    index: int = LayoutFind(l, pane)
    if index == NONE {
        return
    }
    // a height is the pane's: the row of its status line comes on top
    size := size + 1 if kind == .TOP_BOTTOM && LayoutHasStatus(l, index) else size
    parent: int = l.cells[index].parent
    for parent != NONE && l.cells[parent].kind != kind {
        index = parent
        parent = l.cells[index].parent
    }
    if parent == NONE {
        return
    }
    current: int = l.cells[index].sx if kind == .LEFT_RIGHT else l.cells[index].sy
    change: int = current - size if index == l.cells[parent].last else size - current
    LayoutResizePane(l, pane, kind, change, true)
}

// The border right of the pane (`.LEFT_RIGHT`) or below it (`.TOP_BOTTOM`) is dragged to the column or row `position`: the cell that ends there, the pane's or
// one that holds it, takes the size (tmux's `resize-pane -M`).
LayoutMoveBorder :: proc(l: ^Layout, pane: int, kind: LayoutKind, position: int) {
    index: int = LayoutFind(l, pane)
    if index == NONE {
        return
    }
    for parent := l.cells[index].parent; parent != NONE; parent = l.cells[index].parent {
        if l.cells[parent].kind == kind && index != l.cells[parent].last {
            cell: ^LayoutCell = &l.cells[index]
            change: int = position - (cell.xoff + cell.sx if kind == .LEFT_RIGHT else cell.yoff + cell.sy)
            needed: int = change
            for needed != 0 {
                size: int
                if change > 0 {
                    size = ResizeGrow(l, index, kind, needed, false)
                    needed -= size
                } else {
                    size = ResizeShrink(l, index, kind, needed)
                    needed += size
                }
                if size == 0 {
                    break
                }
            }
            FixOffsets(l)
            return
        }
        index = parent
    }
}

// Grows (change > 0) or shrinks the pane's cell in direction `kind`, the space comes from or goes to the neighbours.
LayoutResizePane :: proc(l: ^Layout, pane: int, kind: LayoutKind, change: int, opposite: bool) {
    index: int = LayoutFind(l, pane)
    if index == NONE {
        return
    }
    parent: int = l.cells[index].parent
    for parent != NONE && l.cells[parent].kind != kind {
        index = parent
        parent = l.cells[index].parent
    }
    if parent == NONE {
        return
    }
    if index == l.cells[parent].last {
        index = l.cells[index].prev
    }
    needed: int = change
    for needed != 0 {
        size: int
        if change > 0 {
            size = ResizeGrow(l, index, kind, needed, opposite)
            needed -= size
        } else {
            size = ResizeShrink(l, index, kind, needed)
            needed += size
        }
        if size == 0 {
            break
        }
    }
    FixOffsets(l)
}

@(private)
ResizeGrow :: proc(l: ^Layout, index: int, kind: LayoutKind, needed: int, opposite: bool) -> int {
    size: int
    remove: int = l.cells[index].next
    for remove != NONE {
        size = ResizeCheck(l, remove, kind)
        if size > 0 {
            break
        }
        remove = l.cells[remove].next
    }
    if opposite && remove == NONE {
        remove = l.cells[index].prev
        for remove != NONE {
            size = ResizeCheck(l, remove, kind)
            if size > 0 {
                break
            }
            remove = l.cells[remove].prev
        }
    }
    if remove == NONE {
        return 0
    }
    size = min(size, needed)
    ResizeAdjust(l, index, kind, size)
    ResizeAdjust(l, remove, kind, -size)
    return size
}

@(private)
ResizeShrink :: proc(l: ^Layout, index: int, kind: LayoutKind, needed: int) -> int {
    size: int
    remove: int = index
    for {
        size = ResizeCheck(l, remove, kind)
        if size != 0 {
            break
        }
        remove = l.cells[remove].prev
        if remove == NONE {
            return 0
        }
    }
    add: int = l.cells[index].next
    if add == NONE {
        return 0
    }
    size = min(size, -needed)
    ResizeAdjust(l, add, kind, size)
    ResizeAdjust(l, remove, kind, -size)
    return size
}

// ---- split and close ------------------------------------------------------------------------------------------------------------------------------------

// The size a cell gets when its parent is resized to `size` (`previous` was the old size of the parent, `count_left` cells and `size_left` space remain).
@(private)
NewPaneSize :: proc(l: ^Layout, previous: int, index: int, kind: LayoutKind, size: int, count_left: int, size_left: int) -> int {
    if count_left == 1 {
        return size_left
    }
    c: ^LayoutCell = &l.cells[index]
    // tmux computes in `u_int`: a difference that goes below zero is a huge minimum, a space left below zero is a huge maximum. The 32 bit wrap is done on purpose
    // (the results come back as signed values, as the callers keep them)
    available: u32 = u32(ResizeCheck(l, index, kind))
    minimum: u32 = u32((PANE_MINIMUM + 1) * (count_left - 1))
    new_size: u32
    own: u32 = u32(c.sx if kind == .LEFT_RIGHT else c.sy)
    if own - available > minimum {
        minimum = own - available
    }
    if previous != 0 {
        new_size = own * u32(size) / u32(previous)
    }
    maximum: u32 = u32(size_left) - minimum
    if new_size > maximum {
        new_size = maximum
    }
    if new_size < u32(PANE_MINIMUM) {
        new_size = u32(PANE_MINIMUM)
    }
    return int(i32(new_size))
}

// Can the cell and everything in it be made `size` big?
@(private)
SetSizeCheck :: proc(l: ^Layout, index: int, kind: LayoutKind, size: int) -> bool {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .PANE {
        return size >= PANE_MINIMUM
    }
    available: int = size
    count: int
    for child := c.first; child != NONE; child = l.cells[child].next {
        count += 1
    }
    if c.kind == kind {
        if available < count * 2 - 1 {
            return false
        }
        previous: int = c.sx if kind == .LEFT_RIGHT else c.sy
        position: int
        for child := c.first; child != NONE; child = l.cells[child].next {
            new_size: int = NewPaneSize(l, previous, child, kind, size, count - position, available)
            if position == count - 1 {
                if new_size > available {
                    return false
                }
                available -= new_size
            } else {
                if new_size + 1 > available {
                    return false
                }
                available -= new_size + 1
            }
            if !SetSizeCheck(l, child, kind, new_size) {
                return false
            }
            position += 1
        }
    } else {
        for child := c.first; child != NONE; child = l.cells[child].next {
            if l.cells[child].kind == .PANE {
                continue
            }
            if !SetSizeCheck(l, child, kind, size) {
                return false
            }
        }
    }
    return true
}

// The children of a node get the sizes that fit the node's size.
@(private)
ResizeChildCells :: proc(l: ^Layout, index: int) {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .PANE {
        return
    }
    count, previous: int
    for child := c.first; child != NONE; child = l.cells[child].next {
        count += 1
        if c.kind == .LEFT_RIGHT {
            previous += l.cells[child].sx
        } else {
            previous += l.cells[child].sy
        }
    }
    previous += count - 1
    available: int = c.sx if c.kind == .LEFT_RIGHT else c.sy
    position: int
    for child := c.first; child != NONE; child = l.cells[child].next {
        cc: ^LayoutCell = &l.cells[child]
        if c.kind == .TOP_BOTTOM {
            cc.sx = c.sx
            cc.xoff = c.xoff
        } else {
            cc.sx = NewPaneSize(l, previous, child, c.kind, c.sx, count - position, available)
            available -= cc.sx + 1
        }
        if c.kind == .LEFT_RIGHT {
            cc.sy = c.sy
        } else {
            cc.sy = NewPaneSize(l, previous, child, c.kind, c.sy, count - position, available)
            available -= cc.sy + 1
        }
        ResizeChildCells(l, child)
        position += 1
    }
}

// Splits the cell of `pane` in two and puts `new_pane` in the new half: `kind` is LEFT_RIGHT for side by side, TOP_BOTTOM for one above the other. `size`
// is the wanted size of the new pane (-1: half), `before` puts it left or above, `full` splits the whole window. False when there is no room.
LayoutSplit :: proc(l: ^Layout, pane: int, kind: LayoutKind, new_pane: int, size: int = -1, before: bool = false, full: bool = false) -> bool {
    assert(kind != .PANE)
    index: int = LayoutFind(l, pane)
    if index == NONE {
        return false
    }
    if full {
        index = l.root
    }
    sx, sy, xoff, yoff: int = l.cells[index].sx, l.cells[index].sy, l.cells[index].xoff, l.cells[index].yoff
    saved_size: int = sx if kind == .LEFT_RIGHT else sy
    if saved_size < PANE_MINIMUM * 2 + 1 || kind == .TOP_BOTTOM && saved_size < PANE_MINIMUM * 2 + 2 && LayoutHasStatus(l, index) {
        return false
    }
    // sizes as tmux computes them, in unsigned arithmetic
    size2: u32
    switch {
    case size < 0:
        size2 = u32((saved_size + 1) / 2 - 1)
    case before:
        size2 = u32(saved_size) - u32(size) - 1
    case:
        size2 = u32(size)
    }
    if size2 < PANE_MINIMUM {
        size2 = PANE_MINIMUM
    } else if size2 > u32(saved_size - 2) {
        size2 = u32(saved_size - 2)
    }
    size1: int = saved_size - 1 - int(size2)
    new_size: int = int(size2) if before else size1
    if full && !SetSizeCheck(l, index, kind, new_size) {
        return false
    }
    // a cell for the new pane: next to this one in a node of the same direction, or under the root, or a node made for both
    parent: int = l.cells[index].parent
    resize_first: bool
    created: int
    if parent != NONE && l.cells[parent].kind == kind {
        created = CellNew(l, parent)
        if created == NONE {
            return false
        }
        if before {
            CellInsertBefore(l, parent, index, created)
        } else {
            CellInsertAfter(l, parent, index, created)
        }
    } else if full && parent == NONE && l.cells[index].kind == kind {
        // the new full size pane goes under the existing root: the root's children are resized first
        created = CellNew(l, index)
        if created == NONE {
            return false
        }
        if kind == .LEFT_RIGHT {
            l.cells[index].sx = new_size
            ResizeChildCells(l, index)
            l.cells[index].sx = saved_size
        } else {
            l.cells[index].sy = new_size
            ResizeChildCells(l, index)
            l.cells[index].sy = saved_size
        }
        resize_first = true
        rest: int = saved_size - 1 - new_size
        if kind == .LEFT_RIGHT {
            CellSet(l, created, rest, sy, 0, 0)
        } else {
            CellSet(l, created, sx, rest, 0, 0)
        }
        if before {
            CellInsertHead(l, index, created)
        } else {
            CellInsertTail(l, index, created)
        }
    } else {
        node: int = CellNew(l, parent)
        if node == NONE {
            return false
        }
        created = CellNew(l, node)
        if created == NONE {
            CellFree(l, node)
            return false
        }
        CellMakeNode(l, node, kind)
        CellSet(l, node, sx, sy, xoff, yoff)
        if parent == NONE {
            l.root = node
        } else {
            CellReplace(l, parent, index, node)
        }
        l.cells[index].parent = node
        l.cells[index].prev, l.cells[index].next = NONE, NONE
        l.cells[node].first, l.cells[node].last = index, index
        if before {
            CellInsertHead(l, node, created)
        } else {
            CellInsertTail(l, node, created)
        }
    }
    first, second: int = created, index
    if !before {
        first, second = index, created
    }
    if !resize_first && kind == .LEFT_RIGHT {
        CellSet(l, first, size1, sy, xoff, yoff)
        CellSet(l, second, int(size2), sy, xoff + size1 + 1, yoff)
    } else if !resize_first && kind == .TOP_BOTTOM {
        CellSet(l, first, sx, size1, xoff, yoff)
        CellSet(l, second, sx, int(size2), xoff, yoff + size1 + 1)
    }
    if full && !resize_first {
        ResizeChildCells(l, index)
    }
    l.cells[created].pane = new_pane
    FixOffsets(l)
    WindowSize(l, l.sx, l.sy)                            // the server fits the tree to the window after every command (a full size split can make a tree that does not fit)
    return true
}

// Removes the pane's cell, its space goes to the neighbour. False for the last pane (the window goes with it).
LayoutClose :: proc(l: ^Layout, pane: int) -> bool {
    index: int = LayoutFind(l, pane)
    if index == NONE || l.cells[index].parent == NONE {
        return false
    }
    DestroyCell(l, index, &l.root)
    FixOffsets(l)
    WindowSize(l, l.sx, l.sy)                            // tmux fits the layout to the window again (it may have been too small for its panes)
    return true
}

// Shares the space of a node evenly between its children. True when something changed.
@(private)
SpreadCell :: proc(l: ^Layout, parent: int) -> bool {
    number: int
    for child := l.cells[parent].first; child != NONE; child = l.cells[child].next {
        number += 1
    }
    if number <= 1 {
        return false
    }
    kind: LayoutKind = l.cells[parent].kind
    size: int
    switch kind {
    case .LEFT_RIGHT:
        size = l.cells[parent].sx
    case .TOP_BOTTOM:
        size = l.cells[parent].sy - (1 if LayoutHasStatus(l, parent) else 0)
    case .PANE:
        return false
    }
    if size < number - 1 {
        return false
    }
    each: int = (size - (number - 1)) / number
    if each == 0 {
        return false
    }
    remainder: int = size - number * (each + 1) + 1
    // the row of a status line is on top of the share of the cell that has it
    Share :: proc(l: ^Layout, child: int, kind: LayoutKind, each: int, remainder: ^int) -> int {
        share: int = each + (1 if kind == .TOP_BOTTOM && LayoutHasStatus(l, child) else 0)
        if remainder^ > 0 {
            share += 1
            remainder^ -= 1
        }
        return share
    }
    // a child that has to shrink further than what is in it can: tmux (3.6) goes round for ever in `layout_resize_adjust`, so nothing is done here
    spare: int = remainder
    for child := l.cells[parent].first; child != NONE; child = l.cells[child].next {
        wanted: int = Share(l, child, kind, each, &spare)
        shrink: int = (l.cells[child].sx if kind == .LEFT_RIGHT else l.cells[child].sy) - wanted
        if shrink > 0 && shrink > ResizeCheck(l, child, kind) {
            return false
        }
    }
    changed: bool
    for child := l.cells[parent].first; child != NONE; child = l.cells[child].next {
        this: int = Share(l, child, kind, each, &remainder)
        change: int = this - (l.cells[child].sx if kind == .LEFT_RIGHT else l.cells[child].sy)
        ResizeAdjust(l, child, kind, change)
        changed ||= change != 0
    }
    return changed
}

// Evens out the siblings of the pane (and, when they already are even, those of its parent, and so on).
LayoutSpreadOut :: proc(l: ^Layout, pane: int) {
    index: int = LayoutFind(l, pane)
    if index == NONE {
        return
    }
    for parent := l.cells[index].parent; parent != NONE; parent = l.cells[parent].parent {
        if SpreadCell(l, parent) {
            FixOffsets(l)
            break
        }
    }
}

// ---- layout strings ---------------------------------------------------------------------------------------------------------------------------------------

@(private)
Checksum :: proc(text: string) -> u16 {
    csum: u16
    for b in transmute([]u8)text {
        csum = (csum >> 1) + ((csum & 1) << 15)
        csum += u16(b)
    }
    return csum
}

// The layout as tmux writes it: `checksum,WxH,x,y{...}`; `{}` is a row, `[]` a column, a leaf ends in the pane number (temp allocator).
LayoutDump :: proc(l: ^Layout) -> string {
    body: strings.Builder = strings.builder_make(context.temp_allocator)
    DumpCell(l, l.root, &body)
    text: string = strings.to_string(body)
    return fmt.tprintf("%04x,%s", Checksum(text), text)
}

@(private)
DumpCell :: proc(l: ^Layout, index: int, out: ^strings.Builder) {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .PANE {
        fmt.sbprintf(out, "%dx%d,%d,%d,%d", c.sx, c.sy, c.xoff, c.yoff, c.pane)
        return
    }
    fmt.sbprintf(out, "%dx%d,%d,%d", c.sx, c.sy, c.xoff, c.yoff)
    strings.write_byte(out, '{' if c.kind == .LEFT_RIGHT else '[')
    for child := c.first; child != NONE; child = l.cells[child].next {
        if child != c.first {
            strings.write_byte(out, ',')
        }
        DumpCell(l, child, out)
    }
    strings.write_byte(out, '}' if c.kind == .LEFT_RIGHT else ']')
}

@(private)
Digits :: proc(text: string, at: ^int) -> (value: int, ok: bool) {
    start: int = at^
    for at^ < len(text) && text[at^] >= '0' && text[at^] <= '9' {
        value = value * 10 + int(text[at^] - '0')
        if value > 1 << 30 {
            return 0, false
        }
        at^ += 1
    }
    return value, at^ > start
}

@(private)
PeekByte :: proc(text: string, at: int) -> byte {
    return text[at] if at < len(text) else 0
}

// Builds a cell from `WxH,x,y` (and what follows it) at `at`.
@(private)
Construct :: proc(l: ^Layout, parent: int, text: string, at: ^int, depth: int) -> int {
    if depth > 1000 {
        return NONE
    }
    sx, sy, xoff, yoff: int
    ok: bool
    if sx, ok = Digits(text, at); !ok || PeekByte(text, at^) != 'x' {
        return NONE
    }
    at^ += 1
    if sy, ok = Digits(text, at); !ok || PeekByte(text, at^) != ',' {
        return NONE
    }
    at^ += 1
    if xoff, ok = Digits(text, at); !ok || PeekByte(text, at^) != ',' {
        return NONE
    }
    at^ += 1
    if yoff, ok = Digits(text, at); !ok {
        return NONE
    }
    // an optional `,pane` follows a leaf (it is not the start of the next `WxH`)
    if PeekByte(text, at^) == ',' {
        saved: int = at^
        at^ += 1
        for PeekByte(text, at^) >= '0' && PeekByte(text, at^) <= '9' {
            at^ += 1
        }
        if PeekByte(text, at^) == 'x' {
            at^ = saved
        }
    }
    index: int = CellNew(l, parent)
    if index == NONE {
        return NONE
    }
    CellSet(l, index, sx, sy, xoff, yoff)
    closing: byte
    switch PeekByte(text, at^) {
    case ',', '}', ']', 0:
        return index
    case '{':
        CellMakeNode(l, index, .LEFT_RIGHT)
        closing = '}'
    case '[':
        CellMakeNode(l, index, .TOP_BOTTOM)
        closing = ']'
    case:
        CellFree(l, index)
        return NONE
    }
    for {
        at^ += 1
        child: int = Construct(l, index, text, at, depth + 1)
        if child == NONE {
            CellFree(l, index)
            return NONE
        }
        CellInsertTail(l, index, child)
        if PeekByte(text, at^) != ',' {
            break
        }
    }
    if PeekByte(text, at^) != closing {
        CellFree(l, index)
        return NONE
    }
    at^ += 1
    return index
}

@(private)
CheckCell :: proc(l: ^Layout, index: int) -> bool {
    c: ^LayoutCell = &l.cells[index]
    n: int
    switch c.kind {
    case .PANE:
    case .LEFT_RIGHT:
        for child := c.first; child != NONE; child = l.cells[child].next {
            if l.cells[child].sy != c.sy || !CheckCell(l, child) {
                return false
            }
            n += l.cells[child].sx + 1
        }
        return n - 1 == c.sx
    case .TOP_BOTTOM:
        for child := c.first; child != NONE; child = l.cells[child].next {
            if l.cells[child].sx != c.sx || !CheckCell(l, child) {
                return false
            }
            n += l.cells[child].sy + 1
        }
        return n - 1 == c.sy
    }
    return true
}

// Arranges the window as a layout string says (checksum included). `panes` are the panes of the window in the order of its pane list: the first leaf
// gets the first pane and so on; when the string has more cells than there are panes the bottom right ones go. False (the layout is not changed) for a
// string that is not valid, has fewer cells than panes, or does not add up.
LayoutParse :: proc(l: ^Layout, text: string, panes: []int) -> bool {
    if len(text) < 5 || text[4] != ',' {
        return false
    }
    csum: u32
    for i in 0 ..< 4 {
        digit: u32
        switch b := text[i]; b {
        case '0' ..= '9':
            digit = u32(b - '0')
        case 'a' ..= 'f':
            digit = u32(b - 'a') + 10
        case 'A' ..= 'F':
            digit = u32(b - 'A') + 10
        case:
            return false
        }
        csum = csum << 4 | digit
    }
    body: string = text[5:]
    if u16(csum) != Checksum(body) {
        return false
    }
    // the new tree is built in the same pool: the old one is kept until the new one is known to be good
    at: int
    root: int = Construct(l, NONE, body, &at, 0)
    if root == NONE || at != len(body) {
        if root != NONE {
            CellFree(l, root)
        }
        return false
    }
    for {
        cells: int = CountCells(l, root)
        if len(panes) > cells {
            CellFree(l, root)
            return false
        }
        if len(panes) == cells {
            break
        }
        last: int = root
        for l.cells[last].kind != .PANE {
            last = l.cells[last].last
        }
        DestroyCell(l, last, &root)
    }
    // older tmux wrote a wrong size for the top cell: when it is off, take it from the children
    c: ^LayoutCell = &l.cells[root]
    if c.kind != .PANE {
        sx, sy: int
        for child := c.first; child != NONE; child = l.cells[child].next {
            if c.kind == .LEFT_RIGHT {
                sy = l.cells[child].sy + 1
                sx += l.cells[child].sx + 1
            } else {
                sx = l.cells[child].sx + 1
                sy += l.cells[child].sy + 1
            }
        }
        if c.sx != sx || c.sy != sy {
            c.sx, c.sy = sx - 1, sy - 1
        }
    }
    if !CheckCell(l, root) {
        CellFree(l, root)
        return false
    }
    CellFree(l, l.root)
    l.root = root
    l.sx, l.sy = l.cells[root].sx, l.cells[root].sy
    next: int
    AssignPanes(l, root, panes, &next)
    FixOffsets(l)
    FollowWindow(l)
    return true
}

@(private)
AssignPanes :: proc(l: ^Layout, index: int, panes: []int, next: ^int) {
    c: ^LayoutCell = &l.cells[index]
    if c.kind == .PANE {
        c.pane = panes[next^]
        next^ += 1
        return
    }
    for child := c.first; child != NONE; child = l.cells[child].next {
        AssignPanes(l, child, panes, next)
    }
}

// The strings in the tests are from tmux 3.6 (`display -p '#{window_layout}'`).
@(test)
LayoutTest :: proc(t: ^testing.T) {
    cells: [32]LayoutCell
    l: Layout
    LayoutInit(&l, cells[:], 80, 24, 0)
    testing.expect_value(t, LayoutDump(&l), "b25d,80x24,0,0,0")
    testing.expect(t, LayoutSplit(&l, 0, .LEFT_RIGHT, 1))
    testing.expect(t, LayoutSplit(&l, 1, .TOP_BOTTOM, 2))
    testing.expect(t, LayoutSplit(&l, 0, .TOP_BOTTOM, 3, 5))
    testing.expect_value(t, LayoutDump(&l), "7605,80x24,0,0{40x24,0,0[40x18,0,0,0,40x5,0,19,3],39x24,41,0[39x12,41,0,1,39x11,41,13,2]}")
    order: [4]int = {0, 3, 1, 2}                         // the pane list of tmux: a new pane goes after the one it was split from
    LayoutSelect(&l, .TILED, order[:])
    testing.expect_value(t, LayoutDump(&l), "f1d4,80x24,0,0[80x11,0,0{39x11,0,0,0,40x11,40,0,3},80x12,0,12{39x12,0,12,1,40x12,40,12,2}]")
    // a string loads, with its checksum; a wrong one does not
    LayoutInit(&l, cells[:], 80, 24, 0)
    LayoutSplit(&l, 0, .LEFT_RIGHT, 1)
    two: [2]int = {0, 1}
    testing.expect(t, LayoutParse(&l, "7605,80x24,0,0{40x24,0,0[40x18,0,0,0,40x5,0,19,3],39x24,41,0[39x12,41,0,1,39x11,41,13,2]}", two[:]))
    testing.expect_value(t, LayoutCount(&l), 2)                      // the bottom right cells went
    testing.expect(t, !LayoutParse(&l, "0000,80x24,0,0,0", two[:2]))
    testing.expect(t, !LayoutParse(&l, "b25d,80x24,0,0,0", two[:]))      // one cell, two panes
    // close gives the space back
    testing.expect(t, LayoutClose(&l, 1))
    testing.expect_value(t, LayoutDump(&l)[5:], "80x24,0,0,0")
    testing.expect(t, !LayoutClose(&l, 0))
}

@(test)
LayoutPresetsTest :: proc(t: ^testing.T) {
    cells: [48]LayoutCell
    l: Layout
    LayoutInit(&l, cells[:], 80, 24, 0)
    LayoutSplit(&l, 0, .LEFT_RIGHT, 1)
    LayoutSplit(&l, 0, .TOP_BOTTOM, 2)
    testing.expect(t, LayoutSplit(&l, 1, .TOP_BOTTOM, 3, 5, false, true))      // a full size pane: under the whole window
    testing.expect_value(t, LayoutDump(&l), "71af,80x24,0,0[80x18,0,0{40x18,0,0[40x9,0,0,0,40x8,0,10,2],39x18,41,0,1},80x5,0,19,3]")
    order: [4]int = {0, 2, 1, 3}                         // a full size pane goes to the end of the pane list
    expected: [LayoutPreset]string = {
        .EVEN_HORIZONTAL = "7f76,80x24,0,0{20x24,0,0,0,19x24,21,0,2,19x24,41,0,1,19x24,61,0,3}",
        .EVEN_VERTICAL = "c09a,80x24,0,0[80x6,0,0,0,80x5,0,7,2,80x5,0,13,1,80x5,0,19,3]",
        .MAIN_HORIZONTAL = "4325,80x24,0,0[80x22,0,0,0,80x1,0,23{26x1,0,23,2,26x1,27,23,1,26x1,54,23,3}]",
        .MAIN_HORIZONTAL_MIRRORED = "f6f0,80x24,0,0[80x1,0,0{26x1,0,0,2,26x1,27,0,1,26x1,54,0,3},80x22,0,2,0]",
        .MAIN_VERTICAL = "6662,80x24,0,0{78x24,0,0,0,1x24,79,0[1x8,79,0,2,1x7,79,9,1,1x7,79,17,3]}",
        .MAIN_VERTICAL_MIRRORED = "f14e,80x24,0,0{1x24,0,0[1x8,0,0,2,1x7,0,9,1,1x7,0,17,3],78x24,2,0,0}",
        .TILED = "3155,80x24,0,0[80x11,0,0{39x11,0,0,0,40x11,40,0,2},80x12,0,12{39x12,0,12,1,40x12,40,12,3}]",
    }
    for preset in LayoutPreset {
        LayoutSelect(&l, preset, order[:])
        testing.expect_value(t, LayoutDump(&l), expected[preset])
    }
    // a smaller window: the tree shrinks, a pane resize moves the border, closing a pane gives its space away
    LayoutResizeWindow(&l, 30, 10)
    testing.expect_value(t, LayoutDump(&l), "0892,30x10,0,0[30x4,0,0{14x4,0,0,0,15x4,15,0,2},30x5,0,5{14x5,0,5,1,15x5,15,5,3}]")
    LayoutResizePane(&l, 0, .LEFT_RIGHT, 3, true)
    testing.expect_value(t, LayoutDump(&l), "1462,30x10,0,0[30x4,0,0{17x4,0,0,0,12x4,18,0,2},30x5,0,5{14x5,0,5,1,15x5,15,5,3}]")
    testing.expect(t, LayoutClose(&l, 3))
    testing.expect_value(t, LayoutDump(&l), "67b0,30x10,0,0[30x4,0,0{17x4,0,0,0,12x4,18,0,2},30x5,0,5,1]")
    preset, ok := LayoutPresetLookup("main-h")
    testing.expect(t, !ok)                               // main-horizontal and main-horizontal-mirrored
    preset, ok = LayoutPresetLookup("even-v")
    testing.expect(t, ok && preset == .EVEN_VERTICAL)
}

@(test)
LayoutSpreadStuckTest :: proc(t: ^testing.T) {
    // the right half holds a row of seven panes that needs 13 columns: it cannot have the 9 an even share would be (tmux 3.6 hangs here)
    cells: [32]LayoutCell
    l: Layout
    LayoutInit(&l, cells[:], 20, 10, 0)
    text :: "3f0a,20x10,0,0{2x10,0,0,0,17x10,3,0[17x5,3,0,1,17x4,3,6{5x4,3,6,2,1x4,9,6,8,1x4,11,6,7,1x4,13,6,6,1x4,15,6,5,1x4,17,6,4,1x4,19,6,3}]}"
    testing.expect(t, LayoutParse(&l, text, {0, 1, 2, 3, 4, 5, 6, 7, 8}))
    LayoutSpreadOut(&l, 0)
    // the panes take the numbers of the list in order; the sizes are as they were
    testing.expect_value(t, LayoutDump(&l), "ce50,20x10,0,0{2x10,0,0,0,17x10,3,0[17x5,3,0,1,17x4,3,6{5x4,3,6,2,1x4,9,6,3,1x4,11,6,4,1x4,13,6,5,1x4,15,6,6,1x4,17,6,7,1x4,19,6,8}]}")
}
