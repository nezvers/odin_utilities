#+build !js
package main

// Makes the chunked file the streaming loader reads (chunkfile.odin) from a `.splat`, trainer `.ply` or `.spz` file: the import (drop, fit, crop),
// flip, level, centre, the cut into chunks and the coverage of every chunk, then the header and the splats in chunk order.
//
//   odin run gaussian_splats/tool/chunkfile -- in.splat|in.ply|in.spz out.splatc [--flip-y]
//
// `--flip-y` is for the y down captures (the same flag as tool/inspect). A `.ply` with spherical harmonics keeps them: a second section in the same order as the splats (see chunkfile.odin).

import "core:compress/deflate"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import splats "../.."

main :: proc() {
    if len(os.args) < 3 {
        fmt.println("usage: chunkfile in.splat|in.ply|in.spz out.splatc [--flip-y]")
        os.exit(2)
    }
    flip: bool = false
    for arg in os.args[3:] {
        if arg == "--flip-y" { flip = true }
    }
    bytes_read, err := os.read_entire_file(os.args[1], context.allocator)
    if err != nil {
        fmt.println("cannot read", os.args[1])
        os.exit(1)
    }
    defer delete(bytes_read)
    is_ply: bool = strings.has_suffix(os.args[1], ".ply")
    is_spz: bool = strings.has_suffix(os.args[1], ".spz")
    // an SPZ file is a gzip stream: the library reads its plain bytes
    plain: [dynamic]u8
    defer delete(plain)
    source: []u8 = bytes_read
    if is_spz {
        if deflate.decompress_gzip(&plain, bytes_read) != nil {
            fmt.println("not a gzip stream:", os.args[1])
            os.exit(1)
        }
        source = plain[:]
    }
    count: int = splats.PlyCount(source) if is_ply else (splats.SpzCount(source) if is_spz else splats.SplatCount(source))
    all: []splats.Splat = make([]splats.Splat, count)
    scratch: []f32 = make([]f32, count)
    defer delete(all)
    defer delete(scratch)
    n: int = 0
    degree: int = 0
    coefficients: []f16
    defer delete(coefficients)
    frame: splats.ShFrame = splats.ShFrameMake()
    if is_spz {
        ok: bool
        n, ok = splats.SpzDecode(source, all)
        if !ok {
            fmt.println("not an SPZ file of version 1 to 3")
            os.exit(1)
        }
        degree = splats.SpzShDegree(source)
        if degree > 0 {
            coefficients = make([]f16, count * splats.ShPerSplat(degree))
            degree = splats.SpzDecodeSh(source, coefficients)
        }
        splats.SplatsFlipZ(all[:n]) // SPZ is right, up, back
        splats.ShFrameFlipZ(&frame)
    } else if is_ply {
        ok: bool
        n, ok = splats.PlyDecode(source, all)
        if !ok {
            fmt.println("not a binary little endian trainer .ply")
            os.exit(1)
        }
        degree = splats.PlyShDegree(source)
        if degree > 0 {
            coefficients = make([]f16, count * splats.ShPerSplat(degree))
            degree = splats.PlyDecodeSh(source, coefficients)
        }
    } else {
        n = splats.SplatDecode(source, all)
    }
    n = splats.SplatsImport(all[:n], scratch)
    if flip {
        splats.SplatsFlipY(all[:n])
        splats.ShFrameFlipY(&frame)
    }
    sample: [][3]f32 = make([][3]f32, min(n, 6000))
    distances: []f32 = make([]f32, len(sample))
    defer delete(sample)
    defer delete(distances)
    if rotation, found := splats.SplatsLevel(all[:n], sample, distances, 7); found {
        splats.SplatsRotate(all[:n], rotation)
        splats.ShFrameRotate(&frame, rotation)
    }
    lo, hi := splats.SplatsBounds(all[:n])
    splats.SplatsTranslate(all[:n], {0, -(lo.y + hi.y) / 2 + 1.5, 0})

    chunks: [splats.CHUNKS_MAX]splats.Chunk
    started: time.Tick = time.tick_now()
    chunk_count: int = splats.ChunksBuild(all[:n], chunks[:])
    // the harmonics follow their splats into the new order (the splats' ids are their places in the file the harmonics were read from)
    per: int = splats.ShPerSplat(degree)
    ordered: []f16
    defer delete(ordered)
    if degree > 0 {
        ordered = make([]f16, n * per)
        for i in 0 ..< n {
            copy(ordered[i * per:][:per], coefficients[int(all[i].id) * per:][:per])
        }
    }
    for i in 0 ..< n {
        all[i].id = u32(i)
    }
    biggest: int = splats.ChunksBiggest(chunks[:chunk_count])
    keys: []u64 = make([]u64, splats.CoverageTableSize(biggest))
    clear: []f32 = make([]f32, len(keys))
    sizes: []f32 = make([]f32, biggest)
    rows: [][splats.COVERAGE_STEPS]f32 = make([][splats.COVERAGE_STEPS]f32, chunk_count)
    defer delete(keys)
    defer delete(clear)
    defer delete(sizes)
    defer delete(rows)
    splats.ChunksCoverage(all[:n], chunks[:chunk_count], {keys, clear, sizes}, rows)
    fmt.printfln("%d splats in %d chunks, cut and measured in %.1f s", n, chunk_count, time.duration_seconds(time.tick_since(started)))

    header: []u8 = make([]u8, splats.ChunkFileDataOffset(chunk_count))
    defer delete(header)
    splats.ChunkFileEncodeHeader(chunks[:chunk_count], n, degree, frame, header)
    file, open_error := os.create(os.args[2])
    if open_error != nil {
        fmt.println("cannot write", os.args[2])
        os.exit(1)
    }
    defer os.close(file)
    _, _ = os.write(file, header)
    data: []u8 = (cast([^]u8)raw_data(all))[:n * size_of(splats.Splat)]
    _, write_error := os.write(file, data)
    if write_error != nil {
        fmt.println("write failed")
        os.exit(1)
    }
    if degree > 0 {
        sh_offset: int = splats.ChunkFileShOffset(len(header), n)
        padding: []u8 = make([]u8, sh_offset - len(header) - len(data))
        defer delete(padding)
        _, _ = os.write(file, padding)
        _, sh_error := os.write(file, (cast([^]u8)raw_data(ordered))[:len(ordered) * size_of(f16)])
        if sh_error != nil {
            fmt.println("write failed")
            os.exit(1)
        }
    }
    fmt.printfln("wrote %s: %d bytes of header, %d MB of splats, harmonics of degree %d (%d MB)", os.args[2], len(header), len(data) / 1000000, degree, len(ordered) * size_of(f16) / 1000000)
}
