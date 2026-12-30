package ui_timeline

// The state the timeline widgets keep in a context and its hook: an extension slot of the core (extension.odin), so the core has no timeline fields.

import ui "../.."

// What the timeline widgets keep in a context (an extension, see extension.odin): the timelines declared in this frame.
TimelineCanvases :: struct {
    frames: [UI_MAX_TIMELINES]TimelineFrame,
    frame_count: int,
}

@(private)
timelineState :: proc(ctx: ^ui.Context) -> ^TimelineCanvases {
    return ui.UiExtension(ctx, TimelineCanvases, {begin = timelineBegin})
}

@(private)
timelineBegin :: proc(ctx: ^ui.Context, state: rawptr) {
    (cast(^TimelineCanvases)state).frame_count = 0
}
