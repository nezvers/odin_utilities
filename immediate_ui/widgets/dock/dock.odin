package ui_dock

import ui "../.."
// Docking: panels that sit in tabs inside of a tree of splits, and that the person moves by dragging their tab. The layout is plain data in a `Dock` that the program owns (fixed capacities,
// no pointers into it, so it can be copied, saved and loaded as bytes), and `UiDock` draws it. A node of the tree is a split (two children and a proportion) or a leaf (the panels that share
// a place, one tab each, one shown). The program only says what is in a panel:
//
//     dock: ui.Dock
//     ui.DockInit(&dock)
//     tools, _ := ui.DockPanelAdd(&dock, "Tools")
//     view, _ := ui.DockPanelAdd(&dock, "View")
//     ui.DockPanelDock(&dock, tools, ui.DockLeafOf(&dock, view), .LEFT)          // Tools to the left of View
//     ...
//     ui.UiDock(&ctx, "workspace", &dock, proc(ctx: ^ui.Context, dock: ^ui.Dock, panel: int, user: rawptr) {
//         switch panel { case 0: ...; case 1: ... }                              // the content of the panel that is shown
//     })
//
// Dragging a tab over a panel shows where it would go: the middle makes it a tab of that panel, an edge splits the panel and puts the dragged one on that side. The move happens when the
// button goes up, after the frame was built (the tree is never changed while it is declared). The handle between two parts of a split is dragged like UiSplit's. `DockPanelClose` hides a
// panel (the program offers a menu that calls `DockPanelOpen`). `dock.serial` counts every change of the layout, for a program that saves it.

DOCK_NODES :: #config(DOCK_NODES, 64)
DOCK_PANELS :: #config(DOCK_PANELS, 32)
DOCK_FLOAT_MIN :: ui.Vec2{140, 90}         // the smallest floating window
DOCK_MIN_SIZE :: f32(60)                // the least room a part of a split keeps

DockZone :: enum u8 {
    CENTER,             // a tab of the panel that is there
    LEFT,
    RIGHT,
    TOP,
    BOTTOM,
}

DockNodeKind :: enum u8 {
    LEAF,
    SPLIT,
}

DockNode :: struct {
    used: bool,
    kind: DockNodeKind,
    direction: ui.SplitDirection,          // SPLIT: HORIZONTAL puts the first child on the left
    ratio: f32,                         // SPLIT: the part of the room the first child has
    parent: int,                        // -1 for the root
    first, second: int,                 // SPLIT: the children
    panel_count: int,                   // LEAF: the tabs, in order
    active: int,                        // LEAF: the tab that is shown
    panels: [DOCK_PANELS]i8,
}

// The name of a panel, in bytes at most
DOCK_NAME_MAX :: 48

DockPanel :: struct {
    used: bool,
    name: [DOCK_NAME_MAX]u8,
    name_length: int,
    node: int,                          // the leaf it is in, -1 while it is closed
    floating: bool,                     // in a window of its own over the dock (node is -1); DockPanelFloat
    float_position: ui.Vec2,
    float_size: ui.Vec2,
    float_z: int,                       // the later it was raised (clicked, or made floating) the higher it is
    closable: bool,                     // its tab has a button that closes it (DockPanelSetClosable)
    user: rawptr,                       // of the program (not meant to be saved)
}

@(private)
DockMove :: struct {
    panel: int,
    target: int,
    zone: DockZone,
    index: int,                         // >= 0: the tab goes to this place among the tabs of the leaf
    close: bool,                        // the panel is closed instead
    float: bool,                        // the panel becomes a window of its own at `position`
    position: ui.Vec2,
}

Dock :: struct {
    nodes: [DOCK_NODES]DockNode,
    panels: [DOCK_PANELS]DockPanel,
    root: int,                          // -1: nothing is docked
    serial: u64,
    float_counter: int,                 // counts the raises of floating windows
    over_floating: bool,                // the pointer is over a floating window in this frame (a drop there is for nobody)
    pending: DockMove,                  // a drop that UiDock applies when the frame is built (panel -1: none)
}

DockContentProc :: #type proc(ctx: ^ui.Context, dock: ^Dock, panel: int, user: rawptr)

DockInit :: proc(dock: ^Dock) {
    dock^ = {root = -1, pending = {panel = -1, index = -1}}
}

DockPanelName :: proc(dock: ^Dock, panel: int) -> string {
    if panel < 0 || panel >= DOCK_PANELS || !dock.panels[panel].used { return "" }
    return string(dock.panels[panel].name[:dock.panels[panel].name_length])
}

