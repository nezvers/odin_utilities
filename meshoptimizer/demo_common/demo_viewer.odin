#+private file
package demo_common

// A viewer for 3D models with the optimizations of meshoptimizer: open a .obj, .gltf or .glb with the file browser (or drop it on the window), choose what to run
// in the panel, and look at the original and the result side by side with the same orbit camera (left button turns, right or middle button moves, wheel zooms).
// The meshes are drawn by the software renderer of `rendering/software` into two pictures, so every framework shows them the same and no 3D layer is needed.

import "base:runtime"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:time"
import fb "../../file_browser"
import ui "../../immediate_ui"
import ui_default "../../immediate_ui/default_style"
import ui_kit "../../immediate_ui/kit"
import kit "../../demo_kit"
import mo ".."
import mio "../mesh_io"
import rcam "../../rendering/camera"
import rsoft "../../rendering/software"
import rtex "../../rendering/texture"

@(private = "package")
demo_viewer: kit.Demo = {
    name = "viewer",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

// The biggest mesh that can be opened; a bigger one is refused with a message
MAX_VERTICES :: 400_000
MAX_INDICES :: 1_500_000
MAX_PARTS :: 256                         // materials (glTF primitives) of a model; more are merged into the last one
FILE_CAPACITY :: 48 * 1024 * 1024
VIEW_WIDTH :: 450
BIG_WIDTH :: 2 * VIEW_WIDTH + 10         // one view as wide as both
VIEW_HEIGHT :: 520
PANEL_WIDTH :: 340

MODEL_FILTERS: [2]fb.Filter = {{name = "3D models (obj, gltf, glb)", extensions = {"obj", "gltf", "glb"}}, {name = "All files"}}
SAVE_GLB_FILTERS: [1]fb.Filter = {{name = "glTF binary (glb)", extensions = {"glb"}}}
SAVE_OBJ_FILTERS: [1]fb.Filter = {{name = "Wavefront OBJ", extensions = {"obj"}}}

// a widget as wide as the panel
wide :: proc() -> ui.Size { return {width = ui.Grow()} }

LAYOUTS: [3]string = {"Both", "Original", "Optimized"}
COLOR_MODES: [3]string = {"Shaded", "Triangles", "Normals"}

State :: struct {
    storage: ui.Storage(1024, 2048, 256, 16384),
    ctx: ui.Context,
    painter: ui_default.Painter,
    style: ui.Style,

    io: fb.Io,
    browser: fb.FileBrowser,
    entries: [256]fb.Entry,
    names: [16384]u8,
    fs: fb.MemoryFs,                        // the files of a scripted run
    fs_files: [16]fb.MemoryFile,
    fs_storage: [8 * 1024 * 1024]u8,
    file_bytes: []u8,                       // the file as it is read (heap, once)
    save_bytes: []u8,                       // what a save writes, kept until the browser has it
    drop_path: [kit.DROP_PATH_MAX]u8,

    source_vertices: []mo.Vertex,           // the model as it was loaded
    source_indices: []u32,
    source_count: int,
    source_parts: [MAX_PARTS]mo.Part,       // the materials of the model (none for an OBJ file)
    source_part_count: int,
    images: []mio.Image,                    // the textures of the parts, carried to the saved .glb
    image_textures: []rtex.Texture,           // the same decoded for drawing (an empty one when the format is not read)
    out_parts: [MAX_PARTS]mo.Part,
    out_part_count: int,
    source_index_count: int,
    out_vertices: []mo.Vertex,              // what the chain made of it
    out_indices: []u32,
    result: mo.Result,
    optimize_milliseconds: f64,
    compression: [2]mo.Compression,         // original, optimized
    meshlets: [2]mo.Meshlets,
    projected: []rsoft.Projected,
    tangents: [][2]rcam.Vec3,                 // the frames of the vertices for the normal maps (see rsoft.RenderParts)

    model_name: [128]u8,
    model_name_length: int,
    notice: [200]u8,
    notice_length: int,

    settings: mo.Settings,
    lock_border, prune, regularize, permissive: bool,
    dirty: bool,                            // the chain has to run again
    view_dirty: [2]bool,
    use_gpu: bool,                          // the views come from the GPU renderer of the framework (gpu_drawer), when it has one
    gpu_stale: [2]bool,                     // the mesh of a view changed since it was uploaded
    gpu_ready: [2]bool,                     // a view has its mesh on the GPU
    camera: rcam.Camera,
    style_view: rsoft.Style,
    color_mode: int,
    layout: int,                            // 0 both views, 1 the original alone, 2 the optimized alone
    view_rects: [2]ui.Rect,
    targets: [2]rsoft.Target,
    target_pixels: [2][]u8,
    target_depth: [2][]f32,
    textures: [2]kit.Texture,
    dragging: bool,
    runs: int,                              // how often the chain ran (a test counts it)
    loads: int,
}

state: ^State
last_frame: ^kit.Context

init :: proc(ctx: ^kit.Context) {
    state = new(State)
    ui_kit.PainterInit(&state.painter)
    state.style = ui_default.StyleMake()
    ui.UiInit(&state.ctx, &state.storage, ui_default.Measure, &state.painter)
    ctx.background = {17, 19, 21, 255}

    state.file_bytes = make([]u8, FILE_CAPACITY)
    state.source_vertices = make([]mo.Vertex, MAX_VERTICES)
    state.source_indices = make([]u32, MAX_INDICES)
    state.out_vertices = make([]mo.Vertex, MAX_VERTICES)
    state.out_indices = make([]u32, MAX_INDICES)
    state.projected = make([]rsoft.Projected, MAX_VERTICES)
    state.tangents = make([][2]rcam.Vec3, MAX_VERTICES)
    for i in 0 ..< 2 {
        pixel_bytes, depth_bytes := rsoft.TargetBytes(BIG_WIDTH, VIEW_HEIGHT)
        state.target_pixels[i] = make([]u8, pixel_bytes)
        state.target_depth[i] = make([]f32, depth_bytes / size_of(f32))
        state.targets[i] = {width = VIEW_WIDTH, height = VIEW_HEIGHT, pixels = state.target_pixels[i], depth = state.target_depth[i]}
    }

    state.settings = mo.SETTINGS_DEFAULT
    state.settings.simplify_ratio = 0.25
    state.permissive = true
    state.camera = rcam.CAMERA_DEFAULT
    state.style_view = {smooth = true, normal_map = true, emissive_occlusion = true}

    memory: bool = ctx.backend.headless || kit.DEMO_TEST
    if memory {
        fb.MemoryFsInit(&state.fs, state.fs_files[:], state.fs_storage[:])
        torus_vertices, torus_indices := torus(context.temp_allocator)
        fb.MemoryFsAdd(&state.fs, "/demo/models/torus.obj", mio.MeshSaveObj(torus_vertices, torus_indices, context.temp_allocator))
        fb.MemoryFsAdd(&state.fs, "/demo/models/notes.txt", []u8{'h', 'i'})
        fb.MemoryFsAdd(&state.fs, "/demo/models/checker.glb", texturedTorus(context.temp_allocator))
        fb.MemoryFsAdd(&state.fs, "/demo/models/bumpy.glb", bumpyTorus(context.temp_allocator))
        fb.MemoryFsAdd(&state.fs, "/demo/models/leafy.glb", leafyTorus(context.temp_allocator))
        fb.MemoryFsAdd(&state.fs, "/demo/models/glowing.glb", glowingTorus(context.temp_allocator))
        fb.MemoryFsDirectory(&state.fs, "/demo/saved")
        state.io = fb.IoMemory(&state.fs)
    } else {
        state.io = fb.IoPlatform()
    }
    fb.FileBrowserInit(&state.browser, state.io, state.entries[:], state.names[:])
    if memory { fb.FileBrowserSetDirectories(&state.browser, "/demo/models", "/demo/saved") }

    // something to look at from the start: a torus made here (40 thousand triangles, every vertex shared)
    vertices, indices := torus(context.temp_allocator)
    setModel("torus (generated)", vertices, indices)
    free_all(context.temp_allocator)
}

finit :: proc(ctx: ^kit.Context) {
    for texture in state.textures { kit.TextureUnload(ctx, texture) }
    for i in 0 ..< 2 { if state.gpu_ready[i] { gpu_drawer.unload(i) } }
    delete(state.file_bytes)
    delete(state.save_bytes)
    dropImages()
    delete(state.source_vertices)
    delete(state.source_indices)
    delete(state.out_vertices)
    delete(state.out_indices)
    delete(state.projected)
    delete(state.tangents)
    for i in 0 ..< 2 {
        delete(state.target_pixels[i])
        delete(state.target_depth[i])
    }
    free(state)
    state = nil
}

// A .glb with the torus and a checker board as its base color texture (a PNG made here), for the script that opens a textured model
texturedTorus :: proc(allocator: runtime.Allocator) -> []u8 {
    cells: [16 * 16][4]u8
    for y in 0 ..< 16 {
        for x in 0 ..< 16 {
            even: bool = (x / 2 + y / 2) % 2 == 0
            cells[y * 16 + x] = {230, 140, 40, 255} if even else {40, 90, 200, 255}
        }
    }
    img, pixels_ok := image.pixels_to_image(cells[:], 16, 16)
    assert(pixels_ok)
    png_bytes: [dynamic]u8
    defer delete(png_bytes)
    assert(png.save_to_buffer(&png_bytes, &img) == nil)
    vertices, indices := torus(allocator)
    // the checker repeats: the uvs of the torus run 0..1 once around, so they are scaled to show the cells
    for &v in vertices { v.uv *= {12, 6} }
    parts: [1]mo.Part = {{index_offset = 0, index_count = len(indices), color = {1, 1, 1, 1}, image = 1}}
    images: [1]mio.Image = {{mime_type = "image/png", data = png_bytes[:]}}
    return mio.MeshSaveGlbModel(vertices, indices, parts[:], images[:], allocator)
}

// The textured torus with a normal map of stripes that tilt the normal to the two sides (the GPU and the software picture have to agree on it)
bumpyTorus :: proc(allocator: runtime.Allocator) -> []u8 {
    colors: [16 * 16][4]u8
    bumps: [16 * 16][4]u8
    for y in 0 ..< 16 {
        for x in 0 ..< 16 {
            even: bool = (x / 2 + y / 2) % 2 == 0
            colors[y * 16 + x] = {230, 140, 40, 255} if even else {40, 90, 200, 255}
            bumps[y * 16 + x] = {217, 128, 180, 255} if (x / 2) % 2 == 0 else {38, 128, 180, 255}
        }
    }
    color_png: [dynamic]u8
    bump_png: [dynamic]u8
    defer delete(color_png)
    defer delete(bump_png)
    color_image, color_ok := image.pixels_to_image(colors[:], 16, 16)
    bump_image, bump_ok := image.pixels_to_image(bumps[:], 16, 16)
    assert(color_ok && bump_ok)
    assert(png.save_to_buffer(&color_png, &color_image) == nil)
    assert(png.save_to_buffer(&bump_png, &bump_image) == nil)
    vertices, indices := torus(allocator)
    for &v in vertices { v.uv *= {12, 6} }
    parts: [1]mo.Part = {{index_offset = 0, index_count = len(indices), color = {1, 1, 1, 1}, image = 1}}
    parts[0].maps[.Normal] = 2
    images: [2]mio.Image = {{mime_type = "image/png", data = color_png[:]}, {mime_type = "image/png", data = bump_png[:]}}
    return mio.MeshSaveGlbModel(vertices, indices, parts[:], images[:], allocator)
}

// The torus with a texture whose cells are opaque or clear and an alpha mode of Mask: a renderer that cuts the clear cells out shows the background through them
leafyTorus :: proc(allocator: runtime.Allocator) -> []u8 {
    colors: [16 * 16][4]u8
    for y in 0 ..< 16 {
        for x in 0 ..< 16 { colors[y * 16 + x] = {60, 180, 70, 255} if (x / 4 + y / 4) % 2 == 0 else {60, 180, 70, 0} }
    }
    color_png: [dynamic]u8
    defer delete(color_png)
    color_image, color_ok := image.pixels_to_image(colors[:], 16, 16)
    assert(color_ok)
    assert(png.save_to_buffer(&color_png, &color_image) == nil)
    vertices, indices := torus(allocator)
    for &v in vertices { v.uv *= {12, 6} }
    parts: [1]mo.Part = {{index_offset = 0, index_count = len(indices), color = {1, 1, 1, 1}, image = 1, alpha_mode = .Mask, alpha_cutoff = 0.5}}
    images: [1]mio.Image = {{mime_type = "image/png", data = color_png[:]}}
    return mio.MeshSaveGlbModel(vertices, indices, parts[:], images[:], allocator)
}

// A dark torus whose stripes glow (an emissive map and factor) and whose other stripes are darker in the ambient light (an occlusion map)
glowingTorus :: proc(allocator: runtime.Allocator) -> []u8 {
    glow: [16 * 16][4]u8
    occlusion: [16 * 16][4]u8
    for y in 0 ..< 16 {
        for x in 0 ..< 16 {
            glow[y * 16 + x] = {0, 255, 120, 255} if (x / 4) % 2 == 0 else {0, 0, 0, 255}
            occlusion[y * 16 + x] = {255, 255, 255, 255} if (y / 4) % 2 == 0 else {30, 30, 30, 255}
        }
    }
    glow_png: [dynamic]u8
    occlusion_png: [dynamic]u8
    defer delete(glow_png)
    defer delete(occlusion_png)
    glow_image, glow_ok := image.pixels_to_image(glow[:], 16, 16)
    occlusion_image, occlusion_ok := image.pixels_to_image(occlusion[:], 16, 16)
    assert(glow_ok && occlusion_ok)
    assert(png.save_to_buffer(&glow_png, &glow_image) == nil)
    assert(png.save_to_buffer(&occlusion_png, &occlusion_image) == nil)
    vertices, indices := torus(allocator)
    for &v in vertices { v.uv *= {12, 6} }
    parts: [1]mo.Part = {{index_offset = 0, index_count = len(indices), color = {0.3, 0.3, 0.3, 1}, emissive = {1, 1, 1}, occlusion_strength = 1}}
    parts[0].maps[.Emissive] = 1
    parts[0].maps[.Occlusion] = 2
    images: [2]mio.Image = {{mime_type = "image/png", data = glow_png[:]}, {mime_type = "image/png", data = occlusion_png[:]}}
    return mio.MeshSaveGlbModel(vertices, indices, parts[:], images[:], allocator)
}

// A torus of 200 x 100 quads
torus :: proc(allocator := context.allocator) -> (vertices: []mo.Vertex, indices: []u32) {
    major, minor: int = 200, 100
    vertices = make([]mo.Vertex, major * minor, allocator)
    indices = make([]u32, major * minor * 6, allocator)
    for i in 0 ..< major {
        a: f32 = f32(i) / f32(major) * 2 * math.PI
        for j in 0 ..< minor {
            b: f32 = f32(j) / f32(minor) * 2 * math.PI
            ring: f32 = 1 + 0.35 * math.cos(b)
            vertices[i * minor + j] = {
                position = {ring * math.cos(a), 0.35 * math.sin(b), ring * math.sin(a)},
                normal = {math.cos(b) * math.cos(a), math.sin(b), math.cos(b) * math.sin(a)},
                uv = {f32(i) / f32(major), f32(j) / f32(minor)},
            }
        }
    }
    at: int
    for i in 0 ..< major {
        for j in 0 ..< minor {
            i1, j1: int = (i + 1) % major, (j + 1) % minor
            v00, v01, v10, v11: u32 = u32(i * minor + j), u32(i * minor + j1), u32(i1 * minor + j), u32(i1 * minor + j1)
            indices[at], indices[at + 1], indices[at + 2], indices[at + 3], indices[at + 4], indices[at + 5] = v00, v10, v01, v01, v10, v11
            at += 6
        }
    }
    return
}

// ------------------------------------------------------------------------------------------------------------------------
// Models

say :: proc(format: string, args: ..any) {
    state.notice_length = len(fmt.bprintf(state.notice[:], format, ..args))
}

// Frees the images of the model that is looked at
dropImages :: proc() {
    for image in state.images { delete(image.mime_type); delete(image.data) }
    delete(state.images)
    state.images = nil
    for &texture in state.image_textures { rtex.TextureDestroy(&texture, context.allocator) }
    delete(state.image_textures)
    state.image_textures = nil
}

// Takes a mesh as the model that is looked at (copied into the fixed buffers); false when it does not fit
setModel :: proc(name: string, vertices: []mo.Vertex, indices: []u32, parts: []mo.Part = nil) -> bool {
    if len(vertices) > MAX_VERTICES || len(indices) > MAX_INDICES || len(parts) > MAX_PARTS {
        say("%s is too big: %d vertices and %d triangles (the limits are %d and %d)", name, len(vertices), len(indices) / 3, MAX_VERTICES, MAX_INDICES / 3)
        return false
    }
    copy(state.source_vertices, vertices)
    copy(state.source_indices, indices)
    state.source_count = len(vertices)
    state.source_index_count = len(indices)
    dropImages()                            // those of the model before
    copy(state.source_parts[:], parts)
    state.source_part_count = len(parts)
    state.model_name_length = copy(state.model_name[:], name)
    state.notice_length = 0
    lo, hi := mo.MeshBounds(vertices)
    rcam.CameraFrame(&state.camera, lo, hi)
    state.dirty = true
    state.loads += 1
    return true
}

// A file of the browser or a drop, from its bytes
loadModel :: proc(path: string, bytes: []u8) {
    name: string = fb.PathFileName(path)
    format: mio.Format = mio.FormatOf(name)
    if format == .Unknown {
        say("%s: not a model this program reads (obj, gltf, glb)", name)
        return
    }
    model, ok := mio.MeshLoadModel(bytes, format, context.allocator, directory = fb.PathDirectory(path))
    vertices, indices, parts := model.vertices, model.indices, model.parts
    defer { delete(vertices); delete(indices); delete(parts); free_all(context.temp_allocator) }
    // the images stay with the viewer for the next save (set only when the model was taken)
    keep_images: bool
    defer if !keep_images { for image in model.images { delete(image.mime_type); delete(image.data) }; delete(model.images) }
    if !ok {
        say("%s could not be read as a model (a .gltf needs its .bin and image files in the same folder)", name)
        return
    }
    if setModel(name, vertices, indices, parts) {
        state.images = model.images
        keep_images = true
        state.image_textures = make([]rtex.Texture, len(state.images))
        for image, i in state.images { state.image_textures[i], _ = rtex.TextureDecode(image.data, context.allocator) }
    }
}

// A file dropped on the window
loadDropped :: proc(path: string) {
    count, err := state.io.read(state.io.user, path, state.file_bytes)
    if err != .NONE {
        say("%s: %s", fb.PathFileName(path), fb.ErrorText(err))
        return
    }
    loadModel(path, state.file_bytes[:count])
}

// Runs the chain on the model with the settings of the panel
optimize :: proc() {
    state.dirty = false
    settings: mo.Settings = state.settings
    settings.simplify_options = {}
    if state.lock_border { settings.simplify_options += {.LockBorder} }
    if state.prune { settings.simplify_options += {.Prune} }
    if state.regularize { settings.simplify_options += {.Regularize} }
    if state.permissive { settings.simplify_options += {.Permissive} }
    start: time.Tick = time.tick_now()
    ok: bool
    if state.source_part_count > 0 {
        ok = mo.MeshOptimizeParts(state.source_vertices[:state.source_count], state.source_indices[:state.source_index_count], state.source_parts[:state.source_part_count], settings, state.out_vertices, state.out_indices, state.out_parts[:], &state.result, context.temp_allocator)
        state.out_part_count = state.source_part_count if ok else 0
    } else {
        ok = mo.MeshOptimize(state.source_vertices[:state.source_count], state.source_indices[:state.source_index_count], settings, state.out_vertices, state.out_indices, &state.result, context.temp_allocator)
        state.out_part_count = 0
    }
    state.optimize_milliseconds = time.duration_milliseconds(time.tick_since(start))
    state.compression[0] = mo.MeshCompress(state.source_vertices[:state.source_count], state.source_indices[:state.source_index_count], context.temp_allocator)
    state.compression[1] = mo.MeshCompress(state.out_vertices[:state.result.vertex_count], state.out_indices[:state.result.index_count], context.temp_allocator)
    state.meshlets[0] = mo.MeshMeshlets(state.source_vertices[:state.source_count], state.source_indices[:state.source_index_count], context.temp_allocator)
    state.meshlets[1] = mo.MeshMeshlets(state.out_vertices[:state.result.vertex_count], state.out_indices[:state.result.index_count], context.temp_allocator)
    free_all(context.temp_allocator)
    if !ok { say("the chain refused this mesh (indices outside of the vertices?)") }
    state.runs += 1
    state.view_dirty = {true, true}
    state.gpu_stale = {true, true}
}

// ------------------------------------------------------------------------------------------------------------------------
// Every frame

update :: proc(ctx: ^kit.Context) {
    for {
        path: string = kit.DropTake(ctx, state.drop_path[:])
        if len(path) == 0 { break }
        loadDropped(path)
    }
    if state.dirty { optimize() }

    // the camera: over a view the left button turns, the right and the middle button move, the wheel zooms
    input: ^kit.Input = &ctx.input
    mouse: kit.Vec2 = input.mouse_position
    over: bool = false
    for rect in state.view_rects {
        if !ctx.ui_hover && mouse.x >= rect.x && mouse.x < rect.x + rect.z && mouse.y >= rect.y && mouse.y < rect.y + rect.w { over = true }
    }
    if kit.MousePressed(input, .LEFT) || kit.MousePressed(input, .RIGHT) || kit.MousePressed(input, .MIDDLE) { state.dragging = over }
    if !(kit.MouseDown(input, .LEFT) || kit.MouseDown(input, .RIGHT) || kit.MouseDown(input, .MIDDLE)) { state.dragging = false }
    if state.dragging && (input.mouse_delta.x != 0 || input.mouse_delta.y != 0) {
        if kit.MouseDown(input, .LEFT) {
            rcam.CameraOrbit(&state.camera, -input.mouse_delta.x * 0.01, input.mouse_delta.y * 0.01)
        } else {
            rcam.CameraPan(&state.camera, input.mouse_delta.x / VIEW_HEIGHT, input.mouse_delta.y / VIEW_HEIGHT)
        }
        state.view_dirty = {true, true}
    }
    if over && input.mouse_wheel != 0 {
        rcam.CameraZoom(&state.camera, 1 - input.mouse_wheel * 0.1)
        state.view_dirty = {true, true}
    }
    if !ctx.ui_focus && kit.KeyPressed(input, .F) { frame() }
}

// The camera looks at the whole of the model
frame :: proc() {
    lo, hi := mo.MeshBounds(state.source_vertices[:state.source_count])
    rcam.CameraFrame(&state.camera, lo, hi)
    state.view_dirty = {true, true}
}

draw :: proc(ctx: ^kit.Context) {
    last_frame = ctx
    ui_kit.Begin(&state.ctx, &state.painter, &state.style, ctx)
    c: ^ui.Context = &state.ctx
    browser: ^fb.FileBrowser = &state.browser
    busy: bool = browser.state == .BROWSING || browser.state == .PICKING
    state.view_rects = {}                   // the views that are drawn this frame write theirs
    refreshViews(ctx)

    if ui.UiPanel(c, "viewer", {size = {ui.Grow(), ui.Grow()}, direction = .LEFT_TO_RIGHT, padding = ui.PaddingAll(10), gap = 10}) {
        if ui.UiColumn(c, {gap = 6, size = {ui.Fixed(PANEL_WIDTH), ui.Grow()}}) {
            controls(c, ctx, busy)
        }
        if ui.UiColumn(c, {gap = 6, size = {ui.Grow(), ui.Grow()}}) {
            if ui.UiRow(c, {gap = 10}) {
                if state.layout != 2 { view(c, 0) }
                if state.layout != 1 { view(c, 1) }
            }
            if ui.UiRow(c, {gap = 10}) {
                if state.layout != 2 {
                    if ui.UiColumn(c, {gap = 2, size = {ui.Fixed(viewWidth()), {}}}) {
                        ui.UiTitle(c, "Original", 1)
                        statistics(c, state.result.before, 0, 0, 0)
                    }
                }
                if state.layout != 1 {
                    if ui.UiColumn(c, {gap = 2, size = {ui.Fixed(viewWidth()), {}}}) {
                        ui.UiTitle(c, "Optimized", 1)
                        statistics(c, state.result.after, state.result.error, state.optimize_milliseconds, 1)
                    }
                }
            }
        }
    }
    result: fb.Result = fb.UiFileBrowser(c, browser)
    if result.kind == .OPENED {
        loadModel(result.path, result.data)
    } else if result.kind == .SAVED {
        say("saved %s", fb.PathFileName(result.path))
    } else if result.kind == .FAILED {
        say("%s: %s", fb.PathFileName(result.path), fb.ErrorText(result.error))
    }
    ui.UiEnd(c)
    ui.UiRender(c)
}

controls :: proc(c: ^ui.Context, ctx: ^kit.Context, busy: bool) {
    ui.UiTitle(c, "meshoptimizer")
    if ui.UiRow(c, {gap = 6}) {
        if ui.UiButton(c, "Open model...##open", {}, busy) {
            fb.FileBrowserOpen(&state.browser, state.file_bytes, MODEL_FILTERS[:])
        }
        if ui.UiButton(c, "Save .glb...##save_glb", {}, busy || state.result.index_count == 0) { save(true) }
        if ui.UiButton(c, "Save .obj...##save_obj", {}, busy || state.result.index_count == 0) { save(false) }
    }
    ui.UiLabel(c, fmt.tprintf("%s", string(state.model_name[:state.model_name_length])), .WORDS)
    if kit.DropSupported(ctx.backend) { ui.UiLabelDim(c, "Drop a .obj, .gltf or .glb on the window to open it", .WORDS) }
    if state.notice_length > 0 { ui.UiLabel(c, string(state.notice[:state.notice_length]), .WORDS) }
    ui.UiSeparator(c)

    changed: bool
    settings: ^mo.Settings = &state.settings
    if ui.UiScroll(c, "settings", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, gap = 6}) {
        changed |= ui.UiSwitch(c, "Weld equal vertices##weld", &settings.weld)

        changed |= ui.UiSwitch(c, "Simplify##simplify", &settings.simplify)
        changed |= ui.UiSlider(c, "Triangles kept##ratio", &settings.simplify_ratio, 0.01, 1, wide(), "%.2f", !settings.simplify)
        changed |= ui.UiSlider(c, "Error limit##error", &settings.simplify_error, 0.001, 0.5, wide(), "%.3f", !settings.simplify)
        changed |= ui.UiSlider(c, "Normal weight##normals", &settings.normal_weight, 0, 4, wide(), "%.1f", !settings.simplify)
        changed |= ui.UiSwitch(c, "Lock border##lock", &state.lock_border, {}, !settings.simplify)
        changed |= ui.UiSwitch(c, "Prune small parts##prune", &state.prune, {}, !settings.simplify)
        changed |= ui.UiSwitch(c, "Regularize triangles##regularize", &state.regularize, {}, !settings.simplify)
        changed |= ui.UiSwitch(c, "Collapse across seams##permissive", &state.permissive, {}, !settings.simplify)

        changed |= ui.UiSwitch(c, "Vertex cache order##cache", &settings.vertex_cache)
        changed |= ui.UiSwitch(c, "Overdraw order##overdraw", &settings.overdraw, {}, !settings.vertex_cache)
        changed |= ui.UiSlider(c, "Overdraw threshold##threshold", &settings.overdraw_threshold, 1, 2, wide(), "%.2f", !settings.vertex_cache || !settings.overdraw)
        changed |= ui.UiSwitch(c, "Vertex fetch order##fetch", &settings.vertex_fetch)

        ui.UiSeparator(c)
        ui.UiLabelDim(c, "View")
        if gpu_drawer.upload != nil {
            if ui.UiSwitch(c, "GPU renderer##gpu", &state.use_gpu) { state.view_dirty = {true, true} }
        }
        if state.use_gpu && gpu_drawer.upload != nil {
            if gpu_drawer.normal_maps {
                if ui.UiSwitch(c, "Normal maps##normalmaps", &state.style_view.normal_map) { state.view_dirty = {true, true} }
            }
            ui.UiLabelDim(c, "The GPU renderer shows lit surfaces with their colors and textures; triangle colors, normals and edges are the software renderer's." if gpu_drawer.normal_maps else "The GPU renderer shows lit surfaces with their colors and textures; triangle colors, normals, edges and normal maps are the software renderer's.", .WORDS)
        } else {
            if ui.UiSegmented(c, "color", COLOR_MODES[:], &state.color_mode) {
                state.style_view.color_mode = rsoft.ColorMode(state.color_mode)
                state.view_dirty = {true, true}
            }
            if ui.UiSwitch(c, "Edges##wire", &state.style_view.wireframe) { state.view_dirty = {true, true} }
            if ui.UiSwitch(c, "Smooth normals##smooth", &state.style_view.smooth) { state.view_dirty = {true, true} }
            if ui.UiSwitch(c, "Normal maps##normalmaps", &state.style_view.normal_map) { state.view_dirty = {true, true} }
        }
        if ui.UiSegmented(c, "layout", LAYOUTS[:], &state.layout) { state.view_rects = {} }
        if ui.UiButton(c, "Frame the model (F)##frame") { frame() }
        ui.UiLabelDim(c, "Left button turns, right or middle button moves, wheel zooms. The same camera drives both views.", .WORDS)
    }
    if changed { state.dirty = true }
}

