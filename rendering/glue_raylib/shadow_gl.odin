#+build !js
package render_raylib

import "vendor:raylib/rlgl"

// The few GL calls the shadow map and the render target read need and rlgl does not offer: a depth texture of a chosen format with a compare mode, a framebuffer without a color buffer, and the
// framebuffer and viewport of the caller to put back. All are OpenGL 1.1 entry points, exported by the system GL library itself, so no loader is needed.

when ODIN_OS == .Windows {
    foreign import gl "system:opengl32.lib"
} else when ODIN_OS == .Darwin {
    foreign import gl "system:OpenGL.framework"
} else {
    foreign import gl "system:GL"
}

SHADOWS_AVAILABLE :: true

GL_TEXTURE_2D :: 0x0DE1
GL_DEPTH_COMPONENT :: 0x1902
GL_DEPTH_COMPONENT32F :: 0x8CAC
GL_FLOAT :: 0x1406
GL_TEXTURE_MIN_FILTER :: 0x2801
GL_TEXTURE_MAG_FILTER :: 0x2800
GL_TEXTURE_WRAP_S :: 0x2802
GL_TEXTURE_WRAP_T :: 0x2803
GL_LINEAR :: 0x2601
GL_CLAMP_TO_EDGE :: 0x812F
GL_TEXTURE_COMPARE_MODE :: 0x884C
GL_TEXTURE_COMPARE_FUNC :: 0x884D
GL_COMPARE_REF_TO_TEXTURE :: 0x884E
GL_LEQUAL :: 0x0203
GL_NONE :: 0
GL_FRAMEBUFFER_BINDING :: 0x8CA6
GL_VIEWPORT :: 0x0BA2
GL_TEXTURE_2D_ARRAY :: 0x8C1A
GL_FRAMEBUFFER :: 0x8D40
GL_DEPTH_ATTACHMENT :: 0x8D00
GL_RGBA :: 0x1908
GL_UNSIGNED_BYTE :: 0x1401

// Reads the RGBA8 pixels of a rectangle of `framebuffer` (x, y from the bottom; bottom row first, as GL hands them) into `pixels`
@(private)
framebufferRead :: proc(framebuffer: u32, x, y, width, height: int, pixels: []u8) -> bool {
    rlgl.EnableFramebuffer(framebuffer)
    glReadPixels(i32(x), i32(y), i32(width), i32(height), GL_RGBA, GL_UNSIGNED_BYTE, raw_data(pixels))
    rlgl.DisableFramebuffer()
    return true
}

// Waits until the GPU finished every command sent before (glFinish): for timing a draw, never in a frame that ships
GpuWait :: proc() {
    rlgl.DrawRenderBatchActive()
    glFinish()
}

// Colour writes on or off (a depth only pass into a target with colour); call after `rlgl.DrawRenderBatchActive`
ColorWrites :: proc(on: bool) {
    v: u8 = 1 if on else 0
    glColorMask(v, v, v, v)
}

@(default_calling_convention = "system")
foreign gl {
    glFinish :: proc() ---
    glColorMask :: proc(r, g, b, a: u8) ---
    glGenTextures :: proc(n: i32, textures: [^]u32) ---
    glDeleteTextures :: proc(n: i32, textures: [^]u32) ---
    glBindTexture :: proc(target: u32, texture: u32) ---
    glTexImage2D :: proc(target: u32, level: i32, internal_format: i32, width, height: i32, border: i32, format: u32, type: u32, pixels: rawptr) ---
    glTexParameteri :: proc(target: u32, name: u32, value: i32) ---
    glDrawBuffer :: proc(mode: u32) ---
    glReadBuffer :: proc(mode: u32) ---
    glGetIntegerv :: proc(name: u32, data: [^]i32) ---
    // for `TargetRead` (render_target.odin): the pixels of the bound framebuffer straight into the caller's buffer
    glReadPixels :: proc(x, y, width, height: i32, format: u32, type: u32, pixels: rawptr) ---
}