DockPanelIsOpen :: proc(dock: ^Dock, panel: int) -> bool {
    return panel >= 0 && panel < DOCK_PANELS && dock.panels[panel].used && (dock.panels[panel].node >= 0 || dock.panels[panel].floating)
}

DockPanelIsFloating :: proc(dock: ^Dock, panel: int) -> bool {
    return panel >= 0 && panel < DOCK_PANELS && dock.panels[panel].used && dock.panels[panel].floating
}

// Takes a panel out of the tree into a window of its own at `position` (screen coordinates), `size` big. A floating panel is docked again with DockPanelDock or DockPanelInsert, or by dragging its title
// onto a panel. Its place in the tree is gone with it (an empty leaf and the split above it go).
DockPanelFloat :: proc(dock: ^Dock, panel: int, position: ui.Vec2, size: ui.Vec2 = {320, 240}) -> bool {
    if panel < 0 || panel >= DOCK_PANELS || !dock.panels[panel].used { return false }
    entry: ^DockPanel = &dock.panels[panel]
    if entry.node >= 0 { dockDetach(dock, panel) }
    entry.floating = true
    entry.float_position = position
    dock.float_counter += 1
    entry.float_z = dock.float_counter
    if entry.float_size.x <= 0 || size != {320, 240} { entry.float_size = size }
    dock.serial += 1
    return true
}

// The leaf a panel is in (-1 when it is closed or there is no such panel)
DockLeafOf :: proc(dock: ^Dock, panel: int) -> int {
    if panel < 0 || panel >= DOCK_PANELS || !dock.panels[panel].used { return -1 }
    return dock.panels[panel].node
}

// The leaf that comes first in the tree (the top left one), -1 for an empty dock
DockFirstLeaf :: proc(dock: ^Dock) -> int {
    node: int = dock.root
    for node >= 0 && dock.nodes[node].kind == .SPLIT { node = dock.nodes[node].first }
    return node
}

@(private)
dockNodeNew :: proc(dock: ^Dock, kind: DockNodeKind) -> int {
    for &node, i in dock.nodes {
        if !node.used {
            node = {used = true, kind = kind, parent = -1, first = -1, second = -1, ratio = 0.5}
            return i
        }
    }
    return -1
}

@(private)
dockFreeNodes :: proc(dock: ^Dock) -> (count: int) {
    for node in dock.nodes { if !node.used { count += 1 } }
    return
}

// `new` takes the place of `old` in the tree
@(private)
dockReplace :: proc(dock: ^Dock, old: int, new: int) {
    parent: int = dock.nodes[old].parent
    dock.nodes[new].parent = parent
    if parent < 0 {
        dock.root = new
    } else if dock.nodes[parent].first == old {
        dock.nodes[parent].first = new
    } else {
        dock.nodes[parent].second = new
    }
}

// Takes a panel out of its leaf. An empty leaf goes, and the split above it with it: its other child takes the place of the split.
@(private)
dockDetach :: proc(dock: ^Dock, panel: int) {
    leaf_index: int = dock.panels[panel].node
    if leaf_index < 0 { return }
    leaf: ^DockNode = &dock.nodes[leaf_index]
    for i in 0 ..< leaf.panel_count {
        if int(leaf.panels[i]) == panel {
            for j in i ..< leaf.panel_count - 1 { leaf.panels[j] = leaf.panels[j + 1] }
            leaf.panel_count -= 1
            if leaf.active > i || leaf.active >= leaf.panel_count { leaf.active = max(leaf.active - 1, 0) }
            break
        }
    }
    dock.panels[panel].node = -1
    if leaf.panel_count > 0 { return }
    parent: int = leaf.parent
    if parent < 0 {
        dock.root = -1
    } else {
        sibling: int = dock.nodes[parent].second if dock.nodes[parent].first == leaf_index else dock.nodes[parent].first
        dockReplace(dock, parent, sibling)
        dock.nodes[parent] = {}
    }
    dock.nodes[leaf_index] = {}
}

@(private)
dockAttach :: proc(dock: ^Dock, panel: int, leaf_index: int) {
    leaf: ^DockNode = &dock.nodes[leaf_index]
    leaf.panels[leaf.panel_count] = i8(panel)
    leaf.active = leaf.panel_count
    leaf.panel_count += 1
    dock.panels[panel].node = leaf_index
    dock.panels[panel].floating = false
}

