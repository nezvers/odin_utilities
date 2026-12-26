#+build js
package render_raylib

// raylib draws the web with GLSL 100 and WebGL 1, which has no depth compare: no shadows there, `ModelDraw` ignores the switch.

SHADOWS_AVAILABLE :: false

@(private)
shadowTextureMake :: proc(size: int) -> u32 { return 0 }

@(private)
shadowTextureFree :: proc(id: u32) {}

@(private)
shadowNoColor :: proc() {}

@(private)
currentTarget :: proc() -> (framebuffer: u32, viewport: [4]i32) { return }
