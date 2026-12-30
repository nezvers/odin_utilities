#+build js
package render_raylib

// raylib draws the web with GLSL 100 and WebGL 1, which has no depth compare: no shadows there, `ModelDraw` ignores the switch.

SHADOWS_AVAILABLE :: false

ColorWrites :: proc(on: bool) {}

// no glFinish through raylib on the web: returns at once
GpuWait :: proc() {}

@(private)
shadowTextureMake :: proc(size: int) -> u32 { return 0 }

@(private)
shadowTextureFree :: proc(id: u32) {}

@(private)
shadowNoColor :: proc() {}

@(private)
currentTarget :: proc() -> (framebuffer: u32, viewport: [4]i32) { return }

// no GL entry points of our own on the web: `TargetRead` takes raylib's read, which allocates
@(private)
framebufferRead :: proc(framebuffer: u32, x, y, width, height: int, pixels: []u8) -> bool { return false }

@(private)
shadowArrayMake :: proc(size, layers: int) -> u32 { return 0 }

@(private)
shadowAttachLayer :: proc(texture: u32, layer: int) {}

@(private)
shadowArrayBind :: proc(texture: u32) {}
