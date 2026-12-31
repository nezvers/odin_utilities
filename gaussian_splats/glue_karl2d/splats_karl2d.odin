package splats_karl2d

// Draws splats with the 3D layer of the Karl2D fork the way null3D does (`packages/splats/src/splats.wgsl`): ONE instanced draw of a quad
// through a custom shader of the layer (`shaders/splat.glsl` and `splat.hlsl`, `R3d_Shader`); the sorted splats are the instances (the three
// rows are the factored covariance and the centre, the tint is the colour) and the vertex stage repeats `SplatProject`. The CPU projects
// only for the depth sort and culling (SplatsProject + SplatsSort). The layer's own camera is not used: the picture is in pixels of the
// `View`, the draw goes into the current render texture of that size, between `r3d_begin_scene` and `r3d_end_scene` (any camera).
//
// Limits: alpha over (`R3d_Material.blend`), no depth; the layer has to be started (`demo_kit/glue_karl2d` `R3dStart` or `r3d_init`).

import k2 "../../karl2d"
import splats "../"
import rk "../../rendering/glue_karl2d"

SPLAT_GLSL :: #load("shaders/splat.glsl", string)
SPLAT_HLSL :: #load("shaders/splat.hlsl", string)

Drawer :: struct {
    shader:     k2.R3d_Shader,
    mesh:       k2.R3d_Mesh,
    sh_texture: k2.Texture, // the harmonics (DrawerSetSh), used as the albedo texture of the draw
    scene_texture: k2.Texture, // the depth of the objects (DrawerSetScene), the emissive map of the draw
    pool:       ^splats.ParallelPool, // the threads of the instance fill, nil = on the caller
    cast_buffer:   k2.R3d_Instance_Buffer, // the instances of DrawerCast, kept for the cascades of a frame
    cast_capacity: int,
}

DrawerInit :: proc(d: ^Drawer) -> bool {
    d^ = {}
    shader, shader_ok := k2.r3d_shader_create({glsl = SPLAT_GLSL, hlsl = SPLAT_HLSL, instance_texels = INSTANCE_TEXELS})
    if !shader_ok {
        return false
    }
    vertices: [4]k2.R3d_Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 0}, color = k2.WHITE},
        {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 0}, color = k2.WHITE},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 1}, color = k2.WHITE},
        {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}, color = k2.WHITE},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    mesh, mesh_ok := k2.r3d_mesh_create(vertices[:], indices[:])
    if !mesh_ok {
        k2.r3d_shader_destroy(shader)
        return false
    }
    d^ = {shader = shader, mesh = mesh, pool = splats.ParallelStart()}
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    DrawerClearSh(d)
    DrawerClearScene(d)
    splats.ParallelStop(d.pool)
    if d.cast_buffer != {} {
        k2.r3d_instance_buffer_destroy(d.cast_buffer)
    }
    if d.mesh != {} {
        k2.r3d_mesh_destroy(d.mesh)
    }
    if d.shader != {} {
        k2.r3d_shader_destroy(d.shader)
    }
    d^ = {}
}

// Makes the harmonics texture for `splat_count` splats, empty (192 bytes a splat on the GPU: RGBA 32 bit float, this framework has no 16 bit
// float format; a streamed pool fills it block by block with DrawerUpdateSh). False when the texture could not be made.
DrawerAllocSh :: proc(d: ^Drawer, splat_count: int) -> bool {
    DrawerClearSh(d)
    if splat_count <= 0 {
        return false
    }
    texture, ok := k2.create_texture(splats.SH_TEXTURE_WIDTH, splats.ShTextureHeight(splat_count), .RGBA_32_Float)
    if !ok {
        return false
    }
    d.sh_texture = texture
    return true
}