// A panel with a name. It is docked as a tab in the first leaf (the dock gets its first leaf from the first panel), or left closed.
DockPanelAdd :: proc(dock: ^Dock, name: string, user: rawptr = nil, closed: bool = false) -> (panel: int, ok: bool) {
    for &entry, i in dock.panels {
        if entry.used { continue }
        entry = {used = true, node = -1, user = user}
        ui.setName(entry.name[:], &entry.name_length, name)
        dock.serial += 1
        if !closed { DockPanelOpen(dock, i) }
        return i, true
    }
    return -1, false
}

// Shows a closed panel again: as a tab in the first leaf, or as the whole dock when it is empty
DockPanelOpen :: proc(dock: ^Dock, panel: int) -> bool {
    if panel < 0 || panel >= DOCK_PANELS || !dock.panels[panel].used || dock.panels[panel].node >= 0 || dock.panels[panel].floating { return false }
    leaf: int = DockFirstLeaf(dock)
    if leaf < 0 {
        leaf = dockNodeNew(dock, .LEAF)
        if leaf < 0 { return false }
        dock.root = leaf
    } else if dock.nodes[leaf].panel_count == DOCK_PANELS {
        return false
    }
    dockAttach(dock, panel, leaf)
    dock.serial += 1
    return true
}

// Hides a panel (it stays in the dock, closed). An empty place goes.
DockPanelClose :: proc(dock: ^Dock, panel: int) -> bool {
    if !DockPanelIsOpen(dock, panel) { return false }
    dockDetach(dock, panel)
    dock.panels[panel].floating = false
    dock.serial += 1
    return true
}

// Moves an open or closed panel next to the panel in leaf `target`: as a tab (CENTER) or beside it (the other zones: the leaf is split and the panel gets its own part on that side). Nothing is
// changed when it cannot be done (no room in the storage, no such leaf, the panel is alone in the leaf it would split).
DockPanelDock :: proc(dock: ^Dock, panel: int, target: int, zone: DockZone = .CENTER) -> bool {
    if panel < 0 || panel >= DOCK_PANELS || !dock.panels[panel].used { return false }
    if dock.root < 0 {
        // an empty dock: the panel is all of it
        dock.panels[panel].floating = false
        return DockPanelOpen(dock, panel)
    }
    if target < 0 || target >= DOCK_NODES || !dock.nodes[target].used || dock.nodes[target].kind != .LEAF { return false }
    source: int = dock.panels[panel].node
    if source == target && (zone != .CENTER && dock.nodes[target].panel_count == 1) { return false }
    if source == target && zone == .CENTER { return false }
    if zone == .CENTER && dock.nodes[target].panel_count == DOCK_PANELS { return false }
    if zone != .CENTER && dockFreeNodes(dock) < 2 { return false }
    dockDetach(dock, panel)
    if zone == .CENTER {
        dockAttach(dock, panel, target)
    } else {
        // the target stays where it is in the order of the tree: a new split takes its place and holds the target and the new leaf
        split: int = dockNodeNew(dock, .SPLIT)
        leaf: int = dockNodeNew(dock, .LEAF)
        dockReplace(dock, target, split)
        dock.nodes[split].direction = .HORIZONTAL if zone == .LEFT || zone == .RIGHT else .VERTICAL
        before: bool = zone == .LEFT || zone == .TOP
        if before {
            dock.nodes[split].first, dock.nodes[split].second = leaf, target
        } else {
            dock.nodes[split].first, dock.nodes[split].second = target, leaf
        }
        dock.nodes[target].parent, dock.nodes[leaf].parent = split, split
        dockAttach(dock, panel, leaf)
    }
    dock.serial += 1
    return true
}

// Puts a panel among the tabs of leaf `target` at place `index` (0 is the first tab; a number that is too big is the last place), from another leaf or from the same one (the tabs are
// reordered). The tab becomes the shown one. Nothing is changed when it would stay where it is.
DockPanelInsert :: proc(dock: ^Dock, panel: int, target: int, index: int) -> bool {
    if panel < 0 || panel >= DOCK_PANELS || !dock.panels[panel].used { return false }
    if target < 0 || target >= DOCK_NODES || !dock.nodes[target].used || dock.nodes[target].kind != .LEAF { return false }
    source: int = dock.panels[panel].node
    leaf: ^DockNode = &dock.nodes[target]
    place: int = clamp(index, 0, leaf.panel_count)
    if source == target {
        position: int
        for i in 0 ..< leaf.panel_count { if int(leaf.panels[i]) == panel { position = i } }
        if place > position { place -= 1 }                      // the tab itself leaves its place first
        if place == position { return false }
        for i in position ..< leaf.panel_count - 1 { leaf.panels[i] = leaf.panels[i + 1] }
        for i := leaf.panel_count - 1; i > place; i -= 1 { leaf.panels[i] = leaf.panels[i - 1] }
        leaf.panels[place] = i8(panel)
        leaf.active = place
        dock.serial += 1
        return true
    }
    if leaf.panel_count == DOCK_PANELS { return false }
    dockDetach(dock, panel)
    leaf = &dock.nodes[target]
    for i := leaf.panel_count; i > place; i -= 1 { leaf.panels[i] = leaf.panels[i - 1] }
    leaf.panels[place] = i8(panel)
    leaf.panel_count += 1
    leaf.active = place
    dock.panels[panel].node = target
    dock.panels[panel].floating = false
    dock.serial += 1
    return true
}

