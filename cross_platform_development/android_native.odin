#+build !js
// The C libraries of Odin's vendor folder for the phone (Linux ARM64). What is not obvious:
// - Odin looks for its vendor libraries inside its own folder (`vendor/stb/lib/stb_image.a`, `vendor/box2d/lib/box2d_other.a`, `vendor/box3d/lib/linux-arm64/libbox3d.a`) and stops the
//   build with a compile time panic when one is missing. The installed Odin is not ours to change (and the same names are the ones a Linux x86_64 build looks for), so the phone builds
//   run with ODIN_ROOT set to a copy (`AndroidOdinRoot`) that gets the ARM64 libraries; the copy is made once.
// - The libraries are compiled here, not on the Linux side: clang of this computer cross compiles C and C++ to ARM64 against the headers of the ARM64 root (`linux-arm-root`), it
//   does not link, so no C++ runtime or linker is needed. Windows reads the root through the WSL network path.
package cross_dev

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import dirs "../make_directories"

// The vendor folders that are not copied: large, and nothing for the phone in them
ANDROID_ROOT_SKIP :: []string{"wgpu", "directx", "sdl3", "android"}

BOX2D_VERSION :: "3.2.0"
BOX2D_URL :: "https://github.com/erincatto/box2d/archive/refs/tags/v" + BOX2D_VERSION + ".tar.gz"

STB_LIBRARIES :: []string{"stb_image", "stb_image_write", "stb_image_resize2", "stb_truetype", "stb_rect_pack", "stb_vorbis", "stb_sprintf"}

// The root of the ARM64 tools as this computer's compiler sees it: a path of the Linux side, on Windows through `\\wsl.localhost`.
ArmSysroot :: proc(arm_root: string) -> string {
    when ODIN_OS == .Windows {
        ran: Ran = Run({"wsl", "-d", LinuxDistro(), "--cd", "~", "--exec", "bash", "-c", fmt.tprintf(`R="%s"; R="${{R/#\~/$HOME}}"; echo "$R"`, arm_root)}, {timeout = 30 * time.Second})
        path: string = strings.trim_space(ran.text)
        if ran.code != 0 || path == "" { return "" }
        return fmt.tprintf("//wsl.localhost/%s%s", LinuxDistro(), path)
    } else {
        home: string = os.get_env("HOME", context.temp_allocator)
        return strings.concatenate({home, "/", strings.trim_prefix(arm_root, "~/")}, context.temp_allocator) if strings.has_prefix(arm_root, "~/") else arm_root
    }
}

// Compiles C (or C++) sources to ARM64 objects in `object_dir` and archives them into `library`. `include` and `flags` are added to the command line. "" when it worked.
// With `ndk` (the NDK folder) the clang and llvm-ar of the NDK build it for Android (bionic, target aarch64-linux-android29) and `sysroot` is not used.
NativeLibraryBuild :: proc(sources: []string, object_dir, library, sysroot: string, flags: []string, cxx := false, ndk := "") -> string {
    compiler, archiver: string = "clang++" if cxx else "clang", "llvm-ar"
    if ndk != "" {
        compiler, archiver = NdkTools(ndk, cxx)
        if compiler == "" { return fmt.tprintf("the NDK %s has no host tools", ndk) }
    }
    if !os.exists(object_dir) && os.make_directory_all(object_dir) != nil { return fmt.tprintf("cannot make %s", object_dir) }
    objects: [dynamic]string
    objects.allocator = context.temp_allocator
    for source in sources {
        object: string = fmt.tprintf("%s/%s.o", object_dir, filepath.base(source))
        command: [dynamic]string
        command.allocator = context.temp_allocator
        if ndk != "" {
            append(&command, compiler, "-c", "--target=aarch64-linux-android29", "-O2", "-fPIC")
        } else {
            append(&command, compiler, "-c", "--target=aarch64-linux-gnu", fmt.tprintf("--sysroot=%s", sysroot), "-O2", "-fPIC")
        }
        append(&command, ..flags)
        append(&command, source, "-o", object)
        if ran := Run(command[:], {timeout = 300 * time.Second}); ran.code != 0 { return fmt.tprintf("%s did not compile:\n%s", source, ran.text) }
        append(&objects, object)
    }
    os.remove(library)
    archive: [dynamic]string
    archive.allocator = context.temp_allocator
    append(&archive, archiver, "rcs", library)
    append(&archive, ..objects[:])
    if ran := Run(archive[:], {timeout = 300 * time.Second}); ran.code != 0 { return fmt.tprintf("%s was not archived:\n%s", library, ran.text) }
    for object in objects { os.remove(object) }
    return ""
}

