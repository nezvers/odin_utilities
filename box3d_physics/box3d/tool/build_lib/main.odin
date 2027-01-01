package build_lib

// Builds the static library the bindings link (box3d/lib/box3d_<os>_<arch>.lib or .a) from the C sources of Box3D, which are not part of this
// repository: it clones https://github.com/erincatto/box3d into box3d_physics/box3d/source when that is missing (git is needed) and checks out the
// commit the bindings were written and tested against; BOX3D_SOURCE names another checkout instead (used as it is).
// Needs clang (or cc) and an archiver (llvm-ar / ar) in the PATH. The library is git ignored.
//
//     odin run box3d_physics/box3d/tool/build_lib

import "core:fmt"
import "core:os"
import "core:strings"
import capture "../../../../process_capture"

main :: proc() {
    here: string = #directory
    source: string = os.get_env("BOX3D_SOURCE", context.temp_allocator)
    if len(source) == 0 {
        source = fmt.tprintf("%s../../source", here)
    }
    if !os.exists(fmt.tprintf("%s/src/body.c", source)) {
        if len(os.get_env("BOX3D_SOURCE", context.temp_allocator)) > 0 {
            fmt.eprintln("BOX3D_SOURCE has no Box3D sources:", source)
            os.exit(1)
        }
        fetch(source)
    }
    name: string
    when ODIN_OS == .Windows {
        name = "box3d_windows_amd64.lib"
    } else when ODIN_OS == .Darwin {
        name = "box3d_darwin_arm64.a" when ODIN_ARCH == .arm64 else "box3d_darwin_amd64.a"
    } else {
        name = "box3d_linux_arm64.a" when ODIN_ARCH == .arm64 else "box3d_linux_amd64.a"
    }
    // `--arm64-linux <sysroot>`: the library for Linux ARM64 (the phone's programs), cross compiled against the headers of that root; no web object then
    cross_sysroot: string
    for i in 1 ..< len(os.args) { if os.args[i] == "--arm64-linux" && i + 1 < len(os.args) { cross_sysroot = os.args[i + 1] } }
    if cross_sysroot != "" { name = "box3d_linux_arm64.a" }
    // `--android-ndk <ndk>`: the library an APK links (bionic), compiled by the clang of the NDK
    ndk: string
    for i in 1 ..< len(os.args) { if os.args[i] == "--android-ndk" && i + 1 < len(os.args) { ndk = os.args[i + 1] } }
    if ndk != "" { name = "box3d_android_arm64.a" }
    lib_dir: string = fmt.tprintf("%s../../lib", here)
    object_dir: string = fmt.tprintf("%s/objects", lib_dir)
    if !os.exists(object_dir) { _ = os.make_directory_all(object_dir) }

    // clang and llvm-ar on Windows; the system cc and ar elsewhere (cc is clang on macOS; a clang of the Windows PATH seen from WSL cannot be run)
    compiler: string = "clang"
    archiver: string = "llvm-ar"
    when ODIN_OS != .Windows {
        compiler = "cc"
        archiver = "ar"
    }
    ndk_flags: []string
    if ndk != "" {
        compiler, archiver = ndkTools(ndk, false)
        ndk_flags = NDK_FLAGS
        if compiler == "" { fmt.eprintln("no host tools in the NDK:", ndk); os.exit(1) }
    }
    if ndk == "" && !have(compiler) {
        fmt.eprintln("no C compiler (clang) in the PATH")
        os.exit(1)
    }

    sources: []os.File_Info
    err: os.Error
    sources, err = os.read_all_directory_by_path(fmt.tprintf("%s/src", source), context.temp_allocator)
    if err != nil {
        fmt.eprintln("cannot read the source folder:", err)
        os.exit(1)
    }
    objects: [dynamic]string
    for info in sources {
        if !strings.has_suffix(info.name, ".c") { continue }
        object: string = fmt.tprintf("%s/%s.o", object_dir, info.name)
        command: [dynamic]string
        append(&command, compiler, "-c", "-O2", "-DNDEBUG", "-ffp-contract=off", "-std=gnu17")
        if cross_sysroot != "" { append(&command, "--target=aarch64-linux-gnu", fmt.tprintf("--sysroot=%s", cross_sysroot), "-fPIC") }
        append(&command, ..ndk_flags)
        append(&command, fmt.tprintf("-I%s/include", source))
        append(&command, fmt.tprintf("-I%s/src", source))
        // the wide solver has an AVX2 kernel behind a run time check
        if info.name == "wide8.c" && ODIN_ARCH == .amd64 && cross_sysroot == "" && ndk == "" { append(&command, "-mavx2", "-mfma") }
        // clang 20 with the MSVC headers (the GitHub Windows runner): rtmintrin.h defines _xend with a target attribute that intrin.h
        // declared without, "multiversioning cannot be combined with always_inline"; Box3D uses no RTM, so its header stays out
        when ODIN_OS == .Windows { append(&command, "-D__RTMINTRIN_H") }
        append(&command, info.fullpath, "-o", object)
        if !run(command[:]) { os.exit(1) }
        append(&objects, object)
    }
    library: string = fmt.tprintf("%s/%s", lib_dir, name)
    _ = os.remove(library)
    command: [dynamic]string
    append(&command, archiver, "rcs", library)
    append(&command, ..objects[:])
    if !run(command[:]) { os.exit(1) }
    for object in objects { _ = os.remove(object) }
    fmt.println("built", library)
    if cross_sysroot == "" && ndk == "" { buildWasm(source, lib_dir, object_dir) }
}

