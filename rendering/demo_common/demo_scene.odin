#+private file
package demo_common

// The GPU scene of `rendering/scene` drawn by the scene drawer of the framework (glue_raylib or glue_karl2d `SceneDrawer`): procedural
// boxes, spheres and capsules on a ground with the grid, the torus of `samples` as world space triangles, a transparent sphere and box, an
// outlined capsule, overlay lines and labels, and two uploaded models (`SceneInputs.models`): the Bumpy sample torus (base colour texture
// and normal map) standing up, and the Adventurer of assets/gltf walking (its animation on a fixed step of 1/60 s a frame, so the pictures
// repeat; the file is #loaded, so the page has it too). The panel switches what the drawer does (sky light, ambient occlusion, shadows, the float
// target and its samples, overlays, labels, outline); left button turns, right or middle button moves, wheel zooms. The script checks
// what each pass did and stores the pictures for each framework. `-define:R_MEASURE=true` with `-define:DEMO_TEST=true -define:DEMO_VSYNC=false
// -o:speed` plays the measure of rendering/scene instead (`[MEASURE]` lines: the render of this scene per setting, GPU included).

import "core:fmt"
import "core:math"
import "core:time"
import kit "../../demo_kit"
import rcam "../camera"
import rgltf "../gltf"
import rlight "../lighting"
import rmesh "../mesh"
import mio "../model_io"
import rp "../projected"
import rpkit "../projected/kit"
import rsamples "../samples"
import rscene "../scene"
import rtex "../texture"

@(private = "package")
demo_scene: kit.Demo = {
    name = "scene",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = measure_script_lamp when LAMP_MEASURE else measure_script when R_MEASURE else script,
}

@(private = "package")
R_MEASURE :: #config(R_MEASURE, false)
LIGHTS_STRESS_RANGE :: #config(LIGHTS_STRESS_RANGE, 2.5)   // their reach: the smaller, the fewer overlap
LIGHTS_TILES_OFF :: #config(LIGHTS_TILES_OFF, false)       // measure only: the plain loop over every light
LAMP_MEASURE :: #config(LAMP_MEASURE, false)   // measure only (with R_MEASURE's defines): the lamp's shadows off and on in turns, `CastMeasure`
LAMP_WALK :: #config(LAMP_WALK, false)       // with it the Adventurer keeps walking (the light views are drawn every frame), else he stands (they are kept)
LIGHTS_AUDIT :: #config(LIGHTS_AUDIT, false)   // measure only: prints how many lights the tiles visit per pixel against the ones that reach it (`LightsAuditRun`), on the ground plane
LIGHTS_STRESS :: #config(LIGHTS_STRESS, 0)   // measure only: this many small lights in the frame (at most LIGHTS_MAX)

Vec3 :: rscene.Vec3

NEAR :: 0.1
FAR :: 200.0
BACKGROUND :: [4]u8{235, 237, 240, 255}
PANEL_X :: 20
PANEL_Y :: 70
PANEL_WIDTH :: 220
ROW_HEIGHT :: 36
TORUS_WIDTH :: 1.8            // the torus of `samples` is scaled to this width
TORUS_MAJOR :: 48
TORUS_MINOR :: 24
#assert(TORUS_MAJOR * TORUS_MINOR * 2 <= SCENE_TRIANGLES)
ADVENTURER :: #load("../../assets/gltf/Adventurer.glb")
ADVENTURER_HEIGHT :: 1.7       // scaled to this height
ADVENTURER_AT :: Vec3{-0.4, 0, 3.6}
ADVENTURER_BY_LAMP :: Vec3{3.0, 0, -1.3}   // the move that puts him next to the lamp (LAMP), for the check of the lamp shadows on a model
ADVENTURER_WALK :: "CharacterArmature|Walk"
ADVENTURER_YAW :: 0.9          // turned toward the camera's side
MODEL_TORUS_WIDTH :: 1.3
MODEL_TORUS_AT :: Vec3{-4.4, 0, 0.6}
SLOT_TORUS :: 0
SLOT_ADVENTURER :: 1

// A model of the scene: its mesh on the CPU (the Adventurer is posed into its vertices each frame), its decoded images and where it stands
SceneModelData :: struct {
    vertices:  []rmesh.Vertex,
    indices:   []u32,
    parts:     []rmesh.Part,
    textures:  []rtex.Texture,
    transform: matrix[4, 4]f32,
    uploaded:  bool,
}

// The rows of the panel, in order
Row :: enum {
    SKY,
    AO,
    SHADOWS,
    AO_RESOLUTION,
    FLOAT_TARGET,
    MSAA,
    OVERLAYS,
    LABELS,
    OUTLINE,
}

rowRect :: proc "contextless" (row: Row) -> kit.Rect {
    return {PANEL_X, PANEL_Y + f32(int(row)) * ROW_HEIGHT, PANEL_WIDTH, ROW_HEIGHT - 6}
}

rowCenter :: proc "contextless" (row: Row) -> kit.Vec2 {
    r: kit.Rect = rowRect(row)
    return {r.x + r.z * 0.5, r.y + r.w * 0.5}
}

// The scene's storage: fixed, as the drawers' buffers (scene_drawer.odin)
shape_storage: [3][SCENE_SHAPES]rscene.Instance
triangle_storage: [SCENE_TRIANGLES]rscene.Instance
highlight_storage: [rscene.Kind][SCENE_HIGHLIGHT]rscene.Instance
sort_pairs: [2][SCENE_SHAPES][2]u32
sort_scratch: [SCENE_SHAPES]rscene.Instance
sort_keys: [SCENE_SHAPES]f32
sky_pixels: [rscene.SKY_WIDTH * rscene.SKY_HEIGHT][4]f32

// The list of the overlay lines, points and labels (the kit draws what the drawer cannot)
list_tris: [16]rp.Tri
list_lines: [256]rp.Segment
list_dots: [64]rp.Dot
list_labels: [16]rp.Label
list_sort: [3 * len(list_tris)]u32
list_overlays: [SCENE_OVERLAYS]rp.Overlay

