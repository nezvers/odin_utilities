package impostor_karl2d

// Draws the cards of `impostor` with the 3D layer of the Karl2D fork (`karl2d.r3d_*`, branch `render3d`), from the quads of `impostor.CardsBucket`. Two modes, chosen by `CardsInit`:
// - with only the color atlas: one instanced draw per view of the atlas, each with a quad mesh whose uv is that view's cell; a card reads ONE view (the nearest), unlit, cut out at 0.5.
// - with the surface atlas too: ONE instanced draw for all cards through a custom shader of the layer (`R3d_Shader`, `shaders/card.glsl` and `card.hlsl`): the shader finds the three views of a card from
//   the viewer in the plant's frame, blends them in linear light, takes the coverage of one view per pixel, lights the blended normal with the sun of the scene's environment and an
//   ambient, and fades the card in by a dither where a quad has a hand over distance. The turn, hand over distance and dither phase ride in `R3d_Instance.params[2]`.
// `Trees` draws the near plants as their real mesh (a draw a material: vertex colors, or the texture with its alpha cut out) with a custom shader too (`shaders/tree.glsl` and `tree.hlsl`; fades out by the mesh side of the hand over dither, lit like a card).
// Karl2D has to be started with `depth_test = true` and `karl2d.r3d_init()` called once; `CardsDraw` goes between `r3d_begin_scene` and `r3d_end_scene`. Limits: no fog on cards, one sun.

import "core:math"
import k2 "../../../karl2d"
import geo "../../geometry3d"
import rk "../../../rendering/glue_karl2d"
import rscene "../../../rendering/scene"
import im ".."

MAX_VIEWS :: 64

// The shaders are ours, the fork's 3D layer only compiles them (`r3d_shader_create`): GLSL for GL and WebGL2, HLSL for D3D11
CARD_GLSL :: #load("shaders/card.glsl", string)
CARD_HLSL :: #load("shaders/card.hlsl", string)
TREE_GLSL :: #load("shaders/tree.glsl", string)
TREE_HLSL :: #load("shaders/tree.hlsl", string)

// The atlas on the GPU and one quad per view
Cards :: struct {
    grid:    im.Grid,
    blend:   bool,
    texture: k2.Texture,
    surface: k2.Texture,
    shader:  k2.R3d_Shader,       // the blend mode's card shader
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
        shader, shader_ok := k2.r3d_shader_create({glsl = CARD_GLSL, hlsl = CARD_HLSL})
        if cards.surface == k2.TEXTURE_NONE || !shader_ok {
            CardsUnload(cards)
            return false
        }
        cards.shader = shader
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
    if cards.shader != {} { k2.r3d_shader_destroy(cards.shader) }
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

// The light of the blend mode cards and the near meshes: `sun` times max(n.l, 0) toward `direction` plus `ambient`, on the linear colours.
// `linear`: write linear light (rendering's float target, tone mapped after the draw); else display colours, as the demos' own targets
// take them. `LIGHT_DEFAULT` is the plain look (a white sun over a grey floor).
Light :: struct {
    direction: [3]f32,   // toward the sun, any length; zero: the `sun_direction` of the scene's environment
    sun:       [3]f32,
    ambient:   [3]f32,
    linear:    bool,
    receive:   bool,     // the layer's sun shadow darkens the sun term (LightOfHook: when the frame has shadows)
}

LIGHT_DEFAULT :: Light{sun = 0.55, ambient = 0.45}

// The light of rendering's scene drawer for a draw in its hook (`rk.SceneInputs.hook`, OPAQUE stage): the frame's sun and sky
// (`rscene.FrameLambertLight`) in linear light when the target is the float one; with the layer's sun shadow, taken by the shaders from the
// layer's own cascades (`r3d_sun_shadow`).
LightOfHook :: proc(view: rk.SceneHookView, sky: ^rscene.Sky) -> Light {
    sun, ambient := rscene.FrameLambertLight(view.frame, sky)
    return {direction = view.frame.sun_dir, sun = sun, ambient = ambient, linear = view.linear, receive = view.environment.shadow.mode != .Off}
}

// What a draw is for: the colour pass (the default), a shadow cascade or the occlusion's depth prepass (stages `.SHADOW` and `.DEPTH` of rendering's
// scene drawer). The shaders cut out at half visibility instead of the dither, a cascade is drawn from the light so the viewer's position travels
// in the material, and the depth prepass writes the linear view depth. A card's silhouette faces the camera, not the light.
Pass :: struct {
    mode: enum {COLOR, SHADOW, DEPTH, LIGHT},
    eye:  [3]f32,   // the camera's position (the hand over and the view of a card read it)
    tile: [4]f32,   // LIGHT: the view's tile of the atlas, `view.light_tile` (origin x and y, atlas width and height)
}

// The cast of a hook stage: the colour pass for any stage but `.SHADOW` and `.DEPTH`
PassOfHook :: proc(view: rk.SceneHookView) -> Pass {
    #partial switch view.stage {
    case .SHADOW: return {mode = .SHADOW, eye = view.camera.position}
    case .DEPTH: return {mode = .DEPTH, eye = view.camera.position}
    case .LIGHT_SHADOW: return {mode = .LIGHT, eye = view.frame.eye, tile = view.light_tile} // the layer's camera is the light: the viewer is the frame's
    }
    return {}
}

