#+build !js
package main

// Downloads the prebuilt wgpu-native library that `vendor:wgpu` needs into the Odin installation (`<odin root>/vendor/wgpu/lib/wgpu-<system>-release`): Odin ships
// the Windows one only, and a Linux or macOS machine fails to compile anything that imports `compute` with "Could not find the compiled WGPU Native library". A fresh
// compiler tree (an update builds one) lacks it again. Each release file is listed with its URL, size and SHA-256 (the release v29.0.1.1 of wgpu-native, the one
// `vendor:wgpu` of this Odin matches): a download is checked against them and only then unpacked, a library that is there is left alone.
//
//   odin run tool/fetch                      the library of this system, when it is missing
//   odin run tool/fetch -- --list            every listed system: size, and whether its library is there
//   odin run tool/fetch -- --check           changes nothing, exit 1 when the library of this system is missing
//   odin run tool/fetch -- --target KEY      another system (`linux_amd64`, `linux_arm64`, `darwin_amd64`, `darwin_arm64`, `windows_amd64`)
//   odin run tool/fetch -- --into DIR        another folder than `<odin root>/vendor/wgpu/lib` (a fresh copy to prove the list)
//
// Needs `curl` (every system has it) and a tool that unpacks a zip: `unzip` on Linux and macOS, `tar` (bsdtar, in Windows 10 and later) on Windows.
// The library is MIT and Apache 2.0 licensed code of the wgpu project; it is never committed. On Linux the program still asks libm for `cosh` and `sinh` at GLIBC_2.44:
// a system with an older glibc runs `odin run tool/elf_version -- <program>` on every program built with it (AGENTS.md).

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import pcap "../../../process_capture"

Release :: struct {
    key:    string, // what `--target` names
    asset:  string, // the file of the release
    folder: string, // the folder `vendor:wgpu` looks in
    marker: string, // a file of it that must be there after unpacking
    size:   int,
    sha256: string,
}

TAG :: "v29.0.1.1"
URL :: "https://github.com/gfx-rs/wgpu-native/releases/download/" + TAG + "/"

RELEASES :: [?]Release{
    {"linux_amd64", "wgpu-linux-x86_64-release.zip", "wgpu-linux-x86_64-release", "lib/libwgpu_native.a", 15962605, "95a4d90c071005a98d03eab348beaa6b07e16eb00d1dcdb9f8348f75eb97ec5a"},
    {"linux_arm64", "wgpu-linux-aarch64-release.zip", "wgpu-linux-aarch64-release", "lib/libwgpu_native.a", 15755874, "015fcdf1dbae82e614a783cc38017e5399ae0927a889fe9b69c9b664bc61b47a"},
    {"darwin_amd64", "wgpu-macos-x86_64-release.zip", "wgpu-macos-x86_64-release", "lib/libwgpu_native.a", 13558527, "8e2f7378548ddd0e2cf21e7d864dda46e953f0af724855a33778b85ead206d41"},
    {"darwin_arm64", "wgpu-macos-aarch64-release.zip", "wgpu-macos-aarch64-release", "lib/libwgpu_native.a", 13733288, "a5797a37b1adf720bcd5dcffb291edbbd5b7b14be0a3874c28e6393a655a7a3e"},
    {"windows_amd64", "wgpu-windows-x86_64-msvc-release.zip", "wgpu-windows-x86_64-msvc-release", "lib/wgpu_native.lib", 17062968, "7e67d7445c42aeb85e30f88930fd8d7d83ee769e3390aeb1ada75ebf3cf78132"},
}

main :: proc() {
    list_only, check_only: bool
    target := fmt.tprintf("%v_%v", ODIN_OS, ODIN_ARCH)
    target = strings.to_lower(target, context.temp_allocator)
    into: string
    skip: bool
    for argument, i in os.args[1:] {
        if skip { skip = false; continue }
        switch argument {
        case "--list": list_only = true
        case "--check": check_only = true
        case "--target", "--into":
            if i + 2 >= len(os.args) { fmt.printfln("%s needs a value", argument); os.exit(2) }
            if argument == "--target" { target = os.args[i + 2] } else { into = os.args[i + 2] }
            skip = true
        case:
            fmt.println("usage: odin run tool/fetch [-- --list | --check | --target KEY | --into DIR]")
            os.exit(2)
        }
    }
    folder := into
    if folder == "" {
        root, ok := OdinRoot()
        if !ok { fmt.println("FAILED: `odin root` did not answer (is the compiler on the PATH?)"); os.exit(1) }
        folder = fmt.tprintf("%s/vendor/wgpu/lib", root)
    }
    releases := RELEASES
    if list_only {
        for release in releases {
            fmt.printfln("%-14s %6.1f MB  %s  %s", release.key, f64(release.size) / 1e6, release.folder, "there" if IsThere(folder, release) else "not there")
        }
        return
    }
    chosen: Maybe(Release)
    for release in releases { if release.key == target { chosen = release } }
    release, found := chosen.?
    if !found { fmt.printfln("no wgpu-native build is listed for %s (see --list)", target); os.exit(1) }
    if IsThere(folder, release) { fmt.printfln("have   %s/%s", folder, release.folder); return }
    if check_only { fmt.printfln("MISSING %s/%s", folder, release.folder); os.exit(1) }
    fmt.printfln("fetch  %s  (%.1f MB)  <- %s%s", release.folder, f64(release.size) / 1e6, URL, release.asset)
    if !Fetch(folder, release) { fmt.printfln("FAILED %s: no download, not the listed file (size or SHA-256), or it did not unpack", release.asset); os.exit(1) }
    fmt.printfln("ready  %s/%s", folder, release.folder)
}

