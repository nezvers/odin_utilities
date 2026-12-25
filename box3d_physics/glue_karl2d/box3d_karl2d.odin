package box3d_karl2d

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by the 3D layer of the Karl2D fork with its depth buffer and the official samples'
// shape shaders: a custom shader per kind (shaders/shapes_karl2d.glsl with shaders/shapes.glsl spliced in, shaders/shapes_karl2d.hlsl
// for D3D11), instances of six texels drawn with `r3d_draw_packed` (the layer cuts them into its own batches), the unit cube for cubes and
// impostor proxies, three corners for the triangles. Opaque first, then the transparent instances far to near, blended premultiplied
// (depth tested, not written), as the official renderer.

import "core:strings"
import k2 "../../karl2d"
import b3o ".."

@(private)
SHAPES_GLSL :: #load("shaders/shapes_karl2d.glsl", string)
@(private)
SHAPES_HLSL :: #load("shaders/shapes_karl2d.hlsl", string)
@(private)
MARKER :: "//B3_SHAPES"
@(private)
INSTANCE_TEXELS :: size_of(b3o.GpuInstance) / 16

@(private)
KIND_DEFINES := [b3o.GpuKind]string{.CUBE = "#define KIND_CUBE\n", .SPHERE = "#define KIND_SPHERE\n", .CAPSULE = "#define KIND_CAPSULE\n", .TRIANGLE = "#define KIND_TRIANGLE\n"}

Renderer :: struct {
    shaders:     [b3o.GpuKind]k2.R3d_Shader,
    cube:        k2.R3d_Mesh,
    triangle:    k2.R3d_Mesh,
    target:      k2.Render_Texture,
    target_size: [2]int,
}

// After the window opened and the layer started (`r3d_init`). False when a shader did not compile.
RendererInit :: proc(r: ^Renderer) -> bool {
    text: string = SHAPES_GLSL
    at: int = strings.index(text, MARKER)
    assert(at >= 0)
    glsl_body: string = strings.concatenate({text[:at], b3o.GPU_SHAPES_GLSL, text[at + len(MARKER):]}, context.temp_allocator)
    for kind in b3o.GpuKind {
        source: k2.R3d_Shader_Source = {
            glsl = strings.concatenate({KIND_DEFINES[kind], glsl_body}, context.temp_allocator),
            hlsl = strings.concatenate({KIND_DEFINES[kind], SHAPES_HLSL}, context.temp_allocator),
            instance_texels = INSTANCE_TEXELS,
        }
        ok: bool
        r.shaders[kind], ok = k2.r3d_shader_create(source)
        if !ok { return false }
    }
    corners: [8][3]f32 = b3o.GPU_CUBE_CORNERS
    indices16: [36]u16 = b3o.GPU_CUBE_INDICES
    vertices: [8]k2.R3d_Vertex
    for c, i in corners {
        vertices[i] = {position = c, normal = c * 2, color = {255, 255, 255, 255}}
    }
    indices: [36]u32
    for index, i in indices16 { indices[i] = u32(index) }
    ok: bool
    r.cube, ok = k2.r3d_mesh_create(vertices[:], indices[:])
    if !ok { return false }
    weights: [3][3]f32 = b3o.GPU_TRIANGLE_CORNERS
    corner_vertices: [3]k2.R3d_Vertex
    for w, i in weights {
        corner_vertices[i] = {position = w, normal = {0, 1, 0}, color = {255, 255, 255, 255}}
    }
    r.triangle, ok = k2.r3d_mesh_create(corner_vertices[:], {0, 1, 2})
    return ok
}

RendererUnload :: proc(r: ^Renderer) {
    for shader in r.shaders {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    if r.cube != {} { k2.r3d_mesh_destroy(r.cube) }
    if r.triangle != {} { k2.r3d_mesh_destroy(r.triangle) }
    if r.target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(r.target) }
    r^ = {}
}

@(private)
drawKind :: proc(r: ^Renderer, kind: b3o.GpuKind, instances: []b3o.GpuInstance, frame: b3o.GpuFrame, blend: bool) {
    if len(instances) == 0 { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = r.shaders[kind]
    material.unlit = true
    // impostor boxes from the inside too (the eye may sit in one), mesh triangles from both sides; the cubes too, so their winding does
    // not have to match the layer's front face
    material.double_sided = true
    material.blend = blend
    material.blend_mode = .Premultiplied
    material.user[0] = {frame.sun_dir.x, frame.sun_dir.y, frame.sun_dir.z, 0}
    material.user[1] = frame.sun
    material.user[2] = {frame.tone.x, frame.tone.y, 0, 0}
    material.user[3] = frame.grid_offset
    mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
    k2.r3d_draw_packed(mesh, material, raw_data(instances), len(instances), INSTANCE_TEXELS)
}

// Draws the recorded scene into the renderer's render texture of `width` x `height` (made again when the size changes) over `background`
// and answers its texture (row 0 on top).
RendererDraw :: proc(r: ^Renderer, frame: b3o.GpuFrame, width, height: int, background: k2.Color) -> ^k2.Texture {
    if r.target.render_target == k2.RENDER_TARGET_NONE || r.target_size != {width, height} {
        if r.target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(r.target) }
        r.target = k2.create_render_texture(width, height, format = .RGBA_8_Norm)
        r.target_size = {width, height}
    }
    camera: k2.R3d_Camera = {position = frame.eye, target = frame.target, up = frame.up, fov_y_degrees = frame.fov_degrees, near = frame.near, far = frame.far}
    k2.set_render_texture(r.target)
    k2.clear(background)
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, opaque, frame, false)
    }
    for kind in b3o.GpuKind {
        _, clear := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, clear, frame, true)
    }
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    return &r.target.texture
}
