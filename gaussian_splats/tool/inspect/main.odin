#+build !js
package main

// Reads a `.splat` file, runs the import (drop, fit, crop, order by importance, keep the first N, flip y, level) and prints what is
// left: counts, bounds, the plane that was found. The steps are the ones a renderer's loader will run; nothing is written.
//
//   odin run gaussian_splats/tool/inspect -- file.splat [max splats] [--flip-y]

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"

import splats "../.."

main :: proc() {
    if len(os.args) < 2 {
        fmt.println("usage: inspect file.splat [max splats] [--flip-y]")
        return
    }
    limit: int = 16000
    flip: bool = false
    for arg in os.args[2:] {
        if arg == "--flip-y" {
            flip = true
        } else if value, ok := strconv.parse_int(arg); ok {
            limit = value
        }
    }
    bytes, err := os.read_entire_file(os.args[1], context.allocator)
    if err != nil {
        fmt.println("cannot read", os.args[1])
        os.exit(1)
    }
    defer delete(bytes)
    count: int = splats.SplatCount(bytes)
    all: []splats.Splat = make([]splats.Splat, count)
    scratch: []f32 = make([]f32, count)
    defer delete(all)
    defer delete(scratch)
    fmt.printfln("%d splats in the file", splats.SplatDecode(bytes, all))

    kept: int = splats.SplatsImport(all, scratch)
    fmt.printfln("%d after the import (faint, giant and far splats dropped, scene fitted)", kept)
    splats.SplatsOrder(all[:kept])
    kept = min(kept, limit)
    fmt.printfln("%d kept, most important first (importance %.3f .. %.5f)", kept, splats.SplatImportance(all[0]), splats.SplatImportance(all[kept - 1]))
    if flip {
        splats.SplatsFlipY(all[:kept])
    }
    sample: [][3]f32 = make([][3]f32, min(kept, 6000))
    distances: []f32 = make([]f32, len(sample))
    defer delete(sample)
    defer delete(distances)
    rotation, found := splats.SplatsLevel(all[:kept], sample, distances, 7)
    if found {
        fmt.printfln("floor found, its normal turns to up by %v", rotation)
        splats.SplatsRotate(all[:kept], rotation)
    } else {
        fmt.println("no floor found, orientation left alone")
    }
    lo, hi := splats.SplatsBounds(all[:kept])
    fmt.printfln("bounds %v .. %v", lo, hi)

    // What a frame costs on the CPU: project every kept splat for a camera 12 units away, then sort them back to front.
    view: splats.View = splats.ViewMake({0, 2, 12}, {0, 0, 0}, {0, 1, 0}, 640, 360, 50)
    projected: []splats.Projected = make([]splats.Projected, kept)
    order: []u32 = make([]u32, kept)
    keys: []u16 = make([]u16, kept)
    counts: [splats.SORT_BUCKETS]u32
    defer delete(projected)
    defer delete(order)
    defer delete(keys)
    started: time.Tick = time.tick_now()
    visible: int = splats.SplatsProject(all[:kept], view, projected)
    middle: time.Tick = time.tick_now()
    splats.SplatsSort(projected[:visible], order, keys, &counts)
    done: time.Tick = time.tick_now()
    fmt.printfln("%d in view: project %.2f ms, sort %.2f ms", visible, time.duration_milliseconds(time.tick_diff(started, middle)), time.duration_milliseconds(time.tick_diff(middle, done)))
}