State :: struct {
    scene:       rscene.Scene,
    sky:         rscene.Sky,
    settings:    rscene.Settings,
    shadow:      rscene.ShadowMode,
    ao_auto:     rlight.GtaoAuto,
    camera:      rcam.Camera,
    frame:       rscene.Frame,
    list:        rp.List,
    torus:       rsamples.Sample,  // vertices and indices only (TorusMake)
    torus_scale: f32,
    torus_offset: Vec3,
    overlays, labels, outline: bool,
    drawer_ready: bool,
    extras:      SceneExtras,
    texture:     kit.Texture,
    dragging:    bool,
    drawn:       int,              // frames drawn by the drawer
    measure:     rscene.Measure,
    lamp_measure: rscene.CastMeasure,
    measuring:   bool,
    models:      [SCENE_MODELS]SceneModelData,
    animated:    rgltf.Model,      // the Adventurer as rendering/gltf reads it, for its animation
    has_animation: bool,
    walk:        int,              // the index of its walk
    walk_time:   f32,
    sample:      rsamples.Sample,  // the Bumpy sample behind the torus model
    hook:        bool,             // the markers drawn through the drawer's hook
    hook_pixels: [7][]u8,          // the drawer's picture without and with the markers (0, 1), without and with the lamp (2, 3), 16 lights with and without tiles (4, 5)
    walk_hold:   bool,             // the Adventurer stands still (two pictures to compare)
    lamp_box:    bool,             // a box and a sphere under the lamp
    lamp_shadow: bool,             // the lamp asks for shadows
    lights_extra: int,             // lights added to the frame for the tile check
    lamp:        bool,             // L: a warm point light above the markers' corner of the ground
}

state: ^State

init :: proc(ctx: ^kit.Context) {
    state = new(State)
    ctx.background = kit.Color(BACKGROUND)
    storage: [rscene.Kind][]rscene.Instance = {.CUBE = shape_storage[0][:], .SPHERE = shape_storage[1][:], .CAPSULE = shape_storage[2][:], .TRIANGLE = triangle_storage[:]}
    highlight: [rscene.Kind][]rscene.Instance
    for kind in rscene.Kind { highlight[kind] = highlight_storage[kind][:] }
    rscene.SceneInit(&state.scene, storage, highlight, {pairs = {sort_pairs[0][:], sort_pairs[1][:]}, scratch = sort_scratch[:], keys = sort_keys[:]})
    rscene.SkyInit(&state.sky, sky_pixels[:])
    state.settings = rscene.SETTINGS_DEFAULT
    state.shadow = .CASCADED
    state.camera = {target = {0, 0.7, 0}, yaw = 0.65, pitch = 0.42, distance = 11, fov = 0.8}
    state.overlays, state.labels, state.outline = true, true, true
    rp.ListInit(&state.list, list_tris[:], list_lines[:], list_dots[:], list_labels[:], list_sort[:])
    // the torus stands on the ground at the back right, TORUS_WIDTH wide
    // the torus of `samples` at a resolution the scene holds (the sample's own has 40 000 triangles)
    state.torus.vertices, state.torus.indices = rsamples.TorusMake(TORUS_MAJOR, TORUS_MINOR, context.allocator)
    state.torus.allocator = context.allocator
    lo: Vec3 = math.F32_MAX
    hi: Vec3 = -math.F32_MAX
    for v in state.torus.vertices {
        lo = {min(lo.x, v.position.x), min(lo.y, v.position.y), min(lo.z, v.position.z)}
        hi = {max(hi.x, v.position.x), max(hi.y, v.position.y), max(hi.z, v.position.z)}
    }
    state.torus_scale = TORUS_WIDTH / max(hi.x - lo.x, hi.z - lo.z, 1e-4)
    center: Vec3 = (lo + hi) * 0.5
    state.torus_offset = Vec3{2.6, 0, -2.2} - Vec3{center.x, lo.y, center.z} * state.torus_scale
    if scene_drawer.init != nil { state.drawer_ready, state.extras = scene_drawer.init() }
    modelsLoad()
}

// Decodes the images of a mesh
decodeImages :: proc(images: [][]u8) -> []rtex.Texture {
    textures: []rtex.Texture = make([]rtex.Texture, len(images))
    for data, i in images {
        texture, ok := rtex.TextureDecode(data, context.allocator)
        if ok { textures[i] = texture }
    }
    return textures
}

// `world = translate(at) * yaw * scale * translate(-anchor)`: the anchor of the mesh (the middle of its base) at `at`
placeTransform :: proc(anchor: Vec3, scale: f32, yaw: f32, at: Vec3, stand_up: bool = false) -> matrix[4, 4]f32 {
    c: f32 = math.cos(yaw)
    s: f32 = math.sin(yaw)
    turn: matrix[4, 4]f32 = {
        c, 0, s, 0,
        0, 1, 0, 0,
        -s, 0, c, 0,
        0, 0, 0, 1,
    }
    // a quarter turn about x: the torus of `samples` lies in the xz plane
    up: matrix[4, 4]f32 = {
        1, 0, 0, 0,
        0, 0, 1, 0,
        0, -1, 0, 0,
        0, 0, 0, 1,
    } if stand_up else 1
    move: matrix[4, 4]f32 = 1
    move[0, 3], move[1, 3], move[2, 3] = at.x, at.y, at.z
    center: matrix[4, 4]f32 = 1
    center[0, 3], center[1, 3], center[2, 3] = -anchor.x, -anchor.y, -anchor.z
    sized: matrix[4, 4]f32 = 1
    sized[0, 0], sized[1, 1], sized[2, 2] = scale, scale, scale
    return move * turn * sized * up * center
}

