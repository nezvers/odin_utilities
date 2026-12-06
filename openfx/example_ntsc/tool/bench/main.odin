// Times the NTSC effect on a frame of a real size with 1, 2, 4 ... threads (bands of rows through `ntsc.Runner`) and checks that every number of threads gives the same picture.
// `odin run openfx/example_ntsc/tool/bench -o:speed -- [width height frames]` (default 1920 1080 5). The threads are made for every banded stage and joined (about 25 stages a frame):
// that cost is in the numbers, a pool of the host would be cheaper.
package main

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:thread"
import "core:time"
import ntsc "../.."

Task :: struct {
    body: proc(part, parts: int, arg: rawptr),
    arg: rawptr,
    part, parts: int,
}

taskRun :: proc(t: ^thread.Thread) {
    task: ^Task = cast(^Task)t.data
    task.body(task.part, task.parts, task.arg)
}

// The parts at the same time: the first on this thread, the others on new ones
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

// The time of every stage: a mark closes the stage before it (the stage of the last mark is closed by "end")
Marks :: struct {
    names: [dynamic]string,
    totals: [dynamic]f64,         // milliseconds
    last: time.Tick,
    current: int,                 // index of the open stage, -1 none
}

mark :: proc(user: rawptr, stage: string) {
    marks: ^Marks = cast(^Marks)user
    now: time.Tick = time.tick_now()
    if marks.current >= 0 { marks.totals[marks.current] += time.duration_milliseconds(time.tick_diff(marks.last, now)) }
    marks.last = now
    marks.current = -1
    if stage == "end" { return }
    for name, i in marks.names { if name == stage { marks.current = i; return } }
    append(&marks.names, stage)
    append(&marks.totals, 0)
    marks.current = len(marks.names) - 1
}

// One frame: the picture is loaded, the effect runs, the picture is written back; returns a hash of the output
frame :: proc(workspace: ^ntsc.Workspace, settings: ^ntsc.Settings, source, output: []f32, number: int, parts: int, marks: ^Marks = nil, pool: ^ntsc.Pool = nil) -> u32 {
    width, height: int = workspace.width, workspace.height
    for y in 0 ..< height { ntsc.FieldLoadRow(workspace, .BOTH, y, source[y * width * 4:(y + 1) * width * 4]) }
    runner: ntsc.Runner = {user = marks, parts = parts, run = run, mark = mark if marks != nil else nil}
    if pool != nil { runner = ntsc.PoolRunner(pool) }
    ntsc.EffectRun(workspace, settings, .BOTH, number, {1, 1}, runner)
    for y in 0 ..< height { ntsc.FieldStoreRow(workspace, y, output[y * width * 4:(y + 1) * width * 4]) }
    return hash.crc32(slice.to_bytes(output))
}