// card: material.user[0].zw and [2].w the viewer, [3].w the mode; tree: user[0] = (viewer, mode)
@(private)
passSetCard :: proc(material: ^k2.R3d_Material, pass: Pass) {
    mode: f32 = f32(int(pass.mode))
    material.user[0].z, material.user[0].w = pass.eye.x, pass.eye.y
    material.user[2].w = pass.eye.z
    material.user[3].w = mode
    if pass.mode == .LIGHT { material.user[1] = pass.tile }
}

// material.user[1] = (sun, linear), [2] = (ambient, takes the sun's shadow), [3] = (direction toward the sun, 0)
@(private)
lightSet :: proc(material: ^k2.R3d_Material, light: Light) {
    material.user[1] = {light.sun.x, light.sun.y, light.sun.z, 1 if light.linear else 0}
    material.user[2] = {light.ambient.x, light.ambient.y, light.ambient.z, 1 if light.receive else 0}
    material.user[3] = {light.direction.x, light.direction.y, light.direction.z, 0}
}

// The cards of `quads` (grouped by `CardsBucket`; `starts` is its run table). `scratch` takes the instance rows: at least the biggest run in the single view mode, all quads in the
// blend mode. `light` lights the blend mode (the single view mode is unlit display colours: not for a float target). Inside a scene, or in
// the OPAQUE stage of rendering's scene drawer with `LightOfHook`.
CardsDraw :: proc(cards: Cards, quads: []im.CardQuad, starts: []int, scratch: []k2.R3d_Instance, light: Light = LIGHT_DEFAULT, pass: Pass = {}) {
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
        material.shader = cards.shader
        material.user[0] = {f32(cards.grid.cols), f32(cards.grid.rows), 0, 0}
        lightSet(&material, light)
        if pass.mode != .COLOR { passSetCard(&material, pass) }
        k2.r3d_draw(cards.meshes[0], material, scratch[:total])
        return
    }
    // the single view mode has no cast: its cards are unlit and cut out at the picture's alpha
    if pass.mode != .COLOR { return }
    for frame in 0 ..< views {
        run: []im.CardQuad = quads[starts[frame]:starts[frame + 1]]
        if len(run) == 0 { continue }
        assert(len(scratch) >= len(run), "scratch is shorter than a view's run of quads")
        for quad, i in run { scratch[i] = instanceOf(quad) }
        k2.r3d_draw(cards.meshes[frame], material, scratch[:len(run)])
    }
}

// most materials a plant mesh is split into (one draw each)
TREE_PARTS :: 8

// The triangles of one material: its mesh, texture (none: vertex colors), tint, alpha cutoff and sidedness
TreePart :: struct {
    mesh:         k2.R3d_Mesh,
    texture:      k2.Texture,
    tint:         [4]f32,
    cutoff:       f32,
    double_sided: bool,
}

// The near plants: a mesh a material (flat colors with flat normals, or textured with smooth normals)
Trees :: struct {
    parts:  [TREE_PARTS]TreePart,
    count:  int,
    shader: k2.R3d_Shader,
}

@(private)
faceNormal :: proc(a, b, c: [3]f32) -> [3]f32 {
    n: [3]f32 = {
        (b.y - a.y) * (c.z - a.z) - (b.z - a.z) * (c.y - a.y),
        (b.z - a.z) * (c.x - a.x) - (b.x - a.x) * (c.z - a.z),
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x),
    }
    length: f32 = math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
    return n / length if length > 0 else n
}

TreesInit :: proc(trees: ^Trees, triangles: []geo.Triangle, colors: [][3]u8) -> bool {
    count: int = len(triangles)
    if count == 0 || len(colors) < count { return false }
    vertices: []k2.R3d_Vertex = make([]k2.R3d_Vertex, count * 3, context.temp_allocator)
    indices: []u32 = make([]u32, count * 3, context.temp_allocator)
    for t, i in triangles {
        corners: [3][3]f32 = {t.a, t.b, t.c}
        n: [3]f32 = faceNormal(t.a, t.b, t.c)
        for k in 0 ..< 3 {
            vertices[i * 3 + k] = {position = corners[k], normal = n, color = {colors[i].r, colors[i].g, colors[i].b, 255}}
            indices[i * 3 + k] = u32(i * 3 + k)
        }
    }
    mesh, ok := k2.r3d_mesh_create(vertices, indices)
    if !ok { return false }
    shader, shader_ok := k2.r3d_shader_create({glsl = TREE_GLSL, hlsl = TREE_HLSL})
    if !shader_ok {
        k2.r3d_mesh_destroy(mesh)
        return false
    }
    trees^ = {shader = shader}
    trees.parts[0] = {mesh = mesh, tint = {1, 1, 1, 1}}
    trees.count = 1
    return true
}