DockPanelSetClosable :: proc(dock: ^Dock, panel: int, closable: bool = true) {
    if panel >= 0 && panel < DOCK_PANELS && dock.panels[panel].used { dock.panels[panel].closable = closable }
}

DockSetRatio :: proc(dock: ^Dock, node: int, ratio: f32) {
    if node < 0 || node >= DOCK_NODES || !dock.nodes[node].used || dock.nodes[node].kind != .SPLIT { return }
    dock.nodes[node].ratio = clamp(ratio, ui.SPLIT_RATIO_MIN, 1 - ui.SPLIT_RATIO_MIN)
    dock.serial += 1
}

// The layout is consistent: every open panel is in exactly one leaf, every leaf has panels, the links of the tree agree. For tests and for a layout that was loaded from a file.
DockCheck :: proc(dock: ^Dock) -> bool {
    reached: [DOCK_NODES]bool
    seen: [DOCK_PANELS]int
    visit :: proc(dock: ^Dock, node: int, parent: int, reached: ^[DOCK_NODES]bool, seen: ^[DOCK_PANELS]int) -> bool {
        if node < 0 || node >= DOCK_NODES || reached[node] || !dock.nodes[node].used || dock.nodes[node].parent != parent { return false }
        reached[node] = true
        entry: ^DockNode = &dock.nodes[node]
        if entry.kind == .SPLIT {
            return entry.first != entry.second && visit(dock, entry.first, node, reached, seen) && visit(dock, entry.second, node, reached, seen)
        }
        if entry.panel_count <= 0 || entry.active < 0 || entry.active >= entry.panel_count { return false }
        for i in 0 ..< entry.panel_count {
            panel: int = int(entry.panels[i])
            if panel < 0 || panel >= DOCK_PANELS || !dock.panels[panel].used || dock.panels[panel].node != node { return false }
            seen[panel] += 1
        }
        return true
    }
    if dock.root >= 0 && !visit(dock, dock.root, -1, &reached, &seen) { return false }
    for node, i in dock.nodes {
        if node.used != reached[i] { return false }
    }
    for panel, i in dock.panels {
        if panel.used && (seen[i] > 1 || (seen[i] == 0 && panel.node >= 0) || (panel.floating && panel.node >= 0)) { return false }
    }
    return true
}

// Where in `rect` a dragged panel would go when dropped at `point`: the middle makes a tab, the nearest edge a split on that side
DockDropZone :: proc(rect: ui.Rect, point: ui.Vec2) -> DockZone {
    if rect.z <= 0 || rect.w <= 0 { return .CENTER }
    fx: f32 = (point.x - rect.x) / rect.z
    fy: f32 = (point.y - rect.y) / rect.w
    if fx > 0.3 && fx < 0.7 && fy > 0.3 && fy < 0.7 { return .CENTER }
    distances: [4]f32 = {fx, 1 - fx, fy, 1 - fy}
    nearest: int
    for i in 1 ..< 4 { if distances[i] < distances[nearest] { nearest = i } }
    zones: [4]DockZone = {.LEFT, .RIGHT, .TOP, .BOTTOM}
    return zones[nearest]
}

// The part of `rect` that a drop in `zone` takes: half of it on the side, all of it for a tab
DockZoneRect :: proc(rect: ui.Rect, zone: DockZone) -> ui.Rect {
    switch zone {
    case .LEFT: return {rect.x, rect.y, rect.z * 0.5, rect.w}
    case .RIGHT: return {rect.x + rect.z * 0.5, rect.y, rect.z * 0.5, rect.w}
    case .TOP: return {rect.x, rect.y, rect.z, rect.w * 0.5}
    case .BOTTOM: return {rect.x, rect.y + rect.w * 0.5, rect.z, rect.w * 0.5}
    case .CENTER: return rect
    }
    return rect
}