// The web build (js_wasm32): one relocatable object, compiled with Odin's libc shim as the sysroot like vendor/box3d/src/build.sh does, without SIMD.
// Skipped with a note when clang cannot target wasm, wasm-ld or the shim is missing: only the web build needs it.
buildWasm :: proc(source: string, lib_dir: string, object_dir: string) {
    root_state, root_output, _, root_err := capture.Exec({command = {"odin", "root"}}, context.temp_allocator)
    shim: string = ""
    // Odin ships a wasm-ld in its bin folder on Windows, used when none is in the PATH
    linker: string = "wasm-ld"
    if root_err == nil && root_state.exit_code == 0 {
        root: string = strings.trim_space(string(root_output))
        shim = fmt.tprintf("%s/vendor/libc-shim", root)
        shipped: string = fmt.tprintf("%s/bin/wasm-ld", root)
        when ODIN_OS == .Windows { shipped = fmt.tprintf("%s/bin/wasm-ld.exe", root) }
        if !have(linker) && os.exists(shipped) { linker = shipped }
    }
    if len(shim) == 0 || !os.exists(shim) || !have(linker) {
        fmt.println("note: no web library (needs `odin root` with vendor/libc-shim, and wasm-ld of LLVM in the PATH or in Odin's bin folder)")
        return
    }
    compat_h: string = fmt.tprintf("%s/wasm_compat.h", object_dir)
    compat_c: string = fmt.tprintf("%s/wasm_compat.c", object_dir)
    // fscanf is declared by the shim headers but nothing links it: Box3D reads no files here. puts is neither declared nor linked, and clang
    // turns a printf of a constant line into it: without one the page fails to instantiate (`Import "env" "puts"`)
    _ = os.write_entire_file(compat_h, "#pragma once\n#include <stdio.h>\n#ifndef PRIx64\n#define PRIx64 \"llx\"\n#endif\n#ifndef PRIu64\n#define PRIu64 \"llu\"\n#endif\nint fscanf(FILE* restrict stream, const char* restrict format, ...);\n")
    _ = os.write_entire_file(compat_c, "#include <stdio.h>\nint fscanf(FILE* restrict stream, const char* restrict format, ...) { (void)stream; (void)format; return -1; }\nint puts(const char* text) { return fprintf(stdout, \"%s\\n\", text) < 0 ? -1 : 0; }\n")
    sources, err := os.read_all_directory_by_path(fmt.tprintf("%s/src", source), context.temp_allocator)
    if err != nil { return }
    objects: [dynamic]string
    inputs: [dynamic]string
    for info in sources {
        if strings.has_suffix(info.name, ".c") { append(&inputs, info.fullpath) }
    }
    append(&inputs, compat_c)
    for input in inputs {
        object: string = fmt.tprintf("%s/wasm_%s.o", object_dir, input[max(strings.last_index_byte(input, 0x2f), strings.last_index_byte(input, 0x5c)) + 1:])
        command: [dynamic]string
        append(&command, "clang", "-c", "-O2", "-DNDEBUG", "-std=gnu17", "--target=wasm32", fmt.tprintf("--sysroot=%s", shim), "-include", compat_h, "-DBOX3D_DISABLE_SIMD")
        append(&command, fmt.tprintf("-I%s/include", source), fmt.tprintf("-I%s/src", source), input, "-o", object)
        if !run(command[:]) {
            fmt.println("note: the web library failed to build (see above); the native library is built")
            return
        }
        append(&objects, object)
    }
    library: string = fmt.tprintf("%s/box3d_js_wasm32.o", lib_dir)
    command: [dynamic]string
    append(&command, linker, "-r", "-o", library)
    append(&command, ..objects[:])
    if run(command[:]) { fmt.println("built", library) }
    for object in objects { _ = os.remove(object) }
    _ = os.remove(compat_h)
    _ = os.remove(compat_c)
}

