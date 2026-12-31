#+private file
package demo_common

// The renderers of `rendering` side by side: a sample mesh (`rendering/samples`) drawn by the software renderer on the left and by the GPU renderer of the framework on the right (raylib or
// Karl2D), seen from the same orbit camera (left button turns, right or middle button moves, wheel zooms). The script loads every sample, checks what its material does and that the two
// pictures agree where both are meant to; the pictures of the two views are stored for each framework. A .obj, .gltf or .glb file dropped on the window is drawn the same way.

import "core:fmt"
import "core:strings"
import kit "../../demo_kit"
import rcam "../camera"
import rlight "../lighting"
import rmesh "../mesh"
import mio "../model_io"
import models3d "../gltf"
import rsamples "../samples"
import rsoft "../software"
import rtex "../texture"

@(private = "package")
demo_renderers: kit.Demo = {
    name = "renderers",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

VIEW_WIDTH :: 490
VIEW_HEIGHT :: 540
VIEW_Y :: 100
SOFTWARE_X :: 260
GPU_X :: 770
BUTTON_WIDTH :: 220
MAX_VERTICES :: 300_000      // the biggest mesh that can be opened
MAX_INDICES :: 1_500_000

// What two pictures of the same mesh have in common
Comparison :: struct {
    both:     int,        // pixels that both pictures draw
    only_one: int,        // pixels that only one draws
    mean:     f32,        // the mean difference of a color channel over `both`, 0..255
}

State :: struct {
    kind:      rsamples.SampleKind,
    from_file: bool,                      // the mesh is a dropped file, not a sample
    name:      [128]u8,
    name_length: int,
    notice:    [160]u8,
    notice_length: int,
    drop_path: [kit.DROP_PATH_MAX]u8,
    sample:    rsamples.Sample,
    textures:  []rtex.Texture,           // the images of the sample, decoded
    projected: []rsoft.Projected,
    tangents:  [][2]rcam.Vec3,
    camera:    rcam.Camera,
    normal_maps, material_maps, smooth, nearest, shadows, sky, occlusion: bool,
    occlusion_half: bool,                 // the ambient occlusion forced to half resolution (else the renderer measures and picks)
    occlusion_drawn_half: bool,           // the GPU view has it at half resolution
    shadow_quality: rlight.ShadowQuality,    // with the switch on: Hard, Soft or Cascaded
    view_dirty: bool,
    gpu_ready:  bool,                     // the sample is on the GPU
    pixels:    [2][]u8,                  // 0 software, 1 GPU (RGBA 8 bits)
    depth:     []f32,
    views:     [2]kit.Texture,
    parity:    Comparison,               // the GPU picture against the software picture drawn with what the GPU renderer can do
    drawn:     [2]int,                   // pixels that differ from the background, per picture
    dragging:  bool,
    loads:     int,
    animated:  models3d.Model,           // the dropped glTF file as rendering/gltf reads it, for its animation; loaded only when it has one
    has_animation: bool,
    walk:      bool,                     // the animation plays: both views draw the pose of every frame
    walk_time: f32,
    shadow:    rsoft.ShadowMap,         // the sun's depth map of the software renderer, made at the first use of the switch
}

state: ^State

init :: proc(ctx: ^kit.Context) {
    state = new(State)
    ctx.background = {235, 237, 240, 255}
    pixel_bytes, depth_bytes := rsoft.TargetBytes(VIEW_WIDTH, VIEW_HEIGHT)
    for i in 0 ..< 2 { state.pixels[i] = make([]u8, pixel_bytes) }
    state.depth = make([]f32, depth_bytes / size_of(f32))
    state.projected = make([]rsoft.Projected, MAX_VERTICES)
    state.tangents = make([][2]rcam.Vec3, MAX_VERTICES)
    state.normal_maps, state.material_maps, state.smooth = true, true, true
    state.shadow_quality = .Hard
    loadSample(.Torus)
}

finit :: proc(ctx: ^kit.Context) {
    for view in state.views { kit.TextureUnload(ctx, view) }
    unloadSample()
    delete(state.projected)
    delete(state.tangents)
    delete(state.depth)
    delete(state.shadow.depth)
    for pixels in state.pixels { delete(pixels) }
    free(state)
    state = nil
}

unloadSample :: proc() {
    if state.gpu_ready { gpu_drawer.unload() }
    state.gpu_ready = false
    if state.has_animation { models3d.ModelDestroy(&state.animated) }
    state.has_animation, state.walk, state.walk_time = false, false, 0
    for &texture in state.textures { rtex.TextureDestroy(&texture, context.allocator) }
    delete(state.textures)
    state.textures = nil
    rsamples.SampleDestroy(&state.sample)
}

// The next sample that is loaded draws its blended parts as one surface (`Part.depth_first`): the glassy sample's depth first picture
glass_depth_first: bool

glass_two_pass: []u8     // the two pass glass picture the one surface picture is compared with

// Takes a sample as the mesh that is drawn
loadSample :: proc(kind: rsamples.SampleKind) {
    unloadSample()
    state.kind = kind
    state.from_file = false
    state.sample = rsamples.SampleMake(kind, context.allocator)
    if glass_depth_first {
        for &part in state.sample.parts { if part.alpha_mode == .Blend { part.depth_first = true } }
    }
    state.name_length = copy(state.name[:], rsamples.SAMPLE_NAMES[kind])
    state.notice_length = 0
    adopt()
}

// Opens a model file (.obj, .gltf with its files beside it, .glb) as the mesh that is drawn; a message says why when it cannot
loadFile :: proc(path: string) {
    bytes, read_ok := readFile(path, context.allocator)
    if !read_ok {
        say("%s could not be read", baseName(path))
        return
    }
    defer delete(bytes)
    format: mio.Format = mio.FormatOf(path)
    if format == .Unknown {
        say("%s is not an .obj, .gltf or .glb file", baseName(path))
        return
    }
    model, ok := mio.MeshLoadModel(bytes, format, context.allocator, directory = directoryOf(path))
    if !ok || len(model.indices) < 3 {
        say("%s has no triangles that can be read", baseName(path))
        mio.ModelDestroy(&model, context.allocator)
        return
    }
    if len(model.vertices) > MAX_VERTICES || len(model.indices) > MAX_INDICES {
        say("%s is too big: %d vertices and %d triangles (the limits are %d and %d)", baseName(path), len(model.vertices), len(model.indices) / 3, MAX_VERTICES, MAX_INDICES / 3)
        mio.ModelDestroy(&model, context.allocator)
        return
    }
    unloadSample()
    // the image bytes stay with the sample (PNG or JPEG files, decoded for drawing); the names of their types are not needed
    sample: rsamples.Sample = {vertices = model.vertices, indices = model.indices, parts = model.parts, allocator = context.allocator}
    sample.images = make([][]u8, len(model.images), context.allocator)
    for image, i in model.images {
        sample.images[i] = image.data
        delete(image.mime_type, context.allocator)
    }
    delete(model.images, context.allocator)
    state.sample = sample
    state.from_file = true
    if format == .Gltf || format == .Glb {
        animated, animated_ok := models3d.ModelLoadGltfBytesIn(bytes, directoryOf(path))
        if animated_ok && len(animated.animations) > 0 {
            state.animated, state.has_animation = animated, true
        } else if animated_ok {
            models3d.ModelDestroy(&animated)
        }
    }
    state.name_length = copy(state.name[:], baseName(path))
    state.notice_length = 0
    adopt()
    free_all(context.temp_allocator)
}

// The last part of a path and the folder before it (core:path/filepath needs core:os, which a page does not have)
baseName :: proc(path: string) -> string {
    return path[strings.last_index_any(path, "/\\") + 1:]
}

directoryOf :: proc(path: string) -> string {
    at: int = strings.last_index_any(path, "/\\")
    return path[:at] if at >= 0 else ""
}

say :: proc(format: string, args: ..any) {
    state.notice_length = len(fmt.bprintf(state.notice[:], format, ..args))
}

// The texture filter of every texture, in the software view and on the GPU (its textures are made again, a filter is part of the texture there)
refilter :: proc() {
    for &texture in state.textures { texture.filter = .Nearest if state.nearest else .Smooth }
    if gpu_drawer.upload != nil && state.gpu_ready {
        gpu_drawer.unload()
        state.gpu_ready = gpu_drawer.upload(state.sample.vertices, state.sample.indices, state.sample.parts, state.textures)
    }
    state.view_dirty = true
}

// The software picture of the sample with nearest texels differs from the smooth one (the checker has blocks of 2 texels, so the edges are crisp)
nearestShows :: proc() -> bool {
    pictures: [2][]u8
    for nearest, k in ([2]bool{false, true}) {
        for &texture in state.textures { texture.filter = .Nearest if nearest else .Smooth }
        target: rsoft.Target = {width = VIEW_WIDTH, height = VIEW_HEIGHT, pixels = make([]u8, len(state.pixels[0]), context.temp_allocator), depth = make([]f32, len(state.depth), context.temp_allocator)}
        rsoft.RenderParts(&target, state.camera, {smooth = true}, state.sample.vertices, state.sample.indices, state.sample.parts, state.projected, state.textures, state.tangents)
        pictures[k] = target.pixels
    }
    difference: int
    for i in 0 ..< len(pictures[0]) { difference += abs(int(pictures[0][i]) - int(pictures[1][i])) }
    for &texture in state.textures { texture.filter = .Nearest if state.nearest else .Smooth }
    free_all(context.temp_allocator)
    return difference > 300_000
}

// One frame of the animation: a fixed step (the pictures of a script do not depend on the frame time), the pose written over the
// vertices of the sample so the software view draws it, and handed to the GPU renderer
walkStep :: proc() {
    if !state.has_animation { return }
    state.walk_time += 1.0 / 60
    models3d.ModelAnimate(&state.animated, 0, state.walk_time)
    if mio.GltfPose(&state.animated, state.sample.vertices) == 0 { return }
    if state.gpu_ready && gpu_drawer.pose != nil { gpu_drawer.pose(state.sample.vertices) }
    state.view_dirty = true
}

// What a new mesh in `state.sample` needs: its images decoded, the GPU copy, the camera on it
adopt :: proc() {
    state.textures = make([]rtex.Texture, len(state.sample.images))
    for data, i in state.sample.images {
        texture, ok := rtex.TextureDecode(data, context.allocator)
        if ok { state.textures[i] = texture }
        state.textures[i].filter = .Nearest if state.nearest else .Smooth
    }
    if gpu_drawer.upload != nil { state.gpu_ready = gpu_drawer.upload(state.sample.vertices, state.sample.indices, state.sample.parts, state.textures) }
    lo, hi := rmesh.MeshBounds(state.sample.vertices)
    state.camera = rcam.CAMERA_DEFAULT
    rcam.CameraFrame(&state.camera, lo, hi)
    state.view_dirty = true
    state.loads += 1
}

update :: proc(ctx: ^kit.Context) {
    for {
        path: string = kit.DropTake(ctx, state.drop_path[:])
        if len(path) == 0 { break }
        loadFile(path)
    }
    if state.walk { walkStep() }
    input: ^kit.Input = &ctx.input
    mouse: kit.Vec2 = input.mouse_position
    over: bool
    for x in ([2]f32{SOFTWARE_X, GPU_X}) {
        if !ctx.ui_hover && mouse.x >= x && mouse.x < x + VIEW_WIDTH && mouse.y >= VIEW_Y && mouse.y < VIEW_Y + VIEW_HEIGHT { over = true }
    }
    if kit.MousePressed(input, .LEFT) || kit.MousePressed(input, .RIGHT) || kit.MousePressed(input, .MIDDLE) { state.dragging = over }
    if !(kit.MouseDown(input, .LEFT) || kit.MouseDown(input, .RIGHT) || kit.MouseDown(input, .MIDDLE)) { state.dragging = false }
    if state.dragging && (input.mouse_delta.x != 0 || input.mouse_delta.y != 0) {
        if kit.MouseDown(input, .LEFT) {
            rcam.CameraOrbit(&state.camera, -input.mouse_delta.x * 0.01, input.mouse_delta.y * 0.01)
        } else {
            rcam.CameraPan(&state.camera, input.mouse_delta.x / VIEW_HEIGHT, input.mouse_delta.y / VIEW_HEIGHT)
        }
        state.view_dirty = true
    }
    if over && input.mouse_wheel != 0 {
        rcam.CameraZoom(&state.camera, 1 - input.mouse_wheel * 0.1)
        state.view_dirty = true
    }
}

draw :: proc(ctx: ^kit.Context) {
    refresh(ctx)
    kit.DrawText(ctx, "Renderers: software and GPU", {20, 16}, 24, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("%s: %d vertices, %d triangles. Left button turns, right or middle button moves, wheel zooms.", string(state.name[:state.name_length]), len(state.sample.vertices), len(state.sample.indices) / 3), {SOFTWARE_X, 56}, 16, kit.DARK_GRAY)
    if kit.DropSupported(ctx.backend) {
        kit.DrawText(ctx, "Drop a model file here:", {20, 626}, 14, kit.DARK_GRAY)
        kit.DrawText(ctx, ".obj, .gltf or .glb", {20, 644}, 14, kit.DARK_GRAY)
    }
    if state.notice_length > 0 { kit.DrawText(ctx, string(state.notice[:state.notice_length]), {20, 670}, 14, kit.RED) }
    for kind in rsamples.SampleKind {
        rect: kit.Rect = {20, 100 + f32(int(kind)) * 44, BUTTON_WIDTH, 36}
        selected: bool = !state.from_file && state.kind == kind
        if kit.Toggle(ctx, rect, rsamples.SAMPLE_NAMES[kind], &selected) && (state.from_file || state.kind != kind) { loadSample(kind) }
    }
    changed: bool
    changed |= kit.Toggle(ctx, {20, 420, BUTTON_WIDTH, 32}, "Normal maps", &state.normal_maps)
    changed |= kit.Toggle(ctx, {20, 460, BUTTON_WIDTH, 32}, "Emissive, occlusion, metal", &state.material_maps)
    changed |= kit.Toggle(ctx, {20, 500, BUTTON_WIDTH, 32}, "Smooth normals", &state.smooth)
    if kit.Toggle(ctx, {20, 540, BUTTON_WIDTH, 32}, "Nearest texels (retro)", &state.nearest) {
        refilter()
        changed = true
    }
    changed |= kit.Toggle(ctx, {20, 580, BUTTON_WIDTH, 32}, "Sun and shadows", &state.shadows)
    if gpu_drawer.shadows {
        if state.shadows && kit.Button(ctx, {20, 620, BUTTON_WIDTH, 32}, fmt.tprintf("Shadows: %v", state.shadow_quality)) {
            state.shadow_quality = state.shadow_quality == .Cascaded ? .Hard : rlight.ShadowQuality(int(state.shadow_quality) + 1)
            changed = true
        }
    }
    if gpu_drawer.sky_light {
        changed |= kit.Toggle(ctx, {20, 660, BUTTON_WIDTH, 32}, "Sky light (GPU)", &state.sky)
    }
    if changed { state.view_dirty = true }

    kit.DrawText(ctx, "Software (CPU)", {SOFTWARE_X, VIEW_Y - 22}, 18, kit.BLACK)
    gpu_title: string = fmt.tprintf("GPU: %s", gpu_drawer.name) if state.gpu_ready else "GPU: none here, the software picture again"
    kit.DrawText(ctx, gpu_title, {GPU_X, VIEW_Y - 22}, 18, kit.BLACK)
    if state.has_animation { kit.Toggle(ctx, {GPU_X + VIEW_WIDTH - 150, VIEW_Y - 30, 150, 26}, "Play animation", &state.walk) }
    // over the GPU view, only with the sky light it darkens (the left column is full)
    if state.sky && gpu_drawer.sky_light && gpu_drawer.ambient_occlusion && kit.Toggle(ctx, {GPU_X + 180, VIEW_Y - 30, 150, 26}, "Ambient occlusion", &state.occlusion) { state.view_dirty = true }
    // the resolution of the ambient occlusion, above the GPU view: what the renderer drew it at, and a switch that forces half
    if state.sky && state.occlusion && gpu_drawer.ambient_occlusion && gpu_drawer.occlusion_half != nil {
        kit.DrawText(ctx, fmt.tprintf("Occlusion drawn at %s (%s)", "half" if state.occlusion_drawn_half else "full", "forced" if state.occlusion_half else "Auto"), {GPU_X, 26}, 16, kit.DARK_GRAY)
        if kit.Toggle(ctx, {GPU_X + VIEW_WIDTH - 150, 20, 150, 26}, "Half resolution", &state.occlusion_half) { state.view_dirty = true }
    }
    for x, i in ([2]f32{SOFTWARE_X, GPU_X}) {
        rect: kit.Rect = {x, VIEW_Y, VIEW_WIDTH, VIEW_HEIGHT}
        if state.views[i] != kit.TEXTURE_NONE { kit.DrawTexture(ctx, state.views[i], rect) }
        kit.DrawRectOutline(ctx, rect, 1, kit.GRAY)
    }
    if state.gpu_ready {
        both: int = max(state.parity.both, 1)
        kit.DrawText(ctx, fmt.tprintf("The GPU picture against the software picture: mean difference %.2f of 255 over %d pixels, %.1f %% of the drawn pixels only in one of them", state.parity.mean, state.parity.both, f32(state.parity.only_one) * 100 / f32(both)), {SOFTWARE_X, VIEW_Y + VIEW_HEIGHT + 12}, 16, kit.BLACK)
        kit.DrawText(ctx, fmt.tprintf("%s: normal maps %s, emissive, occlusion and metal %s, blending %s, shadows %s", gpu_drawer.name, yes(gpu_drawer.normal_maps), yes(gpu_drawer.material_maps), yes(gpu_drawer.blends), yes(gpu_drawer.shadows)), {SOFTWARE_X, VIEW_Y + VIEW_HEIGHT + 36}, 16, kit.DARK_GRAY)
    }
}

yes :: proc(value: bool) -> string {
    return "yes" if value else "no"
}

// Draws what changed: the software picture, and the picture of the GPU renderer (or a copy of the software one where there is none), as textures
refresh :: proc(ctx: ^kit.Context) {
    if !state.view_dirty && state.views[0] != kit.TEXTURE_NONE { return }
    state.view_dirty = false
    target: rsoft.Target = {width = VIEW_WIDTH, height = VIEW_HEIGHT, pixels = state.pixels[0], depth = state.depth}
    style: rsoft.Style = {smooth = state.smooth, normal_map = state.normal_maps, emissive_occlusion = state.material_maps, metallic_roughness = state.material_maps}
    sample: ^rsamples.Sample = &state.sample
    // the sun with the software renderer's shadow (its one map, the Hard shadow of the GPU glues)
    shadow: ^rsoft.ShadowMap
    if state.shadows {
        if state.shadow.depth == nil { state.shadow = {size = rsoft.SHADOW_MAP_SIZE, depth = make([]f32, rsoft.SHADOW_MAP_SIZE * rsoft.SHADOW_MAP_SIZE)} }
        rsoft.ShadowMapRender(&state.shadow, SUN, sample.vertices, sample.indices, sample.parts)
        shadow = &state.shadow
        style.light = SUN
    }
    rsoft.RenderParts(&target, state.camera, style, sample.vertices, sample.indices, sample.parts, state.projected, state.textures, state.tangents, shadow)
    state.drawn[0] = drawnPixels(state.pixels[0])
    if state.gpu_ready {
        normal_maps, material_maps: bool = state.normal_maps && gpu_drawer.normal_maps, state.material_maps && gpu_drawer.material_maps
        shadows: rlight.ShadowQuality = state.shadow_quality if state.shadows && gpu_drawer.shadows else .Off
        sky: bool = state.sky && gpu_drawer.sky_light
        occlusion: bool = sky && state.occlusion && gpu_drawer.ambient_occlusion
        if gpu_drawer.occlusion_resolution != nil { gpu_drawer.occlusion_resolution(.Half if state.occlusion_half else .Auto) }
        gpu_drawer.pixels(state.camera, VIEW_WIDTH, VIEW_HEIGHT, state.pixels[1], normal_maps, material_maps, shadows, SUN if shadows != .Off || sky else {}, sky_atlas[:] if sky else nil, occlusion)
        state.occlusion_drawn_half = occlusion && gpu_drawer.occlusion_half != nil && gpu_drawer.occlusion_half()
        // what the software renderer draws with the same features, to compare with
        reference: rsoft.Target = {width = VIEW_WIDTH, height = VIEW_HEIGHT, pixels = make([]u8, len(state.pixels[0]), context.temp_allocator), depth = make([]f32, len(state.depth), context.temp_allocator)}
        // under the GPU's sun, with the software shadow when the GPU draws one (Soft and Cascaded are compared with the Hard map)
        reference_style: rsoft.Style = {smooth = state.smooth, normal_map = normal_maps, emissive_occlusion = material_maps, metallic_roughness = material_maps, light = SUN if shadows != .Off || sky else {}}
        rsoft.RenderParts(&reference, state.camera, reference_style, sample.vertices, sample.indices, sample.parts, state.projected, state.textures, state.tangents, shadow if shadows != .Off else nil)
        state.parity = compare(state.pixels[1], reference.pixels)
        free_all(context.temp_allocator)
    } else {
        copy(state.pixels[1], state.pixels[0])
        state.parity = {}
    }
    state.drawn[1] = drawnPixels(state.pixels[1])
    for i in 0 ..< 2 {
        kit.TextureUnload(ctx, state.views[i])
        state.views[i] = kit.TextureFromPixels(ctx, VIEW_WIDTH, VIEW_HEIGHT, state.pixels[i])
    }
}

drawnPixels :: proc(pixels: []u8) -> (count: int) {
    background: [3]u8 = {rsoft.BACKGROUND.r, rsoft.BACKGROUND.g, rsoft.BACKGROUND.b}
    for i in 0 ..< len(pixels) / 4 {
        if ([3]u8{pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2]}) != background { count += 1 }
    }
    return
}

