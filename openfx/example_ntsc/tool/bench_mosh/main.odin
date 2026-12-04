// Times `MoshReplay` (keyframes, datamosh, added motion) on a picture of a real size: `odin run openfx/example_ntsc/tool/bench_mosh -o:speed -- [width height frames threads]` (default 1920 1080 24 8).
// The source is a textured picture that moves 3 pixels a frame; datamosh at 100% makes the replay start at frame 0 and a pan forces the search and the carry of the error on every one of the `frames` frames (the worst case). The loading of a frame (a copy) is timed apart.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:thread"
import "core:time"
import ntsc "../.."
import ofx "../../.."

Task :: struct {
    body: proc(part, parts: int, arg: rawptr),
    arg: rawptr,
    part, parts: int,
}

taskRun :: proc(t: ^thread.Thread) {
    task: ^Task = cast(^Task)t.data
    task.body(task.part, task.parts, task.arg)
}

run :: proc(user: rawptr, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) {
    tasks: [64]Task
    workers: [64]^thread.Thread
    count: int = min(parts, len(tasks))
    for part in 0 ..< count { tasks[part] = {body, arg, part, count} }
    for part in 1 ..< count {
        workers[part] = thread.create(taskRun)
        workers[part].data = &tasks[part]
        thread.start(workers[part])
    }
    body(0, count, arg)
    for part in 1 ..< count {
        thread.join(workers[part])
        thread.destroy(workers[part])
    }
}

Source :: struct {
    width, height: int,
    texture: []f32,                     // 2 * width wide, so a shifted row is a copy
}

load :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool {
    source: ^Source = cast(^Source)user
    shift: int = (frame * 3) % source.width
    for y in 0 ..< source.height {
        copy(into[0][y * source.width:(y + 1) * source.width], source.texture[y * 2 * source.width + shift:][:source.width])
    }
    return true
}