// `odin root` without the trailing separator, forward slashes
OdinRoot :: proc() -> (root: string, ok: bool) {
    state, stdout, _, error := pcap.Exec({command = {"odin", "root"}}, context.temp_allocator)
    if error != nil || state.exit_code != 0 { return "", false }
    text, _ := strings.replace_all(strings.trim_space(string(stdout)), "\\", "/", context.temp_allocator)
    return strings.trim_right(text, "/"), text != ""
}

IsThere :: proc(folder: string, release: Release) -> bool {
    return os.exists(fmt.tprintf("%s/%s/%s", folder, release.folder, release.marker))
}

// Downloads the zip to the temp folder, checks it, unpacks it beside the others; the partly unpacked folder is removed when anything fails
Fetch :: proc(folder: string, release: Release) -> bool {
    temp, _ := os.temp_directory(context.temp_allocator)
    zip := fmt.tprintf("%s/wgpu_fetch_%d_%s", temp, os.get_pid(), release.asset)
    defer os.remove(zip)
    // -f: an HTTP error is a failure, -L: GitHub redirects to its file server, --retry: a flaky connection
    state, _, _, error := pcap.Exec({command = {"curl", "-fL", "--retry", "3", "-sS", "-o", zip, fmt.tprintf("%s%s", URL, release.asset)}}, context.temp_allocator)
    if error != nil || state.exit_code != 0 { return false }
    info, stat_error := os.stat(zip, context.temp_allocator)
    hex, hashed := FileSha256(zip)
    if stat_error != nil || int(info.size) != release.size || !hashed || hex != release.sha256 { return false }
    target := fmt.tprintf("%s/%s", folder, release.folder)
    if !os.exists(target) && os.make_directory_all(target) != nil { return false }
    command: []string = {"unzip", "-oq", zip, "-d", target}
    when ODIN_OS == .Windows { command = {"tar", "-xf", zip, "-C", target} }
    state, _, _, error = pcap.Exec({command = command}, context.temp_allocator)
    if error != nil || state.exit_code != 0 || !IsThere(folder, release) {
        os.remove_all(target)
        return false
    }
    return true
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
    releases := RELEASES
    for release, i in releases {
        testing.expectf(t, len(release.sha256) == 64, "%s: a SHA-256 is 64 hex digits", release.key)
        testing.expectf(t, release.size > 0, "%s: size", release.key)
        testing.expectf(t, release.asset == strings.concatenate({release.folder, ".zip"}, context.temp_allocator), "%s: the asset %s and the folder %s belong together", release.key, release.asset, release.folder)
        for other in releases[i + 1:] {
            testing.expectf(t, other.key != release.key && other.asset != release.asset, "%s is listed twice", release.key)
        }
    }
}

// `vendor:wgpu` builds the library path from the system and the architecture: the folders and markers listed here must be the ones it looks for
@(test)
test_the_folders_are_the_ones_vendor_wgpu_looks_in :: proc(t: ^testing.T) {
    releases := RELEASES
    for release in releases {
        switch release.key {
        case "linux_amd64": testing.expect_value(t, release.folder, "wgpu-linux-x86_64-release"); testing.expect_value(t, release.marker, "lib/libwgpu_native.a")
        case "linux_arm64": testing.expect_value(t, release.folder, "wgpu-linux-aarch64-release"); testing.expect_value(t, release.marker, "lib/libwgpu_native.a")
        case "darwin_amd64": testing.expect_value(t, release.folder, "wgpu-macos-x86_64-release"); testing.expect_value(t, release.marker, "lib/libwgpu_native.a")
        case "darwin_arm64": testing.expect_value(t, release.folder, "wgpu-macos-aarch64-release"); testing.expect_value(t, release.marker, "lib/libwgpu_native.a")
        case "windows_amd64": testing.expect_value(t, release.folder, "wgpu-windows-x86_64-msvc-release"); testing.expect_value(t, release.marker, "lib/wgpu_native.lib")
        case: testing.expectf(t, false, "an unknown key %s", release.key)
        }
    }
}

@(test)
test_a_file_hashes_to_the_known_sha256 :: proc(t: ^testing.T) {
    temp, _ := os.temp_directory(context.temp_allocator)
    path := fmt.tprintf("%s/wgpu_fetch_hash_test_%d.txt", temp, os.get_pid())
    testing.expect(t, os.write_entire_file(path, "abc") == nil)
    defer os.remove(path)
    hex, ok := FileSha256(path)
    testing.expect(t, ok)
    testing.expect_value(t, hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}
