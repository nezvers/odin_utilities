#+build js
package render_raylib

// No highlight outline on the web (no depth targets there, as no ambient occlusion): the load fails and the caller keeps its own marking.

HIGHLIGHT_SELECT_COLOR :: [4]f32{1.0, 0.78, 0.20, 1.0}
HIGHLIGHT_SELECT_THICKNESS :: 2

Highlight :: struct {}

HighlightLoad :: proc(h: ^Highlight) -> bool { return false }
HighlightUnload :: proc(h: ^Highlight) {}
HighlightFit :: proc(h: ^Highlight, width, height: int) -> bool { return false }
HighlightDepthBegin :: proc(h: ^Highlight) {}
HighlightDepthEnd :: proc(h: ^Highlight) {}
HighlightDraw :: proc(h: ^Highlight, color: [4]f32, thickness_px: f32) {}