// A picture of the model: the pixels of the renderer as a texture. The texture is replaced only when something changed.
view :: proc(c: ^ui.Context, index: int) {
    ui.ElementOpen(c, {
        id = ui.UiId(c, fmt.tprintf("view%d", index)),
        layout = {size = {ui.Fixed(viewWidth()), ui.Fixed(VIEW_HEIGHT)}},
        draw = {kind = .CUSTOM, custom = view_draw, texture = u32(state.textures[index]), actual = f32(index)},
    })
    ui.ElementClose(c)
}

view_draw :: proc(c: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^ui_default.Painter = ui_default.PainterOf(c)
    index: int = int(info.actual)
    state.view_rects[index] = info.rect
    painter.fill_rect(painter, info.rect, painter.theme.track_strong)
    if info.texture != 0 && painter.draw_texture != nil { painter.draw_texture(painter, info.texture, {}, info.rect, {255, 255, 255, 255}) }
}

// Renders the views that are out of date and makes them textures
// The width of a view: both are shown, or one that fills the place of both
viewWidth :: proc() -> f32 {
    return VIEW_WIDTH if state.layout == 0 else BIG_WIDTH
}

refreshViews :: proc(ctx: ^kit.Context) {
    for i in 0 ..< 2 {
        if state.layout != 0 && i != state.layout - 1 { continue }     // a view that is not shown is rendered when it comes back
        width: int = int(viewWidth())
        if state.targets[i].width != width {
            state.targets[i].width = width
            state.view_dirty[i] = true
        }
        if !state.view_dirty[i] && state.textures[i] != kit.TEXTURE_NONE { continue }
        state.view_dirty[i] = false
        vertices: []mo.Vertex = state.source_vertices[:state.source_count]
        indices: []u32 = state.source_indices[:state.source_index_count]
        parts: []mo.Part = state.source_parts[:state.source_part_count]
        if i == 1 {
            vertices = state.out_vertices[:state.result.vertex_count]
            indices = state.out_indices[:state.result.index_count]
            parts = state.out_parts[:state.out_part_count]
        }
        if state.use_gpu && gpu_drawer.upload != nil {
            if state.gpu_stale[i] || !state.gpu_ready[i] {
                if state.gpu_ready[i] { gpu_drawer.unload(i) }
                state.gpu_ready[i] = gpu_drawer.upload(i, vertices, indices, parts, state.image_textures)
                state.gpu_stale[i] = false
            }
        }
        if state.use_gpu && state.gpu_ready[i] {
            gpu_drawer.pixels(i, state.camera, width, VIEW_HEIGHT, state.target_pixels[i][:width * VIEW_HEIGHT * 4], state.style_view.normal_map)
        } else {
            rsoft.RenderParts(&state.targets[i], state.camera, state.style_view, vertices, indices, parts, state.projected, state.image_textures, state.tangents)
        }
        kit.TextureUnload(ctx, state.textures[i])
        state.textures[i] = kit.TextureFromPixels(ctx, width, VIEW_HEIGHT, state.target_pixels[i][:width * VIEW_HEIGHT * 4])
    }
}