// ------------------------------------------------------------------------------------------------------------------------
// The widget

DOCK_DRAG_KIND :: "dock_panel"

// The dock fills the room it is given (`size` says otherwise). Every shown panel's `content` is called inside of its place (a column that cuts what does not fit); without one the
// panels are empty.
UiDock :: proc(ctx: ^ui.Context, name: string, dock: ^Dock, content: DockContentProc, user: rawptr = nil, size: ui.Size = {}) {
    id: ui.Id = ui.UiId(ctx, name)
    dock.pending = {panel = -1, index = -1}
    // the window that is dragged does not count: it follows the pointer
    dragged: int = -1
    if _, dragging := ui.UiDragging(ctx); dragging && ctx.drag.kind == ui.IdFromString(DOCK_DRAG_KIND) { dragged = (^int)(raw_data(ui.UiDragPayload(ctx)))^ }
    dock.over_floating = dockFloatingAt(ctx, dock, id, ctx.input.mouse_position, dragged) >= 0
    ui.ElementOpen(ctx, {
        id = id,
        layout = {size = {ui.growWhenUnset(size.width), ui.growWhenUnset(size.height)}},
        clip = {horizontal = true, vertical = true, cut = true},
    })
    if dock.root >= 0 { dockBuild(ctx, dock, dock.root, id, {ui.Grow(), ui.Grow()}, content, user) }
    dockRaiseFloating(ctx, dock, id)
    for panel in 0 ..< DOCK_PANELS {
        if dock.panels[panel].used && dock.panels[panel].floating { dockFloating(ctx, dock, panel, id, content, user) }
    }
    if source, active := ui.UiDragging(ctx); active && ctx.drag.kind == ui.IdFromString(DOCK_DRAG_KIND) && source != 0 {
        ui.UiDragPreview(ctx, DockPanelName(dock, (^int)(raw_data(ui.UiDragPayload(ctx)))^))
    }
    ui.ElementClose(ctx)
    // a tab or a title that is let go where no panel takes it becomes a window of its own there
    if _, dragging := ui.UiDragging(ctx); dragging && ctx.drag.kind == ui.IdFromString(DOCK_DRAG_KIND) && ctx.input.mouse_released && dock.pending.panel < 0 && !dock.over_floating {
        panel: int = (^int)(raw_data(ui.UiDragPayload(ctx)))^
        grab: ui.Vec2 = {24, 12}
        if DockPanelIsFloating(dock, panel) { grab = ctx.press_position - dock.panels[panel].float_position }
        position: ui.Vec2 = ctx.input.mouse_position - grab
        position.x = clamp(position.x, 0, max(ctx.screen.x - 60, 0))
        position.y = clamp(position.y, 0, max(ctx.screen.y - 30, 0))
        dock.pending = {panel = panel, index = -1, float = true, position = position}
    }
    if dock.pending.panel >= 0 {
        move: DockMove = dock.pending
        switch {
        case move.float: DockPanelFloat(dock, move.panel, move.position, dock.panels[move.panel].float_size if dock.panels[move.panel].float_size.x > 0 else {320, 240})
        case move.close: DockPanelClose(dock, move.panel)
        case move.index >= 0: DockPanelInsert(dock, move.panel, move.target, move.index)
        case: DockPanelDock(dock, move.panel, move.target, move.zone)
        }
        dock.pending = {panel = -1, index = -1}
    }
}