// Thin vertical lines inside a shape: pixels brighter or darker than both horizontal neighbours by more than STREAK_STEP (sum of the three channels),
// counted where two pixels to either side are drawn too, so a silhouette is not one. A blended mesh drawn in one pass, back and front faces in index order,
// showed about 110 of them in the Glassy view (far faces blended over near ones in thin bands); two passes, back faces first, show under 25
STREAK_STEP :: 30
STREAK_LIMIT :: 60

streakPixels :: proc(pixels: []u8, width, height: int) -> (count: int) {
    background: [3]u8 = {rsoft.BACKGROUND.r, rsoft.BACKGROUND.g, rsoft.BACKGROUND.b}
    sum :: proc(pixels: []u8, i: int) -> int { return int(pixels[i * 4]) + int(pixels[i * 4 + 1]) + int(pixels[i * 4 + 2]) }
    for y in 0 ..< height {
        row: int = y * width
        inner: for x in 2 ..< width - 2 {
            for d in -2 ..= 2 {
                i: int = row + x + d
                if ([3]u8{pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2]}) == background { continue inner }
            }
            left, here, right: int = sum(pixels, row + x - 1), sum(pixels, row + x), sum(pixels, row + x + 1)
            if here - max(left, right) > STREAK_STEP || min(left, right) - here > STREAK_STEP { count += 1 }
        }
    }
    return
}