statistics :: proc(c: ^ui.Context, stats: mo.Statistics, error: f32, milliseconds: f64, side: int) {
    ui.UiLabel(c, fmt.tprintf("%d vertices, %d triangles", stats.vertices, stats.triangles))
    ui.UiLabel(c, fmt.tprintf("ACMR %.3f  ATVR %.3f  overfetch %.3f  overdraw %.3f", stats.cache.acmr, stats.cache.atvr, stats.fetch.overfetch, stats.overdraw.overdraw))
    compression: mo.Compression = state.compression[side]
    ui.UiLabel(c, fmt.tprintf("raw %d KB, compressed %d KB%s; %d meshlets", compression.raw_bytes / 1024, (compression.vertex_bytes + compression.index_bytes) / 1024, "" if compression.round_trip else " (round trip failed)", state.meshlets[side].count))
    // the time is left out of a scripted test: it changes with every run and would change the stored pictures
    if milliseconds > 0 && !kit.DEMO_TEST { ui.UiLabelDim(c, fmt.tprintf("simplification error %.4f, the chain took %.1f ms", error, milliseconds)) }
    else if milliseconds > 0 { ui.UiLabelDim(c, fmt.tprintf("simplification error %.4f", error)) }
}

// Hands the optimized mesh to the browser as a file: the bytes stay in `save_bytes` until the next save
save :: proc(glb: bool) {
    delete(state.save_bytes)
    vertices: []mo.Vertex = state.out_vertices[:state.result.vertex_count]
    indices: []u32 = state.out_indices[:state.result.index_count]
    name: string = fb.PathFileName(string(state.model_name[:state.model_name_length]))
    stem: string = name
    if extension := fb.PathExtension(name); len(extension) > 0 { stem = name[:len(name) - len(extension) - 1] }
    if glb {
        state.save_bytes = mio.MeshSaveGlbModel(vertices, indices, state.out_parts[:state.out_part_count], state.images, context.allocator)
        fb.FileBrowserSave(&state.browser, state.save_bytes, fmt.tprintf("%s_optimized.glb", stem), SAVE_GLB_FILTERS[:])
    } else {
        state.save_bytes = mio.MeshSaveObj(vertices, indices, context.allocator)
        fb.FileBrowserSave(&state.browser, state.save_bytes, fmt.tprintf("%s_optimized.obj", stem), SAVE_OBJ_FILTERS[:])
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The script

target: ui.Vec2

find :: proc(path: ..string) -> bool {
    rect, found := ui.UiElementRect(&state.ctx, ui.UiIdPath(..path))
    if found { target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
    return found
}

triangles_before_drop: int
yaw_before: f32
distance_before: f32

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.runs >= 1 && state.result.before.triangles == 40000 && state.result.after.triangles > 0 && state.result.after.triangles < 40000
    }, "the generated torus is simplified when the viewer starts"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.result.after.cache.acmr < state.result.before.cache.acmr + 0.001 }, "the optimized mesh is not worse for the vertex cache"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.compression[0].round_trip && state.compression[1].round_trip && state.meshlets[1].count > 0 }, "both meshes compress and decode back, and split into meshlets"),
    kit.Capture("meshoptimizer_viewer_start"),

    // a smaller share of the triangles gives fewer triangles
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        triangles_before_drop = state.result.after.triangles
        state.settings.simplify_ratio = 0.05
        state.dirty = true
        return true
    }, "the ratio slider is lowered"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.result.after.triangles < triangles_before_drop && state.result.after.triangles <= 2100 }, "5% of 40000 triangles is about 2000"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.settings.simplify = false
        state.dirty = true
        return true
    }, "simplification is switched off"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.result.after.triangles == state.result.before.triangles }, "without simplification the triangle count stays"),

    // the camera: a drag over the left view turns it, the wheel zooms
    kit.Check(proc(ctx: ^kit.Context) -> bool { yaw_before, distance_before = state.camera.yaw, state.camera.distance; return find("viewer", "view0") }, "the left view is found"),
    kit.MoveAt(&target), kit.Wait(1), kit.MouseDownStep(), kit.Wait(1),
    kit.MoveTo({300, 300}), kit.Wait(1), kit.MoveTo({360, 320}), kit.Wait(1), kit.MouseUpStep(), kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(state.camera.yaw - yaw_before) > 0.1 }, "dragging over a view turns the camera"),
    kit.Scroll(3), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.camera.distance != distance_before }, "the wheel over a view zooms"),

    // a file dropped on the window opens like a file of the dialog
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, "/demo/models/torus.obj")
    }, "a dropped file is queued"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.loads == loads_before + 1 }, "the dropped file was loaded"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return string(state.model_name[:state.model_name_length]) == "torus.obj" }, "its name is shown"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.result.before.triangles == 40000 }, "with all its triangles"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, "/demo/models/notes.txt")
    }, "a file that is no model is dropped"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.loads == loads_before && state.notice_length > 0 }, "it is refused with a message and the model stays"),

    // the open dialog
    kit.Check(proc(ctx: ^kit.Context) -> bool { return find("viewer", "Open model...##open") || find("viewer", "open") }, "the Open button is found"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.browser.state == .BROWSING }, "Open model... shows the file browser"),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.browser.state != .BROWSING }, "Escape closes it"),
    // one big view
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.layout = 2; return true }, "the optimized view alone"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.targets[1].width == BIG_WIDTH && state.view_rects[0].z == 0 && state.view_rects[1].z == BIG_WIDTH }, "it fills the place of both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.layout = 0; return true }, "both views again"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.targets[0].width == VIEW_WIDTH && state.view_rects[0].z == VIEW_WIDTH && state.view_rects[1].z == VIEW_WIDTH }, "and each is half"),
    kit.Capture("meshoptimizer_viewer_end"),

    // a model with a texture: opened by a drop, the texture is decoded and the views show it
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, "/demo/models/checker.glb")
    }, "a textured model is dropped"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.loads == loads_before + 1 && len(state.images) == 1 }, "it is loaded with its image"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(state.image_textures) == 1 && state.image_textures[0].width == 16 }, "the PNG is decoded"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.out_part_count == 1 && state.out_parts[0].image == 1 }, "the optimized mesh still points to it"),
    kit.Capture("meshoptimizer_viewer_textured"),
    kit.Wait(1),

    // the GPU renderer of the framework, where it has one: the same textured model, lit and colored like the software picture
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.use_gpu = gpu_drawer.upload != nil
        state.view_dirty = {true, true}
        return true
    }, "the GPU renderer is on where the framework has one"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.use_gpu || (state.gpu_ready[0] && state.gpu_ready[1]) }, "both meshes are on the GPU"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.use_gpu || gpuMatchesSoftware() }, "the GPU picture covers the same pixels as the software picture and is close in color"),
    kit.Capture("meshoptimizer_viewer_gpu"),
    kit.Wait(1),

    // a model with a normal map, on the GPU where it can bend the normals, and as the software renderer draws it
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, "/demo/models/bumpy.glb")
    }, "a model with a normal map is dropped"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.loads == loads_before + 1 && len(state.images) == 2 && state.out_parts[0].maps[.Normal] == 2 }, "it is loaded with both images"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.use_gpu || gpuMatchesSoftware() }, "the GPU picture agrees with the software picture with the normal map too"),
    kit.Capture("meshoptimizer_viewer_bumpy"),
    kit.Wait(1),

    // a model with an alpha mask: the GPU renderer cuts the clear cells out (the software renderer ignores alpha, so it draws the whole torus)
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, "/demo/models/leafy.glb")
    }, "a model with an alpha mask is dropped"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.loads == loads_before + 1 && state.out_parts[0].alpha_mode == .Mask }, "it is loaded as a mask"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.use_gpu || gpuCutsHoles() }, "the GPU picture shows the background through the clear cells"),
    kit.Capture("meshoptimizer_viewer_leafy"),
    kit.Wait(1),

    // a model with an emissive map and an occlusion map: the software picture shows the glow, and a GPU renderer that has the maps agrees with it
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, "/demo/models/glowing.glb")
    }, "a model with an emissive and an occlusion map is dropped"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.loads == loads_before + 1 && len(state.images) == 2 && state.out_parts[0].maps[.Emissive] > 0 && state.out_parts[0].maps[.Occlusion] > 0 }, "it is loaded with both maps"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return glowShowsInSoftware() }, "the software picture shows the glow"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.use_gpu || gpuMatchesSoftware() }, "the GPU picture agrees with the software picture"),
    kit.Capture("meshoptimizer_viewer_glowing"),
}

