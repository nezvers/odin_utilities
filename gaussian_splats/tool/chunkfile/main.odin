#+build !js
package main

// Makes the chunked file the streaming loader reads (chunkfile.odin) from a `.splat`, trainer `.ply`, `.spz` or glTF (`KHR_gaussian_splatting`) file: the import (drop, fit, crop),
// flip, level, centre, the cut into chunks and the coverage of every chunk, then the header and the splats in chunk order.
//
//   odin run gaussian_splats/tool/chunkfile -- in.splat|in.ply|in.spz|in.gltf|in.glb out.splatc [--flip-y] [--packed]
//
// `--packed` writes version 4 (packed.odin): 17 bytes a splat, coefficients as bytes and nibbles, about a third of the plain file with degree 3 harmonics and a quarter without; the quantisation error is printed.
// `--flip-y` is for the y down captures (the same flag as tool/inspect). A `.ply` with spherical harmonics keeps them: a second section in the same order as the splats (see chunkfile.odin).

import "core:compress/deflate"
import "core:path/filepath"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import splats "../.."
import splats_gltf "../../glue_gltf"
import gltf2 "../../../rendering/gltf/glTF2"

main :: proc() {
    if len(os.args) < 3 {
        fmt.println("usage: chunkfile in.splat|in.ply|in.spz|in.gltf|in.glb out.splatc [--flip-y] [--packed]")
        os.exit(2)
    }
    flip, packed: bool
    for arg in os.args[3:] {
        if arg == "--flip-y" { flip = true }
        if arg == "--packed" { packed = true }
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
    n: int = 0
    degree: int = 0
    coefficients: []f16
    defer delete(coefficients)
    frame: splats.ShFrame = splats.ShFrameMake()
    if is_gltf {
        ok: bool
        n, ok = splats_gltf.GltfSplatsDecode(gltf_data, all)
        if !ok {
            fmt.println("the glTF splats could not be decoded")
            os.exit(1)
        }
        degree = splats_gltf.GltfSplatsShDegree(gltf_data)
        if degree > 0 {
            coefficients = make([]f16, count * splats.ShPerSplat(degree))
            n, ok = splats_gltf.GltfSplatsDecode(gltf_data, all, coefficients, degree)
        }
        // the nodes turned the splats: the harmonics are in the file frame, so the frame takes the same turn before the mirror
        if rotation, found := splats_gltf.GltfSplatsRotation(gltf_data); found {
            splats.ShFrameRotate(&frame, rotation)
        }
        splats.SplatsFlipZ(all[:n]) // glTF is right, up, back
        splats.ShFrameFlipZ(&frame)
    } else if is_spz {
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

    if packed {
        size: int = splats.ChunkFilePackedSize(chunk_count, n, degree)
        file_bytes: []u8 = make([]u8, size)
        defer delete(file_bytes)
        splats.ChunkFileEncodePacked(chunks[:chunk_count], all[:n], ordered, degree, frame, file_bytes)
        // what the quantisation cost: the worst position error as a share of the chunk radius, and of Sigma as a share of its largest entry
        worst_position, worst_sigma: f32
        record: [splats.PACKED_SPLAT_BYTES]u8
        for c in chunks[:chunk_count] {
            for i in c.start ..< c.start + c.count {
                splats.SplatPack(all[i], c, record[:])
                back: splats.Splat = splats.SplatUnpack(record[:], c, 0)
                for k in 0 ..< 3 { worst_position = max(worst_position, abs(back.position[k] - all[i].position[k]) / max(c.radius, 1e-9)) }
                was, now: [3][3]f32
                largest: f32
                for a in 0 ..< 3 {
                    for b in 0 ..< 3 {
                        for j in 0 ..< 3 {
                            was[a][b] += all[i].axes[j][a] * all[i].axes[j][b]
                            now[a][b] += back.axes[j][a] * back.axes[j][b]
                        }
                    }
                    largest = max(largest, was[a][a])
                }
                for a in 0 ..< 3 {
                    for b in 0 ..< 3 { worst_sigma = max(worst_sigma, abs(was[a][b] - now[a][b]) / max(largest, 1e-12)) }
                }
            }
        }
        if os.write_entire_file(os.args[2], file_bytes) != nil {
            fmt.println("cannot write", os.args[2])
            os.exit(1)
        }
        fmt.printfln("wrote %s: packed, %d MB (the plain file would be %d MB), harmonics of degree %d; worst position error %.5f of a chunk radius, worst covariance error %.1f percent of its largest entry", os.args[2], size / 1000000, (splats.ChunkFileShOffset(splats.ChunkFileDataOffset(chunk_count), n) + len(ordered) * size_of(f16)) / 1000000, degree, worst_position, worst_sigma * 100)
        return
    }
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