// How alike two pictures are: where both draw, and how far apart their colors are
compare :: proc(a, b: []u8) -> (result: Comparison) {
    background: [3]u8 = {rsoft.BACKGROUND.r, rsoft.BACKGROUND.g, rsoft.BACKGROUND.b}
    sum: int
    for i in 0 ..< len(a) / 4 {
        pa: [3]u8 = {a[i * 4], a[i * 4 + 1], a[i * 4 + 2]}
        pb: [3]u8 = {b[i * 4], b[i * 4 + 1], b[i * 4 + 2]}
        a_drawn, b_drawn: bool = pa != background, pb != background
        if a_drawn && b_drawn {
            result.both += 1
            sum += abs(int(pa.r) - int(pb.r)) + abs(int(pa.g) - int(pb.g)) + abs(int(pa.b) - int(pb.b))
        } else if a_drawn != b_drawn {
            result.only_one += 1
        }
    }
    if result.both > 0 { result.mean = f32(sum) / f32(result.both * 3) }
    return
}

// The GPU picture covers the same pixels as the software one and is close in color
// The sun of the shadows switch: from the front left of the first view and lower than the camera, so the near side of the torus throws its shadow on the inside that
// the camera sees
SUN :: [3]f32{-0.4, 0.3, 0.87}

// The software picture with its shadow against the same picture under the same sun without, as `shadowShows` for the GPU
softwareShadowShows :: proc() -> bool {
    plain: rsoft.Target = {width = VIEW_WIDTH, height = VIEW_HEIGHT, pixels = make([]u8, len(state.pixels[0]), context.temp_allocator), depth = make([]f32, len(state.depth), context.temp_allocator)}
    defer free_all(context.temp_allocator)
    style: rsoft.Style = {smooth = state.smooth, normal_map = state.normal_maps, emissive_occlusion = state.material_maps, metallic_roughness = state.material_maps, light = SUN}
    rsoft.RenderParts(&plain, state.camera, style, state.sample.vertices, state.sample.indices, state.sample.parts, state.projected, state.textures, state.tangents)
    darker, lighter: int
    for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT {
        lit: int = int(plain.pixels[i * 4]) + int(plain.pixels[i * 4 + 1]) + int(plain.pixels[i * 4 + 2])
        now: int = int(state.pixels[0][i * 4]) + int(state.pixels[0][i * 4 + 1]) + int(state.pixels[0][i * 4 + 2])
        if now < lit - 60 { darker += 1 }
        if now > lit + 24 { lighter += 1 }
    }
    return darker > 1_000 && lighter < 50
}