// The software picture of the optimized mesh with the emissive and occlusion maps has more green than without them
glowShowsInSoftware :: proc() -> bool {
    width: int = state.targets[1].width
    pixel_bytes, depth_bytes := rsoft.TargetBytes(width, VIEW_HEIGHT)
    green: [2]int
    for with, k in ([2]bool{false, true}) {
        target: rsoft.Target = {width = width, height = VIEW_HEIGHT, pixels = make([]u8, pixel_bytes, context.temp_allocator), depth = make([]f32, depth_bytes / size_of(f32), context.temp_allocator)}
        rsoft.RenderParts(&target, state.camera, {smooth = true, emissive_occlusion = with}, state.out_vertices[:state.result.vertex_count], state.out_indices[:state.result.index_count], state.out_parts[:state.out_part_count], state.projected, state.image_textures, state.tangents)
        for i in 0 ..< width * VIEW_HEIGHT { green[k] += int(target.pixels[i * 4 + 1]) - int(target.pixels[i * 4]) }
    }
    return green[1] > green[0] + 100_000
}

// The optimized view from the GPU has clearly fewer drawn pixels than the software picture of the same mesh (which draws every triangle)
gpuCutsHoles :: proc() -> bool {
    width: int = state.targets[1].width
    pixel_bytes, depth_bytes := rsoft.TargetBytes(width, VIEW_HEIGHT)
    target: rsoft.Target = {width = width, height = VIEW_HEIGHT, pixels = make([]u8, pixel_bytes, context.temp_allocator), depth = make([]f32, depth_bytes / size_of(f32), context.temp_allocator)}
    rsoft.RenderParts(&target, state.camera, {smooth = true}, state.out_vertices[:state.result.vertex_count], state.out_indices[:state.result.index_count], state.out_parts[:state.out_part_count], state.projected, state.image_textures, state.tangents)
    gpu: []u8 = state.target_pixels[1]
    background: [3]u8 = {rsoft.BACKGROUND.r, rsoft.BACKGROUND.g, rsoft.BACKGROUND.b}
    gpu_drawn, software_drawn: int
    for i in 0 ..< width * VIEW_HEIGHT {
        a: [3]u8 = {gpu[i * 4], gpu[i * 4 + 1], gpu[i * 4 + 2]}
        b: [3]u8 = {target.pixels[i * 4], target.pixels[i * 4 + 1], target.pixels[i * 4 + 2]}
        if a != background { gpu_drawn += 1 }
        if b != background { software_drawn += 1 }
    }
    return software_drawn > 1000 && gpu_drawn * 10 < software_drawn * 8
}

