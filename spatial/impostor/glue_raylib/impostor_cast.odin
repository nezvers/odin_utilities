package impostor_raylib

// The plants as shadow casters and in the ambient occlusion's depth prepass of rendering's scene drawer (`rr.SceneInputs.hook`, stages
// `.SHADOW`, `.LIGHT_SHADOW` and `.DEPTH`). The vertex text of the shading is reused (the same placement, the same hand over), only the position (the light's
// rows, or the scene's matrices) and the fragment differ: a texel cut out as the shading cuts it, nothing else. The card's cell is the one
// of the biggest weight (the shading picks one of the three by noise), and its silhouette is the card quad's, which faces the camera, not
// the light: a card's shadow is thin from the side, the mesh near it casts the real one.

import "core:fmt"
import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rr "../../../rendering/glue_raylib"
import im ".."

@(private)
CAST_SHADOW_POSITION :: `{ vec4 w4 = vec4(WORLD, 1.0); vec3 l = vec3(dot(lightRows[0], w4), dot(lightRows[1], w4), dot(lightRows[2], w4)); gl_Position = vec4(l.xy, 2.0 * l.z - 1.0, 1.0); if (lightPersp > 0.5) { gl_Position = lightClip * w4; } }`
@(private)
CAST_DEPTH_POSITION :: `gl_Position = mvp * vec4(WORLD, 1.0);`

@(private)
TREE_CAST_FRAGMENT :: `#version 330
in vec2 uv;
in vec3 worldPosition;
flat in float visibility;
uniform vec3 eye;
uniform vec3 look;
uniform sampler2D texture0;
uniform vec4 tint;
uniform float cutoff;
out vec4 finalColor;
void main() {
    if (visibility < 0.5) { discard; }
    if (cutoff > 0.0 && (texture(texture0, uv) * tint).a < cutoff) { discard; }
    finalColor = vec4(dot(worldPosition - eye, look));
}
`

@(private)
CARD_CAST_FRAGMENT :: `#version 330
in vec2 uv;
in vec3 worldPosition;
flat in vec2 cellA;
flat in vec2 cellB;
flat in vec2 cellC;
flat in vec3 weights;
flat in vec4 top;
flat in float visibility;
uniform vec3 eye;
uniform vec3 look;
uniform sampler2D texture0;
uniform vec2 grid;
out vec4 finalColor;
void main() {
    if (visibility < 0.5) { discard; }
    vec2 cell = (weights.x >= weights.y && weights.x >= weights.z) ? cellA : (weights.y >= weights.z ? cellB : cellC);
    vec2 point = uv;
    if (grid.x > 2.5 && grid.y > 2.5 && cell * 2.0 == grid - 1.0) {
        point = clamp(vec2(0.5) + mat2(top.x, top.z, top.y, top.w) * (uv - vec2(0.5)), 0.0, 1.0);
    }
    if (texture(texture0, (cell + point) / grid).a < 0.5) { discard; }
    finalColor = vec4(dot(worldPosition - eye, look));
}
`

// A caster program: the stage's position text over the shading's vertex text; the attributes at the locations the shapes were made with
Caster :: struct {
    shader: rl.Shader,
    mvp, light, eye, look, texture, grid, tint, cutoff, clip, persp: i32,
}

