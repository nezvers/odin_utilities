package box3d_raylib

// The GL calls the shadow map needs and rlgl does not offer: a depth texture with a compare mode (a `sampler2DShadow` reads it with one
// hardware compare per tap) and a framebuffer without a color buffer. All are OpenGL 1.1 entry points, exported by the system GL library
// itself, so no loader is needed.

when ODIN_OS == .Windows {
    foreign import gl "system:opengl32.lib"
} else when ODIN_OS == .Darwin {
    foreign import gl "system:OpenGL.framework"
} else {
    foreign import gl "system:GL"
}

@(private)
GL_TEXTURE_2D :: 0x0DE1
@(private)
GL_DEPTH_COMPONENT :: 0x1902
@(private)
GL_DEPTH_COMPONENT32F :: 0x8CAC
@(private)
GL_FLOAT :: 0x1406
@(private)
GL_TEXTURE_MIN_FILTER :: 0x2801
@(private)
GL_TEXTURE_MAG_FILTER :: 0x2800
@(private)
GL_TEXTURE_WRAP_S :: 0x2802
@(private)
GL_TEXTURE_WRAP_T :: 0x2803
@(private)
GL_LINEAR :: 0x2601
@(private)
GL_CLAMP_TO_EDGE :: 0x812F
@(private)
GL_TEXTURE_COMPARE_MODE :: 0x884C
@(private)
GL_TEXTURE_COMPARE_FUNC :: 0x884D
@(private)
GL_COMPARE_REF_TO_TEXTURE :: 0x884E
@(private)
GL_LEQUAL :: 0x0203
@(private)
GL_NONE :: 0

@(private, default_calling_convention = "system")
foreign gl {
    glGenTextures :: proc(n: i32, textures: [^]u32) ---
    glDeleteTextures :: proc(n: i32, textures: [^]u32) ---
    glBindTexture :: proc(target: u32, texture: u32) ---
    glTexImage2D :: proc(target: u32, level: i32, internal_format: i32, width, height: i32, border: i32, format: u32, type: u32, pixels: rawptr) ---
    glTexParameteri :: proc(target: u32, name: u32, value: i32) ---
    glDrawBuffer :: proc(mode: u32) ---
    glReadBuffer :: proc(mode: u32) ---
}

// A depth texture of `size` x `size` compared less or equal (1 where the surface is not behind what the light saw, as the casters' depth
// test keeps the nearest) and filtered linearly, so one tap is a 2x2 percentage closer filter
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

// The bound framebuffer has no color buffer: GL 3.3 calls it incomplete unless it draws and reads none
@(private)
shadowNoColor :: proc() {
    glDrawBuffer(GL_NONE)
    glReadBuffer(GL_NONE)
}
