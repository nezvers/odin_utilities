#+build !js
// A program built for another system is kept between runs: the build of the tests of one package for the phone takes most of a run (the compiler and the link), and most runs
// change nothing of a package. The build writes its source files down (`dependencies.json`); after a good build a stamp is written beside the program that holds one hash of
// everything the build read: the content of every source file, the names and sizes of the files in their folders (a new file of a package changes the build too), the static
// libraries that were linked, the compiler, and the command line. The next build of the same output folder compares the stamp with what is on the disk now and reuses the program
// when nothing differs. A wrong answer can only be a rebuild: nothing here is trusted on a guess (a file that is read fails to hash as a changed one).
package cross_dev

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

BUILD_STAMP :: "build.stamp"
BUILD_HASH_WHOLE_BYTES :: 8 * 1024 * 1024    // a file up to this size is hashed by its content; a bigger one (a static library) by size and time

// The source files a build wrote down (`source_files` and `load_files` of `-export-dependencies:json`), with the backslashes of a Windows path turned to slashes
DependencySources :: proc(dependencies: string, allocator := context.temp_allocator) -> []string {
    data, error := os.read_entire_file(dependencies, context.temp_allocator)
    if error != nil { return nil }
    sources: [dynamic]string
    sources.allocator = allocator
    text: string = string(data)
    // "<key>": [ "path", ... ] : the quoted strings up to the closing bracket
    for key in ([]string{"\"source_files\"", "\"load_files\""}) {
        start: int = strings.index(text, key)
        if start < 0 { continue }
        rest: string = text[start:]
        open: int = strings.index_byte(rest, '[')
        if open < 0 { continue }
        rest = rest[open + 1:]
        end: int = strings.index_byte(rest, ']')
        if end >= 0 { rest = rest[:end] }
        for len(rest) > 0 {
            a: int = strings.index_byte(rest, '"')
            if a < 0 { break }
            b: int = strings.index_byte(rest[a + 1:], '"')
            if b < 0 { break }
            path, _ := strings.replace_all(rest[a + 1:][:b], "\\\\", "/", context.temp_allocator)
            path, _ = strings.replace_all(path, "\\", "/", context.temp_allocator)
            append(&sources, strings.clone(path, allocator))
            rest = rest[a + 1 + b + 1:]
        }
    }
    return sources[:]
}

@(private)
hashFile :: proc(state: ^u64, path: string) {
    info, error := os.stat(path, context.temp_allocator)
    if error != nil {
        state^ = hash.fnv64a(transmute([]byte)string("missing"), state^)
        return
    }
    if info.type == .Regular && info.size <= BUILD_HASH_WHOLE_BYTES {
        data, read_error := os.read_entire_file(path, context.temp_allocator)
        if read_error != nil {
            state^ = hash.fnv64a(transmute([]byte)string("unreadable"), state^)
            return
        }
        state^ = hash.fnv64a(data, state^)
        return
    }
    // too big to read for every build: the size and the time of the last write stand for the content
    text: string = fmt.tprintf("%d %v", info.size, info.modification_time._nsec)
    state^ = hash.fnv64a(transmute([]byte)text, state^)
}

@(private)
hashText :: proc(state: ^u64, text: string) {
    state^ = hash.fnv64a(transmute([]byte)text, state^)
    state^ = hash.fnv64a([]byte{0}, state^)
}

// The hash of what a build of `sources` read and linked, and `identity` (compiler and command line). Sorted, so that the order the compiler listed them in does not matter.
BuildFingerprint :: proc(sources, archives: []string, identity: string) -> u64 {
    state: u64 = 0xcbf29ce484222325
    hashText(&state, identity)
    files: []string = slice.clone(sources, context.temp_allocator)
    slice.sort(files)
    folders: map[string]bool
    folders.allocator = context.temp_allocator
    for file in files {
        hashText(&state, file)
        hashFile(&state, file)
        if slash := strings.last_index_byte(file, '/'); slash > 0 { folders[file[:slash]] = true }
    }
    names: [dynamic]string
    names.allocator = context.temp_allocator
    for folder in folders { append(&names, folder) }
    slice.sort(names[:])
    for folder in names {
        // the files of the folder by name and size: a file added to a package that the build did not read yet is a change too
        hashText(&state, folder)
        entries, error := os.read_all_directory_by_path(folder, context.temp_allocator)
        if error != nil { hashText(&state, "unlisted"); continue }
        listed: [dynamic]string
        listed.allocator = context.temp_allocator
        for entry in entries {
            if entry.type == .Directory || !(strings.has_suffix(entry.name, ".odin") || strings.has_suffix(entry.name, ".a") || strings.has_suffix(entry.name, ".c")) { continue }
            append(&listed, fmt.tprintf("%s %d", entry.name, entry.size))
        }
        slice.sort(listed[:])
        for line in listed { hashText(&state, line) }
    }
    linked: []string = slice.clone(archives, context.temp_allocator)
    slice.sort(linked)
    for archive in linked {
        hashText(&state, archive)
        hashFile(&state, archive)
    }
    return state
}