// The GPU picture with shadows against the same picture under the same sun without: shadow only darkens, so many pixels get darker and none clearly lighter
shadowShows :: proc() -> bool {
    plain: []u8 = make([]u8, len(state.pixels[1]), context.temp_allocator)
    defer free_all(context.temp_allocator)
    gpu_drawer.pixels(state.camera, VIEW_WIDTH, VIEW_HEIGHT, plain, state.normal_maps && gpu_drawer.normal_maps, state.material_maps && gpu_drawer.material_maps, .Off, SUN, nil, false)
    darker, lighter: int
    for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT {
        lit: int = int(plain[i * 4]) + int(plain[i * 4 + 1]) + int(plain[i * 4 + 2])
        now: int = int(state.pixels[1][i * 4]) + int(state.pixels[1][i * 4 + 1]) + int(state.pixels[1][i * 4 + 2])
        if now < lit - 60 { darker += 1 }
        if now > lit + 24 { lighter += 1 }
    }
    return darker > 1_000 && lighter < 50
}

// The hard shadow picture, to compare the soft one with
shadow_hard: [VIEW_WIDTH * VIEW_HEIGHT * 4]u8

// The soft picture differs from the hard one at the shadow edges: many pixels change a little, and the hard picture's edge steps get in-between values
softShows :: proc() -> bool {
    changed: int
    for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT {
        a: int = int(shadow_hard[i * 4]) + int(shadow_hard[i * 4 + 1]) + int(shadow_hard[i * 4 + 2])
        b: int = int(state.pixels[1][i * 4]) + int(state.pixels[1][i * 4 + 1]) + int(state.pixels[1][i * 4 + 2])
        if abs(a - b) > 6 { changed += 1 }
    }
    // the torus's one shadow edge: about 170 pixels on raylib
    return changed > 100
}

