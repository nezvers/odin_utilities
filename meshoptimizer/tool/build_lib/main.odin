package build_lib

// Builds the static library the bindings link (meshoptimizer/lib/meshoptimizer_<os>_<arch>.lib or .a) from the C++ sources of meshoptimizer, which are not part of this
// repository: it clones https://github.com/zeux/meshoptimizer into meshoptimizer/source when that is missing (git is needed) and checks out the version the bindings
// were written for; MESHOPTIMIZER_SOURCE names another checkout instead (used as it is).
// Needs a C++ compiler (clang++, or c++ on Linux and macOS) and an archiver (llvm-ar / ar) in the PATH. The library is git ignored.
//
//     odin run meshoptimizer/tool/build_lib
//
// The library allocates its temporary memory with operator new: a tiny shim (generated here) maps it to malloc, so the result needs no C++ runtime library
// to link (Odin links C only), and the web object needs none either.

import "core:fmt"
import "core:os"
import "core:strings"
import capture "../../../process_capture"

// The version of meshoptimizer the bindings match (tag v1.3)
SOURCE_COMMIT :: "9e1f07b1"
SOURCE_URL :: "https://github.com/zeux/meshoptimizer"

// The allocator cache wants <atomic> and thread_local, which a C only link and the web build do not have; the library works without it
COMMON_FLAGS :: []string{"-c", "-O2", "-DNDEBUG", "-std=c++11", "-fno-exceptions", "-fno-rtti", "-DMESHOPTIMIZER_ALLOC_NOCACHE"}

// the libc shim of Odin has the double versions but no log2f, frexpf and ldexpf (the quantizers and the opacity micromap code call them): declared for every file, defined once
WASM_HEADER :: "#pragma once\nextern \"C\" float log2f(float);\nextern \"C\" float frexpf(float, int*);\nextern \"C\" float ldexpf(float, int);\n"
WASM_SHIM :: SHIM + "extern \"C\" float logf(float);\nextern \"C\" double frexp(double, int*);\nextern \"C\" double ldexp(double, int);\nextern \"C\" float log2f(float x) { return logf(x) * 1.44269504089f; }\nextern \"C\" float frexpf(float x, int* e) { return (float)frexp((double)x, e); }\nextern \"C\" float ldexpf(float x, int e) { return (float)ldexp((double)x, e); }\n"

// declared by hand: the stdlib.h of Odin's libc shim is not valid C++
SHIM :: "extern \"C\" void* malloc(__SIZE_TYPE__);\nextern \"C\" void free(void*);\nvoid* operator new(__SIZE_TYPE__ size) { return malloc(size); }\nvoid operator delete(void* ptr) noexcept { free(ptr); }\nvoid operator delete(void* ptr, __SIZE_TYPE__) noexcept { free(ptr); }\n"

