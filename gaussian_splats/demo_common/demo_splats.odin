#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:slice"
import "core:time"
import splats ".."
import splats_gltf "../glue_gltf"
import gltf2 "../../rendering/gltf/glTF2"
import kit "../../demo_kit"
import ui "../../immediate_ui"
import ui_default "../../immediate_ui/default_style"
import ui_kit "../../immediate_ui/kit"

@(private = "package")
demo_splats: kit.Demo = {
    name = "splats",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

// Gaussian splats drawn by the CPU reference: each frame the splats of the budget are projected to screen ellipses, sorted back to front
// by 1/z and blended into a 480 x 270 picture. The controls are immediate_ui widgets in a panel beside the picture: the scene list (the procedural
// scenes and what is made from files of assets/gaussian_splats, which are not in the repository), the camera (drag the picture, wheel, slider), how many
// splats are drawn (the splats are ordered most important first, so the budget cuts the least visible ones; or the count follows the frame time, splats.Budget),
// the graphics card draw, harmonics and coverage. Big captures are cut into chunks (ChunksSelect picks the splats of each frame by distance). The numbers under the picture say what each stage costs.
VIEW_W :: 480
VIEW_H :: 270
BACKGROUND :: [3]u8{30, 34, 40}
CAPTURE_PATH :: "gaussian_splats/plush.splat"
CLOUD_PATH :: "gaussian_splats/bicycle-7k-mini.splat"
PLY_PATH :: "gaussian_splats/bonsai-7k.ply"
GLTF_PATH :: "gaussian_splats/khr_lego/lego.gltf"
STREAM_PATHS :: [?]string{"gaussian_splats/bonsai-7k.splatc", "gaussian_splats/garden-7k.splatc", "gaussian_splats/khr_lego/lego.splatc"} // the first one that is there (bonsai has harmonics)
STREAM_BLOCKS :: 100          // 410 000 splats (26 MB) resident at most
STREAM_BYTES :: 8 * 1024 * 1024 // read per frame at most
FIRST_VIEW_BYTES :: 250_000 // the first picture waits for the nearest chunks that fit in this many bytes of the file
FIRST_VIEW_FRAMES :: 600     // and not longer than this (a chunk that cannot be read never arrives)
// the working folder is odin_utilities (odin run, the capture tool) or the library folder (VS Code)
ASSET_ROOTS :: [?]string{"assets/", "../assets/"}

readAsset :: proc(name: string) -> (bytes: []u8, ok: bool) {
    for root in ASSET_ROOTS {
        bytes, ok = readFile(fmt.tprintf("%s%s", root, name), context.allocator)
        if ok { return }
    }
    return nil, false
}

scene: [SPLATS_MAX]splats.Splat
scene_count: int
budget: int
governor: splats.Budget
auto_budget: bool
TARGET_MS :: 33.0         // the frame time the automatic budget aims for
projected: [SPLATS_MAX]splats.Projected
order: [SPLATS_MAX]u32
keys: [SPLATS_MAX]u16
counts: [splats.SORT_BUCKETS]u32
pixels: []u8           // the picture (heap, MAX_W x MAX_H at most): the graphics card draw fills the place the layout gives, the CPU reference VIEW_W x VIEW_H
picture_w, picture_h: int = VIEW_W, VIEW_H // the size of this frame's picture
MAX_W :: 2560
MAX_H :: 1440
view_texture: kit.Texture
// Opaque objects (objects.odin): spheres and a floor, rendered by rays into a buffer at most OBJECTS_W wide and shown under the splats, which fade where they meet
// them. The same buffer feeds the CPU reference and the graphics card (as a depth texture), so the two pictures can be compared.
OBJECTS_W :: 640
objects_on: bool
draw_pool: ^splats.ParallelPool   // the threads of the CPU reference draw (nil: one thread, always on the web)
objects_mesh: bool          // the objects come from the software mesh renderer, not from the analytic spheres
objects_soft: f32 = 0.5      // the fade distance, in the units of the scene
objects_color: [OBJECTS_W * OBJECTS_W * 4]u8
objects_depth: [OBJECTS_W * OBJECTS_W]f32
OBJECT_SPHERES := [?]splats.Sphere{{{0, 1.3, 0}, 1.0, {235, 140, 50}}, {{2.0, 0.8, -1.2}, 0.7, {70, 140, 230}}, {{-1.8, 0.6, 1.4}, 0.55, {110, 200, 120}}}
distance: f32
// The camera turns by dragging with the left button: the angles are state, so a mouse that only moves does not throw the view around.
azimuth: f32 = 0.6
elevation: f32 = 0.3
DRAG_TURN :: 0.006
dragging: bool           // a press that began on the picture, not on a control, turns the camera until the button is up
visible: int
drawn_count: int           // the budget this frame was drawn with (the automatic budget changes `budget` after it)
blended: int
project_us, sort_us, draw_us: f32
using_capture: bool
gpu_mode: bool
gpu_ready: bool
compare_pending: bool
difference: f32 = -1      // mean absolute colour difference between the GPU picture and the CPU reference (0 .. 255), -1 before the first comparison
gpu_us: f32
// the chunk path: the whole cloud on the heap (a capture is millions of splats), its chunks, and what the last frame chose
chunk_mode: bool
cloud: []splats.Splat
chunks: [splats.CHUNKS_MAX]splats.Chunk
chunk_count: int
candidates: [splats.CHUNKS_MAX]splats.Candidate
chosen: [splats.CHUNKS_MAX]splats.Selected
chunks_drawn: int
select_us: f32
coverage_rows: [][splats.COVERAGE_STEPS]f32 // the measured coverage of each chunk (heap, made when a cloud is loaded)
// the streamed cloud (key U, a chunked file made by tool/chunkfile): the pool holds what the view needs, the file the rest
streaming: bool
stream: splats.Stream
stream_file: rawptr
stream_pool: []splats.Splat
stream_next: []i32
stream_first, stream_last: []i32
stream_loaded, stream_stamp: []u32
stream_frame: u32
stream_sh: []f16      // the harmonics of the pool (the same layout as the pool)
stream_dirty: []bool
stream_read_bytes: int
stream_resident: int
stream_file_splats: int
stream_scratch: []u8
stream_whole: bool // every pick of this frame is resident in full (the planned number may be steered only then)
stream_settled: bool // every pick of the frame is resident in full (the status of the first picture is for a page check)
stream_view_ready: bool // the first view (the nearest chunks) is resident, or the wait ran out: drawing starts
coverage_on: bool                            // ChunksSelect grows prefixes by the measured coverage (V switches to the area estimate)
// spherical harmonics of the trainer file (key P): coefficients in file order, the frame that turns directions back into the file's
sh: []f16
sh_degree: int
sh_frame: splats.ShFrame
sh_on: bool
gui: ^Gui               // the controls (immediate_ui over the kit)
scene_choice: int       // the entry of the scene list that is shown
scene_before_stream: int
notice: string          // what went wrong with the last choice (a file that is not in assets), empty when all is fine
scene_index: int       // which procedural scene the keys N cycles (scene_more.odin)
thinning: splats.Thinning // what ChunksSelect decided about single splats (the projection applies it)
fill: f32 = 1          // what the chosen budget is multiplied by so that the splats that are drawn come to `budget` (the thinning is planned on the chunks' spheres, the picture cuts what is off screen)
focus: f32              // 0 thins every chunk by the same share, 1 cuts the far chunks first (ChunksSelect)
sh_gpu: bool            // the harmonics are in a GPU texture: the draw shades, the CPU does not

Gui :: struct {
    storage: ui.Storage(512, 1024, 128, 8192),
    ctx: ui.Context,
    painter: ui_default.Painter,
    style: ui.Style,
}

init :: proc(ctx: ^kit.Context) {
    ctx.background = {20, 22, 28, 255}
    free(gui)
    gui = new(Gui)
    if pixels == nil { pixels = make([]u8, MAX_W * MAX_H * 4) }
    ui_kit.PainterInit(&gui.painter)
    gui.style = ui_default.StyleMake()
    ui.UiInit(&gui.ctx, &gui.storage, ui_default.Measure, &gui.painter)
    scene_choice, notice, dragging, focus = 0, "", false, 0
    scene_count = sceneProcedural(scene[:])
    budget = min(scene_count, 11000)
    governor = splats.BudgetMake(TARGET_MS, 200, scene_count, budget)
    auto_budget = false
    distance = 9
    azimuth, elevation = 0.6, 0.3
    using_capture = false
    gpu_mode = false
    chunk_mode = false
    gpu_ready = splats_drawer.init != nil && splats_drawer.init()
    difference = -1
    if draw_pool == nil { draw_pool = splats.ParallelStart() }
}

// The procedural scene `index` on the plain (non chunked) path again
selectScene :: proc(index: int) {
    scene_index = index % SCENE_COUNT
    streamClose()
    scene_count = sceneByIndex(scene_index, scene[:])
    budget = min(scene_count, 11000)
    governor = splats.BudgetMake(TARGET_MS, 200, scene_count, budget)
    distances: [SCENE_COUNT]f32 = SCENE_DISTANCES
    distance = distances[scene_index]
    chunk_mode = false
    using_capture = false
}

finit :: proc(ctx: ^kit.Context) {
    delete(pixels)
    pixels = nil
    free(gui)
    gui = nil
    streamClose()
    meshObjectsFree()
    splats.ParallelStop(draw_pool)
    draw_pool = nil
    delete(cloud)
    cloud = nil
    delete(coverage_rows)
    coverage_rows = nil
    delete(sh)
    sh = nil
    if gpu_ready { splats_drawer.unload() }
    gpu_ready = false
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TEXTURE_NONE
}

// The capture is y down and not fitted: the same steps as tool/inspect (import, order, flip, level).
loadCapture :: proc() -> bool {
    bytes, ok := readAsset(CAPTURE_PATH)
    if !ok { return false }
    defer delete(bytes)
    n: int = splats.SplatDecode(bytes, scene[:])
    scratch: []f32 = make([]f32, n)
    defer delete(scratch)
    n = splats.SplatsImport(scene[:n], scratch)
    splats.SplatsOrder(scene[:n])
    n = min(n, 16000)
    splats.SplatsFlipY(scene[:n])
    sample: [][3]f32 = make([][3]f32, min(n, 6000))
    distances: []f32 = make([]f32, len(sample))
    defer delete(sample)
    defer delete(distances)
    if rotation, found := splats.SplatsLevel(scene[:n], sample, distances, 7); found {
        splats.SplatsRotate(scene[:n], rotation)
    }
    lo, hi := splats.SplatsBounds(scene[:n])
    splats.SplatsTranslate(scene[:n], {0, -(lo.y + hi.y) / 2 + 1.5, 0})
    scene_count = n
    budget = min(n, 6000)
    governor = splats.BudgetMake(TARGET_MS, 200, n, budget)
    distance = 11
    return true
}

streamClose :: proc() {
    if stream_file != nil { closeRange(stream_file) }
    stream_file = nil
    delete(stream_pool)
    delete(stream_next)
    delete(stream_first)
    delete(stream_last)
    delete(stream_loaded)
    delete(stream_stamp)
    delete(stream_sh)
    delete(stream_dirty)
    delete(stream_scratch)
    stream_sh, stream_dirty, stream_scratch = nil, nil, nil
    stream_pool, stream_next, stream_first, stream_last, stream_loaded, stream_stamp = nil, nil, nil, nil, nil, nil
    streaming = false
}

streamRead :: proc(user: rawptr, offset: u64, out: []u8) -> bool {
    return readRange(user, offset, out)
}

StreamOpen :: enum { FAILED, PENDING, DONE }

stream_wanted: bool        // U was pressed: the chunk file is being opened (on a page the header arrives some frames later)
stream_candidate: int      // the next file of STREAM_PATHS and ASSET_ROOTS to try
stream_probe: rawptr       // the file whose header is being read

// Opens a chunked file: only its header is read now, the splats come in as the view asks for them. A page reads asynchronously, so a header that is
// not there yet is PENDING: call again next frame (the candidate in work is remembered).
loadStream :: proc() -> StreamOpen {
    total: int = len(STREAM_PATHS) * len(ASSET_ROOTS)
    for stream_candidate < total {
        if stream_probe == nil {
            roots, names := ASSET_ROOTS, STREAM_PATHS
            path: string = fmt.tprintf("%s%s", roots[stream_candidate % len(roots)], names[stream_candidate / len(roots)])
            handle, ok := openRange(path)
            if !ok {
                stream_candidate += 1
                continue
            }
            stream_probe = handle
        }
        switch streamHeader(stream_probe) {
        case .PENDING:
            return .PENDING
        case .DONE:
            stream_probe, stream_candidate = nil, 0
            return .DONE
        case .FAILED:
            closeRange(stream_probe)
            stream_probe = nil
            stream_candidate += 1
        }
    }
    stream_candidate = 0
    return .FAILED
}

// Reads the header and the chunk table of an opened file and, when they are there, makes it the streamed cloud (DONE); the handle stays open then.
streamHeader :: proc(handle: rawptr) -> StreamOpen {
    // the table of up to CHUNKS_MAX chunks is read whole
    header: []u8 = make([]u8, splats.ChunkFileDataOffset(splats.CHUNKS_MAX))
    defer delete(header)
    if !readRange(handle, 0, header[:splats.CHUNK_FILE_HEADER_BYTES]) {
        return .PENDING if rangePending() else .FAILED
    }
    chunk_total: int = int((^u32)(&header[8])^)
    if chunk_total <= 0 || chunk_total > splats.CHUNKS_MAX {
        return .FAILED
    }
    if !readRange(handle, 0, header[:splats.ChunkFileDataOffset(chunk_total)]) {
        return .PENDING if rangePending() else .FAILED
    }
    rows: [][splats.COVERAGE_STEPS]f32 = make([][splats.COVERAGE_STEPS]f32, splats.CHUNKS_MAX)
    info, header_ok := splats.ChunkFileDecodeHeader(header, chunks[:], rows)
    count, file_splats, data_offset := info.chunk_count, info.splat_count, info.data_offset
    if !header_ok {
        delete(rows)
        return .FAILED
    }
    streamClose()
    delete(cloud)
    cloud = nil
    delete(sh)
    sh, sh_degree, sh_on, sh_gpu = nil, 0, false, false
    delete(coverage_rows)
    coverage_rows = rows
    coverage_on = true
    chunk_count = count
    stream_file = handle
    stream_file_splats = file_splats
    stream_pool = make([]splats.Splat, STREAM_BLOCKS * splats.STREAM_BLOCK)
    stream_next = make([]i32, STREAM_BLOCKS)
    stream_first, stream_last = make([]i32, count), make([]i32, count)
    stream_loaded, stream_stamp = make([]u32, count), make([]u32, count)
    splats.StreamInit(&stream, chunks[:count], data_offset, stream_pool, stream_next, stream_first, stream_last, stream_loaded, stream_stamp)
    stream_frame = 0
    stream_view_ready = false
    stream_settled = false
    streaming = true
    // harmonics: kept for the pool, in the file's frame; on the GPU as a texture of the pool, filled block by block
    stream_dirty = make([]bool, STREAM_BLOCKS)
    if info.sh_degree > 0 {
        stream_sh = make([]f16, len(stream_pool) * splats.ShPerSplat(info.sh_degree))
        splats.StreamEnableSh(&stream, info.sh_degree, info.sh_offset, stream_sh, stream_dirty)
        sh_degree, sh_frame, sh_on = info.sh_degree, info.sh_frame, true
        sh_gpu = gpu_ready && splats_drawer.sh_alloc != nil && splats_drawer.sh_alloc(len(stream_pool))
    }
    if info.packed {
        // the bytes of a read are unpacked through this buffer
        stream_scratch = make([]u8, splats.STREAM_BLOCK * (splats.PACKED_SPLAT_BYTES + splats.ShPackedBytes(info.sh_degree)))
        splats.StreamEnablePacked(&stream, stream_scratch, info.sh_scale, info.sh_scale_high)
    }
    chunk_mode = true
    scene_count = min(file_splats, SPLATS_MAX)
    budget = min(scene_count, 60000 if gpu_ready else 3000)
    governor = splats.BudgetMake(TARGET_MS, 200, scene_count, budget)
    distance = 11
    gpu_mode = gpu_ready
    return .DONE
}

// The coverage of every chunk (one time, a second or two for a million splats): sizes the scratch for the biggest chunk.
measureCoverage :: proc() {
    delete(coverage_rows)
    biggest: int = splats.ChunksBiggest(chunks[:chunk_count])
    keys: []u64 = make([]u64, splats.CoverageTableSize(biggest))
    clear: []f32 = make([]f32, len(keys))
    sizes: []f32 = make([]f32, biggest)
    defer delete(keys)
    defer delete(clear)
    defer delete(sizes)
    coverage_rows = make([][splats.COVERAGE_STEPS]f32, chunk_count)
    splats.ChunksCoverage(cloud, chunks[:chunk_count], {keys, clear, sizes}, coverage_rows)
    coverage_on = true
}

// V: the measured coverage or the area estimate decides how much a prefix grows
switchCoverage :: proc() {
    coverage_on = !coverage_on
    for i in 0 ..< chunk_count {
        chunks[i].coverage = coverage_rows[i][:] if coverage_on else nil
    }
}

// A big capture for the chunk path: the same steps as loadCapture on the whole cloud, then the cut into chunks. The frame budget is
// limited by SPLATS_MAX (the scratch of the draws), not by the size of the cloud.
loadCloud :: proc(trainer_file: bool) -> bool {
    bytes, ok := readAsset(PLY_PATH if trainer_file else CLOUD_PATH)
    if !ok { return false }
    defer delete(bytes)
    count: int = splats.PlyCount(bytes) if trainer_file else splats.SplatCount(bytes)
    fresh: []splats.Splat = make([]splats.Splat, count)
    n: int = 0
    degree: int = 0
    coefficients: []f16
    if trainer_file {
        n, _ = splats.PlyDecode(bytes, fresh)
        degree = splats.PlyShDegree(bytes)
        if degree > 0 {
            coefficients = make([]f16, count * splats.ShPerSplat(degree))
            degree = splats.PlyDecodeSh(bytes, coefficients)
        }
    } else {
        n = splats.SplatDecode(bytes, fresh)
    }
    frame: splats.ShFrame = splats.ShFrameMake()
    finishCloud(fresh, n, coefficients, degree, frame, count, true)
    return true
}

// J: a glTF file with KHR_gaussian_splatting (the Lego capture, node turned 45 degrees: its harmonics ride the frame)
loadGltf :: proc() -> bool {
    bytes: []u8
    directory: string
    ok: bool
    for root in ASSET_ROOTS {
        bytes, ok = readFile(fmt.tprintf("%s%s", root, GLTF_PATH), context.allocator)
        if ok {
            directory = fmt.tprintf("%sgaussian_splats/khr_lego", root)
            break
        }
    }
    if !ok { return false }
    defer delete(bytes)
    data, err := gltf2.parse(bytes, {gltf_dir = directory})
    if err != nil { return false }
    defer gltf2.unload(data)
    count, readable := splats_gltf.GltfSplatsCount(data)
    if !readable || count == 0 { return false }
    fresh: []splats.Splat = make([]splats.Splat, count)
    degree: int = splats_gltf.GltfSplatsShDegree(data)
    coefficients: []f16
    if degree > 0 { coefficients = make([]f16, count * splats.ShPerSplat(degree)) }
    n, decoded := splats_gltf.GltfSplatsDecode(data, fresh, coefficients, degree)
    if !decoded {
        delete(fresh)
        delete(coefficients)
        return false
    }
    frame: splats.ShFrame = splats.ShFrameMake()
    if rotation, found := splats_gltf.GltfSplatsRotation(data); found { splats.ShFrameRotate(&frame, rotation) }
    splats.SplatsFlipZ(fresh[:n]) // glTF is right, up, back
    splats.ShFrameFlipZ(&frame)
    finishCloud(fresh, n, coefficients, degree, frame, count, false)
    return true
}

// The steps every big capture shares: import, floor, chunks, coverage, GPU harmonics. Takes over `fresh` and `coefficients`.
finishCloud :: proc(fresh: []splats.Splat, count_in: int, coefficients: []f16, degree: int, frame_in: splats.ShFrame, count: int, flip_y: bool) {
    streamClose() // a stream keeps pointing at the chunk table that is about to be rebuilt
    n: int = count_in
    frame: splats.ShFrame = frame_in
    scratch: []f32 = make([]f32, n)
    defer delete(scratch)
    n = splats.SplatsImport(fresh[:n], scratch)
    if flip_y {
        splats.SplatsFlipY(fresh[:n]) // trainer captures are y down, glTF is y up
        splats.ShFrameFlipY(&frame)
    }
    sample: [][3]f32 = make([][3]f32, min(n, 6000))
    distances: []f32 = make([]f32, len(sample))
    defer delete(sample)
    defer delete(distances)
    if rotation, found := splats.SplatsLevel(fresh[:n], sample, distances, 7); found {
        splats.SplatsRotate(fresh[:n], rotation)
        splats.ShFrameRotate(&frame, rotation)
    }
    lo, hi := splats.SplatsBounds(fresh[:n])
    splats.SplatsTranslate(fresh[:n], {0, -(lo.y + hi.y) / 2 + 1.5, 0})
    delete(cloud)
    delete(sh)
    cloud = fresh[:n]
    sh, sh_degree, sh_frame, sh_on = coefficients, degree, frame, degree > 0
    sh_gpu = degree > 0 && gpu_ready && splats_drawer.sh_set != nil && splats_drawer.sh_set(coefficients, degree, count)
    chunk_count = splats.ChunksBuild(cloud, chunks[:])
    measureCoverage()
    chunk_mode = true
    scene_count = min(n, SPLATS_MAX)
    budget = min(scene_count, 60000 if gpu_ready else 3000)
    governor = splats.BudgetMake(TARGET_MS, 200, scene_count, budget)
    distance = 11
    gpu_mode = gpu_ready
}

// The scenes of the list: the procedural ones, then what is made from files of assets/gaussian_splats (they are not in the repository)
SCENE_LIST :: [?]string{"Garden", "Fireworks", "Aurora", "Jellyfish", "Galaxy", "Orrery", "Plush capture", "Bicycle, in chunks", "Bonsai with harmonics", "Lego glTF", "Streamed chunk file"}
SCENE_FILE_FIRST :: SCENE_COUNT // the first entry that needs a file

// Makes the scene of an entry of SCENE_LIST the one that is shown. False (and a notice) when its file is not there; the streamed file answers later (stream_wanted).
chooseScene :: proc(entry: int) -> bool {
    notice = ""
    fill = 1
    ok: bool = true
    switch entry {
    case 0 ..< SCENE_COUNT:
        selectScene(entry)
    case SCENE_COUNT:
        ok = loadCapture()
        if ok { using_capture, chunk_mode = true, false }
    case SCENE_COUNT + 1: ok = loadCloud(false)
    case SCENE_COUNT + 2: ok = loadCloud(true)
    case SCENE_COUNT + 3: ok = loadGltf()
    case SCENE_COUNT + 4: stream_wanted = true
    }
    if !ok { notice = "That scene needs a file of assets/gaussian_splats that is not there." }
    if ok && entry >= SCENE_FILE_FIRST && entry != SCENE_COUNT + 4 { using_capture = true }
    return ok
}

update :: proc(ctx: ^kit.Context) {
    // a press on the picture starts a turn of the camera (the pointer is over no control), dragging down lifts the camera
    over_ui: bool = ui.UiPointerOverUi(&gui.ctx)
    if kit.MousePressed(&ctx.input) { dragging = !over_ui }
    if !kit.MouseDown(&ctx.input) { dragging = false }
    if dragging {
        azimuth += ctx.input.mouse_delta.x * DRAG_TURN
        elevation = math.clamp(elevation + ctx.input.mouse_delta.y * DRAG_TURN, 0.05, 1.3)
    }
    if !over_ui && ctx.input.mouse_wheel != 0 { distance = math.clamp(distance - ctx.input.mouse_wheel, 3, 30) }
    if streamRequested() {
        scene_before_stream, scene_choice = scene_choice, SCENE_COUNT + 4
        chooseScene(scene_choice)
    }
    if stream_wanted {
        switch loadStream() {
        case .DONE: using_capture, stream_wanted = true, false
        case .FAILED:
            stream_wanted = false
            scene_choice = scene_before_stream
            notice = "No chunk file in assets/gaussian_splats (tool/chunkfile makes one)."
        case .PENDING:
        }
    }
}

// What the chunk path adds to the status line.
chunkText :: proc() -> string {
    if stream_wanted { return ", opening the chunk file" }
    if !chunk_mode { return "" }
    text: string = fmt.tprintf(", %d chunks of %d, select %.2f ms, growth by %s", chunks_drawn, chunk_count, select_us / 1000, "coverage" if coverage_on else "area")
    if streaming {
        harmonics: string = fmt.tprintf(", harmonics degree %d %s", sh_degree, ("on, GPU" if sh_gpu && gpu_mode else "on, CPU") if sh_on else "off") if sh_degree > 0 else ""
        if !stream_view_ready { return fmt.tprintf("%s, waiting for the first view: %d of %d splats resident", text, stream_resident, stream_file_splats) }
        return fmt.tprintf("%s, streamed: %d of %d splats resident, %.1f MB read this frame%s", text, stream_resident, stream_file_splats, f32(stream_read_bytes) / 1048576, harmonics)
    }
    if sh_degree > 0 {
        return fmt.tprintf("%s, harmonics degree %d %s", text, sh_degree, ("on, GPU" if sh_gpu && gpu_mode else "on, CPU") if sh_on else "off")
    }
    return text
}

draw :: proc(ctx: ^kit.Context) {
    target: [3]f32 = {0, 1.3, 0}
    eye: [3]f32 = target + {math.cos(elevation) * math.cos(azimuth), math.sin(elevation), math.cos(elevation) * math.sin(azimuth)} * distance
    picture_w, picture_h = renderSize()
    view: splats.View = splats.ViewMake(eye, target, {0, 1, 0}, picture_w, picture_h, 47)

    // the objects of the scene: their picture and depth (the buffer is the picture's size up to OBJECTS_W wide)
    fade: splats.SceneDepth
    objects_w, objects_h: int
    if objects_on {
        objects_w = min(picture_w, OBJECTS_W)
        objects_h = clamp(picture_h * objects_w / picture_w, 1, OBJECTS_W)
        if objects_mesh {
            meshObjectsRender(meshObjectsCamera(target, azimuth, elevation, distance, 47), objects_w, objects_h, BACKGROUND, objects_color[:objects_w * objects_h * 4], objects_depth[:objects_w * objects_h])
        } else {
            splats.ObjectsRender(view, {spheres = OBJECT_SPHERES[:], floor = true, floor_y = 0}, objects_w, objects_h, BACKGROUND, objects_color[:objects_w * objects_h * 4], objects_depth[:objects_w * objects_h], 2)
        }
        fade = {depth = objects_depth[:objects_w * objects_h], width = objects_w, height = objects_h, softness = objects_soft}
    }
    on_card: bool = gpu_mode && gpu_ready
    if !on_card {
        clearPicture(pixels[:picture_w * picture_h * 4], picture_w, picture_h, objects_w, objects_h)
    }
    shown_direct: bool // the picture is the render target of the framework, shown without a read to the CPU
    started: time.Tick = time.tick_now()
    drawn_count = budget
    all: []splats.Splat = scene[:]
    chosen_total: int
    if chunk_mode {
        all = cloud
        chunks_drawn, chosen_total = splats.ChunksSelect(chunks[:chunk_count], view, min(int(f32(budget) * fill), SPLATS_MAX), candidates[:], chosen[:], focus, &thinning)
        select_us = f32(time.duration_microseconds(time.tick_since(started)))
        visible = 0
        if streaming {
            // read what the pick asks for, as far as this frame's byte budget goes; a chunk draws what is resident
            all = stream.pool
            stream_frame += 1
            left: int = STREAM_BYTES
            have_of: [splats.CHUNKS_MAX]int
            // while the first picture waits only the nearest chunks are asked for: on a slow link the requests in flight share the speed, so asking for
            // the others too made the nearest ones arrive about 6 times later (measured: 1 MB a second, 7.3 s to the first picture)
            first_need: [splats.CHUNKS_MAX]int
            asked: int = chunks_drawn if stream_view_ready else splats.StreamFirstViewCount(stream, chosen[:chunks_drawn], FIRST_VIEW_BYTES, first_need[:])
            for pick, i in chosen[:asked] {
                // a first view asks for the part of the chunk it needs (the nearest chunk can be a quarter of the cloud)
                wanted: int = int(pick.count) if stream_view_ready else first_need[i]
                have_of[i] = splats.StreamFetch(&stream, int(pick.chunk), wanted, stream_frame, streamRead, stream_file, &left)
            }
            // the first picture waits for the nearest chunks (about 1 MB of them), so a slow link shows the view at once instead of chunks popping in
            if !stream_view_ready && (splats.StreamFirstViewReady(stream, chosen[:chunks_drawn], FIRST_VIEW_BYTES) || stream_frame > FIRST_VIEW_FRAMES) {
                stream_view_ready = true
                streamFirstPicture()
            }
            if stream_view_ready {
                for pick, i in chosen[:chunks_drawn] {
                    if have_of[i] == 0 { continue }
                    visible += splats.StreamProject(stream, int(pick.chunk), have_of[i], view, projected[visible:], pick.grow if have_of[i] == int(pick.count) else splats.ChunkGrow(chunks[pick.chunk], have_of[i]), splats.ThinOf(thinning, pick))
                }
            }
            // the planned number is steered by what is drawn: a view whose chunks are still arriving draws less than planned and must not push `fill` up (it asked
            // for 8 times the budget, i.e. the whole Lego file, before the first part was there)
            stream_whole = true
            for pick, i in chosen[:chunks_drawn] {
                if have_of[i] < int(pick.count) { stream_whole = false; break }
            }
            // what is left of the byte budget reads ahead beside the view (a turn of the camera finds its chunks resident)
            if stream_view_ready && !stream_settled {
                complete: bool = true
                for pick, i in chosen[:chunks_drawn] {
                    if have_of[i] < int(pick.count) { complete = false; break }
                }
                if complete {
                    stream_settled = true
                    streamSettled()
                }
            }
            // only once the view is complete: on a slow link a prefetch asked at once for every chunk beside the view (a read that is not there yet costs no budget),
            // so the whole 31 MB Lego file was on the wire before the view was whole
            if stream_settled {
                splats.StreamPrefetch(&stream, view, 1.4, candidates[:], stream_frame, streamRead, stream_file, &left)
            }
            stream_read_bytes = STREAM_BYTES - left
            for b in 0 ..< STREAM_BLOCKS {
                if splats.StreamTakeDirty(&stream, b) && sh_gpu && splats_drawer.sh_update != nil {
                    splats_drawer.sh_update(stream_sh, sh_degree, b * splats.STREAM_BLOCK, splats.STREAM_BLOCK)
                }
            }
            stream_resident = 0
            for i in 0 ..< chunk_count { stream_resident += int(stream_loaded[i]) }
        } else {
            for pick in chosen[:chunks_drawn] {
                chunk: splats.Chunk = chunks[pick.chunk]
                visible += splats.SplatsProject(cloud[chunk.start:][:pick.count], view, projected[visible:], chunk.start, pick.grow, splats.ThinOf(thinning, pick))
            }
        }
    } else {
        visible = splats.SplatsProject(scene[:budget], view, projected[:])
    }
    // the thinning plans with the chunks' spheres: when the budget is what limits the picture, steer the planned number so that the drawn one comes to `budget`
    if chunk_mode && visible > 0 && (!streaming || stream_whole) && f32(chosen_total) >= 0.9 * f32(min(int(f32(budget) * fill), SPLATS_MAX)) {
        fill = math.clamp(fill * math.pow(f32(budget) / f32(visible), 0.3), 0.3, 8)
    }
    // the planned number is only about the budget (see `fill`): the budget stays a cap, and what is cut is the end of the list, the farthest chunk
    visible = min(visible, drawn_count)
    sh_view: splats.ShView = {frame = sh_frame, eye = eye, by_source = streaming}
    coefficients: []f16 = stream_sh if streaming else sh
    gpu_shades: bool = gpu_mode && gpu_ready && sh_gpu
    if chunk_mode && sh_on && !gpu_shades {
        splats.ShShade(projected[:visible], all, coefficients, sh_degree, sh_frame, eye, streaming)
    }
    project_done: time.Tick = time.tick_now()
    splats.SplatsSort(projected[:visible], order[:], keys[:], &counts)
    sort_done: time.Tick = time.tick_now()
    if gpu_mode && gpu_ready {
        if objects_on && splats_drawer.scene_set != nil {
            splats_drawer.scene_set(objects_color[:objects_w * objects_h * 4], objects_depth[:objects_w * objects_h], objects_w, objects_h, objects_soft)
        } else if splats_drawer.scene_clear != nil {
            splats_drawer.scene_clear()
        }
        card_sh: ^splats.ShView = &sh_view if chunk_mode && sh_on && gpu_shades else nil
        // the comparison needs the pixels of the card, so it reads them; else the render target is shown as it is
        if splats_drawer.render != nil && !compare_pending {
            timed: bool = measure_on && splats_drawer.sync != nil
            if timed { splats_drawer.sync() }
            render_start: time.Tick = time.tick_now()
            native, flipped := splats_drawer.render(all, projected[:visible], order[:visible], view, picture_w, picture_h, BACKGROUND, card_sh)
            if timed && measure_count < MEASURE_FRAMES {
                splats_drawer.sync()
                measure_times[measure_count] = time.duration_milliseconds(time.tick_since(render_start))
                measure_count += 1
            }
            kit.TextureUnload(ctx, view_texture)
            view_texture = kit.TextureWrap(ctx, native, flipped)
            shown_direct = view_texture != kit.TEXTURE_NONE
        }
        if !shown_direct {
            splats_drawer.pixels(all, projected[:visible], order[:visible], view, picture_w, picture_h, BACKGROUND, pixels[:picture_w * picture_h * 4], card_sh)
        }
        blended = 0
    } else {
        blended = splats.SplatsDraw(projected[:visible], order[:visible], pixels[:picture_w * picture_h * 4], picture_w, picture_h, fade, draw_pool)
    }
    project_us = f32(time.duration_microseconds(time.tick_diff(started, project_done)))
    sort_us = f32(time.duration_microseconds(time.tick_diff(project_done, sort_done)))
    draw_us = f32(time.duration_microseconds(time.tick_since(sort_done)))
    // C: the CPU reference of this very frame against the GPU picture
    if compare_pending && gpu_mode && gpu_ready {
        cpu_pixels: []u8 = make([]u8, picture_w * picture_h * 4, context.temp_allocator)
        clearPicture(cpu_pixels, picture_w, picture_h, objects_w, objects_h)
        if chunk_mode && sh_on && gpu_shades {
            splats.ShShade(projected[:visible], all, coefficients, sh_degree, sh_frame, eye, streaming)
        }
        splats.SplatsDraw(projected[:visible], order[:visible], cpu_pixels, picture_w, picture_h, fade, draw_pool)
        total: int = 0
        for i in 0 ..< picture_w * picture_h {
            for k in 0 ..< 3 {
                total += abs(int(pixels[i * 4 + k]) - int(cpu_pixels[i * 4 + k]))
            }
        }
        difference = f32(total) / f32(picture_w * picture_h * 3)
    }
    if gpu_mode { compare_pending = false }

    // The automatic budget takes the time of this frame (project, sort, draw) and sets the count of the next one.
    if auto_budget {
        budget = splats.BudgetUpdate(&governor, (project_us + sort_us + draw_us) / 1000)
    }
    if !shown_direct {
        kit.TextureUnload(ctx, view_texture)
        view_texture = kit.TextureFromPixels(ctx, picture_w, picture_h, pixels[:picture_w * picture_h * 4])
    }
    guiFrame(ctx)
}

// The picture under the splats: the background, or the objects (`objects_w` > 0: their buffer, nearest sample) when they are on
clearPicture :: proc(out: []u8, width, height, objects_w, objects_h: int) {
    for y in 0 ..< height {
        for x in 0 ..< width {
            at: int = (y * width + x) * 4
            if objects_w > 0 {
                from: int = (min(y * objects_h / height, objects_h - 1) * objects_w + min(x * objects_w / width, objects_w - 1)) * 4
                out[at], out[at + 1], out[at + 2], out[at + 3] = objects_color[from], objects_color[from + 1], objects_color[from + 2], 255
            } else {
                out[at], out[at + 1], out[at + 2], out[at + 3] = BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255
            }
        }
    }
}

// The size of this frame's picture: the graphics card draws as many pixels as the place of the picture has (what the layout gave it in the last frame, as
// far as MAX_W x MAX_H), the CPU reference stays small, it takes about a second a million pixels.
renderSize :: proc() -> (width, height: int) {
    if !(gpu_mode && gpu_ready) { return VIEW_W, VIEW_H }
    rect, found := ui.UiElementRect(&gui.ctx, ui.UiIdPath("view"))
    if !found || rect.z < 16 || rect.w < 16 { return VIEW_W, VIEW_H }
    scale: f32 = ui_default.PainterScale(&gui.painter)
    shrink: f32 = min(1, f32(MAX_W) / (rect.z * scale), f32(MAX_H) / (rect.w * scale))
    return max(int(rect.z * scale * shrink), 16), max(int(rect.w * scale * shrink), 16)
}

// The picture of the splats inside its place in the layout
viewDraw :: proc(c: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^ui_default.Painter = ui_default.PainterOf(c)
    // the picture keeps its shape and takes the biggest size that fits the place the layout leaves (the window can be resized), at the top and in the middle
    scale: f32 = min(info.rect.z / f32(picture_w), info.rect.w / f32(picture_h))
    fitted: ui.Rect = {info.rect.x + (info.rect.z - f32(picture_w) * scale) / 2, info.rect.y, f32(picture_w) * scale, f32(picture_h) * scale}
    if painter.draw_texture != nil { painter.draw_texture(painter, u32(view_texture), {}, fitted, {255, 255, 255, 255}) }
}

// The controls and the numbers: a panel on the left, the picture and what it shows on the right.
guiFrame :: proc(ctx: ^kit.Context) {
    ui_kit.Begin(&gui.ctx, &gui.painter, &gui.style, ctx)
    c: ^ui.Context = &gui.ctx
    chunked: bool = chunk_mode && coverage_rows != nil
    if ui.UiRow(c, {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(12), gap = 12}) {
        if ui.UiPanel(c, "controls", {size = {ui.Fixed(290), ui.Grow()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(14), gap = 8}) {
            ui.UiTitle(c, "Gaussian splats")
            ui.UiLabelDim(c, "Scene")
            before: int = scene_choice
            options: [len(SCENE_LIST)]string = SCENE_LIST
            if ui.UiDropdown(c, "##scene", options[:], &scene_choice, {ui.Grow(), {}}) {
                scene_before_stream = before
                if !chooseScene(scene_choice) { scene_choice = before }
            }
            if notice != "" { ui.UiLabelDim(c, notice, .WORDS) }
            ui.UiLabelDim(c, "Camera: drag the picture to turn it, wheel or slider to move closer", .WORDS)
            ui.UiSlider(c, "##distance", &distance, 3, 30, {ui.Grow(), {}}, "%.1f")
            ui.UiSeparator(c)
            ui.UiLabelDim(c, "Splats drawn")
            if ui.UiSliderInt(c, "##budget", &budget, 1, max(scene_count, 2), {ui.Grow(), {}}) { governor.count = max(budget, governor.minimum) }
            ui.UiSwitch(c, "Follow the frame time (33 ms)##auto", &auto_budget)
            ui.UiLabelDim(c, "Which splats go first: all alike (left) or the farthest (right)", .WORDS)
            ui.UiSlider(c, "##focus", &focus, 0, 1, {ui.Grow(), {}}, "%.2f", !chunk_mode)
            ui.UiSeparator(c)
            ui.UiSwitch(c, "Draw on the graphics card##gpu", &gpu_mode, {}, !gpu_ready)
            if ui.UiButton(c, "Compare with the CPU reference##compare", {ui.Grow(), {}}, !gpu_ready || !gpu_mode) { compare_pending = true }
            ui.UiSwitch(c, "Spherical harmonics##harmonics", &sh_on, {}, sh_degree == 0)
            ui.UiSwitch(c, "Objects in the scene##objects", &objects_on)
            ui.UiSwitch(c, "Objects from a mesh renderer##meshobjs", &objects_mesh, {}, !objects_on)
            ui.UiLabelDim(c, "A splat fades over this distance where it meets an object", .WORDS)
            ui.UiSlider(c, "##fade", &objects_soft, 0.05, 2, {ui.Grow(), {}}, "%.2f", !objects_on)
            coverage: bool = coverage_on
            if ui.UiSwitch(c, "Measured coverage for levels##coverage", &coverage, {}, !chunked) { switchCoverage() }
        }
        if ui.UiColumn(c, {size = {ui.Grow(), ui.Grow()}, gap = 8}) {
            ui.UiCustom(c, "view", viewDraw, {ui.Grow(), ui.Grow()})
            ui.UiLabel(c, fmt.tprintf("%s: %d of %d splats%s%s, %d in view, %s", "capture" if using_capture else "procedural", budget, scene_count, " (following the frame time)" if auto_budget else "", chunkText(), visible, fmt.tprintf("graphics card (%s)", splats_drawer.name) if gpu_mode && gpu_ready else fmt.tprintf("%d pixels blended by the CPU reference", blended)), .WORDS)
            timing: [3]f32 = {project_us, sort_us, draw_us}
            // the times differ from run to run, and a stored picture must not hold them
            when kit.DEMO_CAPTURE { timing = {} }
            // one line a number: the digits change every frame, and in one line the whole row jittered with them
            ui.UiLabelDim(c, fmt.tprintf("Project: %.2f ms", timing[0] / 1000))
            ui.UiLabelDim(c, fmt.tprintf("Sort: %.2f ms", timing[1] / 1000))
            ui.UiLabelDim(c, fmt.tprintf("Draw: %.1f ms", timing[2] / 1000))
            if difference >= 0 { ui.UiLabelDim(c, fmt.tprintf("Graphics card against CPU reference: mean difference %.2f of 255", difference), .WORDS) }
        }
    }
    ui.UiEnd(c)
    ui.UiRender(c)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return visible <= drawn_count }, "no more splats are projected than the budget"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return blended >= 0 }, "the draw counts its pixels"),
}

