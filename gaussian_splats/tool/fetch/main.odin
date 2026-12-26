#+build !js
package main

// Downloads the captures the demos, tests and tools of this library use into assets/gaussian_splats (git ignored), so a fresh clone gets the same files: every file is listed with
// its URL, size and SHA-256, a download is checked against them and only then put in place, a file that is there and matches is left alone.
//
//   odin run tool/fetch                      every file below that is missing or differs
//   odin run tool/fetch -- plush garden      only the named ones (a name is the file name without folder, or its source: `huggingface_dylanebert`)
//   odin run tool/fetch -- --list            what is listed: size, source, licence, and whether it is there
//   odin run tool/fetch -- --into DIR       another folder than assets/gaussian_splats (a fresh copy to prove the list)
//   odin run tool/fetch -- --check           changes nothing, checks what is there against the list (exit 1 when something is missing or differs)
//
// The captures are third party data under their own terms, mostly research and non commercial: README.md ("Captures and licences") says which, `--list` prints the same notes. They are
// never committed. The derived files (`.splatc`, `.spz` version 4) are made from these with tool/chunkfile and tool/spzconvert (README.md).
//
// Needs `curl` (Windows 10 and later, Linux and macOS have it).

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

Source :: struct {
    key:     string,                          // what a command line names
    origin:  string,                          // where the files come from
    licence: string,                          // what is known of the terms, as plain words
}

Capture :: struct {
    path:   string,                           // below assets/gaussian_splats
    url:    string,
    size:   int,
    sha256: string,
    source: string,                           // `Source.key`
}

SOURCES :: [?]Source{
    {
        key = "cakewalk",
        origin = "https://huggingface.co/cakewalk/splat-data",
        licence = "no licence stated on the page; a hobby capture, the sneaker shows a brand logo: do not redistribute",
    },
    {
        key = "dylanebert",
        origin = "https://huggingface.co/datasets/dylanebert/3dgs",
        licence = "no licence stated on the page; trained from the Mip-NeRF 360 (bonsai, bicycle, kitchen, garden, room) and Deep Blending (playroom) research datasets, and the 3D Gaussian Splatting trainer is licensed for non commercial use: research use only",
    },
    {
        key = "nianticlabs",
        origin = "https://github.com/nianticlabs/spz",
        licence = "the repository is MIT (Niantic Labs); the sample is part of it",
    },
    {
        key = "mcnopper",
        origin = "https://github.com/McNopper/OpenGL",
        licence = "the repository is MIT (Norbert Nopper); the scene looks like the Blender \"lego\" of the NeRF synthetic dataset (CC BY 3.0 there): keep the credit when it is shown",
    },
}