// The clang (or clang++) and llvm-ar of an Android NDK, "" when it has no tools for this computer
NdkTools :: proc(ndk: string, cxx: bool) -> (compiler, archiver: string) {
    prebuilt: string = fmt.tprintf("%s/toolchains/llvm/prebuilt", ndk)
    entries, _ := os.read_all_directory_by_path(prebuilt, context.temp_allocator)
    for entry in entries {
        if entry.type != .Directory { continue }
        bin: string = fmt.tprintf("%s/%s/bin", prebuilt, entry.name)
        suffix: string = ".exe" if ODIN_OS == .Windows else ""
        return fmt.tprintf("%s/clang%s%s", bin, "++" if cxx else "", suffix), fmt.tprintf("%s/llvm-ar%s", bin, suffix)
    }
    return "", ""
}

// The newest NDK of an SDK folder, "" when there is none
NdkFind :: proc(sdk: string) -> string {
    entries, _ := os.read_all_directory_by_path(fmt.tprintf("%s/ndk", sdk), context.temp_allocator)
    best: string
    for entry in entries { if entry.type == .Directory && entry.name > best { best = entry.name } }
    return fmt.tprintf("%s/ndk/%s", sdk, best) if best != "" else ""
}

// A copy of Odin's folder for APK builds (`AndroidApkBuild` uses it when a build stops at a vendor library Odin has not compiled for Linux ARM64): `vendor/box2d/lib/box2d_other.a`,
// the archive Odin looks for on Linux ARM64, made by the NDK so that it links into an Android program. Made once in the tools folder.
AndroidApkOdinRoot :: proc(dir, ndk: string, say: proc(line: string) = nil) -> (root, problem: string) {
    original: string = strings.trim_right(ODIN_ROOT, "/\\")
    root = fmt.tprintf("%s/android/odin_root_apk", dir)
    tell :: proc(say: proc(line: string), line: string) { if say != nil { say(line) } }
    box2d_lib: string = fmt.tprintf("%s/vendor/box2d/lib/box2d_other.a", root)
    stb_lib: string = fmt.tprintf("%s/vendor/stb/lib/android/arm64-v8a", root)
    box3d_lib: string = fmt.tprintf("%s/vendor/box3d/lib/linux-arm64/libbox3d.a", root)
    libraries: []string = STB_LIBRARIES
    stb_last: string = libraries[len(libraries) - 1]
    // each archive has its own check, so a root made before an archive was added gets only that one
    if os.exists(box2d_lib) && os.exists(box3d_lib) && os.exists(fmt.tprintf("%s/%s.a", stb_lib, stb_last)) { return root, "" }
    tell(say, "copying Odin (core, base, vendor without the large unused packages)")
    if !os.exists(root) && os.make_directory_all(root) != nil { return "", "cannot make the folder for the copy of Odin" }
    for folder in ([]string{"core", "base", "shared", "bin"}) {
        if !os.exists(fmt.tprintf("%s/%s", original, folder)) { continue }
        if text, ok := CopyTree(fmt.tprintf("%s/%s", original, folder), fmt.tprintf("%s/%s", root, folder), nil); !ok { return "", text }
    }
    if text, ok := CopyTree(fmt.tprintf("%s/vendor", original), fmt.tprintf("%s/vendor", root), ANDROID_ROOT_SKIP); !ok { return "", text }
    tmp, _ := os.temp_dir(context.temp_allocator)
    work: string = fmt.tprintf("%s/cross_dev_box2d_apk_%d", tmp, os.get_pid())
    os.make_directory_all(work)
    defer os.remove_all(work)

    if !os.exists(fmt.tprintf("%s/%s.a", stb_lib, stb_last)) {
        // the folder Odin's stb packages look in on Android (`vendor/stb/src/build_stb_android.sh` makes the same), one archive per library
        tell(say, "compiling stb for Android")
        if !os.exists(stb_lib) && os.make_directory_all(stb_lib) != nil { return "", "cannot make the stb library folder" }
        for name in STB_LIBRARIES {
            objects: string = fmt.tprintf("%s/objects_%s", work, name)
            if failed := NativeLibraryBuild({fmt.tprintf("%s/vendor/stb/src/%s.c", root, name)}, objects, fmt.tprintf("%s/%s.a", stb_lib, name), "", nil, false, ndk); failed != "" { return "", failed }
        }
    }
    if !os.exists(box3d_lib) {
        // Odin's own Box3D (vendor:box3d), as `AndroidOdinRoot` makes it for the Termux programs
        tell(say, "compiling box3d (the vendor one) for Android")
        box3d: string = fmt.tprintf("%s/vendor/box3d/src", root)
        if !os.exists(fmt.tprintf("%s/vendor/box3d/lib/linux-arm64", root)) && os.make_directory_all(fmt.tprintf("%s/vendor/box3d/lib/linux-arm64", root)) != nil { return "", "cannot make the box3d library folder" }
        if failed := NativeLibraryBuild(NativeSources(fmt.tprintf("%s/src", box3d)), fmt.tprintf("%s/objects_box3d", work), box3d_lib, "",
            {"-std=c17", fmt.tprintf("-I%s/include", box3d)}, false, ndk); failed != "" { return "", failed }
    }
    if !os.exists(box2d_lib) {
        tell(say, fmt.tprintf("compiling box2d %s for Android (downloads the sources)", BOX2D_VERSION))
        if ran := Run({"curl", "-L", "-s", "-o", fmt.tprintf("%s/box2d.tar.gz", work), BOX2D_URL}, {timeout = 300 * time.Second}); ran.code != 0 { return "", fmt.tprintf("box2d was not downloaded:\n%s", ran.text) }
        if ran := Run({"tar", "-xzf", fmt.tprintf("%s/box2d.tar.gz", work), "-C", work}, {timeout = 120 * time.Second}); ran.code != 0 { return "", fmt.tprintf("box2d was not unpacked:\n%s", ran.text) }
        source: string = fmt.tprintf("%s/box2d-%s", work, BOX2D_VERSION)
        if failed := NativeLibraryBuild(NativeSources(fmt.tprintf("%s/src", source)), fmt.tprintf("%s/objects", work), box2d_lib, "",
            {"-DNDEBUG", "-ffp-contract=off", "-std=gnu17", fmt.tprintf("-I%s/include", source), fmt.tprintf("-I%s/src", source)}, false, ndk); failed != "" { return "", failed }
    }
    return root, ""
}