// The two models: the Bumpy sample torus standing on the ground and the Adventurer, on the CPU and in the drawer's slots
modelsLoad :: proc() {
    state.sample = rsamples.SampleMake(.Bumpy, context.allocator)
    torus: ^SceneModelData = &state.models[SLOT_TORUS]
    torus.vertices, torus.indices, torus.parts = state.sample.vertices, state.sample.indices, state.sample.parts
    torus.textures = decodeImages(state.sample.images)
    lo, hi := rmesh.MeshBounds(torus.vertices)
    scale: f32 = MODEL_TORUS_WIDTH / max(hi.x - lo.x, 1e-4)
    // standing up, its lowest point (the low z before the turn) on the ground
    torus.transform = placeTransform({(lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5, lo.z}, scale, 0.4, MODEL_TORUS_AT, stand_up = true)

    model, ok := mio.MeshLoadModel(ADVENTURER, .Glb, context.allocator)
    adventurer: ^SceneModelData = &state.models[SLOT_ADVENTURER]
    if ok {
        adventurer.vertices, adventurer.indices, adventurer.parts = model.vertices, model.indices, model.parts
        images: [][]u8 = make([][]u8, len(model.images), context.temp_allocator)
        for image, i in model.images { images[i] = image.data }
        adventurer.textures = decodeImages(images)
        for image in model.images { delete(image.data); delete(image.mime_type) }
        delete(model.images)
        // placed by its rest pose, then posed
        lo, hi = rmesh.MeshBounds(adventurer.vertices)
        adventurer.transform = placeTransform({(lo.x + hi.x) * 0.5, lo.y, (lo.z + hi.z) * 0.5}, ADVENTURER_HEIGHT / max(hi.y - lo.y, 1e-4), ADVENTURER_YAW, ADVENTURER_AT)
        animated, animated_ok := rgltf.ModelLoadGltfBytesIn(ADVENTURER, "")
        walk: int = rgltf.ModelFindAnimation(&animated, ADVENTURER_WALK) if animated_ok else -1
        if walk >= 0 {
            state.animated, state.has_animation, state.walk = animated, true, walk
            walkStep()
        } else if animated_ok {
            rgltf.ModelDestroy(&animated)
        }
    }
    if state.drawer_ready && scene_drawer.model_upload != nil {
        for &m, slot in state.models {
            if len(m.vertices) > 0 { m.uploaded = scene_drawer.model_upload(slot, m.vertices, m.indices, m.parts, m.textures) }
        }
    }
    free_all(context.temp_allocator)
}

// Moves the Adventurer by `by` (world units), his transform keeps its scale and turn
moveAdventurer :: proc(by: Vec3) {
    m: ^SceneModelData = &state.models[SLOT_ADVENTURER]
    m.transform[0, 3] += by.x
    m.transform[1, 3] += by.y
    m.transform[2, 3] += by.z
}

// One frame of the Adventurer's walk, on the CPU and to the drawer
walkStep :: proc() {
    if !state.has_animation || state.walk_hold { return }
    state.walk_time += 1.0 / 60
    rgltf.ModelAnimate(&state.animated, state.walk, state.walk_time)
    m: ^SceneModelData = &state.models[SLOT_ADVENTURER]
    if mio.GltfPose(&state.animated, m.vertices) == 0 { return }
    if m.uploaded && scene_drawer.model_pose != nil { scene_drawer.model_pose(SLOT_ADVENTURER, m.vertices) }
}

modelsDestroy :: proc() {
    for &m, slot in state.models {
        for &texture in m.textures { rtex.TextureDestroy(&texture, context.allocator) }
        delete(m.textures)
        if slot == SLOT_ADVENTURER { delete(m.vertices); delete(m.indices); delete(m.parts) }
    }
    rsamples.SampleDestroy(&state.sample)
    if state.has_animation { rgltf.ModelDestroy(&state.animated) }
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, state.texture)
    if state.drawer_ready { scene_drawer.unload() }
    rsamples.SampleDestroy(&state.torus)
    modelsDestroy()
    for pixels in state.hook_pixels { delete(pixels) }
    free(state)
    state = nil
}

update :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    mouse: kit.Vec2 = input.mouse_position
    panel_bottom: f32 = PANEL_Y + f32(len(Row)) * ROW_HEIGHT
    over: bool = !ctx.ui_hover && !(mouse.x < PANEL_X + PANEL_WIDTH + 10 && mouse.y < panel_bottom)
    pressed: bool = kit.MousePressed(input, .LEFT) || kit.MousePressed(input, .RIGHT) || kit.MousePressed(input, .MIDDLE)
    if pressed { state.dragging = over }
    if !(kit.MouseDown(input, .LEFT) || kit.MouseDown(input, .RIGHT) || kit.MouseDown(input, .MIDDLE)) { state.dragging = false }
    // the frame of the press does not turn: its delta is the jump from wherever the mouse was (a script's drag starts there), so the view
    // would depend on the click before it
    if state.dragging && !pressed && (input.mouse_delta.x != 0 || input.mouse_delta.y != 0) {
        if kit.MouseDown(input, .LEFT) {
            rcam.CameraOrbit(&state.camera, -input.mouse_delta.x * 0.01, input.mouse_delta.y * 0.01)
        } else {
            rcam.CameraPan(&state.camera, input.mouse_delta.x / ctx.screen.y, input.mouse_delta.y / ctx.screen.y)
        }
    }
    if over && input.mouse_wheel != 0 { rcam.CameraZoom(&state.camera, 1 - input.mouse_wheel * 0.1) }
    state.camera.pitch = clamp(state.camera.pitch, 0.05, 1.45)
}

// A box turned by `yaw` around the vertical, `size` its edges
yawBox :: proc(center: Vec3, size: Vec3, yaw: f32, color, material: [4]f32) -> rscene.Instance {
    c: f32 = math.cos(yaw)
    s: f32 = math.sin(yaw)
    axes: [3]Vec3 = {Vec3{c, 0, -s} * size.x, Vec3{0, 1, 0} * size.y, Vec3{s, 0, c} * size.z}
    return rscene.InstanceBox(axes, center, color, material)
}

IDENTITY :: [3]Vec3{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}

