package ui

// A history view: the steps of an undo history as a list, the oldest at the top, the current one marked, the steps a redo would bring back dimmed. A click on a step goes there (undo or redo
// as many steps as that takes).
//
//     ui.UiTimelineHistory(&ctx, "History", &history, &timeline)         // or UiGraphHistory(&ctx, "History", &history, &graph)
//
// The steps of the timeline and graph histories have names: what the last event was ("Move clip", "Connect"), or the label a program gives to TimelineHistoryCommit(history, timeline, "Slice").
// A program with a history of its own uses `UiHistoryList` and tells the count, the current step and the name of each.
//
// Limits: a name is at most HISTORY_LABEL_MAX (32) bytes; the names come from the kind of the last event of a step (a step with several events is named by the last); no thumbnails, no branches
//     (a new edit after an undo drops the steps that a redo would bring, as the histories do), no grouping of similar steps.

HISTORY_LABEL_MAX :: 32

@(private)
historyLabelSet :: proc(label: ^[HISTORY_LABEL_MAX]u8, length: ^int, text: string) {
    length^ = min(len(text), HISTORY_LABEL_MAX)
    copy(label[:length^], text)
}

HistoryLabelProc :: proc(user: rawptr, index: int) -> string

// The list. `current` is the step now (0 is the oldest of `count`). Returns the step that was clicked, -1 for none. Ids of the rows are their index under the list's own.
UiHistoryList :: proc(ctx: ^Context, name: string, count: int, current: int, label_of: HistoryLabelProc, user: rawptr, visible_rows: int = 8, size: Size = {}) -> (clicked: int) {
    clicked = -1
    metrics: ^Metrics = &ctx.style.metrics
    row_height: f32 = metrics.control_height * 0.85
    height: f32 = (row_height + 2) * f32(visible_rows) + 8
    id: Id = UiId(ctx, name)
    state: ^WidgetState = stateGet(ctx, id)
    // the current step stays in view when it changes (an undo by the keys, a new step)
    mark: f32 = f32(current) * 4096 + f32(count)
    if mark != state.anim {
        state.anim = mark
        UiScrollSet(ctx, id, max((f32(current) + 1) * (row_height + 2) + 4 - height, 0))
    }
    if UiScroll(ctx, name, widgetSizeOr(size, Fixed(metrics.control_width * 1.4), Fixed(height)), {padding = PaddingAll(4), gap = 2}) {
        for index in 0 ..< count {
            row: Id = IdFromIndex(u32(index), id)
            _ = stateGet(ctx, row)
            interaction: Interaction = widgetBehavior(ctx, row)
            if interaction.clicked { clicked = index }
            flags: Flags = {}
            if index == current { flags += {.SELECTED} }
            if index > current { flags += {.DISABLED} }          // what a redo would bring: dim, still clickable
            ElementOpen(ctx, {
                id = row,
                layout = {size = {Grow(), Fixed(row_height)}},
                hit = {.INTERACTIVE},
                draw = {kind = .SELECTABLE, name = label_of(user, index), font_size = metrics.font_size, flags = flags, value = f32(index)},
            })
            ElementClose(ctx)
        }
    }
    return
}
