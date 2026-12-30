package ui_timeline

import ui "../.."
// The history view of a timeline history (the list itself is `UiHistoryList` of history_view.odin)

TimelineEventLabel :: proc(kind: TimelineEventKind) -> string {
    switch kind {
    case .NONE: return "Edit"
    case .TRACK_ADDED: return "Add track"
    case .TRACK_REMOVED: return "Remove track"
    case .CLIP_ADDED: return "Add clip"
    case .CLIP_REMOVED: return "Remove clip"
    case .CLIP_MOVED: return "Move clip"
    case .CLIP_RESIZED: return "Resize clip"
    case .CLIP_MUTED: return "Mute clip"
    case .CLIP_FADE_IN: return "Fade in"
    case .CLIP_FADE_OUT: return "Fade out"
    case .CLIP_FADE_IN_SHAPE, .CLIP_FADE_OUT_SHAPE: return "Fade shape"
    case .CLIP_GAIN: return "Clip volume"
    case .PLAYHEAD: return "Move playhead"
    case .LOOP_CHANGED: return "Change loop"
    case .EMPTY_DOUBLE_CLICK, .RULER_DOUBLE_CLICK: return "Edit"
    case .MARKER_ADDED: return "Add marker"
    case .MARKER_REMOVED: return "Remove marker"
    case .MARKER_MOVED: return "Move marker"
    case .MARKER_DOUBLE_CLICK: return "Edit"
    case .POINT_ADDED: return "Add point"
    case .POINT_MOVED: return "Move point"
    case .POINT_REMOVED: return "Remove point"
    case .POINT_SHAPED: return "Shape curve"
    case .TRACK_BENT: return "Bend lane"
    case .RESTORED: return "Restore"
    }
    return "Edit"
}

// The name of a step (0 is the oldest)
TimelineHistoryLabel :: proc(history: ^TimelineHistory, index: int) -> string {
    if index < 0 || index >= history.count { return "" }
    state: ^TimelineState = &history.states[(history.first + index) % len(history.states)]
    return string(state.label[:state.label_length])
}

// Goes to a step (0 is the oldest): undo or redo as many times as it takes. What was changed since the last step and not committed becomes a step first, at the end (a ring that was full
// loses its oldest then, so the indexes shift by one: read them again). False when there is no such step.
TimelineHistoryJump :: proc(history: ^TimelineHistory, timeline: ^Timeline, index: int) -> bool {
    TimelineHistoryCommit(history, timeline)
    if index < 0 || index >= history.count { return false }
    if index != history.current { timelineHistoryGo(history, timeline, index) }
    return true
}

@(private)
timelineHistoryLabelOf :: proc(user: rawptr, index: int) -> string {
    return TimelineHistoryLabel(cast(^TimelineHistory)user, index)
}

// The list of a timeline history, and the jump when a step is clicked: true in the frame it jumped
UiTimelineHistory :: proc(ctx: ^ui.Context, name: string, history: ^TimelineHistory, timeline: ^Timeline, visible_rows: int = 8, size: ui.Size = {}) -> (jumped: bool) {
    clicked: int = ui.UiHistoryList(ctx, name, history.count, history.current, timelineHistoryLabelOf, history, visible_rows, size)
    if clicked >= 0 { jumped = TimelineHistoryJump(history, timeline, clicked) }
    return
}