// Whether the text of a failed APK build asks for a library that `AndroidApkOdinRoot` makes: Box2D, the STB archives or Odin's Box3D
AndroidNeedsApkOdinRoot :: proc(text: string) -> bool {
    return strings.contains(text, "Could not find the compiled box2d") || strings.contains(text, "Could not find the compiled STB libraries for Android") ||
        strings.contains(text, "Could not find the compiled Box3D library at \"lib/linux-arm64")
}

// The .c files of a folder, sorted
NativeSources :: proc(folder: string, suffix := ".c") -> []string {
    list: [dynamic]string
    list.allocator = context.temp_allocator
    entries, _ := os.read_all_directory_by_path(folder, context.temp_allocator)
    for entry in entries { if strings.has_suffix(entry.name, suffix) { append(&list, strings.concatenate({folder, "/", entry.name}, context.temp_allocator)) } }
    return list[:]
}

// A copy of Odin's folder with the ARM64 libraries of its vendor packages (stb, box2d, box3d), made once in the tools folder. Returns the folder for ODIN_ROOT.
AndroidOdinRoot :: proc(dir, arm_root: string, say: proc(line: string) = nil) -> (root, problem: string) {
    original: string = strings.trim_right(ODIN_ROOT, "/\\")
    root = fmt.tprintf("%s/android/odin_root", dir)
    done: string = fmt.tprintf("%s/libraries_done.txt", root)
    if os.exists(done) { return root, "" }
    sysroot: string = ArmSysroot(arm_root)
    if sysroot == "" { return "", "the ARM64 root of the Linux side is not known: odin run tool/cross_dev -- linux-arm-root" }
    tell :: proc(say: proc(line: string), line: string) { if say != nil { say(line) } }

    tell(say, "copying Odin (core, base, vendor without the large unused packages)")
    if !os.exists(root) && os.make_directory_all(root) != nil { return "", "cannot make the folder for the copy of Odin" }
    for folder in ([]string{"core", "base", "shared"}) {
        if !os.exists(fmt.tprintf("%s/%s", original, folder)) { continue }
        if text, ok := CopyTree(fmt.tprintf("%s/%s", original, folder), fmt.tprintf("%s/%s", root, folder), nil); !ok { return "", text }
    }
    if text, ok := CopyTree(fmt.tprintf("%s/vendor", original), fmt.tprintf("%s/vendor", root), ANDROID_ROOT_SKIP); !ok { return "", text }

    tell(say, "compiling stb for ARM64")
    stb_lib: string = fmt.tprintf("%s/vendor/stb/lib", root)
    if !os.exists(stb_lib) && os.make_directory_all(stb_lib) != nil { return "", "cannot make the stb library folder" }
    for name in STB_LIBRARIES {
        // the compiler's own default for a library: the stb files keep their own names in the archive, one object each
        if failed := NativeLibraryBuild({fmt.tprintf("%s/vendor/stb/src/%s.c", root, name)}, fmt.tprintf("%s/objects_%s", stb_lib, name), fmt.tprintf("%s/%s.a", stb_lib, name), sysroot, nil); failed != "" { return "", failed }
        os.remove_all(fmt.tprintf("%s/objects_%s", stb_lib, name))
    }

    tell(say, "compiling box3d (the vendor one) for ARM64")
    box3d: string = fmt.tprintf("%s/vendor/box3d/src", root)
    box3d_lib: string = fmt.tprintf("%s/vendor/box3d/lib/linux-arm64", root)
    if !os.exists(box3d_lib) && os.make_directory_all(box3d_lib) != nil { return "", "cannot make the box3d library folder" }
    if failed := NativeLibraryBuild(NativeSources(fmt.tprintf("%s/src", box3d)), fmt.tprintf("%s/objects", box3d_lib), fmt.tprintf("%s/libbox3d.a", box3d_lib), sysroot,
        {"-std=c17", fmt.tprintf("-I%s/include", box3d)}); failed != "" { return "", failed }
    os.remove_all(fmt.tprintf("%s/objects", box3d_lib))

    tell(say, fmt.tprintf("compiling box2d %s for ARM64 (downloads the sources)", BOX2D_VERSION))
    tmp, _ := os.temp_dir(context.temp_allocator)
    work: string = fmt.tprintf("%s/cross_dev_box2d_%d", tmp, os.get_pid())
    os.make_directory_all(work)
    defer os.remove_all(work)
    if ran := Run({"curl", "-L", "-s", "-o", fmt.tprintf("%s/box2d.tar.gz", work), BOX2D_URL}, {timeout = 300 * time.Second}); ran.code != 0 { return "", fmt.tprintf("box2d was not downloaded:\n%s", ran.text) }
    if ran := Run({"tar", "-xzf", fmt.tprintf("%s/box2d.tar.gz", work), "-C", work}, {timeout = 120 * time.Second}); ran.code != 0 { return "", fmt.tprintf("box2d was not unpacked:\n%s", ran.text) }
    source: string = fmt.tprintf("%s/box2d-%s", work, BOX2D_VERSION)
    if failed := NativeLibraryBuild(NativeSources(fmt.tprintf("%s/src", source)), fmt.tprintf("%s/objects", work), fmt.tprintf("%s/vendor/box2d/lib/box2d_other.a", root), sysroot,
        {"-DNDEBUG", "-ffp-contract=off", "-std=gnu17", fmt.tprintf("-I%s/include", source), fmt.tprintf("-I%s/src", source)}); failed != "" { return "", failed }

    _ = os.write_entire_file(done, transmute([]byte)string("stb, box2d and box3d for linux arm64\n"))
    return root, ""
}

