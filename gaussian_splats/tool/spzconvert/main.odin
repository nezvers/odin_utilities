package spzconvert

// Rewrites an SPZ file (version 1 to 3, gzip, or version 4, zstd) as a version 4 file with this library's zstd encoder.
//   odin run tool/spzconvert -- <in.spz> <out.spz> [--fast] [--best] [--stored] [--fractional N]
// The splats are decoded and written again, so what the format quantises is quantised twice (a rotation or a colour of the source can move by a step).

import "core:compress/deflate"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import splats "../.."

main :: proc() {
    if len(os.args) < 3 {
        fmt.println("usage: spzconvert <in.spz> <out.spz> [--fast] [--best] [--stored] [--fractional N]")
        os.exit(2)
    }
    fast, best, stored: bool
    fractional: int = 12
    for i := 3; i < len(os.args); i += 1 {
        switch os.args[i] {
        case "--fast":
            fast = true
        case "--best":
            best = true
        case "--stored":
            stored = true
        case "--fractional":
            i += 1
            value, parsed := strconv.parse_int(os.args[i] if i < len(os.args) else "")
            if !parsed || value < 0 || value > 20 {
                fmt.println("--fractional takes a number of bits from 0 to 20")
                os.exit(2)
            }
            fractional = value
        case:
            fmt.println("unknown argument:", os.args[i])
            os.exit(2)
        }
    }
    file, read_err := os.read_entire_file(os.args[1], context.allocator)
    if read_err != nil {
        fmt.println("cannot read", os.args[1])
        os.exit(1)
    }
    defer delete(file)
    plain: [dynamic]u8
    defer delete(plain)
    if splats.SpzIsV4(file) {
        size, sized := splats.SpzV4PlainSize(file)
        unpack: ^splats.ZstdScratch = new(splats.ZstdScratch)
        defer free(unpack)
        resize(&plain, size)
        if !sized || !splats.SpzV4Unpack(file, plain[:], unpack) {
            fmt.println("cannot read the version 4 file")
            os.exit(1)
        }
    } else if deflate.decompress_gzip(&plain, file) != nil {
        fmt.println("not a gzip stream and not a version 4 file")
        os.exit(1)
    }
    count: int = splats.SpzCount(plain[:])
    degree: int = min(splats.SpzShDegree(plain[:]), 3)
    if count <= 0 || degree < 0 {
        fmt.println("not an SPZ file")
        os.exit(1)
    }
    cloud: []splats.Splat = make([]splats.Splat, count)
    defer delete(cloud)
    if _, ok := splats.SpzDecode(plain[:], cloud); !ok {
        fmt.println("cannot decode the splats")
        os.exit(1)
    }
    splats.SplatsFlipZ(cloud) // the writer takes the cloud in our frame
    sh: []f16 = make([]f16, count * splats.ShPerSplat(degree))
    defer delete(sh)
    if degree > 0 { splats.SpzDecodeSh(plain[:], sh) }
    out_bytes, scratch_bytes, sized := splats.SpzV4WriteSizes(count, degree)
    if !sized {
        fmt.println("a cloud of this size cannot be written")
        os.exit(1)
    }
    out: []u8 = make([]u8, out_bytes)
    defer delete(out)
    scratch: []u8 = make([]u8, scratch_bytes)
    defer delete(scratch)
    encoder: ^splats.ZstdEncoder
    if !stored {
        encoder = new(splats.ZstdEncoder)
        encoder.fast, encoder.best = fast, best
    }
    defer free(encoder)
    started: time.Time = time.now()
    n, ok := splats.SpzV4Write(cloud, sh, degree, fractional, scratch, out, encoder)
    if !ok {
        fmt.println("cannot write: a position does not fit 24 bit fixed point with", fractional, "fractional bits (try a smaller --fractional)")
        os.exit(1)
    }
    if os.write_entire_file(os.args[2], out[:n]) != nil {
        fmt.println("cannot write", os.args[2])
        os.exit(1)
    }
    fmt.printf("%d splats, degree %d: %d bytes in, %d bytes out (%.1f%%), %.2f s\n", count, degree, len(file), n, f64(n) * 100 / f64(len(file)), time.duration_seconds(time.since(started)))
}
