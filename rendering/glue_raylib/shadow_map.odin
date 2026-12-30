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
//
// Layered (`ShadowMapResizeLayers`): a depth texture per cascade (cascade c in layer c, each a `sampler2DShadow` of its own, bound by
// `ShadowMapBindLayers`), and `ShadowMapBegin` clears only the layers it is given, so a cascade that is not drawn this frame keeps what it held.
// A layer is cleared whole: a driver whose depth compression leaves its fast path for a partial clear (a quadrant) or kept content made skipping
// cascades of the one map slower (rendering/TODO.md). Separate textures, not a texture array: an array sampled 2 ms slower on a Steam Deck.

import "vendor:raylib/rlgl"

MAX_SHADOW_LAYERS :: 4

ShadowMap :: struct {
    texture:     u32,       // the depth texture, `size` texels a side (layer 0's when layered)
    layer_textures: [MAX_SHADOW_LAYERS]u32,
    framebuffer: u32,
    size:        int,       // texels a side (of one layer when layered)
    layers:      int,       // 0: one texture, cascades in quadrants; else a texture array of that many layers
    // layered: a framebuffer per layer, so a cascade binds its own and no attachment changes between the passes (`framebuffer` is layer 0's)
    layer_framebuffers: [MAX_SHADOW_LAYERS]u32,
    // the framebuffer and viewport that were current at Begin, put back by End (a drawer may be called inside of BeginTextureMode)
    saved_framebuffer: u32,
    saved_viewport:    [4]i32,
}

// Makes the texture at `size` (nothing when it has that size); the framebuffer that was bound stays bound (a drawer may be inside of BeginTextureMode). False when the
// framebuffer is not complete or shadows are not available.
ShadowMapResize :: proc(m: ^ShadowMap, size: int) -> bool {
    assert(size > 0)
    when !SHADOWS_AVAILABLE {
        return false
    } else {
        return shadowMapMake(m, size, 0)
    }
}

// Makes a texture array of `layers` layers of `size` texels (nothing when it has them). False as `ShadowMapResize`, and when the GL calls of
// a texture array are missing.
ShadowMapResizeLayers :: proc(m: ^ShadowMap, size, layers: int) -> bool {
    assert(size > 0 && layers > 0 && layers <= MAX_SHADOW_LAYERS)
    when !SHADOWS_AVAILABLE {
        return false
    } else {
        return shadowMapMake(m, size, layers)
    }
}

// Binds the map (layer 0 when layered) to the active texture unit
ShadowMapBind :: proc(m: ^ShadowMap) {
    rlgl.EnableTexture(m.texture)
}

// Binds layer i to texture unit units[i] (a layer that is not there: layer 0, so every sampler stays on a depth texture); leaves the last unit active
ShadowMapBindLayers :: proc(m: ^ShadowMap, units: []i32) {
    for unit, i in units {
        rlgl.ActiveTextureSlot(unit)
        rlgl.EnableTexture(m.layer_textures[i] if i < m.layers else m.texture)
    }
}

@(private)
shadowMapMake :: proc(m: ^ShadowMap, size, layers: int) -> bool {
    if m.size == size && m.layers == layers && m.framebuffer != 0 { return true }
    rlgl.DrawRenderBatchActive()
    bound, _ := currentTarget()
    shadowFramebuffersFree(m)
    shadowTexturesFree(m)
    if layers > 0 {
        for layer in 0 ..< layers {
            m.layer_textures[layer] = shadowTextureMake(size)
            if m.layer_textures[layer] == 0 { return false }
        }
        m.texture = m.layer_textures[0]
    } else {
        m.texture = shadowTextureMake(size)
    }
    m.size = size
    m.layers = layers
    if m.texture == 0 { return false }
    complete: bool = true
    if layers > 0 {
        for layer in 0 ..< layers {
            m.layer_framebuffers[layer] = rlgl.LoadFramebuffer()
            rlgl.EnableFramebuffer(m.layer_framebuffers[layer])
            rlgl.FramebufferAttach(m.layer_framebuffers[layer], m.layer_textures[layer], i32(rlgl.FramebufferAttachType.DEPTH), i32(rlgl.FramebufferAttachTextureType.TEXTURE2D), 0)
            shadowNoColor()
            complete = complete && rlgl.FramebufferComplete(m.layer_framebuffers[layer])
        }
        m.framebuffer = m.layer_framebuffers[0]
    } else {
        m.framebuffer = rlgl.LoadFramebuffer()
        rlgl.EnableFramebuffer(m.framebuffer)
        rlgl.FramebufferAttach(m.framebuffer, m.texture, i32(rlgl.FramebufferAttachType.DEPTH), i32(rlgl.FramebufferAttachTextureType.TEXTURE2D), 0)
        shadowNoColor()
        complete = rlgl.FramebufferComplete(m.framebuffer)
    }
    if bound == 0 { rlgl.DisableFramebuffer() } else { rlgl.EnableFramebuffer(bound) }
    if !complete { shadowFramebuffersFree(m) }
    return complete
}