@(private)
dockBuild :: proc(ctx: ^ui.Context, dock: ^Dock, node_index: int, dock_id: ui.Id, size: ui.Size, content: DockContentProc, user: rawptr) {
    node: ^DockNode = &dock.nodes[node_index]
    node_id: ui.Id = ui.IdFromIndex(u32(node_index), dock_id)
    state: ^ui.WidgetState = ui.stateGet(ctx, node_id)
    if node.kind == .SPLIT {
        horizontal: bool = node.direction == .HORIZONTAL
        extent: f32 = state.rect.z if horizontal else state.rect.w
        ui.ElementOpen(ctx, {
            id = node_id,
            layout = {size = size, direction = .LEFT_TO_RIGHT if horizontal else .TOP_TO_BOTTOM},
            clip = {horizontal = true, vertical = true, cut = true},
        })
        if extent > 0 { node.ratio = clamp(node.ratio, DOCK_MIN_SIZE / extent, max((extent - ui.UiSplitterThickness(ctx) - DOCK_MIN_SIZE) / extent, DOCK_MIN_SIZE / extent)) }
        first: ui.SizingAxis = ui.Percent(node.ratio)
        first.min = DOCK_MIN_SIZE
        second: ui.SizingAxis = ui.Percent(max(1 - node.ratio - ui.UiSplitterThickness(ctx) / extent, 0)) if extent > 0 else ui.Grow(DOCK_MIN_SIZE)
        dockBuild(ctx, dock, node.first, dock_id, {first, ui.Grow()} if horizontal else {ui.Grow(), first}, content, user)
        dockHandle(ctx, dock, node, node_id, extent)
        dockBuild(ctx, dock, node.second, dock_id, {second, ui.Grow()} if horizontal else {ui.Grow(), second}, content, user)
        ui.ElementClose(ctx)
        return
    }
    metrics: ^ui.Metrics = &ctx.style.metrics
    ui.ElementOpen(ctx, {
        id = node_id,
        layout = {size = size, direction = .TOP_TO_BOTTOM},
        clip = {horizontal = true, vertical = true, cut = true},
        draw = {kind = .PANEL, font_size = metrics.font_size},
    })
    bar_id: ui.Id = ui.IdFromString("bar", node_id)
    bar: ^ui.WidgetState = ui.stateGet(ctx, bar_id)
    ui.ElementOpen(ctx, {id = bar_id, layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 2}})
    for i in 0 ..< node.panel_count {
        panel: int = int(node.panels[i])
        tab: ui.Id = ui.IdFromIndex(u32(panel), ui.IdFromString("tab", dock_id))
        _ = ui.stateGet(ctx, tab)
        interaction: ui.Interaction = ui.widgetBehavior(ctx, tab)
        if interaction.clicked { node.active = i }
        shown: string = DockPanelName(dock, panel)
        ui.ElementOpen(ctx, {
            id = tab,
            layout = {size = {ui.Fit(ui.textWidth(ctx, shown) + metrics.padding.x * 2), ui.Fixed(ui.UiControlHeight(ctx))}},
            hit = {.INTERACTIVE},
            draw = {kind = .TAB, name = shown, font_size = metrics.font_size, flags = {.SELECTED} if node.active == i else {}},
        })
        ui.ElementClose(ctx)
        ctx.last_id = tab
        moved: int = panel
        ui.UiDragSourceValue(ctx, DOCK_DRAG_KIND, &moved)
        if dock.panels[panel].closable {
            close_id: ui.Id = ui.IdFromIndex(u32(panel), ui.IdFromString("close", dock_id))
            _ = ui.stateGet(ctx, close_id)
            close: ui.Interaction = ui.widgetBehavior(ctx, close_id)
            if close.clicked { dock.pending = {panel = panel, index = -1, close = true} }
            ui.ElementOpen(ctx, {
                id = close_id,
                layout = {size = {ui.Fixed(ui.UiControlHeight(ctx, 0.7)), ui.Fixed(ui.UiControlHeight(ctx))}},
                hit = {.INTERACTIVE},
                draw = {kind = .BUTTON, name = "x", font_size = metrics.font_size},
            })
            ui.ElementClose(ctx)
        }
    }
    ui.ElementClose(ctx)
    // a tab dragged over the bar: where among the tabs it would go (a line shows it)
    over_bar: bool
    if _, dragging := ui.UiDragging(ctx); dragging && ctx.drag.kind == ui.IdFromString(DOCK_DRAG_KIND) && !dock.over_floating && ui.RectContains(bar.rect, ctx.input.mouse_position) && node.panel_count > 0 {
        over_bar = true
        place: int = node.panel_count
        line: f32
        for i in 0 ..< node.panel_count {
            tab: ui.Rect = ui.stateGet(ctx, ui.IdFromIndex(u32(node.panels[i]), ui.IdFromString("tab", dock_id))).rect
            if ctx.input.mouse_position.x < tab.x + tab.z * 0.5 {
                place, line = i, tab.x - 2
                break
            }
            line = tab.x + tab.z + 1
        }
        ui.ElementOpen(ctx, {
            layout = {size = {ui.Fixed(3), ui.Fixed(bar.rect.w)}},
            floating = {attach_to = .ROOT, offset = {line, bar.rect.y}, z_index = 440},
            draw = {kind = .HIGHLIGHT, color = {90, 150, 255, 255}},
        })
        ui.ElementClose(ctx)
        if ctx.input.mouse_released { dock.pending = {panel = (^int)(raw_data(ui.UiDragPayload(ctx)))^, target = node_index, index = place} }
    }
    ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingXY(metrics.padding.x, metrics.padding.y)}, clip = {horizontal = true, vertical = true, cut = true}})
    if node.panel_count > 0 && content != nil { content(ctx, dock, int(node.panels[node.active]), user) }
    ui.ElementClose(ctx)
    // a tab is over this place: show where it would go, and take the drop
    if _, dragging := ui.UiDragging(ctx); dragging && !over_bar && !dock.over_floating && ctx.drag.kind == ui.IdFromString(DOCK_DRAG_KIND) && ui.RectContains(state.rect, ctx.input.mouse_position) {
        zone: DockZone = DockDropZone(state.rect, ctx.input.mouse_position)
        area: ui.Rect = DockZoneRect(state.rect, zone)
        ui.ElementOpen(ctx, {
            layout = {size = {ui.Fixed(area.z), ui.Fixed(area.w)}},
            floating = {attach_to = .ROOT, offset = {area.x, area.y}, z_index = 440},
            draw = {kind = .HIGHLIGHT, color = {90, 150, 255, 255}},
        })
        ui.ElementClose(ctx)
        if ctx.input.mouse_released { dock.pending = {panel = (^int)(raw_data(ui.UiDragPayload(ctx)))^, target = node_index, zone = zone, index = -1} }
    }
    ui.ElementClose(ctx)
}

