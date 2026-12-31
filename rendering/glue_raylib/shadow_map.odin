package render_raylib

// A sun shadow map for any raylib drawer: a depth texture read with a hardware compare (`sampler2DShadow`, less or equal, linear: one tap is a 2x2
// percentage closer filter) and a depth only framebuffer. Cascades share the one texture in its quadrants (cascade c at ((c % 2), (c / 2)) * size / 2,
// left to right, bottom to top as GL's viewports and texture rows), each drawn with a viewport of its own so a shape larger than its cascade cannot reach
// into the next. `ModelDraw` uses it with one cascade; box3d_physics draws its four with its own casters.
//
//     ShadowMapResize(&map, 4096)                  once, and when the size changes (1: a valid sampler while shadows are off)
//     if ShadowMapBegin(&map) {
//         for c in 0 ..< count { ShadowMapCascade(&map, c, count); draw the casters with the light matrix of c }
//         ShadowMapEnd(&map)
//     }
//     bind map.texture to the unit of the `sampler2DShadow`
//
// Desktop GL only: raylib draws the web with WebGL 1, which has no depth compare (SHADOWS_AVAILABLE is false there, Begin answers false).

import "vendor:raylib/rlgl"

ShadowMap :: struct {
    texture:     u32,       // the depth texture, `size` texels a side
    framebuffer: u32,
    size:        int,
    height:      int,       // `size` for a square map
    // the framebuffer and viewport that were current at Begin, put back by End (a drawer may be called inside of BeginTextureMode)
    saved_framebuffer: u32,
    saved_viewport:    [4]i32,
}

// Makes the texture at `size` (nothing when it has that size); the framebuffer that was bound stays bound (a drawer may be inside of BeginTextureMode). False when the
// framebuffer is not complete or shadows are not available.
ShadowMapResize :: proc(m: ^ShadowMap, size: int) -> bool {
    return ShadowMapResizeRect(m, size, size)
}

// The same for a map `width` x `height` texels (the light shadows' views side by side)
ShadowMapResizeRect :: proc(m: ^ShadowMap, width, height: int) -> bool {
    assert(width > 0 && height > 0)
    when !SHADOWS_AVAILABLE {
        return false
    } else {
        return shadowMapMake(m, width, height)
    }
}

@(private)
shadowMapMake :: proc(m: ^ShadowMap, size, height: int) -> bool {
    if m.size == size && m.height == height && m.framebuffer != 0 { return true }
    rlgl.DrawRenderBatchActive()
    bound, _ := currentTarget()
    shadowTextureFree(m.texture)
    m.texture = shadowTextureMake(size, height)
    m.size = size
    m.height = height
    if m.framebuffer == 0 { m.framebuffer = rlgl.LoadFramebuffer() }
    rlgl.FramebufferAttach(m.framebuffer, m.texture, i32(rlgl.FramebufferAttachType.DEPTH), i32(rlgl.FramebufferAttachTextureType.TEXTURE2D), 0)
    rlgl.EnableFramebuffer(m.framebuffer)
    shadowNoColor()
    complete: bool = rlgl.FramebufferComplete(m.framebuffer)
    if bound == 0 { rlgl.DisableFramebuffer() } else { rlgl.EnableFramebuffer(bound) }
    if !complete {
        rlgl.UnloadFramebuffer(m.framebuffer)
        m.framebuffer = 0
    }
    return complete
}

ShadowMapUnload :: proc(m: ^ShadowMap) {
    if m.framebuffer != 0 { rlgl.UnloadFramebuffer(m.framebuffer) }
    shadowTextureFree(m.texture)
    m^ = {}
}

// Draws what is batched, keeps the current framebuffer and viewport, binds the map with its whole viewport, clears it to the far depth and turns on the
// depth test and depth writes (left on by End: the caller turns them off when it wants). False (and nothing changed) when the map has no framebuffer.
ShadowMapBegin :: proc(m: ^ShadowMap, clear: bool = true) -> bool {
    if m.framebuffer == 0 { return false }
    rlgl.DrawRenderBatchActive()
    m.saved_framebuffer, m.saved_viewport = currentTarget()
    rlgl.EnableFramebuffer(m.framebuffer)
    rlgl.Viewport(0, 0, i32(m.size), i32(m.height))
    rlgl.EnableDepthMask()
    if clear { rlgl.ClearScreenBuffers() }
    rlgl.EnableDepthTest()
    return true
}

// Clears a rectangle of the map (colour and depth) and nothing else: a view of a map that holds several is made again while the others stay
ShadowMapClearRect :: proc(m: ^ShadowMap, x, y, width, height: int) {
    rlgl.EnableScissorTest()
    rlgl.Scissor(i32(x), i32(y), i32(width), i32(height))
    rlgl.ClearScreenBuffers()
    rlgl.DisableScissorTest()
}

// The viewport of cascade `c` of `count`: the whole map for one, else its quadrant
ShadowMapCascade :: proc(m: ^ShadowMap, c, count: int) {
    assert(c >= 0 && c < max(count, 1) && count <= 4)
    if count <= 1 {
        rlgl.Viewport(0, 0, i32(m.size), i32(m.size))
        return
    }
    half: int = m.size / 2
    rlgl.Viewport(i32((c % 2) * half), i32((c / 2) * half), i32(half), i32(half))
}

// The viewport of a rectangle of the map (the light shadows' views), from the bottom left
ShadowMapRect :: proc(m: ^ShadowMap, x, y, width, height: int) {
    rlgl.Viewport(i32(x), i32(y), i32(width), i32(height))
}

// Draws what is batched and puts back the framebuffer and viewport of Begin
ShadowMapEnd :: proc(m: ^ShadowMap) {
    rlgl.DrawRenderBatchActive()
    if m.saved_framebuffer == 0 { rlgl.DisableFramebuffer() } else { rlgl.EnableFramebuffer(m.saved_framebuffer) }
    rlgl.Viewport(m.saved_viewport[0], m.saved_viewport[1], m.saved_viewport[2], m.saved_viewport[3])
}
