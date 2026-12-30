package ui_graph

import ui "../.."
// The history view of a graph history (the list itself is `UiHistoryList` of history_view.odin)

GraphEventLabel :: proc(kind: GraphEventKind) -> string {
    switch kind {
    case .NONE: return "Edit"
    case .CONNECTED: return "Connect"
    case .DISCONNECTED: return "Disconnect"
    case .NODE_ADDED: return "Add node"
    case .NODE_REMOVED: return "Remove node"
    case .NODE_MOVED: return "Move node"
    case .TIE_ADDED: return "Add tie"
    case .TIE_REMOVED: return "Remove tie"
    case .TIE_CHANGED: return "Change tie"
    case .NODE_COLLAPSED: return "Collapse node"
    case .LINK_LABELED: return "Label cable"
    case .RESTORED: return "Restore"
    case .DROPPED_ON_EMPTY: return "Edit"
    }
    return "Edit"
}

GraphHistoryLabel :: proc(history: ^GraphHistory, index: int) -> string {
    if index < 0 || index >= history.count { return "" }
    state: ^GraphState = &history.states[(history.first + index) % len(history.states)]
    return string(state.label[:state.label_length])
}

GraphHistoryJump :: proc(history: ^GraphHistory, graph: ^Graph, index: int) -> bool {
    GraphHistoryCommit(history, graph)
    if index < 0 || index >= history.count { return false }
    if index != history.current { graphHistoryGo(history, graph, index) }
    return true
}

@(private)
graphHistoryLabelOf :: proc(user: rawptr, index: int) -> string {
    return GraphHistoryLabel(cast(^GraphHistory)user, index)
}

UiGraphHistory :: proc(ctx: ^ui.Context, name: string, history: ^GraphHistory, graph: ^Graph, visible_rows: int = 8, size: ui.Size = {}) -> (jumped: bool) {
    clicked: int = ui.UiHistoryList(ctx, name, history.count, history.current, graphHistoryLabelOf, history, visible_rows, size)
    if clicked >= 0 { jumped = GraphHistoryJump(history, graph, clicked) }
    return
}
