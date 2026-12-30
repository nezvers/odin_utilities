package ui_graph

// The state the graph widgets keep in a context and its hooks: an extension slot of the core (extension.odin), so the core has no graph fields.

import ui "../.."

// What the graph widgets keep in a context (an extension, see extension.odin): the canvases and minimaps declared in this frame.
GraphCanvases :: struct {
    frames: [UI_MAX_GRAPHS]GraphFrame,          // the canvases of this frame
    frame_count: int,
    stack: [UI_MAX_GRAPHS]int,                  // the canvases that are open
    stack_count: int,
    minimaps: [UI_MAX_GRAPHS]GraphMinimapData,
    minimap_count: int,
}

@(private)
graphState :: proc(ctx: ^ui.Context) -> ^GraphCanvases {
    return ui.UiExtension(ctx, GraphCanvases, {begin = graphBegin, after_layout = graphAfterLayoutHook})
}

@(private)
graphBegin :: proc(ctx: ^ui.Context, state: rawptr) {
    graph: ^GraphCanvases = cast(^GraphCanvases)state
    graph.frame_count, graph.stack_count, graph.minimap_count = 0, 0, 0
}

@(private)
graphAfterLayoutHook :: proc(ctx: ^ui.Context, state: rawptr) {
    graphAfterLayout(ctx)
}