// A depth texture that a `sampler2DShadow` reads with a hardware compare (less or equal: 1 where the surface is not behind what the light saw), filtered, so one
// fetch is a 2x2 percentage closer filter
@(private)
shadowTextureMake :: proc(size: int) -> u32 {
    id: u32
    glGenTextures(1, &id)
    glBindTexture(GL_TEXTURE_2D, id)
    glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32F, i32(size), i32(size), 0, GL_DEPTH_COMPONENT, GL_FLOAT, nil)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_FUNC, GL_LEQUAL)
    glBindTexture(GL_TEXTURE_2D, 0)
    return id
}

@(private)
shadowTextureFree :: proc(id: u32) {
    id := id
    if id != 0 { glDeleteTextures(1, &id) }
}

// The framebuffer that is bound has no color buffer: GL 3.3 calls it incomplete unless it draws and reads none
@(private)
shadowNoColor :: proc() {
    glDrawBuffer(GL_NONE)
    glReadBuffer(GL_NONE)
}

// The framebuffer and the viewport that are current, to put back after the shadow pass (ModelDraw is called inside of BeginTextureMode too)
@(private)
currentTarget :: proc() -> (framebuffer: u32, viewport: [4]i32) {
    binding: i32
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &binding)
    glGetIntegerv(GL_VIEWPORT, &viewport[0])
    return u32(binding), viewport
}

// The GL 1.2 and 3.0 calls of a layered map (`ShadowMapResizeLayers`): not exported by every system GL library, so from raylib's loader
@(private = "file")
ShadowLayerGl :: struct {
    loaded:                 bool,
    TexImage3D:             proc "system" (target: u32, level: i32, internal_format: i32, width, height, depth: i32, border: i32, format: u32, type: u32, pixels: rawptr),
    FramebufferTextureLayer: proc "system" (target: u32, attachment: u32, texture: u32, level: i32, layer: i32),
}

@(private = "file")
layer_gl: ShadowLayerGl

@(private = "file")
shadowLayerGlLoad :: proc() -> bool {
    if layer_gl.loaded { return true }
    g: ShadowLayerGl
    g.TexImage3D = auto_cast rlgl.GetProcAddress("glTexImage3D")
    g.FramebufferTextureLayer = auto_cast rlgl.GetProcAddress("glFramebufferTextureLayer")
    if g.TexImage3D == nil || g.FramebufferTextureLayer == nil { return false }
    g.loaded = true
    layer_gl = g
    return true
}

// A depth texture array of `layers` layers of `size` texels a side, read with the same compare and filter as `shadowTextureMake` by a
// `sampler2DArrayShadow`; 0 when the calls are missing
@(private)
shadowArrayMake :: proc(size, layers: int) -> u32 {
    if !shadowLayerGlLoad() { return 0 }
    id: u32
    glGenTextures(1, &id)
    glBindTexture(GL_TEXTURE_2D_ARRAY, id)
    layer_gl.TexImage3D(GL_TEXTURE_2D_ARRAY, 0, GL_DEPTH_COMPONENT32F, i32(size), i32(size), i32(layers), 0, GL_DEPTH_COMPONENT, GL_FLOAT, nil)
    glTexParameteri(GL_TEXTURE_2D_ARRAY, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
    glTexParameteri(GL_TEXTURE_2D_ARRAY, GL_TEXTURE_MAG_FILTER, GL_LINEAR)
    glTexParameteri(GL_TEXTURE_2D_ARRAY, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
    glTexParameteri(GL_TEXTURE_2D_ARRAY, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
    glTexParameteri(GL_TEXTURE_2D_ARRAY, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE)
    glTexParameteri(GL_TEXTURE_2D_ARRAY, GL_TEXTURE_COMPARE_FUNC, GL_LEQUAL)
    glBindTexture(GL_TEXTURE_2D_ARRAY, 0)
    return id
}

// Makes layer `layer` of `texture` the depth attachment of the bound framebuffer
@(private)
shadowAttachLayer :: proc(texture: u32, layer: int) {
    layer_gl.FramebufferTextureLayer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, texture, 0, i32(layer))
}

// Binds a texture array to the active unit (rlgl binds TEXTURE_2D only)
@(private)
shadowArrayBind :: proc(texture: u32) {
    glBindTexture(GL_TEXTURE_2D_ARRAY, texture)
}