@(private)
compilerVersion: string

// The version line of the compiler that builds (asked once per program): a new compiler builds new objects
@(private)
odinVersion :: proc() -> string {
    if compilerVersion == "" {
        ran: Ran = Run({"odin", "version"}, {timeout = 30 * time.Second}, context.allocator)
        compilerVersion = strings.trim_space(ran.text) if ran.code == 0 else "unknown"
    }
    return compilerVersion
}

// What the command line of a build says, in one line: a different package, flag, target or Odin root is a different program
BuildIdentity :: proc(build: Linux_Build) -> string {
    return fmt.tprintf("%s|%v|%v|%v|%v|%s|%v|%v|%s|%s", build.package_, build.arch, build.tests, build.odin_flags, build.link_flags, build.odin_root, build.archive_roots, build.arm_root, odinVersion(), BUILD_STAMP)
}

@(private)
stampPath :: proc(build: Linux_Build) -> string { return fmt.tprintf("%s/%s", build.out_dir, BUILD_STAMP) }

// Whether the program of an earlier build of this output folder is still what a build would make: the stamp holds the hash, the source files come from the dependency file of that
// build, and the libraries that were linked are found again the way the build finds them.
BuildIsCurrent :: proc(build: Linux_Build, program: string) -> bool {
    if !os.exists(program) { return false }
    stamp, error := os.read_entire_file(stampPath(build), context.temp_allocator)
    if error != nil { return false }
    written, ok := strconv.parse_u64_of_base(strings.trim_space(string(stamp)), 16)
    if !ok { return false }
    dependencies: string = fmt.tprintf("%s/dependencies.json", build.out_dir)
    sources: []string = DependencySources(dependencies)
    if len(sources) == 0 { return false }
    archives: []string
    if len(build.archive_roots) > 0 { archives = NativeArchives(dependencies, build.archive_roots) }
    return BuildFingerprint(sources, archives, BuildIdentity(build)) == written
}

// Writes the stamp after a build that made `program`
BuildStamp :: proc(build: Linux_Build) {
    dependencies: string = fmt.tprintf("%s/dependencies.json", build.out_dir)
    sources: []string = DependencySources(dependencies)
    if len(sources) == 0 { return }
    archives: []string
    if len(build.archive_roots) > 0 { archives = NativeArchives(dependencies, build.archive_roots) }
    value: u64 = BuildFingerprint(sources, archives, BuildIdentity(build))
    _ = os.write_entire_file(stampPath(build), fmt.tprintf("%x\n", value))
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_fingerprint_follows_content_and_the_files_of_a_folder :: proc(t: ^testing.T) {
    folder: string = fmt.tprintf("%s/cross_dev_fingerprint_test_%d", temp_dir(), os.get_pid())
    testing.expect(t, os.make_directory(folder) == nil) // one level: make_directory_all fails on a phone
    defer os.remove_all(folder)
    a: string = fmt.tprintf("%s/a.odin", folder)
    b: string = fmt.tprintf("%s/b.odin", folder)
    testing.expect(t, os.write_entire_file(a, "package x\n") == nil)
    testing.expect(t, os.write_entire_file(b, "package x\n") == nil)
    first: u64 = BuildFingerprint({a}, nil, "one")
    testing.expect_value(t, BuildFingerprint({a}, nil, "one"), first)
    testing.expect(t, BuildFingerprint({a}, nil, "two") != first, "a different command line is a different build")
    testing.expect(t, os.write_entire_file(a, "package y\n") == nil)
    changed: u64 = BuildFingerprint({a}, nil, "one")
    testing.expect(t, changed != first, "the content of a source file")
    testing.expect(t, os.write_entire_file(a, "package x\n") == nil)
    testing.expect_value(t, BuildFingerprint({a}, nil, "one"), first)
    c: string = fmt.tprintf("%s/c.odin", folder)
    testing.expect(t, os.write_entire_file(c, "package x\n") == nil)
    testing.expect(t, BuildFingerprint({a}, nil, "one") != first, "a new file in the folder of a source file")
    os.remove(c)
    testing.expect_value(t, BuildFingerprint({a}, nil, "one"), first)
    testing.expect_value(t, BuildFingerprint({b, a}, nil, "one"), BuildFingerprint({a, b}, nil, "one"))
}

@(test)
test_the_dependency_file_is_read_with_its_load_files :: proc(t: ^testing.T) {
    file: string = fmt.tprintf("%s/cross_dev_dependencies_test_%d.json", temp_dir(), os.get_pid())
    testing.expect(t, os.write_entire_file(file, `{"source_files": ["C:\\a\\x.odin", "C:/a/y.odin"], "load_files": ["C:/a/data.txt"]}`) == nil)
    defer os.remove(file)
    sources: []string = DependencySources(file)
    testing.expect_value(t, len(sources), 3)
    if len(sources) == 3 {
        testing.expect_value(t, sources[0], "C:/a/x.odin")
        testing.expect_value(t, sources[2], "C:/a/data.txt")
    }
}
