package build_lib

// Builds the static library the bindings link (box3d/lib/box3d_<os>_<arch>.lib or .a) from the C sources of Box3D, which are not part of this
// repository: clone https://github.com/erincatto/box3d into odin_utilities/references/box3d (or set BOX3D_SOURCE to another checkout).
// Needs clang (or gcc / cc) and an archiver (llvm-ar / ar) in the PATH. The library is git ignored.
//
//     odin run box3d_physics/box3d/tool/build_lib

import "core:fmt"
import "core:os"
import "core:strings"

main :: proc() {
    here: string = #directory
    source: string = os.get_env("BOX3D_SOURCE", context.temp_allocator)
    if len(source) == 0 {
        source = fmt.tprintf("%s../../../../references/box3d", here)
    }
    if !os.exists(fmt.tprintf("%s/src/body.c", source)) {
        fmt.eprintln("no Box3D sources at", source, "- clone https://github.com/erincatto/box3d there or set BOX3D_SOURCE")
        os.exit(1)
    }
    name: string
    when ODIN_OS == .Windows {
        name = "box3d_windows_amd64.lib"
    } else when ODIN_OS == .Darwin {
        name = "box3d_darwin_arm64.a" when ODIN_ARCH == .arm64 else "box3d_darwin_amd64.a"
    } else {
        name = "box3d_linux_arm64.a" when ODIN_ARCH == .arm64 else "box3d_linux_amd64.a"
    }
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
    if !have(compiler) {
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
        append(&command, fmt.tprintf("-I%s/include", source))
        append(&command, fmt.tprintf("-I%s/src", source))
        // the wide solver has an AVX2 kernel behind a run time check
        if info.name == "wide8.c" && ODIN_ARCH == .amd64 { append(&command, "-mavx2", "-mfma") }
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
}

have :: proc(program: string) -> bool {
    state, _, _, err := os.process_exec({command = {program, "--version"}}, context.temp_allocator)
    return err == nil && state.exit_code == 0
}

run :: proc(command: []string) -> bool {
    state, _, stderr, err := os.process_exec({command = command}, context.temp_allocator)
    if err != nil || state.exit_code != 0 {
        fmt.eprintln("failed:", strings.join(command, " ", context.temp_allocator))
        fmt.eprintln(string(stderr))
        return false
    }
    return true
}