// Copies the harmonics of splats `first` .. `first + count` (`sh` holds them from splat 0 on, `splats.ShPerSplat(degree)` half floats each) into
// the texture. False when the texture refused.
DrawerUpdateSh :: proc(d: ^Drawer, sh: []f16, degree: int, first, count: int) -> bool {
    packed: [splats.SH_ROW_SPLATS * splats.SH_TEXELS * 4]f16
    floats: [splats.SH_ROW_SPLATS * splats.SH_TEXELS * 4]f32
    done: int = 0
    for done < count {
        at: int = first + done
        row: int = at / splats.SH_ROW_SPLATS
        in_row: int = min(splats.SH_ROW_SPLATS - at % splats.SH_ROW_SPLATS, count - done)
        splats.ShPackRow(sh, degree, at, in_row, packed[:])
        for i in 0 ..< in_row * splats.SH_TEXELS * 4 {
            floats[i] = f32(packed[i])
        }
        bytes: []u8 = (cast([^]u8)raw_data(floats[:]))[:in_row * splats.SH_TEXELS * 16]
        if !k2.update_texture(d.sh_texture, bytes, {f32(at % splats.SH_ROW_SPLATS * splats.SH_TEXELS), f32(row), f32(in_row * splats.SH_TEXELS), 1}) {
            return false
        }
        done += in_row
    }
    return true
}

// Uploads the spherical harmonics of a cloud (file order, `splats.ShPerSplat(degree)` half floats a splat) as a float texture the shader reads
// by `Splat.id`. False when the texture could not be made. `DrawerDraw` shades with it when given an `ShView`.
DrawerSetSh :: proc(d: ^Drawer, sh: []f16, degree: int, splat_count: int) -> bool {
    if degree <= 0 || !DrawerAllocSh(d, splat_count) {
        return false
    }
    for first := 0; first < splat_count; first += splats.SH_ROW_SPLATS {
        if !DrawerUpdateSh(d, sh, degree, first, min(splats.SH_ROW_SPLATS, splat_count - first)) {
            DrawerClearSh(d)
            return false
        }
    }
    return true
}

// The depth of the opaque objects for the fade (objects.odin: `SceneDepth`), `width` x `height` floats, row 0 on top. Made again when the size
// changes, updated in place otherwise. False when the texture could not be made. `DrawerDraw` fades with it when it is given a softness.
DrawerSetScene :: proc(d: ^Drawer, depth: []f32, width, height: int) -> bool {
    assert(len(depth) >= width * height)
    if d.scene_texture != k2.TEXTURE_NONE {
        size: k2.Vec2 = k2.get_texture_size(d.scene_texture)
        if int(size.x) != width || int(size.y) != height {
            DrawerClearScene(d)
        }
    }
    if d.scene_texture == k2.TEXTURE_NONE {
        texture, ok := k2.create_texture(width, height, .R_32_Float)
        if !ok {
            return false
        }
        d.scene_texture = texture
    }
    bytes: []u8 = (cast([^]u8)raw_data(depth))[:width * height * size_of(f32)]
    return k2.update_texture(d.scene_texture, bytes, {0, 0, f32(width), f32(height)})
}

DrawerClearScene :: proc(d: ^Drawer) {
    if d.scene_texture != k2.TEXTURE_NONE {
        k2.destroy_texture(d.scene_texture)
    }
    d.scene_texture = k2.TEXTURE_NONE
}

DrawerClearSh :: proc(d: ^Drawer) {
    if d.sh_texture != k2.TEXTURE_NONE {
        k2.destroy_texture(d.sh_texture)
    }
    d.sh_texture = k2.TEXTURE_NONE
}

// One splat for the shader: three texels of axes times grow (row r = axes[0][r], axes[1][r], axes[2][r], centre[r]), the colour, and the harmonics
// direction with the splat id (id negative: none). 5 texels = 80 bytes, not the 128 of `k2.R3d_Instance`: the fill is the cost of a big frame, and
// the shader reads only these.
SplatInstance :: struct {
    rows:   [3][4]f32,
    colour: [4]f32,
    sh:     [4]f32,
}
INSTANCE_TEXELS :: 5
#assert(size_of(SplatInstance) == INSTANCE_TEXELS * 16)