@(private)
shadowFramebuffersFree :: proc(m: ^ShadowMap) {
    if m.framebuffer != 0 && m.framebuffer != m.layer_framebuffers[0] { rlgl.UnloadFramebuffer(m.framebuffer) }
    for &f in m.layer_framebuffers {
        if f != 0 { rlgl.UnloadFramebuffer(f) }
        f = 0
    }
    m.framebuffer = 0
}

ShadowMapUnload :: proc(m: ^ShadowMap) {
    shadowFramebuffersFree(m)
    shadowTexturesFree(m)
    m^ = {}
}

@(private)
shadowTexturesFree :: proc(m: ^ShadowMap) {
    if m.texture != m.layer_textures[0] { shadowTextureFree(m.texture) }
    for &t in m.layer_textures {
        shadowTextureFree(t)
        t = 0
    }
    m.texture = 0
}

// Draws what is batched, keeps the current framebuffer and viewport, binds the map with its whole viewport, clears it to the far depth and turns on the
// depth test and depth writes (left on by End: the caller turns them off when it wants). A layered map clears the layers of `clear` only (bit c:
// layer c), each whole. False (and nothing changed) when the map has no framebuffer.
ShadowMapBegin :: proc(m: ^ShadowMap, clear: u32 = 0xFFFF_FFFF) -> bool {
    if m.framebuffer == 0 { return false }
    rlgl.DrawRenderBatchActive()
    m.saved_framebuffer, m.saved_viewport = currentTarget()
    rlgl.EnableFramebuffer(m.framebuffer)
    rlgl.Viewport(0, 0, i32(m.size), i32(m.size))
    rlgl.EnableDepthMask()
    if m.layers > 0 {
        for layer in 0 ..< m.layers {
            if clear & (1 << u32(layer)) == 0 { continue }
            rlgl.EnableFramebuffer(m.layer_framebuffers[layer])
            rlgl.ClearScreenBuffers()
        }
    } else {
        rlgl.ClearScreenBuffers()
    }
    rlgl.EnableDepthTest()
    return true
}

// The viewport of cascade `c` of `count`: the whole map for one, else its quadrant; a layered map attaches layer c with the whole viewport
ShadowMapCascade :: proc(m: ^ShadowMap, c, count: int) {
    assert(c >= 0 && c < max(count, 1) && count <= 4)
    if m.layers > 0 {
        assert(c < m.layers)
        // no batch flush here: it would bind raylib's default shader between the caller's caster draws
        rlgl.EnableFramebuffer(m.layer_framebuffers[c])
        rlgl.Viewport(0, 0, i32(m.size), i32(m.size))
        return
    }
    if count <= 1 {
        rlgl.Viewport(0, 0, i32(m.size), i32(m.size))
        return
    }
    half: int = m.size / 2
    rlgl.Viewport(i32((c % 2) * half), i32((c / 2) * half), i32(half), i32(half))
}

// Draws what is batched and puts back the framebuffer and viewport of Begin
ShadowMapEnd :: proc(m: ^ShadowMap) {
    rlgl.DrawRenderBatchActive()
    if m.saved_framebuffer == 0 { rlgl.DisableFramebuffer() } else { rlgl.EnableFramebuffer(m.saved_framebuffer) }
    rlgl.Viewport(m.saved_viewport[0], m.saved_viewport[1], m.saved_viewport[2], m.saved_viewport[3])
}