main :: proc() {
    here: string = #directory
    source: string = os.get_env("MESHOPTIMIZER_SOURCE", context.temp_allocator)
    if len(source) == 0 {
        source = fmt.tprintf("%s../../source", here)
    }
    if !os.exists(fmt.tprintf("%s/src/meshoptimizer.h", source)) {
        if len(os.get_env("MESHOPTIMIZER_SOURCE", context.temp_allocator)) > 0 {
            fmt.eprintln("MESHOPTIMIZER_SOURCE has no meshoptimizer sources:", source)
            os.exit(1)
        }
        fetch(source)
    }
    name: string
    when ODIN_OS == .Windows {
        name = "meshoptimizer_windows_amd64.lib"
    } else when ODIN_OS == .Darwin {
        name = "meshoptimizer_darwin_arm64.a" when ODIN_ARCH == .arm64 else "meshoptimizer_darwin_amd64.a"
    } else {
        name = "meshoptimizer_linux_arm64.a" when ODIN_ARCH == .arm64 else "meshoptimizer_linux_amd64.a"
    }
    // `--arm64-linux <sysroot>`: the library for Linux ARM64 (the phone's programs), cross compiled against the headers of that root; no web object then
    cross_sysroot: string
    for i in 1 ..< len(os.args) { if os.args[i] == "--arm64-linux" && i + 1 < len(os.args) { cross_sysroot = os.args[i + 1] } }
    if cross_sysroot != "" { name = "meshoptimizer_linux_arm64.a" }
    // `--android-ndk <ndk>`: the library an APK links (bionic), compiled by the clang++ of the NDK
    ndk: string
    for i in 1 ..< len(os.args) { if os.args[i] == "--android-ndk" && i + 1 < len(os.args) { ndk = os.args[i + 1] } }
    if ndk != "" { name = "meshoptimizer_android_arm64.a" }
    lib_dir: string = fmt.tprintf("%s../../lib", here)
    object_dir: string = fmt.tprintf("%s/objects", lib_dir)
    if !os.exists(object_dir) { _ = os.make_directory_all(object_dir) }

    // clang++ and llvm-ar on Windows; the system c++ and ar elsewhere (c++ is clang on macOS; a clang of the Windows PATH seen from WSL cannot be run)
    compiler: string = "clang++"
    archiver: string = "llvm-ar"
    when ODIN_OS != .Windows {
        compiler = "c++"
        archiver = "ar"
    }
    ndk_flags: []string
    if ndk != "" {
        compiler, archiver = ndkTools(ndk, true)
        ndk_flags = NDK_FLAGS
        if compiler == "" { fmt.eprintln("no host tools in the NDK:", ndk); os.exit(1) }
    }
    if ndk == "" && !have(compiler) {
        fmt.eprintfln("no C++ compiler (%s) in the PATH", compiler)
        os.exit(1)
    }

    shim: string = fmt.tprintf("%s/shim.cpp", object_dir)
    _ = os.write_entire_file(shim, SHIM)
    inputs: [dynamic]string = sources(source)
    append(&inputs, shim)

    objects: [dynamic]string
    for input in inputs {
        object: string = fmt.tprintf("%s/%s.o", object_dir, baseName(input))
        command: [dynamic]string
        append(&command, compiler)
        if cross_sysroot != "" { append(&command, "--target=aarch64-linux-gnu", fmt.tprintf("--sysroot=%s", cross_sysroot), "-fPIC") }
        append(&command, ..ndk_flags)
        append(&command, ..COMMON_FLAGS)
        append(&command, fmt.tprintf("-I%s/src", source), input, "-o", object)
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
    _ = os.remove(shim)
    fmt.println("built", library)
    if cross_sysroot == "" && ndk == "" { buildWasm(source, lib_dir, object_dir) }
}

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

// The .cpp files of src/
sources :: proc(source: string) -> [dynamic]string {
    entries, err := os.read_all_directory_by_path(fmt.tprintf("%s/src", source), context.temp_allocator)
    if err != nil {
        fmt.eprintln("cannot read the source folder:", err)
        os.exit(1)
    }
    result: [dynamic]string
    for info in entries {
        if strings.has_suffix(info.name, ".cpp") { append(&result, info.fullpath) }
    }
    return result
}

// The file name of a path, with / or \
baseName :: proc(path: string) -> string {
    return path[max(strings.last_index_byte(path, 0x2f), strings.last_index_byte(path, 0x5c)) + 1:]
}

// The web build (js_wasm32): one relocatable object, compiled with Odin's libc shim as the sysroot (C headers only, the library includes no C++ ones), without SIMD.
// Skipped with a note when clang cannot target wasm, wasm-ld or the shim is missing: only the web build needs it.
buildWasm :: proc(source: string, lib_dir: string, object_dir: string) {
    root_state, root_output, _, root_err := capture.Exec({command = {"odin", "root"}}, context.temp_allocator)
    libc: string = ""
    if root_err == nil && root_state.exit_code == 0 {
        libc = fmt.tprintf("%s/vendor/libc-shim", strings.trim_space(string(root_output)))
    }
    if len(libc) == 0 || !os.exists(libc) || !have("wasm-ld") || !have("clang++") {
        fmt.println("note: no web library (needs `odin root` with vendor/libc-shim, and clang++ and wasm-ld of LLVM in the PATH)")
        return
    }
    shim: string = fmt.tprintf("%s/wasm_shim.cpp", object_dir)
    _ = os.write_entire_file(shim, WASM_SHIM)
    header: string = fmt.tprintf("%s/wasm_compat.h", object_dir)
    _ = os.write_entire_file(header, WASM_HEADER)
    inputs: [dynamic]string = sources(source)
    append(&inputs, shim)
    objects: [dynamic]string
    for input in inputs {
        object: string = fmt.tprintf("%s/wasm_%s.o", object_dir, baseName(input))
        command: [dynamic]string
        append(&command, "clang++")
        append(&command, ..COMMON_FLAGS)
        append(&command, "--target=wasm32", fmt.tprintf("--sysroot=%s", libc), "-nostdinc++", "-include", header, fmt.tprintf("-I%s/src", source), input, "-o", object)
        if !run(command[:]) {
            fmt.println("note: the web library failed to build (see above); the native library is built")
            _ = os.remove(shim)
            _ = os.remove(header)
            return
        }
        append(&objects, object)
    }
    library: string = fmt.tprintf("%s/meshoptimizer_js_wasm32.o", lib_dir)
    command: [dynamic]string
    append(&command, "wasm-ld", "-r", "-o", library)
    append(&command, ..objects[:])
    if run(command[:]) { fmt.println("built", library) }
    for object in objects { _ = os.remove(object) }
    _ = os.remove(shim)
    _ = os.remove(header)
}

// Clone the sources into the folder of the library, or say exactly what to run by hand
fetch :: proc(source: string) {
    fmt.println("meshoptimizer sources not found, fetching", SOURCE_URL, "into", source)
    if !have("git") {
        fmt.eprintln("git is not installed. Install it, or get the sources yourself:")
        fmt.eprintfln("    git clone %s <folder>", SOURCE_URL)
        fmt.eprintfln("    git -C <folder> checkout %s", SOURCE_COMMIT)
        fmt.eprintln("and run again with MESHOPTIMIZER_SOURCE=<folder>")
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