// `world` is the name of the vertex shader's world position variable, `from` the line that gave gl_Position
@(private)
casterLoad :: proc(c: ^Caster, vertex, fragment: string, position_line, world: string, declares_world: bool, shadow: bool, instance_at: u32) -> bool {
    text: string = vertex
    text, _ = strings.replace(text, "in mat4 instanceTransform;", fmt.tprintf("layout(location = %d) in mat4 instanceTransform;", instance_at), 1, context.temp_allocator)
    text, _ = strings.replace(text, "in vec3 vertexPosition;", "layout(location = 0) in vec3 vertexPosition;", 1, context.temp_allocator)
    text, _ = strings.replace(text, "in vec2 vertexTexCoord;", "layout(location = 1) in vec2 vertexTexCoord;", 1, context.temp_allocator)
    // a tree vertex also declares the normal and the color (the locations the shapes were made with); the card vertex has neither
    text, _ = strings.replace(text, "in vec3 vertexNormal;", "layout(location = 2) in vec3 vertexNormal;", 1, context.temp_allocator)
    text, _ = strings.replace(text, "in vec4 vertexColor;", "layout(location = 3) in vec4 vertexColor;", 1, context.temp_allocator)
    text, _ = strings.replace(text, "uniform mat4 mvp;", "uniform mat4 mvp;\nuniform vec4 lightRows[3];\nuniform mat4 lightClip;\nuniform float lightPersp;", 1, context.temp_allocator)
    position: string = CAST_SHADOW_POSITION if shadow else CAST_DEPTH_POSITION
    position, _ = strings.replace(position, "WORLD", world, -1, context.temp_allocator)
    assert(strings.contains(text, position_line))
    if declares_world {
        // the card vertex has no world position output yet
        text, _ = strings.replace(text, "out vec2 uv;", "out vec2 uv;\nout vec3 worldPosition;", 1, context.temp_allocator)
        position = strings.concatenate({"worldPosition = ", world, ";\n    ", position}, context.temp_allocator)
    }
    text, _ = strings.replace(text, position_line, position, 1, context.temp_allocator)
    c.shader = rl.LoadShaderFromMemory(strings.clone_to_cstring(text, context.temp_allocator), strings.clone_to_cstring(fragment, context.temp_allocator))
    if c.shader.id == 0 { return false }
    c.mvp = rl.GetShaderLocation(c.shader, "mvp")
    c.light = rl.GetShaderLocation(c.shader, "lightRows")
    c.clip = rl.GetShaderLocation(c.shader, "lightClip")
    c.persp = rl.GetShaderLocation(c.shader, "lightPersp")
    c.eye = rl.GetShaderLocation(c.shader, "eye")
    c.look = rl.GetShaderLocation(c.shader, "look")
    c.texture = rl.GetShaderLocation(c.shader, "texture0")
    c.grid = rl.GetShaderLocation(c.shader, "grid")
    c.tint = rl.GetShaderLocation(c.shader, "tint")
    c.cutoff = rl.GetShaderLocation(c.shader, "cutoff")
    return true
}

// The shadow (index 0) and depth (index 1) programs of a stage
@(private)
casterIndex :: proc(stage: rr.SceneStage) -> int {
    return 0 if stage == .SHADOW || stage == .LIGHT_SHADOW else 1
}

