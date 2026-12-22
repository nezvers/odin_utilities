package impostor_karl2d

// Draws the cards of `impostor` with the 3D layer of the Karl2D fork (`karl2d.r3d_*`, branch `render3d`), from the quads of `impostor.CardsBucket`. Two modes, chosen by `CardsInit`:
// - with only the color atlas: one instanced draw per view of the atlas, each with a quad mesh whose uv is that view's cell; a card reads ONE view (the nearest), unlit, cut out at 0.5.
// - with the surface atlas too: ONE instanced draw for all cards through the card mode of the layer's shader (`R3d_Material.card_grid`): the shader finds the three views of a card from
//   the viewer in the plant's frame, blends them in linear light, takes the coverage of one view per pixel, lights the blended normal with the sun of the scene's environment and an
//   ambient, and fades the card in by a dither where a quad has a hand over distance. The turn, hand over distance and dither phase ride in `R3d_Instance.params[2]`.
// Karl2D has to be started with `depth_test = true` and `karl2d.r3d_init()` called once; `CardsDraw` goes between `r3d_begin_scene` and `r3d_end_scene`. Limits: no fog on cards, one sun.

import "core:math"
import k2 "../../../karl2d"
import im ".."

MAX_VIEWS :: 64

// The atlas on the GPU and one quad per view
Cards :: struct {
    grid:    im.Grid,
    blend:   bool,
    texture: k2.Texture,
    surface: k2.Texture,
    meshes:  [MAX_VIEWS]k2.R3d_Mesh,
}

@(private)
textureOf :: proc(params: im.BakeParams, pixels: []u8) -> k2.Texture {
    size: [2]int = im.AtlasSize(params)
    texture, ok := k2.create_texture(size.x, size.y, .RGBA_8_Norm, 1)
    if !ok { return k2.TEXTURE_NONE }
    k2.update_texture(texture, pixels, {0, 0, f32(size.x), f32(size.y)})
    // no mips: a mip would mix the neighbouring views; the two dilated rings keep the filter from finding black at an outline
    k2.set_texture_sampler(texture, k2.Texture_Sampler{scale_down_filter = .Linear, scale_up_filter = .Linear, mip_filter = .Linear, wrap_x = .Clamp, wrap_y = .Clamp})
    return texture
}

// Uploads the atlases of `Bake` (`AtlasSize(params)` pixels, RGBA8) and makes the quads. With `surface_atlas` the cards blend three views and are lit (needs the card mode of the
// fork's shader); without it they read one view, unlit. False when the grid has more than `MAX_VIEWS` views, an atlas is short or the GPU refuses.
CardsInit :: proc(cards: ^Cards, params: im.BakeParams, color_atlas: []u8, surface_atlas: []u8 = nil) -> bool {
    views: int = im.GridViews(params.grid)
    blend: bool = len(surface_atlas) > 0
    if views > MAX_VIEWS || len(color_atlas) < im.AtlasBytes(params) || (blend && len(surface_atlas) < im.AtlasBytes(params)) { return false }
    texture: k2.Texture = textureOf(params, color_atlas)
    if texture == k2.TEXTURE_NONE { return false }
    cards^ = {grid = params.grid, texture = texture, blend = blend}
    if blend {
        cards.surface = textureOf(params, surface_atlas)
        if cards.surface == k2.TEXTURE_NONE {
            CardsUnload(cards)
            return false
        }
    }
    count: int = 1 if blend else views
    for frame in 0 ..< count {
        uv: [4]f32 = {0, 0, 1, 1}
        if !blend { uv = im.FrameUv(params.grid, frame) }
        vertices: [4]k2.R3d_Vertex = {
            {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {uv[0], uv[1]}, color = k2.WHITE},
            {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {uv[2], uv[1]}, color = k2.WHITE},
            {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {uv[2], uv[3]}, color = k2.WHITE},
            {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {uv[0], uv[3]}, color = k2.WHITE},
        }
        indices: [6]u32 = {0, 1, 2, 0, 2, 3}
        mesh, mesh_ok := k2.r3d_mesh_create(vertices[:], indices[:])
        if !mesh_ok {
            CardsUnload(cards)
            return false
        }
        cards.meshes[frame] = mesh
    }
    return true
}

CardsUnload :: proc(cards: ^Cards) {
    for frame in 0 ..< (1 if cards.blend else im.GridViews(cards.grid)) {
        if cards.meshes[frame] != {} { k2.r3d_mesh_destroy(cards.meshes[frame]) }
    }
    if cards.texture != k2.TEXTURE_NONE { k2.destroy_texture(cards.texture) }
    if cards.surface != k2.TEXTURE_NONE { k2.destroy_texture(cards.surface) }
    cards^ = {}
}

@(private)
instanceOf :: proc(quad: im.CardQuad) -> k2.R3d_Instance {
    normal: [3]f32 = {quad.right.y * quad.up.z - quad.right.z * quad.up.y, quad.right.z * quad.up.x - quad.right.x * quad.up.z, quad.right.x * quad.up.y - quad.right.y * quad.up.x}
    length: f32 = math.sqrt(normal.x * normal.x + normal.y * normal.y + normal.z * normal.z)
    if length > 0 { normal = normal / length }
    m: k2.Mat4 = 1
    for r in 0 ..< 3 {
        m[r, 0] = quad.right[r]
        m[r, 1] = quad.up[r]
        m[r, 2] = normal[r]
        m[r, 3] = quad.center[r]
    }
    instance: k2.R3d_Instance = k2.r3d_instance_from_matrix(m)
    instance.params[2] = {quad.turn, quad.limit, quad.phase, 0}
    return instance
}

// The cards of `quads` (grouped by `CardsBucket`; `starts` is its run table). `scratch` takes the instance rows: at least the biggest run in the single view mode, all quads in the
// blend mode. The sun of the scene's environment (`sun_direction`, toward the light) lights the blend mode; `ambient` is its floor. Inside a scene.
CardsDraw :: proc(cards: Cards, quads: []im.CardQuad, starts: []int, scratch: []k2.R3d_Instance, ambient: f32 = 0.45) {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.albedo = cards.texture
    material.unlit = true
    material.cutout = 0.5
    material.double_sided = true
    views: int = im.GridViews(cards.grid)
    if cards.blend {
        total: int = starts[views]
        if total == 0 { return }
        assert(len(scratch) >= total, "scratch is shorter than the quads")
        for quad, i in quads[:total] { scratch[i] = instanceOf(quad) }
        material.normal_map = cards.surface
        material.card_grid = {f32(cards.grid.cols), f32(cards.grid.rows)}
        material.card_ambient = ambient
        k2.r3d_draw(cards.meshes[0], material, scratch[:total])
        return
    }
    for frame in 0 ..< views {
        run: []im.CardQuad = quads[starts[frame]:starts[frame + 1]]
        if len(run) == 0 { continue }
        assert(len(scratch) >= len(run), "scratch is shorter than a view's run of quads")
        for quad, i in run { scratch[i] = instanceOf(quad) }
        k2.r3d_draw(cards.meshes[frame], material, scratch[:len(run)])
    }
}