// The handle between the two parts of a split: it moves the proportion that the split keeps (the same way as UiSplit's)
@(private)
dockHandle :: proc(ctx: ^ui.Context, dock: ^Dock, node: ^DockNode, node_id: ui.Id, extent: f32) {
    id: ui.Id = ui.IdFromString("handle", node_id)
    state: ^ui.WidgetState = ui.stateGet(ctx, id)
    interaction: ui.Interaction = ui.widgetBehavior(ctx, id)
    horizontal: bool = node.direction == .HORIZONTAL
    axis: int = 0 if horizontal else 1
    if extent > 0 && interaction.pressed && (ctx.input.mouse_down || ctx.input.mouse_released) {
        if ctx.input.mouse_pressed {
            state.drag = ctx.input.mouse_position
        } else {
            shown: f32 = node.ratio * extent
            wanted: f32 = shown + (ctx.input.mouse_position[axis] - state.drag[axis])
            applied: f32 = clamp(wanted, DOCK_MIN_SIZE, max(extent - ui.UiSplitterThickness(ctx) - DOCK_MIN_SIZE, DOCK_MIN_SIZE))
            state.drag[axis] += applied - shown
            node.ratio = clamp(applied / extent, ui.SPLIT_RATIO_MIN, 1 - ui.SPLIT_RATIO_MIN)
            dock.serial += 1
        }
    }
    flags: ui.Flags
    if interaction.hovered { flags += {.HOVERED} }
    if interaction.pressed { flags += {.PRESSED} }
    ui.ElementOpen(ctx, {
        id = id,
        layout = {size = {ui.Fixed(ui.UiSplitterThickness(ctx)), ui.Grow()} if horizontal else {ui.Grow(), ui.Fixed(ui.UiSplitterThickness(ctx))}},
        hit = {.INTERACTIVE},
        cursor = .RESIZE_HORIZONTAL if horizontal else .RESIZE_VERTICAL,
        draw = {kind = .SPLITTER, name = "dock", actual = f32(node.direction), flags = flags, font_size = ctx.style.metrics.font_size},
    })
    ui.ElementClose(ctx)
}

