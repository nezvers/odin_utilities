package impostor_karl2d

// Draws the cards of `impostor` with the 3D layer of the Karl2D fork (`karl2d.r3d_*`, branch `render3d`): one instanced draw per view of the atlas, each with a quad mesh whose uv
// is that view's cell, so a draw needs no shader of its own. The quads come from `impostor.CardsBucket` (grouped by view). The layer has no shader hook, so a card reads ONE view
// (the nearest) and is drawn unlit and cut out at alpha 0.5; the blend of three views and the lighting by the stored normals need a shader of their own (see the raylib glue, TODO).
// Karl2D has to be started with `depth_test = true` and `karl2d.r3d_init()` called once; `CardsDraw` goes between `r3d_begin_scene` and `r3d_end_scene`.

import "core:math"
import k2 "../../../karl2d"
import im ".."

MAX_VIEWS :: 64

// The atlas on the GPU and one quad per view
Cards :: struct {
    grid:    im.Grid,
    texture: k2.Texture,
    meshes:  [MAX_VIEWS]k2.R3d_Mesh,
}

// Uploads the color atlas of `Bake` (`AtlasSize(params)` pixels, RGBA8) and makes the quads. False when the grid has more than `MAX_VIEWS` views or the GPU refuses.
CardsInit :: proc(cards: ^Cards, params: im.BakeParams, color_atlas: []u8) -> bool {
    views: int = im.GridViews(params.grid)
    if views > MAX_VIEWS || len(color_atlas) < im.AtlasBytes(params) { return false }
    size: [2]int = im.AtlasSize(params)
    texture, ok := k2.create_texture(size.x, size.y, .RGBA_8_Norm, 1)
    if !ok { return false }
    k2.update_texture(texture, color_atlas, {0, 0, f32(size.x), f32(size.y)})
    // no mips: a mip would mix the neighbouring views; the two dilated rings keep the filter from finding black at an outline
    k2.set_texture_sampler(texture, k2.Texture_Sampler{scale_down_filter = .Linear, scale_up_filter = .Linear, mip_filter = .Linear, wrap_x = .Clamp, wrap_y = .Clamp})
    cards^ = {grid = params.grid, texture = texture}
    for frame in 0 ..< views {
        uv: [4]f32 = im.FrameUv(params.grid, frame)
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
    for frame in 0 ..< im.GridViews(cards.grid) {
        if cards.meshes[frame] != {} { k2.r3d_mesh_destroy(cards.meshes[frame]) }
    }
    if cards.texture != k2.TEXTURE_NONE { k2.destroy_texture(cards.texture) }
    cards^ = {}
}

// One instanced draw per view that has quads. `scratch` takes the instance rows of the biggest run (at least as long as it; the layer splits a longer run by itself). Inside a scene.
CardsDraw :: proc(cards: Cards, quads: []im.CardQuad, starts: []int, scratch: []k2.R3d_Instance) {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.albedo = cards.texture
    material.unlit = true
    material.cutout = 0.5
    material.double_sided = true
    for frame in 0 ..< im.GridViews(cards.grid) {
        run: []im.CardQuad = quads[starts[frame]:starts[frame + 1]]
        if len(run) == 0 { continue }
        assert(len(scratch) >= len(run), "scratch is shorter than a view's run of quads")
        for quad, i in run {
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
            scratch[i] = k2.r3d_instance_from_matrix(m)
        }
        k2.r3d_draw(cards.meshes[frame], material, scratch[:len(run)])
    }
}
