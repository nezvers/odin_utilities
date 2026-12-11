package mux

// The preset layouts of `select-layout` (tmux `layout-set.c`): the tree is made again from the list of panes of the window, in the order of that
// list (not of the tree). The window is made as big as the tree needs when the panes do not fit in it.

LayoutPreset :: enum u8 {
    EVEN_HORIZONTAL,
    EVEN_VERTICAL,
    MAIN_HORIZONTAL,
    MAIN_HORIZONTAL_MIRRORED,
    MAIN_VERTICAL,
    MAIN_VERTICAL_MIRRORED,
    TILED,
}

// The window options the presets read, with tmux's defaults.
LayoutOptions :: struct {
    main_pane_height: int,
    main_pane_width: int,
    tiled_max_columns: int,                              // 0: no limit
    other_pane_height: string,                           // "" or a size (a percentage is of the room): what the other panes get, the main pane gives way
    other_pane_width: string,
}

LAYOUT_OPTIONS_DEFAULT :: LayoutOptions{main_pane_height = 24, main_pane_width = 80, tiled_max_columns = 0}

@(rodata)
PRESET_NAMES := [LayoutPreset]string {
    .EVEN_HORIZONTAL = "even-horizontal",
    .EVEN_VERTICAL = "even-vertical",
    .MAIN_HORIZONTAL = "main-horizontal",
    .MAIN_HORIZONTAL_MIRRORED = "main-horizontal-mirrored",
    .MAIN_VERTICAL = "main-vertical",
    .MAIN_VERTICAL_MIRRORED = "main-vertical-mirrored",
    .TILED = "tiled",
}

// The preset a name (or an unambiguous start of it) stands for.
LayoutPresetLookup :: proc(name: string) -> (preset: LayoutPreset, ok: bool) {
    for candidate in LayoutPreset {
        if PRESET_NAMES[candidate] == name {
            return candidate, true
        }
    }
    found: bool
    for candidate in LayoutPreset {
        if len(name) <= len(PRESET_NAMES[candidate]) && PRESET_NAMES[candidate][:len(name)] == name {
            if found {
                return {}, false                         // ambiguous
            }
            preset, found = candidate, true
        }
    }
    return preset, found
}

// Arranges the panes (the pane list of the window, in its order) as the preset says. One pane or none: nothing changes.
LayoutSelect :: proc(l: ^Layout, preset: LayoutPreset, panes: []int, options: LayoutOptions = LAYOUT_OPTIONS_DEFAULT) {
    // tmux's window is never smaller than its tree (`resize_window`): a tree that could not shrink to the size asked for is what the preset fills
    if l.root != NONE {
        l.sx, l.sy = max(l.sx, l.cells[l.root].sx), max(l.sy, l.cells[l.root].sy)
    }
    switch preset {
    case .EVEN_HORIZONTAL:
        SetEven(l, .LEFT_RIGHT, panes)
    case .EVEN_VERTICAL:
        SetEven(l, .TOP_BOTTOM, panes)
    case .MAIN_HORIZONTAL:
        SetMain(l, .TOP_BOTTOM, false, panes, options)
    case .MAIN_HORIZONTAL_MIRRORED:
        SetMain(l, .TOP_BOTTOM, true, panes, options)
    case .MAIN_VERTICAL:
        SetMain(l, .LEFT_RIGHT, false, panes, options)
    case .MAIN_VERTICAL_MIRRORED:
        SetMain(l, .LEFT_RIGHT, true, panes, options)
    case .TILED:
        SetTiled(l, panes, options)
    }
    l.last_preset = int(preset)
}

// `select-layout -n` and `-p`: the next or previous preset in the list.
LayoutPresetNext :: proc(l: ^Layout) -> LayoutPreset {
    count: int = len(LayoutPreset)
    return LayoutPreset(0 if l.last_preset == -1 else (l.last_preset + 1) % count)
}

LayoutPresetPrevious :: proc(l: ^Layout) -> LayoutPreset {
    count: int = len(LayoutPreset)
    return LayoutPreset(count - 1 if l.last_preset == -1 else (l.last_preset + count - 1) % count)
}

// A new tree: the old one is gone, the root has the given size.
@(private)
SetNewRoot :: proc(l: ^Layout, sx: int, sy: int, kind: LayoutKind) -> int {
    CellFree(l, l.root)
    root: int = CellNew(l, NONE)
    assert(root != NONE, "layout: no room for the cells")
    l.root = root
    CellSet(l, root, sx, sy, 0, 0)
    CellMakeNode(l, root, kind)
    return root
}

@(private)
NewLeaf :: proc(l: ^Layout, parent: int, pane: int, sx: int, sy: int) -> int {
    leaf: int = CellNew(l, parent)
    assert(leaf != NONE, "layout: no room for the cells")
    CellSet(l, leaf, sx, sy, 0, 0)
    l.cells[leaf].pane = pane
    CellInsertTail(l, parent, leaf)
    return leaf
}

@(private)
FinishPreset :: proc(l: ^Layout) {
    FixOffsets(l)
    l.sx, l.sy = l.cells[l.root].sx, l.cells[l.root].sy        // the window is as big as the tree
    FollowWindow(l)                                      // unless its size was fixed
}