main :: proc() {
    width, height, frames: int = 1920, 1080, 5
    if len(os.args) > 2 {
        width, _ = strconv.parse_int(os.args[1])
        height, _ = strconv.parse_int(os.args[2])
    }
    if len(os.args) > 3 { frames, _ = strconv.parse_int(os.args[3]) }
    cores: int = os.get_processor_core_count()
    fmt.printfln("%d x %d, %d frames each, %d logical cores", width, height, frames, cores)

    storage: []f32 = make([]f32, ntsc.WorkspaceFloats(width, height))
    source: []f32 = make([]f32, width * height * 4)
    output: []f32 = make([]f32, width * height * 4)
    defer delete(storage); defer delete(source); defer delete(output)
    for y in 0 ..< height { for x in 0 ..< width {
        i: int = (y * width + x) * 4
        source[i], source[i + 1], source[i + 2], source[i + 3] = f32(x) / f32(width), f32(y) / f32(height), f32((x / 16 + y / 16) & 1), 1
    } }
    workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage, width, height)

    // threads made for every stage against a pool that stays (the defaults, the box filter): what a program that renders many frames should use
    fmt.println("\nthreads made per stage against a pool of threads that stay (the defaults, ms a frame)")
    for parts := 2; parts <= max(cores, 2); parts *= 2 {
        settings: ntsc.Settings = ntsc.SettingsDefault()
        pool: ntsc.Pool
        ntsc.PoolInit(&pool, parts)
        spawn, kept: [dynamic]f64
        defer delete(spawn); defer delete(kept)
        same: bool = true
        for number in 0 ..< frames + 1 {
            start: time.Tick = time.tick_now()
            a: u32 = frame(&workspace, &settings, source, output, 3, parts)
            if number > 0 { append(&spawn, time.duration_milliseconds(time.tick_since(start))) }
            start = time.tick_now()
            b: u32 = frame(&workspace, &settings, source, output, 3, parts, nil, &pool)
            if number > 0 { append(&kept, time.duration_milliseconds(time.tick_since(start))) }
            same &&= a == b
        }
        ntsc.PoolDestroy(&pool)
        slice.sort(spawn[:]); slice.sort(kept[:])
        fmt.printfln("  %2d parts: %6.1f ms made per stage, %6.1f ms pool  %s", parts, spawn[len(spawn) / 2], kept[len(kept) / 2], "same picture" if same else "DIFFERENT PICTURE")
    }

    for mode in ntsc.ChromaDemodulation {
        settings: ntsc.Settings = ntsc.SettingsDefault()
        settings.chroma_demodulation = mode
        fmt.printfln("\n%v (the defaults of ntsc-rs, VHS on)", mode)
        reference: u32
        base: f64
        parts: int = 1
        for parts <= max(cores, 1) {
            times: [dynamic]f64
            defer delete(times)
            checksum: u32
            for number in 0 ..< frames + 1 {        // the first frame warms the caches and is not counted
                start: time.Tick = time.tick_now()
                checksum = frame(&workspace, &settings, source, output, 3, parts)
                if number > 0 { append(&times, time.duration_milliseconds(time.tick_since(start))) }
            }
            slice.sort(times[:])
            median: f64 = times[len(times) / 2]
            if parts == 1 { reference, base = checksum, median }
            fmt.printfln("  %2d threads: %8.1f ms  x%.2f  %s", parts, median, base / median, "same picture" if checksum == reference else "DIFFERENT PICTURE")
            parts *= 2
        }
    }

    // Where the time goes: one frame with one thread and with 8, per stage (the stages that are not banded run on the calling thread whatever the number of threads). First the defaults, then every
    // section on at its defaults (camera with the camcorder sensor, compression, VCR deck, RF, TV, low resolution, CRT): what the whole plug-in costs when all of it is used.
    settings: ntsc.Settings = ntsc.SettingsDefault()
    stageTable(&workspace, &settings, source, output, frames, cores, "the defaults of ntsc-rs")
    everything: ntsc.Settings = ntsc.SettingsDefault()
    everything.camera.enabled, everything.camera.sensor, everything.camera.saturation, everything.camera.halo = true, .CAMCORDER, 1, 1
    everything.camera.noise, everything.camera.sharpen, everything.camera.reduction = 0.3, 0.3, 0.3
    everything.compression.enabled, everything.compression.block, everything.compression.chroma, everything.compression.quality = true, 8, .HALF, 0.5
    everything.compression.deblocking, everything.compression.generations, everything.compression.smooth = 0.5, 1, true
    everything.vcr.enabled, everything.rf.enabled, everything.tv.enabled, everything.resolution.enabled, everything.crt.enabled = true, true, true, true, true
    stageTable(&workspace, &everything, source, output, frames, cores, "every section on")
    everything.crt.fast = true
    stageTable(&workspace, &everything, source, output, frames, cores, "every section on, fast CRT curves")
    everything.crt.fast_glow = true
    stageTable(&workspace, &everything, source, output, frames, cores, "every section on, fast CRT curves and glow")
    everything.crt.fast, everything.crt.fast_glow, everything.crt.anti_alias = false, false, true
    stageTable(&workspace, &everything, source, output, frames, cores, "every section on, anti-aliased lines")
    everything.crt.anti_alias, everything.crt.beam = false, .TWO_LINES
    stageTable(&workspace, &everything, source, output, frames, cores, "every section on, two-line beam")
    // the Royale look: coupled triad mask, bloom (bright pass) and the glow after the mask
    everything.crt.beam, everything.crt.mask, everything.crt.glow_late = .TWO_LINES, .COUPLED, true
    everything.crt.triad = {2.76, 0.255, 0.108, 0.648, 2.744, 0.616, 0.098, 0.287, 2.771}
    everything.crt.bloom, everything.crt.bloom_sigma, everything.crt.glow, everything.crt.glow_radius, everything.crt.fast_glow = 0.866, 1.872, 0.164, 0.006, true
    stageTable(&workspace, &everything, source, output, frames, cores, "every section on, Royale look (bloom, late glow)")
    // the same without bloom and glow: the mask stage alone
    everything.crt.bloom, everything.crt.glow = 0, 0.001
    stageTable(&workspace, &everything, source, output, frames, cores, "every section on, Royale mask only (no bloom, the glow almost off)")
}

stageTable :: proc(workspace: ^ntsc.Workspace, settings: ^ntsc.Settings, source, output: []f32, frames, cores: int, title: string) {
    fmt.printfln("\nper stage, %s, ms a frame (mean of %d frames)", title, frames)
    results: [2]Marks
    counts: [2]int = {1, min(8, max(cores, 1))}
    for k in 0 ..< 2 {
        results[k].current = -1
        _ = frame(workspace, settings, source, output, 3, counts[k])         // warm up
        clear(&results[k].names); clear(&results[k].totals)
        for _ in 0 ..< frames { _ = frame(workspace, settings, source, output, 3, counts[k], &results[k]) }
    }
    fmt.printfln("  %-34s %10s %10s", "stage", fmt.tprintf("%d thread", counts[0]), fmt.tprintf("%d threads", counts[1]))
    total: [2]f64
    for name, i in results[0].names {
        one: f64 = results[0].totals[i] / f64(frames)
        many: f64 = results[1].totals[i] / f64(frames) if i < len(results[1].totals) else 0
        total[0] += one; total[1] += many
        fmt.printfln("  %-34s %10.2f %10.2f", name, one, many)
    }
    fmt.printfln("  %-34s %10.2f %10.2f", "stages together", total[0], total[1])
}