// A panel in a window of its own: the title is dragged like a tab (let go over a panel it docks there, let go anywhere else it moves the window), the body is the content of the panel.
@(private)
dockFloating :: proc(ctx: ^ui.Context, dock: ^Dock, panel: int, dock_id: ui.Id, content: DockContentProc, user: rawptr) {
    entry: ^DockPanel = &dock.panels[panel]
    metrics: ^ui.Metrics = &ctx.style.metrics
    if entry.float_size.x <= 0 || entry.float_size.y <= 0 { entry.float_size = {320, 240} }
    largest: ui.Vec2 = ui.windowLargest(ctx, {})
    entry.float_size.x = ui.windowAxis(entry.float_size.x, DOCK_FLOAT_MIN.x, largest.x)
    entry.float_size.y = ui.windowAxis(entry.float_size.y, DOCK_FLOAT_MIN.y, largest.y)
    ui.windowKeepOnScreen(ctx, &entry.float_position, entry.float_size)
    size: ui.Vec2 = entry.float_size
    old_size: ui.Vec2 = entry.float_size
    old_position: ui.Vec2 = entry.float_position
    rank: int
    for other in 0 ..< DOCK_PANELS {
        if dock.panels[other].used && dock.panels[other].floating && dock.panels[other].float_z < entry.float_z { rank += 1 }
    }
    window_id: ui.Id = ui.IdFromIndex(u32(panel), ui.IdFromString("float", dock_id))
    title_id: ui.Id = ui.IdFromString("title", window_id)
    _ = ui.stateGet(ctx, window_id)
    _ = ui.stateGet(ctx, title_id)
    ui.ElementOpen(ctx, {
        id = window_id,
        layout = {size = {ui.Fixed(size.x), ui.Fixed(size.y)}, direction = .TOP_TO_BOTTOM},
        floating = {attach_to = .ROOT, parent_point = .LEFT_TOP, element_point = .LEFT_TOP, offset = entry.float_position, z_index = 300 + i16(rank), capture = true},
        hit = {.BLOCKER},
        draw = {kind = .PANEL, font_size = metrics.font_size},
    })
    ui.windowGrips(ctx, window_id, &entry.float_position, &entry.float_size, DOCK_FLOAT_MIN, largest)
    _ = ui.widgetBehavior(ctx, title_id)                           // the title takes the press: it is the handle of the drag
    if old_size != entry.float_size || old_position != entry.float_position { dock.serial += 1 }
    ui.ElementOpen(ctx, {
        id = title_id,
        layout = {size = {ui.Grow(), ui.Fixed(ui.UiControlHeight(ctx))}, direction = .LEFT_TO_RIGHT, align = {y = .CENTER}},
        hit = {.INTERACTIVE, .NO_FOCUS},
        draw = {kind = .WINDOW_TITLE, name = DockPanelName(dock, panel), font_size = metrics.font_size},
    })
    if entry.closable {
        ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), ui.Fixed(1)}}})
        ui.ElementClose(ctx)
        close_id: ui.Id = ui.IdFromIndex(u32(panel), ui.IdFromString("close", dock_id))
        _ = ui.stateGet(ctx, close_id)
        close: ui.Interaction = ui.widgetBehavior(ctx, close_id)
        if close.clicked { dock.pending = {panel = panel, index = -1, close = true} }
        ui.ElementOpen(ctx, {
            id = close_id,
            layout = {size = {ui.Fixed(ui.UiControlHeight(ctx, 0.7)), ui.Fixed(ui.UiControlHeight(ctx))}},
            hit = {.INTERACTIVE},
            draw = {kind = .BUTTON, name = "x", font_size = metrics.font_size},
        })
        ui.ElementClose(ctx)
    }
    ui.ElementClose(ctx)
    moved: int = panel
    ctx.last_id = title_id
    ui.UiDragSourceValue(ctx, DOCK_DRAG_KIND, &moved)
    ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingXY(metrics.padding.x, metrics.padding.y)}, clip = {horizontal = true, vertical = true, cut = true}})
    if content != nil { content(ctx, dock, panel, user) }
    ui.ElementClose(ctx)
    ui.ElementClose(ctx)
}

// The floating window under a point (the one on top), -1 when there is none. Uses the places of the last frame.
@(private)
dockFloatingAt :: proc(ctx: ^ui.Context, dock: ^Dock, dock_id: ui.Id, point: ui.Vec2, except: int = -1) -> int {
    best: int = -1
    for panel in 0 ..< DOCK_PANELS {
        entry: ^DockPanel = &dock.panels[panel]
        if !entry.used || !entry.floating || panel == except { continue }
        window: ^ui.WidgetState = ui.stateFind(ctx, ui.IdFromIndex(u32(panel), ui.IdFromString("float", dock_id)))
        if window == nil || !ui.RectContains(window.rect, point) { continue }
        if best < 0 || entry.float_z > dock.panels[best].float_z { best = panel }
    }
    return best
}

// A press on a floating window brings it to the front: the order of float_z is the order they are drawn in
@(private)
dockRaiseFloating :: proc(ctx: ^ui.Context, dock: ^Dock, dock_id: ui.Id) {
    if ctx.input.mouse_pressed {
        if hit: int = dockFloatingAt(ctx, dock, dock_id, ctx.input.mouse_position); hit >= 0 && dock.panels[hit].float_z != dock.float_counter {
            dock.float_counter += 1
            dock.panels[hit].float_z = dock.float_counter
        }
    }
}