@(private)
SetEven :: proc(l: ^Layout, kind: LayoutKind, panes: []int) {
    n: int = len(panes)
    if n <= 1 {
        return
    }
    sx, sy: int = l.sx, l.sy
    if kind == .LEFT_RIGHT {
        sx = max(n * (PANE_MINIMUM + 1) - 1, l.sx)
    } else {
        sy = max(n * (PANE_MINIMUM + 1) - 1, l.sy)
    }
    wx, wy: int = l.sx, l.sy
    root: int = SetNewRoot(l, sx, sy, kind)
    for pane in panes {
        NewLeaf(l, root, pane, wx, wy)
    }
    SpreadCell(l, root)
    FinishPreset(l)
}

// One big pane (the first of the list) and the others in a row or column next to it. `kind` is the direction the two parts are laid out in:
// TOP_BOTTOM is main-horizontal (the main pane above), LEFT_RIGHT is main-vertical (the main pane on the left); `mirrored` swaps the parts.
@(private)
SetMain :: proc(l: ^Layout, kind: LayoutKind, mirrored: bool, panes: []int, options: LayoutOptions) {
    if len(panes) <= 1 {
        return
    }
    n: int = len(panes) - 1                              // without the main pane
    vertical: bool = kind == .TOP_BOTTOM
    available: int = (l.sy if vertical else l.sx) - 1    // the border takes one
    main_size: int = options.main_pane_height if vertical else options.main_pane_width
    if main_size > available {
        main_size = 24 if vertical else 80               // a value above the room is an error for tmux, which then uses its default
    }
    other_size: int
    if main_size + PANE_MINIMUM >= available {
        main_size = PANE_MINIMUM if available <= PANE_MINIMUM + PANE_MINIMUM else available - PANE_MINIMUM
        other_size = PANE_MINIMUM
    } else {
        text: string = options.other_pane_height if vertical else options.other_pane_width
        size, valid := ParseSize(text, available)
        switch {
        case !valid || size == 0:
            other_size = available - main_size           // not set: what is left
        case size > available || available - size < main_size:
            other_size = available - main_size
        case:
            other_size, main_size = size, available - size
        }
    }
    across: int                                          // the size the other way: wide enough for the panes of the other part
    if vertical {
        across = max(n * (PANE_MINIMUM + 1) - 1, l.sx)
    } else {
        across = max(n * (PANE_MINIMUM + 1) - 1, l.sy)
    }
    root: int
    if vertical {
        root = SetNewRoot(l, across, main_size + other_size + 1, .TOP_BOTTOM)
    } else {
        root = SetNewRoot(l, main_size + other_size + 1, across, .LEFT_RIGHT)
    }
    make_main :: proc(l: ^Layout, root: int, pane: int, vertical: bool, across: int, main_size: int) {
        if vertical {
            NewLeaf(l, root, pane, across, main_size)
        } else {
            NewLeaf(l, root, pane, main_size, across)
        }
    }
    if mirrored {
        // the others come first, the main pane last: made below in the order of the list
    } else {
        make_main(l, root, panes[0], vertical, across, main_size)
    }
    other: int = CellNew(l, root)
    assert(other != NONE, "layout: no room for the cells")
    if vertical {
        CellSet(l, other, across, other_size, 0, 0)
    } else {
        CellSet(l, other, other_size, across, 0, 0)
    }
    CellInsertTail(l, root, other)
    if n == 1 {
        l.cells[other].pane = panes[1]
    } else {
        CellMakeNode(l, other, .LEFT_RIGHT if vertical else .TOP_BOTTOM)
        for pane in panes[1:] {
            if vertical {
                NewLeaf(l, other, pane, PANE_MINIMUM, other_size)
            } else {
                NewLeaf(l, other, pane, other_size, PANE_MINIMUM)
            }
        }
        SpreadCell(l, other)
    }
    if mirrored {
        make_main(l, root, panes[0], vertical, across, main_size)
    }
    FinishPreset(l)
}

@(private)
SetTiled :: proc(l: ^Layout, panes: []int, options: LayoutOptions) {
    n: int = len(panes)
    if n <= 1 {
        return
    }
    rows, columns: int = 1, 1
    for rows * columns < n {
        rows += 1
        if rows * columns < n && (options.tiled_max_columns == 0 || columns < options.tiled_max_columns) {
            columns += 1
        }
    }
    width: int = max((l.sx - (columns - 1)) / columns, PANE_MINIMUM)
    height: int = max((l.sy - (rows - 1)) / rows, PANE_MINIMUM)
    wx, wy: int = l.sx, l.sy
    root: int = SetNewRoot(l, max((width + 1) * columns - 1, wx), max((height + 1) * rows - 1, wy), .TOP_BOTTOM)
    next: int
    for _ in 0 ..< rows {
        if next >= n {
            break
        }
        row: int = CellNew(l, root)
        assert(row != NONE, "layout: no room for the cells")
        CellSet(l, row, wx, height, 0, 0)
        CellInsertTail(l, root, row)
        if n - next == 1 || columns == 1 {
            l.cells[row].pane = panes[next]
            next += 1
            continue
        }
        CellMakeNode(l, row, .LEFT_RIGHT)
        i: int
        for i = 0; i < columns; i += 1 {
            NewLeaf(l, row, panes[next], width, height)
            next += 1
            if next >= n {
                break
            }
        }
        if i == columns {
            i -= 1
        }
        used: int = (i + 1) * (width + 1) - 1
        if wx <= used {
            continue
        }
        ResizeAdjust(l, l.cells[row].last, .LEFT_RIGHT, wx - used)
    }
    used: int = rows * height + rows - 1
    if wy > used {
        ResizeAdjust(l, l.cells[root].last, .TOP_BOTTOM, wy - used)
    }
    FinishPreset(l)
}