// The scene of a frame: the same shapes each frame, sorted for the eye
buildScene :: proc(eye: Vec3) {
    scene: ^rscene.Scene = &state.scene
    rscene.SceneClear(scene)
    plain: [4]f32 = rscene.InstanceMaterial(0, 0.55)
    ground_axes: [3]Vec3 = {{40, 0, 0}, {0, 0.5, 0}, {0, 0, 40}}
    rscene.SceneAppend(scene, .CUBE, rscene.InstanceBox(ground_axes, {0, -0.25, 0}, rscene.ColorLinear({0.62, 0.64, 0.66, 1}), rscene.InstanceMaterial(0, 0.9, rscene.GRID_CELL)))
    if state.lamp_box {
        // under the lamp of key L, for the check of its shadows: a box and a sphere that hide the ground from it
        rscene.SceneAppend(scene, .CUBE, yawBox({2.0, 0.45, 2.6}, {0.5, 0.5, 0.5}, 0.3, rscene.ColorLinear({0.7, 0.7, 0.7, 1}), plain))
        rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {2.9, 0.3, 2.0}, 0.3, rscene.ColorLinear({0.7, 0.7, 0.7, 1}), plain))
    }
    // a stack of boxes at the left, turned so the sun grazes their faces
    rscene.SceneAppend(scene, .CUBE, yawBox({-2.6, 0.5, 0.4}, {1, 1, 1}, 0.3, rscene.ColorLinear({0.85, 0.45, 0.25, 1}), plain))
    rscene.SceneAppend(scene, .CUBE, yawBox({-2.5, 1.3, 0.4}, {0.6, 0.6, 0.6}, 0.9, rscene.ColorLinear({0.95, 0.8, 0.3, 1}), plain))
    rscene.SceneAppend(scene, .CUBE, yawBox({-1.2, 0.35, -1.4}, {2.4, 0.7, 0.5}, -0.2, rscene.ColorLinear({0.35, 0.55, 0.85, 1}), plain))
    // spheres: rough, metal, transparent
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {-0.4, 0.6, 1.6}, 0.6, rscene.ColorLinear({0.8, 0.2, 0.2, 1}), rscene.InstanceMaterial(0, 0.8)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {0.9, 0.5, 0.6}, 0.5, rscene.ColorLinear({1.0, 0.78, 0.34, 1}), rscene.InstanceMaterial(1, 0.3)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {3.1, 0.7, 0.9}, 0.7, rscene.ColorLinear({0.3, 0.6, 1.0, 0.4}), rscene.InstanceMaterial(0, 0.1)))
    // capsules: one lying along x, one standing (its local x up) and outlined
    rscene.SceneAppend(scene, .CAPSULE, rscene.InstanceCapsule(IDENTITY, {0.3, 0.3, -0.4}, 0.6, 0.3, rscene.ColorLinear({0.3, 0.75, 0.4, 1}), plain))
    standing: [3]Vec3 = {{0, 1, 0}, {-1, 0, 0}, {0, 0, 1}}
    rscene.SceneAppend(scene, .CAPSULE, rscene.InstanceCapsule(standing, {-1.5, 0.9, 2.2}, 0.5, 0.4, rscene.ColorLinear({0.65, 0.4, 0.85, 1}), plain), highlight = true)
    // a transparent box in front of the torus
    rscene.SceneAppend(scene, .CUBE, yawBox({1.4, 0.4, -0.9}, {0.8, 0.8, 0.8}, 0.5, rscene.ColorLinear({0.4, 0.9, 0.5, 0.5}), plain))
    // the torus of `samples` as world space triangles
    t: ^rsamples.Sample = &state.torus
    torus_color: [4]f32 = rscene.ColorLinear({0.9, 0.9, 0.92, 1})
    torus_material: [4]f32 = rscene.InstanceMaterial(0, 0.35)
    for i := 0; i + 2 < len(t.indices); i += 3 {
        a: Vec3 = t.vertices[t.indices[i]].position * state.torus_scale + state.torus_offset
        b: Vec3 = t.vertices[t.indices[i + 1]].position * state.torus_scale + state.torus_offset
        c: Vec3 = t.vertices[t.indices[i + 2]].position * state.torus_scale + state.torus_offset
        rscene.SceneAppend(scene, .TRIANGLE, rscene.InstanceTriangle(a, b, c, torus_color, torus_material))
    }
    rscene.SceneFinish(scene, eye)
}

// The overlay lines and points and the labels of a frame
buildList :: proc(ctx: ^kit.Context) {
    list: ^rp.List = &state.list
    rp.Begin(list, rp.ViewFromCamera(state.camera, ctx.screen, NEAR, FAR))
    rp.ListOverlays(list, list_overlays[:], state.extras.overlays)
    rp.ListText(list, state.extras.text)
    if state.overlays {
        origin: Vec3 = {-3.6, 0.01, 2.6}
        rp.Arrow(list, origin, origin + {1, 0, 0}, {0.9, 0.2, 0.2, 1})
        rp.Arrow(list, origin, origin + {0, 1, 0}, {0.2, 0.8, 0.3, 1})
        rp.Arrow(list, origin, origin + {0, 0, 1}, {0.25, 0.45, 1, 1})
        // the box of the stack, and a line through the metal sphere that is dashed where the sphere hides it
        rp.Aabb(list, {-3.25, 0, -0.25}, {-1.95, 1.6, 1.05}, {1, 1, 1, 0.9})
        rp.LineEx(list, {0.9, 0.5, -0.6}, {0.9, 0.5, 1.8}, {1, 0.95, 0.2, 1}, rp.LINE_THICKNESS * 1.5, .Pixels, .Dashed)
        rp.PointEx(list, {3.1, 1.6, 0.9}, 8, {1, 0.3, 0.6, 1}, .Pixels, .Dim)
    }
    if state.labels {
        white: rp.Color = {1, 1, 1, 1}
        rp.Text3D(list, {-2.6, 2.4, 0.4}, white, "boxes")
        rp.Text3D(list, {0.9, 1.15, 0.6}, white, "metal")
        rp.Text3D(list, {3.1, 1.8, 0.9}, white, "glass")
        rp.Text3D(list, {-1.5, 2.0, 2.2}, white, "outlined capsule")
        rp.Text3D(list, {2.6, 1.0, -2.2}, white, "torus (samples)")
        rp.Text3D(list, MODEL_TORUS_AT + {0, MODEL_TORUS_WIDTH + 0.3, 0}, white, "textured model")
        rp.Text3D(list, ADVENTURER_AT + {0, ADVENTURER_HEIGHT + 0.3, 0}, white, "glTF model")
    }
}