// The atlas of the sky light switch (rlight.EnvironmentBake under SUN), baked by the drawer when the sun moved
sky_atlas: [rlight.ENVIRONMENT_WIDTH * rlight.ENVIRONMENT_HEIGHT][4]f32

// Lit by the sky instead of the flat grey ambient, the torus under the same sun turns bluer (the sky is blue) and keeps about its brightness (the sky light is
// scaled to the flat ambient for a surface that faces up; the horizon is brighter than the zenith, so the sides get more: 1.3 times, blue 2.7 of 255 on both)
skyShows :: proc() -> bool {
    plain: []u8 = make([]u8, len(state.pixels[1]), context.temp_allocator)
    defer free_all(context.temp_allocator)
    gpu_drawer.pixels(state.camera, VIEW_WIDTH, VIEW_HEIGHT, plain, state.normal_maps && gpu_drawer.normal_maps, state.material_maps && gpu_drawer.material_maps, .Off, SUN, nil, false)
    blue_plain, blue_sky, light_plain, light_sky: f64
    count: int
    for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT {
        if plain[i * 4] == rsoft.BACKGROUND.r && plain[i * 4 + 1] == rsoft.BACKGROUND.g && plain[i * 4 + 2] == rsoft.BACKGROUND.b { continue }
        blue_plain += f64(plain[i * 4 + 2]) - f64(plain[i * 4])
        blue_sky += f64(state.pixels[1][i * 4 + 2]) - f64(state.pixels[1][i * 4])
        light_plain += f64(plain[i * 4]) + f64(plain[i * 4 + 1]) + f64(plain[i * 4 + 2])
        light_sky += f64(state.pixels[1][i * 4]) + f64(state.pixels[1][i * 4 + 1]) + f64(state.pixels[1][i * 4 + 2])
        count += 1
    }
    if count < 1000 { return false }
    shift: f64 = (blue_sky - blue_plain) / f64(count)
    ratio: f64 = light_sky / max(light_plain, 1)
    fmt.printfln("[DEMO TEST] sky light: blue shift %.1f of 255, brightness %.2f of the flat ambient's", shift, ratio)
    return shift > 1.5 && ratio > 0.7 && ratio < 1.5
}