CAPTURES :: [?]Capture{
    {path = "plush.splat", url = "https://huggingface.co/cakewalk/splat-data/resolve/main/plush.splat", size = 9007936, sha256 = "80e0ae670ee980f166d9b00045d33710dd77e65ff004f1886ab442220e2c48fa", source = "cakewalk"},
    {path = "nike.splat", url = "https://huggingface.co/cakewalk/splat-data/resolve/main/nike.splat", size = 8655712, sha256 = "35888459aeddcda0b75a2bd76bba5a94c6e32aec0a0d566e96cd10dfd6e18b3c", source = "cakewalk"},
    {path = "bonsai-7k-mini.splat", url = "https://huggingface.co/datasets/dylanebert/3dgs/resolve/main/bonsai/bonsai-7k-mini.splat", size = 8734592, sha256 = "9e67a38943cd02aa0388c5abf3cb0465a330b7b45ad8aa3d3decc82e5cc8fbb1", source = "dylanebert"},
    {path = "bicycle-7k-mini.splat", url = "https://huggingface.co/datasets/dylanebert/3dgs/resolve/main/bicycle/bicycle-7k-mini.splat", size = 18166848, sha256 = "4d80ea79c5eac870683c33749dcd23bc60f18984f77ea42258e54c7dbb5a39ba", source = "dylanebert"},
    {path = "kitchen-7k.splat", url = "https://huggingface.co/datasets/dylanebert/3dgs/resolve/main/kitchen/kitchen-7k.splat", size = 53908736, sha256 = "8454b92d1a5cd452ff98e86e732d8487fe01d85af5fc35e062c632cd53ea1e3f", source = "dylanebert"},
    {path = "garden-7k.splat", url = "https://huggingface.co/datasets/dylanebert/3dgs/resolve/main/garden/garden-7k.splat", size = 140356544, sha256 = "916d1d6eb725d000b0f2ffed990a4ab3df2d103b237385b8a809eed02e4b3369", source = "dylanebert"},
    {path = "room-7k.splat", url = "https://huggingface.co/datasets/dylanebert/3dgs/resolve/main/room/room-7k.splat", size = 36164000, sha256 = "ee0d8c542719cbe69a574112382b4d39e8ea56d84c16ac7c3f7b0839980fd34e", source = "dylanebert"},
    {path = "playroom-7k.splat", url = "https://huggingface.co/datasets/dylanebert/3dgs/resolve/main/playroom/playroom-7k.splat", size = 55507424, sha256 = "a1a3431a585cce9de35c4dc23dfd10231da8bd612f745b3d0148689a035733b0", source = "dylanebert"},
    // the trainer's own file of the bonsai at iteration 7000: the `.ply` with harmonics the demo reads (the .splat files above have colour only)
    {path = "bonsai-7k.ply", url = "https://huggingface.co/datasets/dylanebert/3dgs/resolve/main/bonsai/point_cloud/iteration_7000/point_cloud.ply", size = 286972500, sha256 = "d910c613ffc2410a2e6331757940f5b2f20342ebf7e5203e803e484f75dce4b3", source = "dylanebert"},
    {path = "hornedlizard.spz", url = "https://github.com/nianticlabs/spz/raw/main/samples/hornedlizard.spz", size = 18143098, sha256 = "a076ca6aeb9f1a8fe52526f4a7c381fe8fffec60c0d7eb64b45532189b64bc6a", source = "nianticlabs"},
    {path = "khr_lego/lego.gltf", url = "https://raw.githubusercontent.com/McNopper/OpenGL/master/Binaries/lego.gltf", size = 6359, sha256 = "a88d818ec9849d5c5ed60a221a5f3d207c47363cdc10adb25b133248867b8d4f", source = "mcnopper"},
    // a Git LFS file: the plain raw address would give the pointer text, the media address the data
    {path = "khr_lego/lego.bin", url = "https://media.githubusercontent.com/media/McNopper/OpenGL/main/Binaries/lego.bin", size = 57112472, sha256 = "375a72ced8eaec10bd47507ab24fa3a0b896d5307e53006ef2cb65bd20d5e4f1", source = "mcnopper"},
}

Status :: enum {
    OK,                                       // there and as listed
    MISSING,
    DIFFERS,                                  // there, but another size or hash
}

FOLDER :: "assets/gaussian_splats"

// The folder the files go to (`--into`)
folder: string = FOLDER