draw :: proc(ctx: ^kit.Context) {
    basis: rcam.Basis = rcam.CameraBasis(state.camera)
    buildScene(basis.eye)
    buildList(ctx)
    walkStep()
    places: [SCENE_MODELS]SceneModelPlace
    place_count: int
    for m, slot in state.models {
        if !m.uploaded { continue }
        places[place_count] = {slot = slot, transform = m.transform}
        place_count += 1
    }
    view: rscene.View = {eye = basis.eye, right = basis.right, up = basis.up, back = -basis.forward, fov = state.camera.fov, near = NEAR, far = FAR}
    timed: bool = false
    when LAMP_MEASURE {
        if state.measuring {
            state.lamp, state.walk_hold = true, !LAMP_WALK
            timed = rscene.CastMeasureBegin(&state.lamp_measure, &state.lamp_shadow)
        }
    } else {
        timed = state.measuring && rscene.MeasureBegin(&state.measure, &state.settings)
    }
    state.frame = rscene.FrameMake(view, state.settings, &state.sky)
    if LIGHTS_TILES_OFF { state.frame.light_tiles_off = true }
    if state.lamp {
        lamp: rscene.Light = LAMP
        lamp.shadow = state.lamp_shadow
        _ = rscene.FrameLightAdd(&state.frame, lamp)
    }
    for i := 0; i < LIGHTS_STRESS + state.lights_extra; i += 1 {
        // a grid of small lights over the ground, for the measure of the plain loop over many lights
        gx: f32 = f32(i % 8) - 3.5
        gz: f32 = f32(i / 8) - 3.5
        _ = rscene.FrameLightAdd(&state.frame, {position = {gx * 1.2, 0.8, gz * 1.2 + 2}, range = LIGHTS_STRESS_RANGE, color = {1.2, 1.0, 0.8}})
    }
    when LIGHTS_AUDIT {
        @(static) audit_texels: [rscene.SKY_WIDTH * rscene.TILES_ROWS_MAX][4]f32
        @(static) audit_done: bool
        if !audit_done && state.frame.light_count >= rscene.TILES_MIN_LIGHTS {
            audit_done = true
            size: [2]int = {int(ctx.screen.x), int(ctx.screen.y)}
            audit, ok := rscene.LightsAuditRun(state.frame, size.x, size.y, 0, 2, audit_texels[:])
            if ok { rscene.LightsAuditReport(audit, "rendering scene, lights of the stress grid over the ground", size) }
        }
    }
    if kit.KeyPressed(&ctx.input, .L) { state.lamp = !state.lamp }
    if state.drawer_ready {
        list: ^rp.List = &state.list
        inputs: SceneInputs = {
            scene = &state.scene, frame = state.frame, sky = &state.sky, shadow = state.shadow, ao_auto = &state.ao_auto,
            overlays = list.overlays[:list.overlay_count] if list.world else nil,
            labels = list if list.text_gpu else nil,
            outline = state.outline && state.extras.outline,
            models = places[:place_count],
            hook = state.hook,
        }
        if timed {
            // what was queued before is not counted, the GPU work of the render is
            scene_drawer.wait()
            when LAMP_MEASURE { state.lamp_measure.start = time.tick_now() } else { state.measure.start = time.tick_now() }
        }
        native, flipped := scene_drawer.render(inputs, int(ctx.screen.x), int(ctx.screen.y), BACKGROUND)
        if timed {
            scene_drawer.wait()
            when LAMP_MEASURE { rscene.CastMeasureEnd(&state.lamp_measure) } else { rscene.MeasureEnd(&state.measure, int(ctx.screen.x), int(ctx.screen.y)) }
        }
        kit.TextureUnload(ctx, state.texture)
        state.texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, state.texture, {0, 0, ctx.screen.x, ctx.screen.y})
        state.drawn += 1
    }
    // what the drawer did not take: lines and labels on the screen
    rpkit.Draw(ctx, &state.list)
    drawPanel(ctx)
}

yes :: proc(b: bool) -> string { return "yes" if b else "no" }

drawPanel :: proc(ctx: ^kit.Context) {
    rows: f32 = f32(len(Row))
    kit.DrawRect(ctx, {PANEL_X - 10, PANEL_Y - 50, PANEL_WIDTH + 20, rows * ROW_HEIGHT + 60}, {240, 242, 245, 225})
    kit.DrawText(ctx, "Scene", {PANEL_X, PANEL_Y - 42}, 22, kit.BLACK)
    name: string = scene_drawer.name if state.drawer_ready else "no GPU scene drawer"
    kit.DrawText(ctx, name, {PANEL_X + 80, PANEL_Y - 36}, 14, kit.DARK_GRAY)
    s: ^rscene.Settings = &state.settings
    kit.Toggle(ctx, rowRect(.SKY), "Sky light", &s.ibl)
    kit.Toggle(ctx, rowRect(.AO), "Ambient occlusion", &s.ao)
    if kit.Button(ctx, rowRect(.SHADOWS), fmt.tprintf("Shadows: %v", state.shadow)) {
        state.shadow = rscene.ShadowMode((int(state.shadow) + 1) % len(rscene.ShadowMode))
    }
    if kit.Button(ctx, rowRect(.AO_RESOLUTION), fmt.tprintf("AO resolution: %v", s.ao_resolution)) {
        s.ao_resolution = rscene.AoResolution((int(s.ao_resolution) + 1) % len(rscene.AoResolution))
    }
    kit.Toggle(ctx, rowRect(.FLOAT_TARGET), "Float target, tone map", &s.float_target)
    kit.Toggle(ctx, rowRect(.MSAA), "Multisampling (4x)", &s.msaa)
    kit.Toggle(ctx, rowRect(.OVERLAYS), "Overlay lines", &state.overlays)
    kit.Toggle(ctx, rowRect(.LABELS), "Labels", &state.labels)
    kit.Toggle(ctx, rowRect(.OUTLINE), "Outline", &state.outline)
    if state.drawer_ready {
        half: bool = scene_drawer.occlusion_half != nil && scene_drawer.occlusion_half()
        kit.DrawText(ctx, fmt.tprintf("%d instances, %d of them torus triangles. AO %s. Left button turns, right or middle button moves, wheel zooms.",
            rscene.SceneCount(&state.scene), len(state.torus.indices) / 3, "at half resolution" if half else "at full resolution"),
            {PANEL_X, ctx.screen.y - 28}, 16, kit.BLACK)
    }
}

