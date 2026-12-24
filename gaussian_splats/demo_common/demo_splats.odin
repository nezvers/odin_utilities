#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:time"
import splats ".."
import splats_gltf "../glue_gltf"
import gltf2 "../../gltf_models/glTF2"
import kit "../../demo_kit"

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
// by 1/z and blended into a 480 x 270 picture that the kit shows. Mouse: the camera around the middle, W/S: distance, R/F: more or fewer
// splats (they are ordered most important first, so the budget cuts the least visible ones), B: the count follows the frame time (splats.Budget), L: the plush capture of assets/gaussian_splats
// when it is there (it is not in the repository), K: a big capture cut into chunks (ChunksSelect picks the splats of each frame by distance, then the GPU draws them). The numbers say what each stage costs on the CPU.
VIEW_W :: 480
VIEW_H :: 270
SHOWN :: kit.Rect{128, 40, 1024, 576}
BACKGROUND :: [3]u8{30, 34, 40}
CAPTURE_PATH :: "gaussian_splats/plush.splat"
CLOUD_PATH :: "gaussian_splats/bicycle-7k-mini.splat"
PLY_PATH :: "gaussian_splats/bonsai-7k.ply"
GLTF_PATH :: "gaussian_splats/khr_lego/lego.gltf"
STREAM_PATHS :: [?]string{"gaussian_splats/bonsai-7k.splatc", "gaussian_splats/garden-7k.splatc", "gaussian_splats/khr_lego/lego.splatc"} // the first one that is there (bonsai has harmonics)
STREAM_BLOCKS :: 100          // 410 000 splats (26 MB) resident at most
STREAM_BYTES :: 8 * 1024 * 1024 // read per frame at most
FIRST_VIEW_BYTES :: 1_000_000 // the first picture waits for the nearest chunks that fit in this many bytes of the file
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
pixels: [VIEW_W * VIEW_H * 4]u8
view_texture: kit.Texture
distance: f32
// The camera turns by dragging with the left button: the angles are state, so a mouse that only moves does not throw the view around.
azimuth: f32 = 0.6
elevation: f32 = 0.3
DRAG_TURN :: 0.006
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
cpu_pixels: [VIEW_W * VIEW_H * 4]u8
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
stream_view_ready: bool // the first view (the nearest chunks) is resident, or the wait ran out: drawing starts
coverage_on: bool                            // ChunksSelect grows prefixes by the measured coverage (V switches to the area estimate)
// spherical harmonics of the trainer file (key P): coefficients in file order, the frame that turns directions back into the file's
sh: []f16
sh_degree: int
sh_frame: splats.ShFrame
sh_on: bool
scene_index: int       // which procedural scene the keys N cycles (scene_more.odin)
sh_gpu: bool            // the harmonics are in a GPU texture: the draw shades, the CPU does not