// The picture of the optimized view from the GPU against the software renderer for the same mesh and camera: the same silhouette, and about the same colors where both draw
gpuMatchesSoftware :: proc() -> bool {
    width: int = state.targets[1].width
    pixel_bytes, depth_bytes := rsoft.TargetBytes(width, VIEW_HEIGHT)
    target: rsoft.Target = {width = width, height = VIEW_HEIGHT, pixels = make([]u8, pixel_bytes, context.temp_allocator), depth = make([]f32, depth_bytes / size_of(f32), context.temp_allocator)}
    style: rsoft.Style = {smooth = true, normal_map = state.style_view.normal_map && gpu_drawer.normal_maps, emissive_occlusion = gpu_drawer.material_maps}
    rsoft.RenderParts(&target, state.camera, style, state.out_vertices[:state.result.vertex_count], state.out_indices[:state.result.index_count], state.out_parts[:state.out_part_count], state.projected, state.image_textures, state.tangents)
    gpu: []u8 = state.target_pixels[1]
    both, only_one, difference: int
    for i in 0 ..< width * VIEW_HEIGHT {
        a: [3]u8 = {gpu[i * 4], gpu[i * 4 + 1], gpu[i * 4 + 2]}
        b: [3]u8 = {target.pixels[i * 4], target.pixels[i * 4 + 1], target.pixels[i * 4 + 2]}
        a_drawn: bool = a != {rsoft.BACKGROUND.r, rsoft.BACKGROUND.g, rsoft.BACKGROUND.b}
        b_drawn: bool = b != {rsoft.BACKGROUND.r, rsoft.BACKGROUND.g, rsoft.BACKGROUND.b}
        if a_drawn && b_drawn {
            both += 1
            difference += abs(int(a.r) - int(b.r)) + abs(int(a.g) - int(b.g)) + abs(int(a.b) - int(b.b))
        } else if a_drawn != b_drawn {
            only_one += 1
        }
    }
    return both > 1000 && only_one * 20 < both && difference < both * 3 * 6
}

loads_before: int