// The static libraries a build has to link: `-build-mode:obj` links nothing, and Odin names no library on its command line. The build wrote its source files down
// (`dependencies.json`); a library `<owner>/lib/<name>.a` (or `lib/linux-arm64/<name>.a`) is linked when a source file of the build is inside `<owner>`: the stb archives when
// `vendor:stb` is imported, `box3d_linux_arm64.a` of a repository folder when its bindings are. Archives for other systems are left out by their names.
NativeArchives :: proc(dependencies: string, roots: []string) -> []string {
    sources: []string = DependencySources(dependencies)
    found: [dynamic]string
    found.allocator = context.temp_allocator
    for root in roots { nativeArchivesIn(root, 0, sources, &found) }
    return found[:]
}

@(private)
nativeArchivesIn :: proc(folder: string, depth: int, sources: []string, found: ^[dynamic]string) {
    if depth > 5 { return }
    entries, error := os.read_all_directory_by_path(folder, context.temp_allocator)
    if error != nil { return }
    for entry in entries {
        full, _ := strings.replace_all(entry.fullpath, "\\", "/", context.temp_allocator)
        // a worktree links the built libraries of the main checkout: a link is followed, and a file that is none just fails to list
        if entry.type == .Directory || (entry.type == .Symlink && !strings.has_suffix(entry.name, ".a")) {
            switch entry.name {
            case ".git", "karl2d", "references", "assets", "source", "captures", "node_modules", "src", "include": continue
            }
            nativeArchivesIn(full, depth + 1, sources, found)
        } else if strings.has_suffix(entry.name, ".a") {
            lower: string = strings.to_lower(full, context.temp_allocator)
            skip: bool
            for word in ([]string{"amd64", "x86", "darwin", "wasm", "windows", "/raylib/"}) { if strings.contains(lower, word) { skip = true } }
            at: int = strings.last_index(full, "/lib/")
            if skip || at < 0 { continue }
            owner: string = fmt.tprintf("%s/", full[:at])
            // the drive letter comes in both cases (o: and O:), so the comparison ignores case
            owner = strings.to_lower(owner, context.temp_allocator)
            for source in sources { if strings.has_prefix(strings.to_lower(source, context.temp_allocator), owner) { append(found, full); break } }
        }
    }
}