// A mesh a material from the triangles of a textured source (`impostor.BakeTriangle`), at most TREE_PARTS: smooth normals, the uv, the texture times the tint, the alpha cut out and back
// faces drawn and lit for a double sided one, so a near plant looks like its card. Vertex colors are not read (the bake does not either).
TreesInitTextured :: proc(trees: ^Trees, triangles: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool {
    if len(triangles) == 0 || len(materials) == 0 || len(materials) > TREE_PARTS { return false }
    shader, shader_ok := k2.r3d_shader_create({glsl = TREE_GLSL, hlsl = TREE_HLSL})
    if !shader_ok { return false }
    trees^ = {shader = shader}
    for material, m in materials {
        count: int
        for t in triangles { if clamp(t.material, 0, len(materials) - 1) == m { count += 1 } }
        if count == 0 { continue }
        vertices: []k2.R3d_Vertex = make([]k2.R3d_Vertex, count * 3, context.temp_allocator)
        indices: []u32 = make([]u32, count * 3, context.temp_allocator)
        at: int
        for t in triangles {
            if clamp(t.material, 0, len(materials) - 1) != m { continue }
            corners: [3][3]f32 = {t.corners.a, t.corners.b, t.corners.c}
            face: [3]f32 = faceNormal(t.corners.a, t.corners.b, t.corners.c)
            for k in 0 ..< 3 {
                normal: [3]f32 = t.normals[k] if t.normals[k] != {} else face
                vertices[at * 3 + k] = {position = corners[k], normal = normal, uv = {t.uv[k][0], t.uv[k][1]}, color = {255, 255, 255, 255}}
                indices[at * 3 + k] = u32(at * 3 + k)
            }
            at += 1
        }
        mesh, ok := k2.r3d_mesh_create(vertices, indices)
        if !ok { return false }
        part: TreePart = {mesh = mesh, cutoff = material.alpha_cutoff, double_sided = material.double_sided}
        // the shader squares an sRGB color, so the linear factor goes in as its sRGB form
        for c in 0 ..< 3 { part.tint[c] = math.pow(clamp(material.tint[c], 0, 1), 1.0 / 2.2) }
        part.tint[3] = material.tint[3]
        if material.width > 0 && len(material.pixels) >= material.width * material.height * 4 {
            texture, texture_ok := k2.create_texture(material.width, material.height, .RGBA_8_Norm, 1)
            if texture_ok {
                k2.update_texture(texture, material.pixels, {0, 0, f32(material.width), f32(material.height)})
                k2.set_texture_sampler(texture, k2.Texture_Sampler{scale_down_filter = .Linear, scale_up_filter = .Linear, mip_filter = .Linear, wrap_x = .Repeat, wrap_y = .Repeat})
                part.texture = texture
            }
        }
        trees.parts[trees.count] = part
        trees.count += 1
    }
    return trees.count > 0
}

TreesUnload :: proc(trees: ^Trees) {
    for i in 0 ..< trees.count {
        if trees.parts[i].mesh != {} { k2.r3d_mesh_destroy(trees.parts[i].mesh) }
        if trees.parts[i].texture != k2.TEXTURE_NONE { k2.destroy_texture(trees.parts[i].texture) }
    }
    if trees.shader != {} { k2.r3d_shader_destroy(trees.shader) }
    trees^ = {}
}

// Draws the meshes of `instances` (one draw a material); `scratch` is as long as `instances`. `light` lights them. Inside a scene, or in the
// OPAQUE stage of rendering's scene drawer with `LightOfHook`.
TreesDraw :: proc(trees: Trees, instances: []im.MeshInstance, scratch: []k2.R3d_Instance, light: Light = LIGHT_DEFAULT, pass: Pass = {}) {
    if len(instances) == 0 { return }
    assert(len(scratch) >= len(instances), "scratch is shorter than the instances")
    for instance, i in instances {
        m: k2.Mat4 = 1
        for r in 0 ..< 3 { for c in 0 ..< 4 { m[r, c] = instance.rows[r * 4 + c] } }
        scratch[i] = k2.r3d_instance_from_matrix(m)
        scratch[i].params[2] = {instance.centre, instance.limit, instance.phase, 0}
    }
    for i in 0 ..< trees.count {
        part: TreePart = trees.parts[i]
        material: k2.R3d_Material = k2.r3d_material_default()
        material.use_vertex_color = part.texture == k2.TEXTURE_NONE
        material.albedo = part.texture
        material.tint = part.tint
        material.cutout = part.cutoff
        material.double_sided = true if part.texture == k2.TEXTURE_NONE else part.double_sided
        material.shader = trees.shader
        lightSet(&material, light)
        if pass.mode != .COLOR { material.user[0] = {pass.eye.x, pass.eye.y, pass.eye.z, f32(int(pass.mode))} }
        if pass.mode == .LIGHT { material.user[1] = pass.tile }
        k2.r3d_draw(part.mesh, material, scratch[:len(instances)])
    }
}
