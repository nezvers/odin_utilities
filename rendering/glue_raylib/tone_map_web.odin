#+build js
package render_raylib

// No float scene target on the web (WebGL 1 has no float colour buffers): the load fails and the caller tone maps per fragment.

ToneMap :: struct {
    samples: int,
}

ToneMapLoad :: proc(t: ^ToneMap) -> bool { return false }
ToneMapUnload :: proc(t: ^ToneMap) {}
ToneMapFit :: proc(t: ^ToneMap, width, height: int, samples: int = 1) -> bool { return false }
AlphaToCoverage :: proc(on: bool) {}
ToneMapBegin :: proc(t: ^ToneMap) {}
ToneMapEnd :: proc(t: ^ToneMap) {}
ToneMapDraw :: proc(t: ^ToneMap, tone: [2]f32, dither: bool = true) {}