// Binds the stage's uniforms; `eye` is the camera's (the hand over and the linear depth read it)
@(private)
casterBegin :: proc(c: ^Caster, view: rr.SceneHookView, eye: [3]f32) {
    rlgl.EnableShader(c.shader.id)
    mvp: rlgl.Matrix = rr.InstanceMvp()
    rlgl.SetUniformMatrix(c.mvp, mvp)
    rows: [3][4]f32 = {view.light[0], view.light[1], view.light[2]}
    rlgl.SetUniform(c.light, &rows, i32(rl.ShaderUniformDataType.VEC4), 3)
    // a local light's view is a perspective camera: its world to clip matrix replaces the rows
    persp: f32 = 1 if view.stage == .LIGHT_SHADOW else 0
    rlgl.SetUniform(c.persp, &persp, i32(rl.ShaderUniformDataType.FLOAT), 1)
    if view.stage == .LIGHT_SHADOW { rlgl.SetUniformMatrix(c.clip, rlgl.Matrix(view.light_clip)) }
    eye_value: [3]f32 = eye
    look: [3]f32 = view.frame.look
    rlgl.SetUniform(c.eye, &eye_value, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(c.look, &look, i32(rl.ShaderUniformDataType.VEC3), 1)
}

// The meshes of `instances` into the shadow map's cascade or the depth prepass (stage `.SHADOW` or `.DEPTH` of `view`). `eye` is the viewer the
// hand over reads (the camera's, not the light's).
TreesCast :: proc(trees: ^Trees, instances: []im.MeshInstance, scratch: []rl.Matrix, eye: [3]f32, view: rr.SceneHookView) {
    if len(instances) == 0 || (view.stage != .SHADOW && view.stage != .DEPTH && view.stage != .LIGHT_SHADOW) { return }
    assert(len(scratch) >= len(instances), "scratch is shorter than the instances")
    caster: ^Caster = &trees.casters[casterIndex(view.stage)]
    if caster.shader.id == 0 { return }
    shapes: [TREE_PARTS]rr.InstanceShape
    for i in 0 ..< trees.count { shapes[i] = trees.parts[i].shape }
    if !instancesReserve(&trees.instances, shapes[:trees.count], len(scratch)) { return }
    for i in 0 ..< trees.count { trees.parts[i].shape = shapes[i] }
    for instance, i in instances { scratch[i] = columnsOf(treeMatrix(instance)) }
    rr.InstanceBufferUpdate(&trees.instances, raw_data(scratch), 0, len(instances))
    casterBegin(caster, view, eye)
    defer rlgl.DisableShader()
    defer rlgl.DisableTexture()
    for i in 0 ..< trees.count {
        part: TreePart = trees.parts[i]
        tint: [4]f32 = part.tint
        cutoff: f32 = part.cutoff
        rlgl.SetUniform(caster.tint, &tint, i32(rl.ShaderUniformDataType.VEC4), 1)
        rlgl.SetUniform(caster.cutoff, &cutoff, i32(rl.ShaderUniformDataType.FLOAT), 1)
        rlgl.DisableBackfaceCulling()
        bindTexture(caster.texture, 0, part.texture.id if part.texture.id != 0 else rlgl.GetTextureIdDefault())
        rr.InstanceShapeDraw(&part.shape, 0, len(instances))
    }
}

// The blend mode cards into the shadow map's cascade or the depth prepass (see `TreesCast`); the single view mode has none.
CardsCast :: proc(cards: ^Cards, quads: []im.CardQuad, starts: []int, scratch: []rl.Matrix, eye: [3]f32, view: rr.SceneHookView) {
    if !cards.blend || (view.stage != .SHADOW && view.stage != .DEPTH && view.stage != .LIGHT_SHADOW) { return }
    caster: ^Caster = &cards.casters[casterIndex(view.stage)]
    if caster.shader.id == 0 { return }
    views: int = im.GridViews(cards.grid)
    total: int = starts[views]
    if total == 0 { return }
    assert(len(scratch) >= total, "scratch is shorter than the quads")
    if !instancesReserve(&cards.instances, cards.quads[:1], len(scratch)) { return }
    for quad, i in quads[:total] { scratch[i] = columnsOf(matrixOf(quad)) }
    rr.InstanceBufferUpdate(&cards.instances, raw_data(scratch), 0, total)
    casterBegin(caster, view, eye)
    defer rlgl.DisableShader()
    defer rlgl.DisableTexture()
    grid: [2]f32 = {f32(cards.grid.cols), f32(cards.grid.rows)}
    rlgl.SetUniform(caster.grid, &grid, i32(rl.ShaderUniformDataType.VEC2), 1)
    rlgl.DisableBackfaceCulling()
    bindTexture(caster.texture, 0, cards.texture.id)
    rr.InstanceShapeDraw(&cards.quads[0], 0, total)
}

@(private)
castersLoad :: proc(casters: ^[2]Caster, vertex, fragment, position_line, world: string, declares_world: bool, instance_at: u32) {
    casterLoad(&casters[0], vertex, fragment, position_line, world, declares_world, true, instance_at)
    casterLoad(&casters[1], vertex, fragment, position_line, world, declares_world, false, instance_at)
}

@(private)
casterUnload :: proc(casters: ^[2]Caster) {
    for c in casters { if c.shader.id != 0 { rl.UnloadShader(c.shader) } }
}