@(private)
instanceOf :: proc(s: splats.Splat, color: [4]u8, grow: f32, sh: ^splats.ShView, id: u32) -> SplatInstance {
    instance: SplatInstance
    for r in 0 ..< 3 {
        instance.rows[r] = {s.axes[0][r] * grow, s.axes[1][r] * grow, s.axes[2][r] * grow, s.position[r]}
    }
    instance.colour = {f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255, f32(color.a) / 255}
    instance.sh = {0, 0, 0, -1}
    if sh != nil {
        direction: [3]f32 = sh.frame * (s.position - sh.eye)
        instance.sh = {direction.x, direction.y, direction.z, f32(id)}
    }
    return instance
}

// Draws `order` (indices into `projected`, back to front, from SplatsSort) with the splats they point at (`projected[i].source`) into the
// current render texture of `view.size` pixels, inside a scene. `scratch` takes one instance a splat.
// The objects of rendering's scene drawer for a draw in its hook (`rk.SceneInputs.hook`, TRANSPARENT stage, with `depth` asked for): the
// splats fade against its linear view depth (R32F, the distance along the view, 0 where nothing was drawn) instead of the depth of
// DrawerSetScene, and write linear light into its float target. The `View` of the draw has to be the scene's camera at the target's size.
HookScene :: struct {
    depth:  k2.Texture,   // TEXTURE_NONE: no fade (the frame made no depth)
    linear: bool,         // the target is linear light: the colours (display colours) are decoded
    half:   bool,         // the draw goes into the half pass's target (`HookSceneHalf`): premultiplied, the alpha is the coverage; the `View` is `splats.ViewHalf`
}

HookSceneOf :: proc(view: rk.SceneHookView) -> HookScene {
    return {depth = view.depth, linear = view.linear}
}

// The draw of the `.HALF` stage (`rk.HookHalf`): the fade reads the half depth, the half target takes the splats premultiplied with their coverage
HookSceneHalf :: proc(h: ^rk.HookHalf, view: rk.SceneHookView) -> HookScene {
    return {depth = h.depth.texture.texture, linear = view.linear, half = true}
}

// Draws `casters` into the shadow cascade the hook's `.SHADOW` stage is in (`rk.SceneInputs.hook`, inside the layer's shadow pass): depth only, each
// splat where it is at least `cutoff` opaque (0.5 casts the solid core), placed by the layer's own orthographic camera (the light), so no `View` is
// needed. The caller chooses the set: the whole cloud casts onto what the camera sees even from behind it or out of its view (the sort and projection
// of the colour pass cull those). The layer drops blended materials from its shadow pass, so the draw is an opaque one that the shader cuts out
// (material.user[3].w = 0 is the flag, the cutoff in user[3].x). `scratch` takes one instance a splat. The instances live in a buffer of the drawer
// (`r3d_instance_buffer`): `refill` makes them (the first cascade of a frame does; the others draw the buffer as it is, nothing else writes it between them).
// `light_tile` over zero in w (the `.LIGHT_SHADOW` stage, `view.light_tile`): the cast is into a local light's view, a perspective camera, and the quads move into the
// light's tile of the atlas; the colour written is the distance from the light.
DrawerCast :: proc(d: ^Drawer, casters: []splats.Splat, scratch: []SplatInstance, cutoff: f32, refill: bool, light_tile: [4]f32 = {}) {
    if len(casters) == 0 { return }
    assert(len(scratch) >= len(casters))
    fill: bool = refill
    if d.cast_buffer == {} || d.cast_capacity < len(casters) {
        if d.cast_buffer != {} { k2.r3d_instance_buffer_destroy(d.cast_buffer) }
        buffer, ok := k2.r3d_instance_buffer_create(len(scratch), INSTANCE_TEXELS)
        if !ok {
            d.cast_buffer, d.cast_capacity = {}, 0
            return
        }
        d.cast_buffer, d.cast_capacity = buffer, len(scratch)
        fill = true
    }
    if fill {
        CastJob :: struct {
            casters: []splats.Splat,
            scratch: []SplatInstance,
        }
        job: CastJob = {casters, scratch}
        splats.ParallelRange(d.pool, len(casters), proc(first, last: int, user: rawptr) {
            job: ^CastJob = (^CastJob)(user)
            for k in first ..< last { job.scratch[k] = instanceOf(job.casters[k], job.casters[k].color, 1, nil, 0) }
        }, &job)
        k2.r3d_instance_buffer_update(d.cast_buffer, 0, raw_data(scratch), len(casters))
    }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = d.shader
    material.unlit = true
    material.double_sided = true
    material.user[3] = {cutoff, 0, 0, 0}
    if light_tile.w > 0 {
        material.user[0] = {0, light_tile.x, light_tile.y, light_tile.z}
        material.user[1] = {1, light_tile.w, 0, 0}
    }
    k2.r3d_draw_buffer(d.mesh, material, d.cast_buffer, len(casters))
}