target: ui.Vec2

// Aims the next click at a control of the panel, at `along` (0 .. 1) of its width: a click on a slider sets the value there
aim :: proc(name: string, along: f32 = 0.5) -> bool {
    rect, found := ui.UiElementRect(&gui.ctx, ui.UiIdPath("controls", name))
    if found { target = {rect.x + rect.z * along, rect.y + rect.w * 0.5} }
    return found
}

// An option of the scene list (the list has to be open)
aimScene :: proc(entry: u32) -> bool {
    rect, found := ui.UiElementRect(&gui.ctx, ui.IdFromIndex(entry, ui.IdFromString("popup", ui.UiIdPath("controls", "##scene"))))
    if found { target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
    return found
}

// The measurement (SPLATS_MEASURE): the garden on the graphics card with every splat in the budget, MEASURE_FRAMES frames of render + GPU
// between two syncs (the median), then one comparison with the CPU reference. Run it once per build to compare two (a target format).
MEASURE_FRAMES :: 200
measure_on: bool
measure_times: [MEASURE_FRAMES]f64
measure_count: int

@(init)
measure_install :: proc "contextless" () {
    // `demos` holds a copy of demo_splats (demos.odin), made before this runs
    when SPLATS_MEASURE { demos[0].script = measure_script }
}

measure_script: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_count > 5000 }, "the scene was made"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        gpu_mode = gpu_ready
        budget = scene_count
        governor.count = budget
        return true
    }, "the graphics card draws every splat"),
    kit.Wait(20),
    kit.Check(proc(ctx: ^kit.Context) -> bool { measure_on = true; return true }, "time the draw"),
    kit.Wait(MEASURE_FRAMES + 5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { measure_on = false; compare_pending = true; return true }, "compare with the CPU reference"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        times: []f64 = measure_times[:measure_count]
        slice.sort(times)
        fmt.printfln("[MEASURE] %s, %d splats drawn of %d, picture %d x %d", splats_drawer.name if gpu_ready else "no drawer", visible, scene_count, picture_w, picture_h)
        fmt.printfln("[MEASURE] render + GPU, median of %d frames: %.2f ms; against the CPU reference: mean difference %.2f of 255", measure_count, times[len(times) / 2] if len(times) > 0 else 0, difference)
        return !gpu_ready || measure_count > 0
    }, "the draw was timed"),
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_count > 5000 }, "the scene was made"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return visible > 1000 && blended > 20000 }, "the splats are in view and blended"),
    kit.Capture("splats_start"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("##budget", 0.1) }, "the splat slider"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return budget < 9000 }, "a click at the left of the splat slider draws fewer"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("##budget", 0.9) }, "the splat slider again"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return budget > 9000 }, "a click at the right of the splat slider draws more"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Follow the frame time (33 ms)##auto") }, "the switch that follows the frame time"),
    kit.ClickAt(&target),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return auto_budget && budget >= governor.minimum && budget <= governor.maximum }, "the automatic budget stays inside its limits"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !auto_budget }, "the switch turns it off again"),
    // the automatic budget ends wherever the frame times of this machine put it: the pictures below need the same count every run
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        budget = 9500
        governor.count = budget
        return true
    }, "the budget is fixed again for the pictures"),
    // the framework draw (raylib and Karl2D have one; the headless test has none): the same picture as the reference
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Draw on the graphics card##gpu", 0.1) }, "the switch for the graphics card"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Compare with the CPU reference##compare") }, "the compare button"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !gpu_ready || (difference >= 0 && difference < 3) }, "the GPU picture agrees with the CPU reference"),
    kit.Capture("splats_gpu"),
    kit.Wait(1),
    // objects in the scene: the splats fade where they meet them, on the card as in the reference
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Objects in the scene##objects", 0.1) }, "the switch for the objects"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Compare with the CPU reference##compare") }, "the compare button with objects"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return objects_on && (!gpu_ready || (difference >= 0 && difference < 3)) }, "the objects and the fade agree with the CPU reference"),
    kit.Capture("splats_objects"),
    kit.Wait(1),
    // the same from a mesh renderer: its depth buffer feeds the fade
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Objects from a mesh renderer##meshobjs", 0.1) }, "the switch for the mesh objects"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Compare with the CPU reference##compare") }, "the compare button with mesh objects"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return objects_mesh && (!gpu_ready || (difference >= 0 && difference < 3)) }, "the mesh objects and the fade agree with the CPU reference"),
    kit.Capture("splats_mesh"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Objects from a mesh renderer##meshobjs", 0.1) }, "the switch for the mesh objects again"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !objects_mesh }, "the mesh objects are off again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Objects in the scene##objects", 0.1) }, "the switch for the objects again"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !objects_on }, "the objects are gone again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("Draw on the graphics card##gpu", 0.1) }, "the switch for the graphics card again"),
    kit.ClickAt(&target),
    kit.MoveTo({600, 400}),   // the press must start where the mouse already is, or the jump counts as a drag
    kit.Wait(1),
    kit.Drag({600, 400}, {700, 460}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return azimuth > 0.8 && elevation > 0.3 }, "dragging the picture turns the camera, down lifts it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("##distance", 0.1) }, "the distance slider"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return distance < 8 }, "a click at the left of the distance slider moves the camera closer"),
    kit.Capture("splats_end"),
    kit.Wait(1),
    // the list of scenes: another procedural scene, then the garden again
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("##scene") }, "the scene list"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimScene(1) }, "the second entry of the scene list"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_index == 1 && scene_choice == 1 }, "choosing an entry of the list shows that scene"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim("##scene") }, "the scene list again"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimScene(0) }, "the first entry of the scene list"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_index == 0 && scene_choice == 0 }, "and the garden again"),
    kit.Wait(1),
}