main :: proc() {
    // the paths are relative to odin_utilities
    os.set_working_directory(#directory + "../../..")
    list_only, check_only: bool
    wanted: [dynamic]string
    defer delete(wanted)
    skip: bool
    for argument, i in os.args[1:] {
        if skip { skip = false; continue }
        switch argument {
        case "--into":
            if i + 2 >= len(os.args) { fmt.println("--into needs a folder"); os.exit(2) }
            folder, skip = os.args[i + 2], true
        case "--list": list_only = true
        case "--check": check_only = true
        case:
            if strings.has_prefix(argument, "-") {
                fmt.println("usage: odin run tool/fetch [-- --list | --check | <name or source> ...]")
                os.exit(2)
            }
            append(&wanted, argument)
        }
    }
    captures := CAPTURES
    failed: int
    for capture in captures {
        if !selected(capture, wanted[:]) { continue }
        status := CaptureStatus(capture)
        source := SourceOf(capture.source)
        if list_only {
            fmt.printfln("%-22s %10.1f MB  %-12s %s", capture.path, f64(capture.size) / 1e6, capture.source, "there" if status == .OK else "not there" if status == .MISSING else "DIFFERS")
            fmt.printfln("%s%s", strings.repeat(" ", 24, context.temp_allocator), source.licence)
            continue
        }
        if status == .OK {
            fmt.printfln("have   %s", capture.path)
            continue
        }
        if check_only {
            fmt.printfln("%s %s", "MISSING" if status == .MISSING else "DIFFERS", capture.path)
            failed += 1
            continue
        }
        fmt.printfln("fetch  %s  (%.1f MB)  <- %s", capture.path, f64(capture.size) / 1e6, capture.url)
        if !Download(capture) {
            fmt.printfln("FAILED %s: no download, or it is not the listed file (size or SHA-256)", capture.path)
            failed += 1
        }
    }
    if list_only { return }
    if failed > 0 { os.exit(1) }
    fmt.printfln("captures in %s; the terms of each source: `odin run tool/fetch -- --list` and README.md", folder)
}

@(private)
selected :: proc(capture: Capture, wanted: []string) -> bool {
    if len(wanted) == 0 { return true }
    for name in wanted {
        if capture.source == name || strings.has_prefix(capture.path, name) || strings.contains(capture.path, name) { return true }
    }
    return false
}

SourceOf :: proc(key: string) -> Source {
    sources := SOURCES
    for source in sources {
        if source.key == key { return source }
    }
    return {}
}

// Where the file belongs: assets/gaussian_splats/<path>
CapturePath :: proc(capture: Capture, allocator := context.temp_allocator) -> string {
    return fmt.aprintf("%s/%s", folder, capture.path, allocator = allocator)
}

CaptureStatus :: proc(capture: Capture) -> Status {
    path := CapturePath(capture)
    info, error := os.stat(path, context.temp_allocator)
    if error != nil { return .MISSING }
    if int(info.size) != capture.size { return .DIFFERS }
    hex, ok := FileSha256(path)
    if !ok || hex != capture.sha256 { return .DIFFERS }
    return .OK
}

// Downloads to a `.part` file, checks size and hash, and only then puts it in place
Download :: proc(capture: Capture) -> bool {
    path := CapturePath(capture)
    slash := strings.last_index_byte(path, '/')
    os.make_directory_all(path[:slash])
    part := fmt.tprintf("%s.part", path)
    // -f: an HTTP error is a failure, -L: the hosts redirect to their file servers, --retry: a flaky connection
    state, _, _, error := os.process_exec({command = {"curl", "-fL", "--retry", "3", "-sS", "-o", part, capture.url}}, context.temp_allocator)
    if error != nil || state.exit_code != 0 { os.remove(part); return false }
    info, stat_error := os.stat(part, context.temp_allocator)
    hex, hashed := FileSha256(part)
    if stat_error != nil || int(info.size) != capture.size || !hashed || hex != capture.sha256 { os.remove(part); return false }
    os.remove(path)
    return os.rename(part, path) == nil
}

// The SHA-256 of a file as lower case hex, read in pieces (the files are large)
FileSha256 :: proc(path: string) -> (hex: string, ok: bool) {
    file, open_error := os.open(path)
    if open_error != nil { return "", false }
    defer os.close(file)
    ctx: sha2.Context_256
    sha2.init_256(&ctx)
    piece := make([]u8, 1 << 20, context.temp_allocator)
    for {
        count, read_error := os.read(file, piece)
        if count > 0 { sha2.update(&ctx, piece[:count]) }
        if read_error != nil || count <= 0 { break }
    }
    digest: [sha2.DIGEST_SIZE_256]u8
    sha2.final(&ctx, digest[:])
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    for byte in digest { fmt.sbprintf(&builder, "%02x", byte) }
    return strings.to_string(builder), true
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_list_is_well_formed :: proc(t: ^testing.T) {
    captures := CAPTURES
    for capture, i in captures {
        testing.expectf(t, len(capture.sha256) == 64, "%s: a SHA-256 is 64 hex digits", capture.path)
        testing.expectf(t, capture.size > 0, "%s: size", capture.path)
        testing.expectf(t, strings.has_prefix(capture.url, "https://"), "%s: https", capture.path)
        testing.expectf(t, SourceOf(capture.source).origin != "", "%s: its source %s is described", capture.path, capture.source)
        testing.expectf(t, SourceOf(capture.source).licence != "", "%s: its licence note", capture.path)
        for other in captures[i + 1:] {
            testing.expectf(t, other.path != capture.path, "%s is listed twice", capture.path)
        }
    }
}

@(test)
test_a_file_hashes_to_the_known_sha256 :: proc(t: ^testing.T) {
    temp, _ := os.temp_directory(context.temp_allocator)
    path := fmt.tprintf("%s/gaussian_splats_fetch_hash_test_%d.txt", temp, os.get_pid())
    testing.expect(t, os.write_entire_file(path, "abc") == nil)
    defer os.remove(path)
    hex, ok := FileSha256(path)
    testing.expect(t, ok)
    testing.expect_value(t, hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}