ready :: proc() -> bool { return state.drawer_ready }

// The drawer's picture into `state.hook_pixels[i]` (made at the screen's size); false without a read
// The lamp of key L: a warm point light over the ground, reaching 2.5 world units
LAMP :: rscene.Light{position = {2.0, 1.1, 2.6}, range = 2.5, color = {24.0, 12.0, 4.0}}
LAMP_NEAR :: Vec3{2.0, 0.0, 2.6}   // on the ground under it
LAMP_FAR :: Vec3{-2.6, 0.5, 0.4}   // the orange box, beyond its range

hookRead :: proc(ctx: ^kit.Context, i: int) -> bool {
    if scene_drawer.read == nil { return false }
    size: int = int(ctx.screen.x) * int(ctx.screen.y) * 4
    if len(state.hook_pixels[i]) != size {
        delete(state.hook_pixels[i])
        state.hook_pixels[i] = make([]u8, size)
    }
    return scene_drawer.read(state.hook_pixels[i])
}

// The colour at the screen point of `p` in a picture read by `hookRead`
hookPixel :: proc(ctx: ^kit.Context, pixels: []u8, p: Vec3) -> [3]int {
    // the drawer's own projection of the frame (rp.ViewToScreen is the kit's screen list, another convention)
    v: [4]f32 = state.frame.view * [4]f32{p.x, p.y, p.z, 1}
    f: f32 = 1 / math.tan(state.frame.fov_degrees * math.RAD_PER_DEG * 0.5)
    aspect: f32 = ctx.screen.x / ctx.screen.y
    ndc: [2]f32 = {f / aspect * v.x / -v.z, f * v.y / -v.z}
    width: int = int(ctx.screen.x)
    x: int = clamp(int((ndc.x + 1) * 0.5 * ctx.screen.x), 0, width - 1)
    y: int = clamp(int((1 - ndc.y) * 0.5 * ctx.screen.y), 0, int(ctx.screen.y) - 1)
    i: int = (y * width + x) * 4
    return {int(pixels[i]), int(pixels[i + 1]), int(pixels[i + 2])}
}

// The markers of the hook against the picture without them: the cube shows its own colour, the translucent box tints what is behind it
// toward blue, and the twins under the ground leave their pixels as they were (the depth test against the shapes)
hookShows :: proc(ctx: ^kit.Context) -> bool {
    off: []u8 = state.hook_pixels[0]
    on: []u8 = state.hook_pixels[1]
    cube_off, cube_on := hookPixel(ctx, off, HOOK_CUBE), hookPixel(ctx, on, HOOK_CUBE)
    pane_off, pane_on := hookPixel(ctx, off, HOOK_PANE), hookPixel(ctx, on, HOOK_PANE)
    hidden_cube_off, hidden_cube_on := hookPixel(ctx, off, HOOK_CUBE_HIDDEN), hookPixel(ctx, on, HOOK_CUBE_HIDDEN)
    hidden_pane_off, hidden_pane_on := hookPixel(ctx, off, HOOK_PANE_HIDDEN), hookPixel(ctx, on, HOOK_PANE_HIDDEN)
    far :: proc(a, b: [3]int) -> int { return max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) }
    fmt.printfln("[DEMO TEST] hook: cube %v -> %v, translucent box %v -> %v, hidden cube %v -> %v, hidden box %v -> %v",
        cube_off, cube_on, pane_off, pane_on, hidden_cube_off, hidden_cube_on, hidden_pane_off, hidden_pane_on)
    magenta: bool = cube_on.r > cube_on.g + 80 && cube_on.b > cube_on.g + 80 && far(cube_on, cube_off) > 40
    tinted: bool = pane_on.b - pane_on.r > pane_off.b - pane_off.r + 8 && far(pane_on, pane_off) > 15
    return magenta && tinted && far(hidden_cube_on, hidden_cube_off) <= 6 && far(hidden_pane_on, hidden_pane_off) <= 6
}

