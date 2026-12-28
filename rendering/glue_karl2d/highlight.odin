package render_karl2d

// The outline of a highlighted object (a selection, post/highlight_outline.glsl of the official Box3D samples) through the 3D layer, the
// same steps as glue_raylib's highlight.odin: the caller draws the highlighted shapes alone with its depth only shaders into `selected` (an
// R32F target like the AO prepass, cleared to 0, nothing), then `HighlightDraw`, inside the scene's r3d_begin_scene / r3d_end_scene,
// rings their outer contour over everything: one full screen triangle (shaders/highlight_karl2d.*,
// rendering/shaders highlight.glsl / .hlsl spliced in), premultiplied blend. GL, WebGL 2 and D3D11.
//
//     highlight: Highlight
//     HighlightLoad(&highlight)
//     each frame with something highlighted:
//     HighlightFit(&highlight, width, height); HighlightDepthBegin(&highlight)
//     r3d_begin_scene(camera, ...); ...draw the shapes...; r3d_end_scene()
//     ... inside the scene's r3d_begin_scene / r3d_end_scene, after the scene:
//     HighlightDraw(&highlight, HIGHLIGHT_SELECT_COLOR, HIGHLIGHT_SELECT_THICKNESS)

import "core:strings"
import k2 "../../karl2d"
import rshaders "../shaders"

// The official samples' selection: warm orange yellow, 2 pixels, opaque (so premultiplied as it is)
HIGHLIGHT_SELECT_COLOR :: [4]f32{1.0, 0.78, 0.20, 1.0}
HIGHLIGHT_SELECT_THICKNESS :: 2

@(private = "file")
HIGHLIGHT_GLSL :: #load("shaders/highlight_karl2d.glsl", string)
@(private = "file")
HIGHLIGHT_HLSL :: #load("shaders/highlight_karl2d.hlsl", string)
@(private = "file")
HIGHLIGHT_MARKER :: "//R_HIGHLIGHT"

Highlight :: struct {
    selected: RenderTarget,                 // the linear view depth of the highlighted shapes
    shader:   k2.R3d_Shader,
    triangle: k2.R3d_Mesh,
    instance: k2.R3d_Instance_Buffer,       // one instance that the shader does not read
}

// After the layer started (`r3d_init`). False when the shader did not compile.
HighlightLoad :: proc(h: ^Highlight) -> bool {
    glsl: string = HIGHLIGHT_GLSL
    hlsl: string = HIGHLIGHT_HLSL
    glsl_at: int = strings.index(glsl, HIGHLIGHT_MARKER)
    hlsl_at: int = strings.index(hlsl, HIGHLIGHT_MARKER)
    assert(glsl_at >= 0 && hlsl_at >= 0)
    ok: bool
    h.shader, ok = k2.r3d_shader_create({
        glsl = strings.concatenate({glsl[:glsl_at], rshaders.HIGHLIGHT_GLSL, glsl[glsl_at + len(HIGHLIGHT_MARKER):]}, context.temp_allocator),
        hlsl = strings.concatenate({hlsl[:hlsl_at], rshaders.HIGHLIGHT_HLSL, hlsl[hlsl_at + len(HIGHLIGHT_MARKER):]}, context.temp_allocator),
        instance_texels = 1,
    })
    if !ok { return false }
    corners: [3]k2.R3d_Vertex = {{position = {1, 0, 0}}, {position = {0, 1, 0}}, {position = {0, 0, 1}}}
    h.triangle, ok = k2.r3d_mesh_create(corners[:], {0, 1, 2})
    if !ok { return false }
    h.instance, ok = k2.r3d_instance_buffer_create(1, 1)
    if !ok { return false }
    zero: [4]f32
    k2.r3d_instance_buffer_update(h.instance, 0, &zero, 1)
    return true
}

HighlightUnload :: proc(h: ^Highlight) {
    TargetUnload(&h.selected)
    if h.shader != {} { k2.r3d_shader_destroy(h.shader) }
    if h.triangle != {} { k2.r3d_mesh_destroy(h.triangle) }
    if h.instance != {} { k2.r3d_instance_buffer_destroy(h.instance) }
    h^ = {}
}

// The target for a view of `width` x `height` (the size of the scene and its depth), made again only when the size changed
HighlightFit :: proc(h: ^Highlight, width, height: int) -> bool {
    return TargetFit(&h.selected, width, height, .R_32_Float)
}

// Sets the target of the highlighted shapes and clears it; the caller then draws them with a shader that writes the positive linear view
// depth (as for the AO prepass) between r3d_begin_scene and r3d_end_scene
HighlightDepthBegin :: proc(h: ^Highlight) {
    k2.set_render_texture(h.selected.texture)
    k2.clear({0, 0, 0, 0})
}

// Rings the highlighted shapes in `color` (premultiplied), `thickness_px` 1 to 4 wide, inside the scene that is being drawn (a target of
// the size given to `HighlightFit`)
HighlightDraw :: proc(h: ^Highlight, color: [4]f32, thickness_px: f32) {
    if h.shader == {} || h.selected.texture.render_target == k2.RENDER_TARGET_NONE { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = h.shader
    material.unlit = true
    material.double_sided = true
    material.blend = true
    material.blend_mode = .Premultiplied
    material.nearest = true
    material.albedo = h.selected.texture.texture
    material.user[0] = color
    material.user[1] = {thickness_px, 0, 0, 0}
    k2.r3d_draw_buffer(h.triangle, material, h.instance, 1)
}