// The commit of Box3D the bindings match (struct layouts are checked by abi_test.odin against the headers of exactly this one)
SOURCE_COMMIT :: "804557e"
SOURCE_URL :: "https://github.com/erincatto/box3d"

// Clone the sources into the folder of the bindings (git ignored), or say exactly what to run by hand
NDK_FLAGS :: []string{"--target=aarch64-linux-android29", "-fPIC"}

// The tools of an Android NDK (`--android-ndk <ndk folder>`): its clang for the target aarch64 bionic, so a library that an APK links needs no glibc symbol
// (`bcmp`, `__isoc99_fscanf` of the Linux ARM64 build are not in bionic). Returns the compiler and the archiver, "" when the NDK has no host tools.
ndkTools :: proc(ndk: string, cxx: bool) -> (compiler, archiver: string) {
    prebuilt: string = fmt.tprintf("%s/toolchains/llvm/prebuilt", ndk)
    entries, _ := os.read_all_directory_by_path(prebuilt, context.temp_allocator)
    for entry in entries {
        if entry.type != .Directory { continue }
        bin: string = fmt.tprintf("%s/%s/bin", prebuilt, entry.name)
        suffix: string = ".exe" when ODIN_OS == .Windows else ""
        compiler = fmt.tprintf("%s/clang%s%s", bin, "++" if cxx else "", suffix)
        archiver = fmt.tprintf("%s/llvm-ar%s", bin, suffix)
        return
    }
    return
}

fetch :: proc(source: string) {
    fmt.println("Box3D sources not found, fetching", SOURCE_URL, "into", source)
    if !have("git") {
        fmt.eprintln("git is not installed. Install it, or get the sources yourself:")
        fmt.eprintfln("    git clone %s <folder>", SOURCE_URL)
        fmt.eprintfln("    git -C <folder> checkout %s", SOURCE_COMMIT)
        fmt.eprintln("and run again with BOX3D_SOURCE=<folder>")
        os.exit(1)
    }
    if !run({"git", "clone", SOURCE_URL, source}) || !run({"git", "-C", source, "checkout", SOURCE_COMMIT}) {
        fmt.eprintln("fetching failed (no network?). By hand:")
        fmt.eprintfln("    git clone %s %s", SOURCE_URL, source)
        fmt.eprintfln("    git -C %s checkout %s", source, SOURCE_COMMIT)
        os.exit(1)
    }
}

have :: proc(program: string) -> bool {
    state, _, _, err := capture.Exec({command = {program, "--version"}}, context.temp_allocator)
    return err == nil && state.exit_code == 0
}

run :: proc(command: []string) -> bool {
    state, _, stderr, err := capture.Exec({command = command}, context.temp_allocator)
    if err != nil || state.exit_code != 0 {
        fmt.eprintln("failed:", strings.join(command, " ", context.temp_allocator))
        fmt.eprintln(string(stderr))
        return false
    }
    return true
}