script: []kit.Step = {
    kit.Wait(5),
    // a shader that does not compile would leave the window empty unseen
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_drawer.init == nil || state.drawer_ready }, "an installed scene drawer started (its shaders compiled)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for kind in rscene.Kind {
            opaque, _ := rscene.SceneInstances(&state.scene, kind)
            if len(opaque) == 0 { return false }
        }
        _, clear_spheres := rscene.SceneInstances(&state.scene, .SPHERE)
        _, clear_cubes := rscene.SceneInstances(&state.scene, .CUBE)
        triangles, _ := rscene.SceneInstances(&state.scene, .TRIANGLE)
        return state.scene.dropped == 0 && len(clear_spheres) == 1 && len(clear_cubes) == 1 && len(triangles) == len(state.torus.indices) / 3
    }, "the scene holds every kind, the transparent ones apart, and every triangle of the torus"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rscene.SceneHighlightAny(&state.scene) }, "the standing capsule is highlighted"),
    // stored pictures: ambient occlusion at full resolution whatever the GPU measures, no dither (a dithered PNG is about four times larger)
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        ok: bool = state.settings.dither && state.settings.ao_resolution == .AUTO
        state.settings.ao_resolution = .FULL
        state.settings.dither = false
        return ok
    }, "the tone map dithers and the AO resolution is chosen by measuring, by default; the pictures take full resolution and no dither"),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || state.drawn > 30 }, "the drawer draws every frame"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.tone_mapped == nil || scene_drawer.tone_mapped() }, "the scene is tone mapped once from a float target"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.multisampled == nil || scene_drawer.multisampled() }, "the float target is multisampled"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.prepassed == nil || scene_drawer.prepassed() }, "the opaque cubes and triangles go depth only into the samples first"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.occlusion == nil || scene_drawer.occlusion() }, "the ambient occlusion is made"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.occlusion_half == nil || !scene_drawer.occlusion_half() }, "at full resolution when FULL is asked"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || !state.extras.overlays || (state.list.world && state.list.overlay_count >= 6) }, "the lines and points go to the drawer in world space"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || !state.extras.text || (state.list.text_gpu && state.list.label_count == 7) }, "the labels go to the drawer"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !ready() || scene_drawer.model_upload == nil || (state.models[SLOT_TORUS].uploaded && state.models[SLOT_ADVENTURER].uploaded)
    }, "the textured torus and the glTF model are uploaded into the drawer's slots"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.has_animation && state.walk_time > 0.5 }, "the glTF model walks (posed every frame)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.extras.overlays || state.list.line_count > 0 }, "without overlays in the drawer the kit draws the lines on the screen"),
    kit.Capture("scene_default"),
    // the flat ambient: no sky light, no ambient occlusion
    kit.Click(rowCenter(.SKY)),
    kit.Click(rowCenter(.AO)),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.settings.ibl && !state.settings.ao && state.frame.sun.w == rscene.FLAT_AMBIENT }, "the switches turn the sky light off (the flat ambient) and the ambient occlusion"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.occlusion == nil || !scene_drawer.occlusion() }, "no ambient occlusion is made when it is off"),
    kit.Capture("scene_flat"),
    kit.Click(rowCenter(.SKY)),
    kit.Click(rowCenter(.AO)),
    // shadows off, then simple, then cascaded again
    kit.Click(rowCenter(.SHADOWS)),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.shadow == .OFF }, "the shadow button goes from cascaded to off"),
    kit.Click(rowCenter(.SHADOWS)),
    kit.Click(rowCenter(.SHADOWS)),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.shadow == .CASCADED }, "and through simple back to cascaded"),
    // without multisampling and without the float target
    kit.Click(rowCenter(.MSAA)),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.multisampled == nil || !scene_drawer.multisampled() }, "the multisampling switch takes the samples away"),
    kit.Click(rowCenter(.FLOAT_TARGET)),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.tone_mapped == nil || !scene_drawer.tone_mapped() }, "without the float target the shapes tone map per fragment"),
    kit.Click(rowCenter(.MSAA)),
    kit.Click(rowCenter(.FLOAT_TARGET)),
    // the extras off
    kit.Click(rowCenter(.OVERLAYS)),
    kit.Click(rowCenter(.LABELS)),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.list.overlay_count == 0 && state.list.line_count == 0 && state.list.label_count == 0 }, "the overlay and label switches empty the list"),
    kit.Click(rowCenter(.OVERLAYS)),
    kit.Click(rowCenter(.LABELS)),
    // the AO resolution: HALF, AUTO (it times the passes and decides), FULL again, through the panel's button
    kit.Click(rowCenter(.AO_RESOLUTION)),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.settings.ao_resolution == .HALF && (!ready() || scene_drawer.occlusion_half == nil || (scene_drawer.occlusion() && scene_drawer.occlusion_half()))
    }, "the ambient occlusion is made at half resolution when HALF is asked"),
    kit.Click(rowCenter(.AO_RESOLUTION)),
    kit.Wait(rlight.GTAO_AUTO_WARM + rlight.GTAO_AUTO_SAMPLES + 5),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.settings.ao_resolution == .AUTO && (!ready() || scene_drawer.occlusion == nil || state.ao_auto.decided)
    }, "AUTO has timed the passes and decided"),
    kit.Click(rowCenter(.AO_RESOLUTION)),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.settings.ao_resolution == .FULL && (!ready() || scene_drawer.occlusion_half == nil || !scene_drawer.occlusion_half())
    }, "and FULL again"),
    // the caller's own draws inside the scene: the markers through the hook, after the opaque and after the transparent shapes
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.read == nil || hookRead(ctx, 0) }, "the drawer's picture without the markers is read"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.hook = true; scene_hook_seen = {}; return true }, "the markers are drawn through the drawer's hook"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || (scene_hook_seen.opaque && scene_hook_seen.transparent) }, "the hook is called after the opaque and after the transparent shapes"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return !ready() || ((scene_drawer.tone_mapped == nil || scene_hook_seen.linear) && (scene_drawer.occlusion == nil || scene_hook_seen.depth))
    }, "it draws into the float target and is handed the scene's linear depth"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.read == nil || (hookRead(ctx, 1) && hookShows(ctx)) }, "its cube shows, its translucent box tints the scene, the twins under the ground stay hidden"),
    kit.Capture("scene_hook"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.hook = false; return true }, "the markers are taken away"),
    kit.Wait(2),
    // the local lights: the lamp lights the ground under it and nothing beyond its range
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.read == nil || hookRead(ctx, 2) }, "the picture without the lamp is read"),
    kit.Tap(.L),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !ready() || scene_drawer.read == nil { return true }
        if !hookRead(ctx, 3) { return false }
        near_off, near_on := hookPixel(ctx, state.hook_pixels[2], LAMP_NEAR), hookPixel(ctx, state.hook_pixels[3], LAMP_NEAR)
        far_off, far_on := hookPixel(ctx, state.hook_pixels[2], LAMP_FAR), hookPixel(ctx, state.hook_pixels[3], LAMP_FAR)
        fmt.printfln("[DEMO TEST] lamp: ground under it %v -> %v, beyond its range %v -> %v", near_off, near_on, far_off, far_on)
        return near_on.r > near_off.r + 25 && near_on.r > near_on.b && abs(far_on.r - far_off.r) + abs(far_on.g - far_off.g) + abs(far_on.b - far_off.b) <= 6
    }, "the lamp lights the ground under it, warm, and leaves what is beyond its range as it was"),
    kit.Capture("scene_lamp"),
    kit.Wait(1),
    // the lamp's shadows: the same view with them darkens what a shape hides from the lamp and lights nothing more
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp_box = true; state.walk_hold = true; return true }, "a box and a sphere stand under the lamp"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.read == nil || hookRead(ctx, 3) }, "the picture with the lamp and the shapes is read"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp_shadow = true; return true }, "the lamp asks for shadows"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !ready() || scene_drawer.read == nil || scene_drawer.light_shadows == nil || !scene_drawer.light_shadows() { return true }
        if !hookRead(ctx, 6) { return false }
        darker, lighter: int
        a, b: []u8 = state.hook_pixels[3], state.hook_pixels[6]
        for i in 0 ..< len(a) {
            if int(b[i]) < int(a[i]) - 6 { darker += 1 }
            if int(b[i]) > int(a[i]) + 2 { lighter += 1 }
        }
        fmt.printfln("[DEMO TEST] lamp shadow: %v bytes darker, %v lighter than without", darker, lighter)
        return darker > 300 && lighter <= darker / 50
    }, "the lamp's shadows darken what the shapes hide from it"),
    kit.Wait(2),
    kit.Capture("scene_lamp_shadow"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp_shadow = false; state.lamp_box = false; state.walk_hold = false; return true }, "the lamp's shadows and shapes are taken away"),
    kit.Wait(2),
    // a model in the lamp's light: the Adventurer stands under it, the lamp's shadows darken the ground behind him and the side he turns away
    kit.Check(proc(ctx: ^kit.Context) -> bool { moveAdventurer(ADVENTURER_BY_LAMP); state.walk_hold = true; return true }, "the Adventurer stands by the lamp"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.read == nil || hookRead(ctx, 3) }, "the picture with the Adventurer by the lamp is read"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp_shadow = true; return true }, "the lamp asks for shadows"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !ready() || scene_drawer.read == nil || scene_drawer.light_shadows == nil || !scene_drawer.light_shadows() { return true }
        if !hookRead(ctx, 6) { return false }
        darker, lighter: int
        a, b: []u8 = state.hook_pixels[3], state.hook_pixels[6]
        for i in 0 ..< len(a) {
            if int(b[i]) < int(a[i]) - 6 { darker += 1 }
            if int(b[i]) > int(a[i]) + 2 { lighter += 1 }
        }
        fmt.printfln("[DEMO TEST] model lamp shadow: %v bytes darker, %v lighter than without", darker, lighter)
        return darker > 300 && lighter <= darker / 50
    }, "the lamp's shadows darken the ground and the Adventurer by the lamp"),
    kit.Wait(2),
    kit.Capture("scene_lamp_model"),
    kit.Wait(1),
    // nothing moved: the views of the frame before stay; a model that moves makes them again, then they stay again
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !ready() || scene_drawer.light_views == nil || !scene_drawer.light_shadows() { return true }
        drawn: int = scene_drawer.light_views()
        fmt.printfln("[DEMO TEST] light views drawn while still: %v", drawn)
        moveAdventurer({0.1, 0, 0})
        return drawn == 0
    }, "a still scene draws no light views again"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !ready() || scene_drawer.light_views == nil || !scene_drawer.light_shadows() { return true }
        drawn: int = scene_drawer.light_views()
        fmt.printfln("[DEMO TEST] light views drawn after a move: %v", drawn)
        moveAdventurer({-0.1, 0, 0})
        return drawn > 0
    }, "a moved model draws the light views again"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !ready() || scene_drawer.light_views == nil || !scene_drawer.light_shadows() { return true }
        return scene_drawer.light_views() == 0
    }, "and a still scene again keeps them"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp_shadow = false; moveAdventurer(-ADVENTURER_BY_LAMP); state.walk_hold = false; return true }, "the Adventurer goes back"),
    kit.Wait(2),
    kit.Tap(.L),
    kit.Wait(2),
    // many lights: the picture with the screen tiles equals the one of the plain loop over every light
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lights_extra = 24; state.walk_hold = true; state.settings.light_tiles_off = false; return true }, "24 small lights are added with the tiles on"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ready() || scene_drawer.read == nil || hookRead(ctx, 4) }, "the picture with the tiles is read"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.settings.light_tiles_off = true; return true }, "the tiles are switched off"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !ready() || scene_drawer.read == nil { return true }
        if !hookRead(ctx, 5) { return false }
        differ, lit: int
        a, b, c: []u8 = state.hook_pixels[4], state.hook_pixels[5], state.hook_pixels[2]
        for i in 0 ..< len(a) {
            if abs(int(a[i]) - int(b[i])) > 1 { differ += 1 }
            if abs(int(a[i]) - int(c[i])) > 8 { lit += 1 }
        }
        fmt.printfln("[DEMO TEST] light tiles: %v of %v bytes differ from the plain loop, %v differ from no lights", differ, len(a), lit)
        return lit > len(a) / 100 && differ <= len(a) / 2000
    }, "the lights change the picture, and the screen tiles give the picture of the plain loop"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lights_extra = 0; state.walk_hold = false; state.settings.light_tiles_off = false; return true }, "the extra lights are taken away"),
    kit.Wait(2),
    // the camera turns with the left button
    kit.Drag({760, 400}, {900, 380}, 20),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.camera.yaw < 0.4 }, "a drag with the left button turns the camera"),
    kit.Capture("scene_turned"),
}