init :: proc(ctx: ^kit.Context) {
    ctx.background = {20, 22, 28, 255}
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
    streamClose()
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

update :: proc(ctx: ^kit.Context) {
    dt: f32 = 1.0 / 60.0
    if kit.MouseDown(&ctx.input) {
        azimuth += ctx.input.mouse_delta.x * DRAG_TURN
        elevation = math.clamp(elevation - ctx.input.mouse_delta.y * DRAG_TURN, 0.05, 1.3)
    }
    if kit.KeyDown(&ctx.input, .W) { distance = max(distance - 6 * dt, 3) }
    if kit.KeyDown(&ctx.input, .S) { distance = min(distance + 6 * dt, 30) }
    if kit.KeyPressed(&ctx.input, .R) { budget = min(int(f32(budget) * 1.25) + 1, scene_count); governor.count = budget }
    if kit.KeyPressed(&ctx.input, .F) { budget = max(int(f32(budget) / 1.25), 1); governor.count = max(budget, governor.minimum) }
    if kit.KeyPressed(&ctx.input, .B) { auto_budget = !auto_budget }
    if kit.KeyPressed(&ctx.input, .G) && gpu_ready { gpu_mode = !gpu_mode }
    if kit.KeyPressed(&ctx.input, .C) { compare_pending = true }
    if kit.KeyPressed(&ctx.input, .L) {
        if loadCapture() { using_capture = true; chunk_mode = false }
    }
    if kit.KeyPressed(&ctx.input, .K) { using_capture = loadCloud(false) || using_capture }
    if kit.KeyPressed(&ctx.input, .P) { using_capture = loadCloud(true) || using_capture }
    if kit.KeyPressed(&ctx.input, .J) { using_capture = loadGltf() || using_capture }
    if kit.KeyPressed(&ctx.input, .U) { stream_wanted = true }
    if kit.KeyPressed(&ctx.input, .N) { selectScene(scene_index + 1) }
    if stream_wanted {
        switch loadStream() {
        case .DONE: using_capture, stream_wanted = true, false
        case .FAILED: stream_wanted = false
        case .PENDING:
        }
    }
    if kit.KeyPressed(&ctx.input, .V) && chunk_mode { switchCoverage() }
    if kit.KeyPressed(&ctx.input, .H) { sh_on = !sh_on && sh_degree > 0 }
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
    kit.DrawText(ctx, "splats: drag = camera, W/S distance, R/F splats, B budget, G GPU, C compare, L capture, K chunked capture, P with spherical harmonics, J glTF, H on/off, V coverage, U streamed, N next scene", {20, 10}, 20, kit.WHITE)
    target: [3]f32 = {0, 1.3, 0}
    eye: [3]f32 = target + {math.cos(elevation) * math.cos(azimuth), math.sin(elevation), math.cos(elevation) * math.sin(azimuth)} * distance
    view: splats.View = splats.ViewMake(eye, target, {0, 1, 0}, VIEW_W, VIEW_H, 47)

    for i in 0 ..< VIEW_W * VIEW_H {
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255
    }
    started: time.Tick = time.tick_now()
    drawn_count = budget
    all: []splats.Splat = scene[:]
    if chunk_mode {
        all = cloud
        chosen_total: int
        chunks_drawn, chosen_total = splats.ChunksSelect(chunks[:chunk_count], view, budget, candidates[:], chosen[:])
        select_us = f32(time.duration_microseconds(time.tick_since(started)))
        visible = 0
        if streaming {
            // read what the pick asks for, as far as this frame's byte budget goes; a chunk draws what is resident
            all = stream.pool
            stream_frame += 1
            left: int = STREAM_BYTES
            have_of: [splats.CHUNKS_MAX]int
            for pick, i in chosen[:chunks_drawn] {
                have_of[i] = splats.StreamFetch(&stream, int(pick.chunk), int(pick.count), stream_frame, streamRead, stream_file, &left)
            }
            // the first picture waits for the nearest chunks (about 1 MB of them), so a slow link shows the view at once instead of chunks popping in
            if !stream_view_ready && (splats.StreamFirstViewReady(stream, chosen[:chunks_drawn], FIRST_VIEW_BYTES) || stream_frame > FIRST_VIEW_FRAMES) {
                stream_view_ready = true
            }
            if stream_view_ready {
                for pick, i in chosen[:chunks_drawn] {
                    if have_of[i] == 0 { continue }
                    visible += splats.StreamProject(stream, int(pick.chunk), have_of[i], view, projected[visible:], splats.ChunkGrow(chunks[pick.chunk], have_of[i]))
                }
            }
            // what is left of the byte budget reads ahead beside the view (a turn of the camera finds its chunks resident)
            splats.StreamPrefetch(&stream, view, 1.4, candidates[:], stream_frame, streamRead, stream_file, &left)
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
                visible += splats.SplatsProject(cloud[chunk.start:][:pick.count], view, projected[visible:], chunk.start, pick.grow)
            }
        }
    } else {
        visible = splats.SplatsProject(scene[:budget], view, projected[:])
    }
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
        splats_drawer.pixels(all, projected[:visible], order[:visible], view, VIEW_W, VIEW_H, BACKGROUND, pixels[:], &sh_view if chunk_mode && sh_on && gpu_shades else nil)
        blended = 0
    } else {
        blended = splats.SplatsDraw(projected[:visible], order[:visible], pixels[:], VIEW_W, VIEW_H)
    }
    project_us = f32(time.duration_microseconds(time.tick_diff(started, project_done)))
    sort_us = f32(time.duration_microseconds(time.tick_diff(project_done, sort_done)))
    draw_us = f32(time.duration_microseconds(time.tick_since(sort_done)))
    // C: the CPU reference of this very frame against the GPU picture
    if compare_pending && gpu_mode && gpu_ready {
        for i in 0 ..< VIEW_W * VIEW_H {
            cpu_pixels[i * 4], cpu_pixels[i * 4 + 1], cpu_pixels[i * 4 + 2], cpu_pixels[i * 4 + 3] = BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255
        }
        if chunk_mode && sh_on && gpu_shades {
            splats.ShShade(projected[:visible], all, coefficients, sh_degree, sh_frame, eye, streaming)
        }
        splats.SplatsDraw(projected[:visible], order[:visible], cpu_pixels[:], VIEW_W, VIEW_H)
        total: int = 0
        for i in 0 ..< VIEW_W * VIEW_H {
            for k in 0 ..< 3 {
                total += abs(int(pixels[i * 4 + k]) - int(cpu_pixels[i * 4 + k]))
            }
        }
        difference = f32(total) / f32(VIEW_W * VIEW_H * 3)
    }
    if gpu_mode { compare_pending = false }

    // The automatic budget takes the time of this frame (project, sort, draw) and sets the count of the next one.
    if auto_budget {
        budget = splats.BudgetUpdate(&governor, (project_us + sort_us + draw_us) / 1000)
    }
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TextureFromPixels(ctx, VIEW_W, VIEW_H, pixels[:])
    kit.DrawTexture(ctx, view_texture, SHOWN)
    kit.DrawRectOutline(ctx, SHOWN, 1, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("%s: %d of %d splats%s%s, %d in view, %s", "capture" if using_capture else "procedural", budget, scene_count, " (auto, aims at 33 ms)" if auto_budget else "", chunkText(), visible, fmt.tprintf("GPU draw (%s)", splats_drawer.name) if gpu_mode && gpu_ready else fmt.tprintf("%d pixels blended by the CPU reference", blended)), {128, 630}, 18, kit.WHITE)
    timing: [3]f32 = {project_us, sort_us, draw_us}
    // the times differ from run to run, and a stored picture must not hold them
    when kit.DEMO_CAPTURE { timing = {} }
    kit.DrawText(ctx, fmt.tprintf("project %.2f ms   sort %.2f ms   draw %.1f ms%s", timing[0] / 1000, timing[1] / 1000, timing[2] / 1000, fmt.tprintf("   GPU against CPU reference: mean difference %.2f of 255", difference) if difference >= 0 else "   (G: GPU draw when the framework has one, C: compare it with the CPU reference)"), {128, 658}, 16, kit.LIGHT_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return visible <= drawn_count }, "no more splats are projected than the budget"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return blended >= 0 }, "the draw counts its pixels"),
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scene_count > 5000 }, "the scene was made"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return visible > 1000 && blended > 20000 }, "the splats are in view and blended"),
    kit.Capture("splats_start"),
    kit.Tap(.F),
    kit.Tap(.F),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return budget < 9000 }, "fewer splats with F"),
    kit.Tap(.R),
    kit.Tap(.R),
    kit.Tap(.R),
    kit.Tap(.R),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return budget > 9000 }, "more splats with R"),
    kit.Tap(.B),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return auto_budget && budget >= governor.minimum && budget <= governor.maximum }, "the automatic budget stays inside its limits"),
    kit.Tap(.B),
    // the automatic budget ends wherever the frame times of this machine put it: the pictures below need the same count every run
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        budget = 9500
        governor.count = budget
        return true
    }, "the budget is fixed again for the pictures"),
    // the framework draw (raylib and Karl2D have one; the headless test has none): the same picture as the reference
    kit.Tap(.G),
    kit.Wait(3),
    kit.Tap(.C),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !gpu_ready || (difference >= 0 && difference < 3) }, "the GPU picture agrees with the CPU reference"),
    kit.Capture("splats_gpu"),
    kit.Wait(1),
    kit.Tap(.G),
    kit.MoveTo({600, 400}),   // the press must start where the mouse already is, or the jump counts as a drag
    kit.Wait(1),
    kit.Drag({600, 400}, {700, 340}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return azimuth > 0.8 && elevation > 0.3 }, "dragging with the left button turns the camera"),
    kit.Hold(.W, 40),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return distance < 8 }, "W moves the camera closer"),
    kit.Capture("splats_end"),
    kit.Wait(1),
}