main :: proc() {
    width, height, frames, threads: int = 1920, 1080, 24, 8
    if len(os.args) > 4 {
        width, _ = strconv.parse_int(os.args[1]); height, _ = strconv.parse_int(os.args[2])
        frames, _ = strconv.parse_int(os.args[3]); threads, _ = strconv.parse_int(os.args[4])
    }
    plane: int = width * height
    source: Source = {width = width, height = height, texture = make([]f32, 2 * plane)}
    rng: ntsc.Rng = {7}
    for y in 0 ..< height {
        for x in 0 ..< width {
            // blobs plus grain: detail at every scale, the worst case for a search that wants an edge to hold on to
            v: f32 = 0.5 + 0.3 * f32(((x / 37 + y / 29) % 2)) + 0.2 * (ntsc.RngFloat(&rng) - 0.5)
            source.texture[y * 2 * width + x], source.texture[y * 2 * width + width + x] = v, v
        }
    }
    storage: []f32 = make([]f32, 19 * plane)
    ws: ntsc.Workspace = ntsc.WorkspaceMake(storage, width, height)
    planes: ntsc.MoshPlanes = ws.mosh
    comp: ntsc.Compression = ntsc.SettingsDefault().compression
    comp.enabled, comp.datamosh, comp.motion, comp.motion_speed = true, 1, .PAN, 0.5
    interval: int = frames + 1
    for thread_count in ([]int{1, 2, 4, threads}) {
        runner: ntsc.Runner = {parts = thread_count, run = run}
        start: time.Tick = time.tick_now()
        runs: int = 3
        for _ in 0 ..< runs { ntsc.MoshReplay(comp, interval, frames, width, height, &planes, ws.scratch, {}, 1, 1, load, &source, runner) }
        total: f64 = time.duration_milliseconds(time.tick_since(start)) / f64(runs)
        fmt.printfln("%d threads: %.1f ms for %d frames, %.2f ms a frame", thread_count, total, frames, total / f64(frames))
    }
    // playing forward with "reuse the frame before": the frame after one that was replayed takes two steps
    cache: ntsc.MoshCache
    runner: ntsc.Runner = {parts = threads, run = run}
    ntsc.MoshReplay(comp, interval, frames, width, height, &planes, ws.scratch, {}, 1, 1, load, &source, runner, &cache, 1)
    cached_start: time.Tick = time.tick_now()
    runs: int = 5
    for step in 1 ..= runs {
        again: ntsc.MoshPlanes = ws.mosh
        ntsc.MoshReplay(comp, interval, frames + step, width, height, &again, ws.scratch, {}, 1, 1, load, &source, runner, &cache, 1)
    }
    fmt.printfln("%d threads with the frame before reused: %.2f ms a frame", threads, time.duration_milliseconds(time.tick_since(cached_start)) / f64(runs))
    // the buffer of the bitrate limit: every frame of the walk is a transform of the picture
    comp.bitrate, comp.buffer_frames = 0.5, 12
    for thread_count in ([]int{1, threads}) {
        rate_runner: ntsc.Runner = {parts = thread_count, run = run}
        rate_start: time.Tick = time.tick_now()
        ntsc.RateReplay(comp, interval, frames, width, height, &planes, load, &source, rate_runner)
        fmt.printfln("%d threads, buffer walk: %.1f ms for %d frames, %.2f ms a frame", thread_count, time.duration_milliseconds(time.tick_since(rate_start)), frames, time.duration_milliseconds(time.tick_since(rate_start)) / f64(frames))
    }
    rate_cache: ntsc.RateCache
    ntsc.RateReplay(comp, interval, frames, width, height, &planes, load, &source, runner, &rate_cache, 1)
    cached_rate: time.Tick = time.tick_now()
    for step in 1 ..= 5 { ntsc.RateReplay(comp, interval, frames + step, width, height, &planes, load, &source, runner, &rate_cache, 1) }
    fmt.printfln("%d threads, buffer walk on the cache: %.2f ms a frame", threads, time.duration_milliseconds(time.tick_since(cached_rate)) / 5)
    // Video 1: the encoder's picture at the frame before, from the keyframe
    video: ntsc.Compression = ntsc.SettingsDefault().compression
    video.enabled, video.codec, video.quality, video.block, video.chroma = true, .BLOCK_COLORS, 0.5, 4, .FULL
    for thread_count in ([]int{1, threads}) {
        video_runner: ntsc.Runner = {parts = thread_count, run = run}
        video_start: time.Tick = time.tick_now()
        ntsc.Video1Replay(video, interval, frames, width, height, &planes, load, &source, video_runner)
        total: f64 = time.duration_milliseconds(time.tick_since(video_start))
        fmt.printfln("%d threads, video 1 replay: %.1f ms for %d frames, %.2f ms a frame", thread_count, total, frames, total / f64(frames))
    }
    video_cache: ntsc.Video1Cache
    ntsc.Video1Replay(video, interval, frames, width, height, &planes, load, &source, runner, &video_cache, 1)
    video_cached: time.Tick = time.tick_now()
    for step in 1 ..= 5 { ntsc.Video1Replay(video, interval, frames + step, width, height, &planes, load, &source, runner, &video_cache, 1) }
    fmt.printfln("%d threads, video 1 replay on the cache: %.2f ms a frame", threads, time.duration_milliseconds(time.tick_since(video_cached)) / 5)
    // the sensors of the camera: one thread over the whole field
    sensor_rows: ntsc.Rows = {width = width, count = height, y = ws.y, i = ws.i, q = ws.q, scratch = ws.scratch}
    for sensor in ([]ntsc.CameraSensor{.MOSAIC, .CAMCORDER}) {
        sensor_start: time.Tick = time.tick_now()
        for _ in 0 ..< 5 { ntsc.passCameraSensor(&sensor_rows, sensor) }
        fmt.printfln("sensor %v: %.1f ms a frame", sensor, time.duration_milliseconds(time.tick_since(sensor_start)) / 5)
    }
    start: time.Tick = time.tick_now()
    for n in 0 ..< frames { load(&source, n, planes.now) }
    fmt.printfln("loading alone: %.2f ms a frame", time.duration_milliseconds(time.tick_since(start)) / f64(frames))

    // reading a host image into the planes: a call for every channel against a loop for a row (a float RGBA image, one thread)
    buffer: []f32 = make([]f32, 4 * plane)
    image: ofx.OfxImage = {data = cast([^]u8)raw_data(buffer), row_bytes = i32(width * 16), depth = .Float, components = .RGBA}
    start = time.tick_now()
    for y in 0 ..< height { for x in 0 ..< width {
        r, g, b: f32 = ofx.OfxImageGet(image, i32(x), i32(y), 0), ofx.OfxImageGet(image, i32(x), i32(y), 1), ofx.OfxImageGet(image, i32(x), i32(y), 2)
        planes.now[0][y * width + x], planes.now[1][y * width + x], planes.now[2][y * width + x] = ntsc.RgbToYiq(r, g, b)
    } }
    fmt.printfln("a pixel at a time: %.2f ms a frame", time.duration_milliseconds(time.tick_since(start)))
    start = time.tick_now()
    for y in 0 ..< height {
        base: int = y * width
        r, g, b: []f32 = planes.now[0][base:base + width], planes.now[1][base:base + width], planes.now[2][base:base + width]
        ofx.OfxImageReadRow(image, 0, i32(y), width, r, g, b)
        for x in 0 ..< width { r[x], g[x], b[x] = ntsc.RgbToYiq(r[x], g[x], b[x]) }
    }
    fmt.printfln("a row at a time: %.2f ms a frame", time.duration_milliseconds(time.tick_since(start)))
}