// The ambient occlusion only takes sky light away: against the same picture without it, the inside of the torus and where it meets itself in the view
// get darker, nothing clearly lighter (no software reference has it)
occlusionShows :: proc() -> bool {
    plain: []u8 = make([]u8, len(state.pixels[1]), context.temp_allocator)
    defer free_all(context.temp_allocator)
    gpu_drawer.pixels(state.camera, VIEW_WIDTH, VIEW_HEIGHT, plain, state.normal_maps && gpu_drawer.normal_maps, state.material_maps && gpu_drawer.material_maps, .Off, SUN, sky_atlas[:], false)
    // the model's pixels are those that differ from the background in the corner: a picture that lost the model (drawn on the screen
    // instead of the view's target) is darker almost everywhere, which the occlusion alone never is
    darker, lighter, model: int
    background: int = int(plain[0]) + int(plain[1]) + int(plain[2])
    for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT {
        open: int = int(plain[i * 4]) + int(plain[i * 4 + 1]) + int(plain[i * 4 + 2])
        now: int = int(state.pixels[1][i * 4]) + int(state.pixels[1][i * 4 + 1]) + int(state.pixels[1][i * 4 + 2])
        if now < open - 9 { darker += 1 }
        if now > open + 9 { lighter += 1 }
        if abs(open - background) > 9 { model += 1 }
    }
    fmt.printfln("[DEMO TEST] ambient occlusion: %d pixels darker, %d lighter, of %d of the model", darker, lighter, model)
    return darker > 1_000 && darker * 2 < model && lighter < 50
}

// Draws with the ambient occlusion on Auto until the renderer decided, at the view's size and at 1280 x 720 (the size a game would ask for), and
// prints what it measured; false when it never decided
occlusionAutoDecides :: proc() -> bool {
    defer free_all(context.temp_allocator)
    gpu_drawer.occlusion_resolution(.Auto)
    for size in ([2][2]int{{VIEW_WIDTH, VIEW_HEIGHT}, {1280, 720}}) {
        pixels: []u8 = make([]u8, size.x * size.y * 4, context.temp_allocator)
        decided, half: bool
        ms: f32
        for _ in 0 ..< rlight.GTAO_AUTO_WARM + rlight.GTAO_AUTO_SAMPLES + 2 {
            gpu_drawer.pixels(state.camera, size.x, size.y, pixels, state.normal_maps && gpu_drawer.normal_maps, state.material_maps && gpu_drawer.material_maps, .Off, SUN, sky_atlas[:], true)
            decided, half, ms = gpu_drawer.occlusion_auto()
            if decided { break }
        }
        fmt.printfln("[DEMO TEST] ambient occlusion Auto at %d x %d: %s (prepass and passes %.2f ms at full resolution, budget %.1f)", size.x, size.y, "half" if half else "full" if decided else "undecided", ms, rlight.GTAO_AUTO_BUDGET_MS)
        if !decided { return false }
    }
    return true
}

agrees :: proc() -> bool {
    ok: bool = !state.gpu_ready || (state.parity.both > 1000 && state.parity.only_one * 20 < state.parity.both && state.parity.mean < 6)
    // a failed check says by how much (a page shows no picture to look at)
    if !ok { fmt.printfln("[DEMO TEST] parity of %s: mean %.2f of 255 over %d pixels, %d only in one", string(state.name[:state.name_length]), state.parity.mean, state.parity.both, state.parity.only_one) }
    return ok
}

// The software picture of the metal sample differs from the one without the metal look (a highlight and a darker diffuse part)
metalShows :: proc() -> bool {
    sums: [2]int
    for with, k in ([2]bool{false, true}) {
        target: rsoft.Target = {width = VIEW_WIDTH, height = VIEW_HEIGHT, pixels = make([]u8, len(state.pixels[0]), context.temp_allocator), depth = make([]f32, len(state.depth), context.temp_allocator)}
        rsoft.RenderParts(&target, state.camera, {smooth = true, metallic_roughness = with}, state.sample.vertices, state.sample.indices, state.sample.parts, state.projected, state.textures, state.tangents)
        for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT * 4 { sums[k] += int(target.pixels[i]) }
    }
    free_all(context.temp_allocator)
    return abs(sums[1] - sums[0]) > 500_000
}

// The software picture with the emissive and occlusion maps has more green than the same picture without them (the sample glows green)
glowShows :: proc() -> bool {
    green: [2]int
    sample: ^rsamples.Sample = &state.sample
    for with, k in ([2]bool{false, true}) {
        target: rsoft.Target = {width = VIEW_WIDTH, height = VIEW_HEIGHT, pixels = make([]u8, len(state.pixels[0]), context.temp_allocator), depth = make([]f32, len(state.depth), context.temp_allocator)}
        rsoft.RenderParts(&target, state.camera, {smooth = true, emissive_occlusion = with}, sample.vertices, sample.indices, sample.parts, state.projected, state.textures, state.tangents)
        for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT { green[k] += int(target.pixels[i * 4 + 1]) - int(target.pixels[i * 4]) }
    }
    free_all(context.temp_allocator)
    return green[1] > green[0] + 100_000
}

