#+build js
package render_raylib

// The web has no float targets to draw into (see ambient_occlusion_web.odin): a hook finds `SceneHookView.depth` zero there and skips its extra passes.

import rl "vendor:raylib"

HookSurfaceKind :: enum {
    COLOUR,
    DEPTH,
}

HOOK_PASS_VERTEX :: ""

HookSurfaceMake :: proc(s: ^Surface, width, height: int, kind: HookSurfaceKind) -> bool { return false }
HookSurfaceFree :: proc(s: ^Surface) { s^ = {} }
HookSurfaceBegin :: proc(s: Surface, width, height: int) {}
HookSurfaceEnd :: proc(view: SceneHookView) {}
HookTriangleDraw :: proc() {}
HookPassLoad :: proc(fragment: cstring) -> (shader: rl.Shader, ok: bool) { return {}, false }