DrawerDraw :: proc(d: Drawer, all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, scratch: []SplatInstance, sh: ^splats.ShView = nil, softness: f32 = 0, hook: HookScene = {}) {
    if len(order) == 0 {
        return
    }
    assert(len(scratch) >= len(order))
    // the gather from the cloud in sorted order is the biggest CPU cost of a frame at 200 000 splats: every record is independent
    FillJob :: struct {
        all: []splats.Splat,
        projected: []splats.Projected,
        order: []u32,
        scratch: []SplatInstance,
        sh: ^splats.ShView,
        by_source: bool,
    }
    job: FillJob = {all, projected, order, scratch, sh if d.sh_texture != k2.TEXTURE_NONE else nil, sh != nil && sh.by_source}
    splats.ParallelRange(d.pool, len(order), proc(first, last: int, user: rawptr) {
        job: ^FillJob = (^FillJob)(user)
        for k in first ..< last {
            p: splats.Projected = job.projected[job.order[k]]
            job.scratch[k] = instanceOf(job.all[p.source], p.color, p.grow, job.sh, p.source if job.by_source else job.all[p.source].id)
        }
    }, &job)
    r: matrix[3, 3]f32 = view.rotation
    shift: [3]f32 = -(view.rotation * view.eye)
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = d.shader
    material.unlit = true
    material.blend = true
    material.double_sided = true
    material.albedo = d.sh_texture
    // the objects' depth is the emissive map, the softness the x of the emissive colour (the layer passes both to the shader, see splat.hlsl)
    // with rendering's depth (y = 1) the fade is on at any softness: the splats are not depth tested; z = 1 writes linear light
    if hook.depth != k2.TEXTURE_NONE {
        material.emissive_map = hook.depth
        material.emissive = {softness, 1, 0}
    } else if softness > 0 && d.scene_texture != k2.TEXTURE_NONE {
        material.emissive_map = d.scene_texture
        material.emissive = {softness, 0, 0}
    }
    if hook.linear {
        material.emissive.z = 1
    }
    if hook.half {
        material.emissive.z += 2
        material.blend_mode = .Premultiplied_Coverage
    }
    material.user[0] = {r[0, 0], r[0, 1], r[0, 2], view.focal.x}
    material.user[1] = {r[1, 0], r[1, 1], r[1, 2], view.focal.y}
    material.user[2] = {r[2, 0], r[2, 1], r[2, 2], view.size.x}
    // the sign of the height is the "target is flipped" flag of the shader; no backend needs it now: the picture in the render texture is upright for the layer on all of them
    // (shown by draw_texture it is right on D3D11, GL and WebGL, and r3d_read_pixels hands the rows top first on all of them)
    material.user[3] = {shift.x, shift.y, shift.z, view.size.y}
    k2.r3d_draw_packed(d.mesh, material, raw_data(scratch), len(order), INSTANCE_TEXELS)
}