ADVENTURER :: #directory + "../../assets/gltf/Adventurer.glb"
loads_before: int
rest_picture: [VIEW_WIDTH * VIEW_HEIGHT * 4]u8

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.kind == .Torus && len(state.sample.vertices) == rsamples.TORUS_MAJOR * rsamples.TORUS_MINOR }, "the torus is drawn when the demo starts"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.drawn[0] > 20_000 }, "the software view shows it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return agrees() }, "the GPU picture agrees with the software picture"),
    kit.Capture("renderers_torus"),
    kit.Wait(1),

    // a base color texture
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Checker); return true }, "the checker sample is loaded"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(state.textures) == 1 && state.textures[0].width == 16 }, "its PNG is decoded"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return agrees() }, "the GPU picture agrees with the software picture"),
    kit.Capture("renderers_checker"),
    kit.Wait(1),

    // a normal map: both renderers bend the normals with it
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Bumpy); return true }, "the bumpy sample is loaded"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return agrees() }, "the GPU picture agrees with the software picture with the normal map"),
    kit.Capture("renderers_bumpy"),
    kit.Wait(1),

    // an alpha mask: a GPU renderer cuts the clear cells out, the software renderer ignores alpha and draws the whole torus
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Leafy); return true }, "the leafy sample is loaded"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.sample.parts[0].alpha_mode == .Mask && state.drawn[0] > 20_000 }, "it is a mask and the software view draws all of it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || state.drawn[1] * 10 < state.drawn[0] * 8 }, "the GPU picture shows the background through the clear cells"),
    kit.Capture("renderers_leafy"),
    kit.Wait(1),

    // emissive and occlusion: the software picture glows, and a GPU renderer that has the maps agrees with it
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Glowing); return true }, "the glowing sample is loaded"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return glowShows() }, "the software picture shows the glow"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return agrees() }, "the GPU picture agrees with the software picture with the emissive and occlusion maps"),
    kit.Capture("renderers_glowing"),
    kit.Wait(1),

    // blending: a GPU renderer that blends shows the inside of the torus through the glass, the software renderer ignores alpha; one that does not blend draws it opaque
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Glassy); return true }, "the glassy sample is loaded"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.sample.parts[0].alpha_mode == .Blend }, "it is a blended part"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !state.gpu_ready { return true }
        return state.parity.mean > 8 if gpu_drawer.blends else agrees()
    }, "a blending GPU renderer shows the glass, one that does not draws it opaque"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !state.gpu_ready { return true }
        streaks: int = streakPixels(state.pixels[1], VIEW_WIDTH, VIEW_HEIGHT)
        fmt.printfln("[DEMO TEST] glass streak pixels %d (limit %d)", streaks, STREAK_LIMIT)
        return streaks <= STREAK_LIMIT
    }, "the glass has no thin streaks: back faces are blended before front faces"),
    kit.Capture("renderers_glassy"),
    kit.Wait(1),

    // the same glass as one surface: depth first, then the colour where the depth is equal, so only the nearest layer shows (a thick glass object, not a shell
    // meant to show its inside): the picture is not the two pass one, it covers the same pixels, and it has no streaks either
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        glass_two_pass = make([]u8, len(state.pixels[1]))
        copy(glass_two_pass, state.pixels[1])
        glass_depth_first = true
        loadSample(.Glassy)
        glass_depth_first = false
        return true
    }, "the glassy sample is loaded with its glass as one surface"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        defer { delete(glass_two_pass); glass_two_pass = nil }
        if !state.gpu_ready || !gpu_drawer.blends { return true }
        same: Comparison = compare(glass_two_pass, state.pixels[1])
        fmt.printfln("[DEMO TEST] glass as one surface against two passes: mean %.2f of 255 over %d pixels, %d only in one", same.mean, same.both, same.only_one)
        return same.both > 1000 && same.only_one * 50 < same.both && same.mean > 1
    }, "the glass as one surface covers the pixels of the two pass glass and differs from it (one layer shows, not all)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !state.gpu_ready || !gpu_drawer.blends { return true }
        streaks: int = streakPixels(state.pixels[1], VIEW_WIDTH, VIEW_HEIGHT)
        fmt.printfln("[DEMO TEST] glass as one surface, streak pixels %d (limit %d)", streaks, STREAK_LIMIT)
        return streaks <= STREAK_LIMIT
    }, "the glass as one surface has no thin streaks: the equal test lets one layer through"),
    kit.Capture("renderers_glassy_one_surface"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Glassy); return true }, "the glassy sample is back with two passes"),
    kit.Wait(3),

    // a model file dropped on the window: the Adventurer has several materials and a palette texture
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, ADVENTURER)
    }, "a model file is dropped"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ODIN_OS == .JS || (state.loads == loads_before + 1 && state.from_file && len(state.sample.vertices) > 10_000 && len(state.sample.parts) > 1) }, "it is loaded with its materials (a page has no files to read)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.drawn[0] > 5_000 }, "the software view draws it"),
    // a page keeps the Glassy sample, which is meant to differ
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ODIN_OS == .JS || agrees() }, "the GPU picture agrees with the software picture"),
    kit.Capture("renderers_model"),
    kit.Wait(1),
    // its walk: both views draw the pose of each frame (rendering/gltf animates, model_io poses, the glue takes the new vertices) and still agree
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if ODIN_OS == .JS { return true }
        copy(rest_picture[:], state.pixels[0][:len(rest_picture)])
        state.walk = true
        return state.has_animation
    }, "the animation of the model plays"),
    kit.Wait(20),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if ODIN_OS == .JS { return true }
        moved: int
        for i := 0; i < len(rest_picture); i += 4 {
            if abs(int(rest_picture[i]) - int(state.pixels[0][i])) > 24 { moved += 1 }
        }
        return moved > 2_000
    }, "the software view shows a new pose"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ODIN_OS == .JS || agrees() }, "the GPU picture agrees in the new pose"),
    kit.Capture("renderers_walk"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.walk = false; return true }, "the animation stops"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        loads_before = state.loads
        return kit.DropPush(ctx.backend, ADVENTURER + ".missing")
    }, "a file that is not there is dropped"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.loads == loads_before && state.notice_length > 0 }, "it is refused with a message and the model stays"),

    // a metal part: the highlight and the darker body show in the software view and the GPU picture agrees where it draws the same
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Metal); return true }, "the Metal sample is loaded"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return metalShows() }, "its metal look changes the software picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return agrees() }, "the GPU picture agrees"),
    kit.Capture("renderers_metal"),
    kit.Wait(1),

    // nearest texels: the textures of the Checker are read without blur, in both views
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Checker); state.nearest = true; refilter(); return true }, "the nearest texels switch is turned on"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return nearestShows() }, "the software picture has crisp texels"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return agrees() }, "the GPU picture agrees"),
    kit.Capture("renderers_nearest"),
    kit.Wait(1),

    // a fixed sun with shadows: the GPU picture of the torus gets darker where its ring hides the sun, and nowhere lighter; off again, it agrees with the software picture
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Torus); state.nearest = false; refilter(); state.shadows = true; state.view_dirty = true; return true }, "the shadows switch is turned on"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || !gpu_drawer.shadows || shadowShows() }, "the GPU picture is darker where the torus hides the light"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return softwareShadowShows() }, "the software picture is darker there too"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !gpu_drawer.shadows || agrees() }, "the GPU picture agrees with the software picture, shadow and all"),
    kit.Capture("renderers_shadows"),
    kit.Wait(1),
    // the same with the 16 tap kernel: still shadow, edges spread over more pixels than the one 2x2 compare gives
    kit.Check(proc(ctx: ^kit.Context) -> bool { copy(shadow_hard[:], state.pixels[1]); state.shadow_quality = .Soft; state.view_dirty = true; return true }, "Soft shadows"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || !gpu_drawer.shadows || (shadowShows() && (!gpu_drawer.soft_shadows || softShows())) }, "the soft shadow still darkens and its edges are softer"),
    kit.Capture("renderers_shadows_soft"),
    kit.Wait(1),
    // four cascades fitted to the view instead of one map around the torus: still shadow where the ring hides the sun
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.shadow_quality = .Cascaded; state.view_dirty = true; return true }, "Cascaded shadows"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || !gpu_drawer.shadows || shadowShows() }, "the cascaded shadow darkens where the torus hides the light"),
    kit.Capture("renderers_shadows_cascaded"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.shadows = false; state.shadow_quality = .Hard; state.view_dirty = true; return true }, "it is turned off again"),
    kit.Wait(2),
    // lit by the sky: the image based light of rendering/lighting in place of the flat ambient
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.sky = true; state.view_dirty = true; return true }, "the sky light switch is turned on"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || !gpu_drawer.sky_light || skyShows() }, "the GPU picture turns bluer under the sky and keeps its brightness"),
    kit.Capture("renderers_sky"),
    kit.Wait(1),
    // the sky light darkened by the ambient occlusion of the model (rendering/lighting's passes over a prepass of its parts)
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.occlusion = true; state.view_dirty = true; return true }, "the ambient occlusion switch is turned on"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || !gpu_drawer.sky_light || !gpu_drawer.ambient_occlusion || occlusionShows() }, "the ambient occlusion darkens the inside of the torus and lightens nothing"),
    kit.Capture("renderers_ambient_occlusion"),
    kit.Wait(1),
    // at half resolution (what a slow GPU gets by itself): the passes on targets of half the size, the visibility brought up to the view
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.occlusion_half = true; state.view_dirty = true; return true }, "the half resolution switch is turned on"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || gpu_drawer.occlusion_half == nil || state.occlusion_drawn_half }, "the renderer drew the ambient occlusion at half resolution"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || !gpu_drawer.sky_light || !gpu_drawer.ambient_occlusion || occlusionShows() }, "at half resolution it darkens the inside of the torus too and lightens nothing"),
    kit.Capture("renderers_ambient_occlusion_half"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.occlusion_half = false; state.view_dirty = true; return true }, "the half resolution switch is turned off"),
    // Auto: the renderer times its passes and picks the resolution by itself (full on a fast GPU, half on a slow one: both pass, the numbers are printed)
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || gpu_drawer.occlusion_auto == nil || occlusionAutoDecides() }, "the renderer decides the resolution of the ambient occlusion by itself"),
    // a part with an occlusion map of its own: the ambient occlusion multiplies the map, so the stripes the map darkens stay dark (a renderer that put
    // the term in the map's place lightened them)
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Glowing); return true }, "the glowing sample is loaded under the sky with ambient occlusion"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.gpu_ready || !gpu_drawer.sky_light || !gpu_drawer.ambient_occlusion || !gpu_drawer.material_maps || occlusionShows() }, "the ambient occlusion darkens the part and keeps what its occlusion map darkens"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Torus); return true }, "the torus is loaded again"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.sky = false; state.occlusion = false; state.view_dirty = true; return true }, "both are turned off again"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return agrees() }, "the GPU picture agrees with the software picture again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Checker); state.nearest = true; refilter(); return true }, "the Checker with nearest texels is back"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.nearest = false; refilter(); return true }, "it is turned off again"),
    kit.Wait(2),

    // the switches change the pictures
    kit.Check(proc(ctx: ^kit.Context) -> bool { loadSample(.Glowing); state.material_maps = false; state.view_dirty = true; return true }, "the emissive and occlusion switch is turned off"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !glowShowsNow() }, "the glow is gone from the software view"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.material_maps = true; state.view_dirty = true; return true }, "it is turned on again"),
    kit.Wait(2),
}

// The software view itself shows the glow (a bright green average)
glowShowsNow :: proc() -> bool {
    green: int
    for i in 0 ..< VIEW_WIDTH * VIEW_HEIGHT { green += int(state.pixels[0][i * 4 + 1]) - int(state.pixels[0][i * 4]) }
    return green > 1_000_000
}
