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

// One frame: the picture is loaded, the effect runs, the picture is written back; returns a hash of the output
frame :: proc(workspace: ^ntsc.Workspace, settings: ^ntsc.Settings, source, output: []f32, number: int, parts: int) -> u32 {
    width, height: int = workspace.width, workspace.height
    for y in 0 ..< height { ntsc.FieldLoadRow(workspace, .BOTH, y, source[y * width * 4:(y + 1) * width * 4]) }
    ntsc.EffectRun(workspace, settings, .BOTH, number, {1, 1}, {parts = parts, run = run})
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
}
