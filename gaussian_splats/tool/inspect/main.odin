#+build !js
package main

// Reads a `.splat`, trainer `.ply`, `.spz` or glTF (`KHR_gaussian_splatting`) file, runs the import (drop, fit, crop, order by importance, keep the first N, flip y, level) and prints what is
// left: counts, bounds, the plane that was found. The steps are the ones a renderer's loader will run; nothing is written.
//
//   odin run gaussian_splats/tool/inspect -- file.splat|file.ply|file.spz|file.gltf|file.glb [max splats] [--flip-y] [--chunks [budget]]
//
// --chunks keeps every splat of the import (no cut to `max splats`), cuts the cloud into chunks and draws from one camera with a budget
// (default 200 000): it prints what the cut and a frame of selection, projection and sort cost.

import "core:compress/deflate"
import "core:path/filepath"
import "core:fmt"
import "core:strings"
import "core:os"
import "core:strconv"
import "core:time"

import splats "../.."
import splats_gltf "../../glue_gltf"
import gltf2 "../../../rendering/gltf/glTF2"

main :: proc() {
    if len(os.args) < 2 {
        fmt.println("usage: inspect file.splat [max splats] [--flip-y]")
        return
    }
    limit: int = 16000
    flip: bool = false
    chunk_mode: bool = false
    budget: int = 200000
    for arg, i in os.args[2:] {
        if arg == "--flip-y" {
            flip = true
        } else if arg == "--chunks" {
            chunk_mode = true
        } else if value, ok := strconv.parse_int(arg); ok {
            if chunk_mode && os.args[1 + i] == "--chunks" {
                budget = value
            } else {
                limit = value
            }
        }
    }
    bytes_read, err := os.read_entire_file(os.args[1], context.allocator)
    if err != nil {
        fmt.println("cannot read", os.args[1])
        os.exit(1)
    }
    defer delete(bytes_read)
    is_ply: bool = strings.has_suffix(os.args[1], ".ply")
    is_spz: bool = strings.has_suffix(os.args[1], ".spz")
    // an SPZ file of version 1 to 3 is a gzip stream, version 4 has zstd frames: the library reads the plain bytes of both
    plain: [dynamic]u8
    defer delete(plain)
    zstd_scratch: ^splats.ZstdScratch
    defer free(zstd_scratch)
    source: []u8 = bytes_read
    if is_spz {
        if splats.SpzIsV4(bytes_read) {
            size, sized := splats.SpzV4PlainSize(bytes_read)
            zstd_scratch = new(splats.ZstdScratch)
            resize(&plain, size)
            if !sized || !splats.SpzV4Unpack(bytes_read, plain[:], zstd_scratch) {
                fmt.println("cannot read the SPZ version 4 file:", os.args[1])
                os.exit(1)
            }
        } else if deflate.decompress_gzip(&plain, bytes_read) != nil {
            fmt.println("not a gzip stream:", os.args[1])
            os.exit(1)
        }
        source = plain[:]
    }
    // a glTF file is parsed first: the count comes from the scene
    is_gltf: bool = strings.has_suffix(os.args[1], ".gltf") || strings.has_suffix(os.args[1], ".glb")
    gltf_data: ^gltf2.Data
    if is_gltf {
        directory: string = filepath.dir(os.args[1])
        err_gltf: gltf2.Error
        gltf_data, err_gltf = gltf2.parse(bytes_read, {is_glb = strings.has_suffix(os.args[1], ".glb"), gltf_dir = directory})
        if err_gltf != nil {
            fmt.println("cannot parse the glTF file", os.args[1])
            os.exit(1)
        }
    }
    count: int = splats.PlyCount(source) if is_ply else (splats.SpzCount(source) if is_spz else splats.SplatCount(source))
    if is_gltf {
        gltf_ok: bool
        count, gltf_ok = splats_gltf.GltfSplatsCount(gltf_data)
        if !gltf_ok || count == 0 {
            fmt.println("no KHR_gaussian_splatting splats (ellipse kernel) in the file")
            os.exit(1)
        }
    }
    all: []splats.Splat = make([]splats.Splat, count)
    scratch: []f32 = make([]f32, count)
    defer delete(all)
    defer delete(scratch)
    if is_gltf {
        n, _ := splats_gltf.GltfSplatsDecode(gltf_data, all)
        splats.SplatsFlipZ(all[:n]) // glTF is right, up, back
        fmt.printfln("%d splats in the file", n)
    } else if is_spz {
        n, ok := splats.SpzDecode(source, all)
        if !ok {
            fmt.println("not an SPZ file of version 1 to 3")
            os.exit(1)
        }
        splats.SplatsFlipZ(all[:n]) // SPZ is right, up, back
        fmt.printfln("%d splats in the file", n)
    } else if is_ply {
        n, ok := splats.PlyDecode(source, all)
        if !ok {
            fmt.println("not a binary little endian trainer .ply")
            os.exit(1)
        }
        fmt.printfln("%d splats in the file", n)
    } else {
        fmt.printfln("%d splats in the file", splats.SplatDecode(source, all))
    }

    kept: int = splats.SplatsImport(all, scratch)
    fmt.printfln("%d after the import (faint, giant and far splats dropped, scene fitted)", kept)
    if chunk_mode {
        if flip {
            splats.SplatsFlipY(all[:kept])
        }
        chunkStage(all[:kept], budget)
        return
    }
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

// The chunk path: cut the whole cloud, then one frame from a camera 12 units from the middle.
chunkStage :: proc(all: []splats.Splat, budget: int) {
    chunks: [splats.CHUNKS_MAX]splats.Chunk
    started: time.Tick = time.tick_now()
    count: int = splats.ChunksBuild(all, chunks[:])
    fmt.printfln("%d splats in %d chunks, cut in %.0f ms", len(all), count, time.duration_milliseconds(time.tick_since(started)))
    biggest: int = splats.ChunksBiggest(chunks[:count])
    cover_keys: []u64 = make([]u64, splats.CoverageTableSize(biggest))
    cover_clear: []f32 = make([]f32, len(cover_keys))
    cover_sizes: []f32 = make([]f32, biggest)
    cover_rows: [][splats.COVERAGE_STEPS]f32 = make([][splats.COVERAGE_STEPS]f32, count)
    defer delete(cover_keys)
    defer delete(cover_clear)
    defer delete(cover_sizes)
    defer delete(cover_rows)
    cover_started: time.Tick = time.tick_now()
    splats.ChunksCoverage(all, chunks[:count], {cover_keys, cover_clear, cover_sizes}, cover_rows)
    fmt.printfln("coverage of %d chunks (biggest %d splats) measured in %.0f ms", count, biggest, time.duration_milliseconds(time.tick_since(cover_started)))
    view: splats.View = splats.ViewMake({0, 2, 12}, {0, 0, 0}, {0, 1, 0}, 640, 360, 50)
    candidates: [splats.CHUNKS_MAX]splats.Candidate
    chosen: [splats.CHUNKS_MAX]splats.Selected
    projected: []splats.Projected = make([]splats.Projected, budget)
    order: []u32 = make([]u32, budget)
    keys: []u16 = make([]u16, budget)
    counts: [splats.SORT_BUCKETS]u32
    defer delete(projected)
    defer delete(order)
    defer delete(keys)
    started = time.tick_now()
    selected, total := splats.ChunksSelect(chunks[:count], view, budget, candidates[:], chosen[:])
    middle: time.Tick = time.tick_now()
    visible: int = 0
    for pick in chosen[:selected] {
        chunk: splats.Chunk = chunks[pick.chunk]
        visible += splats.SplatsProject(all[chunk.start:][:pick.count], view, projected[visible:], chunk.start, pick.grow)
    }
    projected_at: time.Tick = time.tick_now()
    splats.SplatsSort(projected[:visible], order, keys, &counts)
    done: time.Tick = time.tick_now()
    fmt.printfln("%d chunks in view, %d splats chosen of budget %d, %d on screen", selected, total, budget, visible)
    grow_low, grow_high: f32 = 1e9, 0
    for pick in chosen[:selected] {
        grow_low, grow_high = min(grow_low, pick.grow), max(grow_high, pick.grow)
    }
    fmt.printfln("growth of the chosen prefixes %.2f .. %.2f", grow_low, grow_high)
    fmt.printfln("select %.2f ms, project %.2f ms, sort %.2f ms", time.duration_milliseconds(time.tick_diff(started, middle)), time.duration_milliseconds(time.tick_diff(middle, projected_at)), time.duration_milliseconds(time.tick_diff(projected_at, done)))
}