// Copies a folder tree, leaving out the named top level folders. robocopy on Windows, cp elsewhere.
CopyTree :: proc(from, to: string, skip: []string) -> (text: string, ok: bool) {
    when ODIN_OS == .Windows {
        command: [dynamic]string
        command.allocator = context.temp_allocator
        append(&command, "robocopy", from, to, "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP")
        if len(skip) > 0 {
            append(&command, "/XD")
            for name in skip { append(&command, fmt.tprintf("%s/%s", from, name)) }
        }
        ran: Ran = Run(command[:], {timeout = 600 * time.Second})
        // robocopy answers 0 to 7 when it copied (1 = files copied, 2 = extras, 4 = mismatches)
        return ran.text, ran.code >= 0 && ran.code < 8
    } else {
        os.make_directory_all(to)
        ran: Ran = Run({"cp", "-r", fmt.tprintf("%s/.", from), to}, {timeout = 600 * time.Second})
        for name in skip { os.remove_all(fmt.tprintf("%s/%s", to, name)) }
        return ran.text, ran.code == 0
    }
}

@(test)
test_archives_are_chosen_by_the_sources_of_the_build :: proc(t: ^testing.T) {
    tmp, _ := os.temp_dir(context.temp_allocator)
    base: string = fmt.tprintf("%s/cross_dev_archives_test_%d", tmp, os.get_pid())
    defer os.remove_all(base)
    // os.make_directory_all fails on the phone (Termux), DirsMake does not
    _ = dirs.DirsMake(fmt.tprintf("%s/box/lib", base))
    _ = dirs.DirsMake(fmt.tprintf("%s/other/lib", base))
    for name in ([]string{"box/lib/box_linux_arm64.a", "box/lib/box_linux_amd64.a", "other/lib/other_linux_arm64.a"}) { _ = os.write_entire_file(fmt.tprintf("%s/%s", base, name), transmute([]byte)string("!<arch>\n")) }
    deps: string = fmt.tprintf("%s/dependencies.json", base)
    shown, _ := strings.replace_all(base, "\\", "/", context.temp_allocator)
    _ = os.write_entire_file(deps, transmute([]byte)fmt.tprintf("{{\"source_files\": [\"%s/box/box.odin\", \"x/y.odin\"], \"load_files\": []}}", shown))
    archives := NativeArchives(deps, {base})
    testing.expect_value(t, len(archives), 1)
    if len(archives) == 1 { testing.expect(t, strings.has_suffix(archives[0], "box/lib/box_linux_arm64.a")) }
}

@(test)
test_the_arm_sysroot_and_the_list_of_sources :: proc(t: ^testing.T) {
    testing.expect(t, strings.has_suffix(BOX2D_URL, "v3.2.0.tar.gz"))
    testing.expect_value(t, len(STB_LIBRARIES), 7)
    when ODIN_OS != .Windows {
        testing.expect_value(t, ArmSysroot("/opt/arm"), "/opt/arm")
    }
    testing.expect_value(t, len(NativeSources("a folder that is not there")), 0)
}