// The measure (rendering/scene measure.odin) on this scene: the warm frames run the defaults (AUTO decides the AO resolution), then the cases
measure_script_lamp: []kit.Step = {
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ready() && scene_drawer.wait != nil }, "the scene drawer started and can wait for the GPU"),
    kit.Wait(rscene.CAST_WARM),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.measuring = true; return true }, "the measure starts"),
    kit.Wait(rscene.CAST_FRAMES + 2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.measuring = false
        rscene.CastMeasureReport(&state.lamp_measure, "rendering scene, a lamp with the Adventurer walking" if LAMP_WALK else "rendering scene, a lamp with everything still", scene_drawer.name, {int(ctx.screen.x), int(ctx.screen.y)}, "lamp without shadows", "lamp with shadows")
        return rscene.CastMeasureDone(&state.lamp_measure)
    }, "both cases were timed and the medians are printed"),
}

measure_script: []kit.Step = {
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ready() && scene_drawer.wait != nil }, "the scene drawer started and can wait for the GPU"),
    kit.Wait(rscene.MEASURE_WARM),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rscene.MeasureReportAuto(state.ao_auto)
        state.measuring = true
        return true
    }, "the measure starts"),
    kit.Wait(rscene.MEASURE_FRAMES + 2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rscene.MeasureReport(&state.measure, "rendering scene", scene_drawer.name)
        state.measuring = false
        state.settings = rscene.SETTINGS_DEFAULT
        return rscene.MeasureDone(&state.measure)
    }, "every case was timed and the medians are printed"),
}
