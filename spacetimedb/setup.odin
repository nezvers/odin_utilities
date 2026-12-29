package spacetimedb

// Setup: gets what working with SpacetimeDB from Odin needs and keeps all of it out of git. `SetupRun` is called by `odin run spacetimedb/tool/setup` and by the setup of a library that builds
// on this one (the Godot extension, a game template): it clones the sources the library follows into the `references` folder of odin_utilities (a clone that is there is left alone, `update`
// pulls it), and downloads the server of the release that matches them into `spacetimedb/bin`. Everything it makes is untracked (`references/` and `spacetimedb/bin/` are in .gitignore).
//
// What it clones (shallow, only the newest state; a tool that reads the history clones in full by hand):
//   SpacetimeDB             the server, the protocol (crates/client-api-messages), the module ABI (crates/bindings-sys), the SDKs and the docs: the reference of every part of this library.
//                           It is vendored into this library (`spacetimedb/SpacetimeDB`, ignored by `spacetimedb/.gitignore`) and not into references/: it is the source this library is written
//                           against and the one that a build of the server for a platform without a release would use, so it lives next to the code that follows it. The others are references/.
//   BitCraftPublic          the server code of a real MMO that runs on SpacetimeDB: what a big module looks like
//   spacetimedb-python-sdk  an SDK of a language that is not Rust, C# or TypeScript
//   spacetimedb-bindings-cpp  the module bindings for C++: the nearest thing to what an Odin module needs
//   spacetimedb-cookbook    examples of the account of clockworklabs
//   spacetime-studio        a desktop database manager (ElegonCode): the REST side of the server in use
//
// The commands it runs are `git` and the `tar` of the system (a zip is unpacked by the tar of Windows 10; on Linux and macOS the release is a .tar.gz).

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import web_build "../web_build"
import capture "../process_capture"

SPACETIMEDB_VERSION :: "v2.16.1"                  // the release that the library is tested with: the protocol and the module ABI are of this one

Reference :: struct {
    name: string,               // the folder in references/
    url: string,
    purpose: string,
    local: bool,                // vendored into spacetimedb/<name> (untracked by the .gitignore of the library) and not into references/
}

REFERENCES :: [?]Reference{
    {"SpacetimeDB", "https://github.com/clockworklabs/SpacetimeDB.git", "the server, the protocol, the module ABI, the SDKs, the docs", true},
    {"BitCraftPublic", "https://github.com/clockworklabs/BitCraftPublic.git", "the server of an MMO on SpacetimeDB", false},
    {"spacetimedb-python-sdk", "https://github.com/clockworklabs/spacetimedb-python-sdk.git", "a client SDK in another language", false},
    {"spacetimedb-bindings-cpp", "https://github.com/clockworklabs/spacetimedb-bindings-cpp.git", "module bindings in C++", false},
    {"spacetimedb-cookbook", "https://github.com/clockworklabs/spacetimedb-cookbook.git", "examples", false},
    {"spacetime-studio", "https://github.com/ElegonCode/spacetime-studio.git", "a desktop manager of a database: the REST side in use", false},
}

SetupOptions :: struct {
    root: string,               // odin_utilities: references/ and spacetimedb/bin are made in it ("" : the folder this library is in, found by #directory)
    update: bool,               // pull the clones that exist
    skip_server: bool,          // only the references
    skip_references: bool,      // only the server
    skip_fixtures: bool,        // do not build the test modules (they need Rust: rustup with the wasm32-unknown-unknown target; the toolchain of fixtures/*/rust-toolchain.toml is fetched by rustup)
    log: proc(text: string),    // told what is done (nil: printed)
}

SetupResult :: struct {
    cloned: int,
    present: int,
    failed: int,
    server: bool,               // the server is there (downloaded now or before)
    fixtures: int,              // the test modules that are built
}

// The folder of odin_utilities (this library is in it)
SetupRoot :: proc() -> string {
    return #directory + ".."
}

ServerBinFolder :: proc(root: string = "") -> string {
    return fmt.tprintf("%s/spacetimedb/bin", root if root != "" else SetupRoot())
}

// The names of the two programs of the server on this system (they have to be in one folder)
SERVER_CLI_FILE :: "spacetimedb-cli.exe" when ODIN_OS == .Windows else "spacetimedb-cli"
SERVER_STANDALONE_FILE :: "spacetimedb-standalone.exe" when ODIN_OS == .Windows else "spacetimedb-standalone"

// The executable of the CLI (it starts the standalone server): where setup puts it
ServerCliPath :: proc(root: string = "") -> string {
    return fmt.tprintf("%s/%s", ServerBinFolder(root), SERVER_CLI_FILE)
}

// The executable of the standalone server (what ServerStart runs)
ServerBinaryPath :: proc(root: string = "") -> string {
    return fmt.tprintf("%s/%s", ServerBinFolder(root), SERVER_STANDALONE_FILE)
}

@(private)
setupSay :: proc(options: SetupOptions, text: string) {
    if options.log != nil {
        options.log(text)
    } else {
        fmt.println(text)
    }
}

@(private)
runCommand :: proc(command: []string, working_dir: string = "") -> bool {
    state, _, _, err := capture.Exec({command = command, working_dir = working_dir}, context.temp_allocator)
    return err == nil && state.exit_code == 0
}

// Clones what is missing, downloads the server when it is missing. Idempotent: run it as often as you like.
SetupRun :: proc(options: SetupOptions = {}) -> (result: SetupResult) {
    root: string = options.root if options.root != "" else SetupRoot()
    if !options.skip_references {
        folder: string = fmt.tprintf("%s/references", root)
        os.make_directory_all(folder)
        // everything in references/ stays out of git: one rule in the folder itself, so no .gitignore of the repository has to know it
        ignore: string = fmt.tprintf("%s/.gitignore", folder)
        if !os.exists(ignore) { _ = os.write_entire_file(ignore, transmute([]u8)string("*\n")) }
        table := REFERENCES
        for reference in table {
            path: string = fmt.tprintf("%s/spacetimedb/%s", root, reference.name) if reference.local else fmt.tprintf("%s/%s", folder, reference.name)
            if os.exists(path) {
                result.present += 1
                if options.update && runCommand({"git", "pull", "--ff-only"}, path) { setupSay(options, fmt.tprintf("updated %s", reference.name)) }
                continue
            }
            setupSay(options, fmt.tprintf("cloning %s (%s)", reference.name, reference.purpose))
            if runCommand({"git", "clone", "--depth", "1", reference.url, path}) {
                result.cloned += 1
            } else {
                result.failed += 1
                setupSay(options, fmt.tprintf("could not clone %s", reference.url))
            }
        }
    }
    if !options.skip_server {
        result.server = SetupServer(options, root)
        if !result.server { result.failed += 1 }
    }
    if !options.skip_fixtures {
        if SetupFixture(options, "basic-rs", root) { result.fixtures += 1 }
        if SetupFixture(options, "shapes-rs", root) { result.fixtures += 1 }
        if SetupOdinModule(options, "basic", root) { result.fixtures += 1 }
        if SetupOdinModule(options, "rich", root) { result.fixtures += 1 }
        if SetupOdinModule(options, "arena", root) { result.fixtures += 1 }
        if SetupOdinModule(options, "auth", root) { result.fixtures += 1 }
    }
    return
}

// The built module of a fixture (fixtures/<name>/ is a Rust module, the module of the server's own template): `bin/<name>.wasm`. "" when it is not built.
FixturePath :: proc(name: string, root: string = "") -> string {
    path: string = fmt.tprintf("%s/%s.wasm", ServerBinFolder(root), name)
    return path if os.exists(path) else ""
}

// Builds a fixture module with cargo (when cargo is there and the module is not built or older than its source): a table and a reducer that the tests of a session publish and call.
SetupFixture :: proc(options: SetupOptions, name: string, root: string = "") -> bool {
    base: string = root if root != "" else SetupRoot()
    source: string = fmt.tprintf("%s/spacetimedb/fixtures/%s", base, name)
    built_path: string = fmt.tprintf("%s/%s.wasm", ServerBinFolder(base), name)
    if os.exists(built_path) && !outOfDate(built_path, {source, fmt.tprintf("%s/src", source)}) { return true }
    if !os.exists(source) { return false }
    os.remove(built_path)       // out of date: a build that fails or cannot run must not leave it in use
    // Rust is only for this test module and for building the server from source: nothing else of the library needs it (the server is a release binary, a module can be written in Odin)
    if !runCommand({"cargo", "--version"}) {
        setupSay(options, fmt.tprintf("no Rust here: the module %s is skipped (the session test runs with the module in Odin, which needs only the Odin compiler)", name))
        return false
    }
    bin: string = ServerBinFolder(base)
    os.make_directory_all(bin)
    target: string = fmt.tprintf("%s/cargo_target", bin)
    setupSay(options, fmt.tprintf("building the module %s with cargo", name))
    if !runCommand({"cargo", "build", "--release", "--target", "wasm32-unknown-unknown", "--target-dir", target}, source) {
        setupSay(options, "the build failed (is Rust installed, with the wasm32-unknown-unknown target?)")
        return false
    }
    crate, _ := strings.replace_all(name, "-", "_", context.temp_allocator)
    built: string = fmt.tprintf("%s/wasm32-unknown-unknown/release/%s_fixture.wasm", target, crate)
    data, err := os.read_entire_file(built, context.temp_allocator)
    if err != nil { return false }
    return os.write_entire_file(fmt.tprintf("%s/%s.wasm", bin, name), data) == nil
}

// The release of the server for this machine: the name of the archive, and the executables inside of it
@(private)
releaseArchive :: proc() -> (name: string, zipped: bool, ok: bool) {
    when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
        return "spacetime-x86_64-pc-windows-msvc.zip", true, true
    } else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
        return "spacetime-x86_64-unknown-linux-gnu.tar.gz", false, true
    } else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
        return "spacetime-aarch64-unknown-linux-gnu.tar.gz", false, true
    } else when ODIN_OS == .Darwin && ODIN_ARCH == .arm64 {
        return "spacetime-aarch64-apple-darwin.tar.gz", false, true
    } else when ODIN_OS == .Darwin && ODIN_ARCH == .amd64 {
        return "spacetime-x86_64-apple-darwin.tar.gz", false, true
    }
    return "", false, false
}

// Downloads the release into spacetimedb/bin and unpacks it (`curl` and `tar` are the ones of the system). True when the CLI is there afterwards.
SetupServer :: proc(options: SetupOptions = {}, root: string = "") -> bool {
    base: string = root if root != "" else SetupRoot()
    cli: string = ServerCliPath(base)
    if os.exists(cli) {
        SetupLicense(options, base)
        return true
    }
    archive, zipped, supported := releaseArchive()
    if !supported {
        setupSay(options, "no release of the server for this system: build it from spacetimedb/SpacetimeDB (cargo build -p spacetimedb-cli -p spacetimedb-standalone --release)")
        return false
    }
    folder: string = ServerBinFolder(base)
    os.make_directory_all(folder)
    file: string = fmt.tprintf("%s/%s", folder, archive)
    url: string = fmt.tprintf("https://github.com/clockworklabs/SpacetimeDB/releases/download/%s/%s", SPACETIMEDB_VERSION, archive)
    setupSay(options, fmt.tprintf("downloading %s", url))
    if !runCommand({"curl", "-sL", "-f", "-o", file, url}) {
        setupSay(options, "the download failed")
        return false
    }
    // the tar of Windows reads a zip, the tar of git bash does not: ask for the system one by its path
    tar: string = "tar"
    when ODIN_OS == .Windows { tar = "C:/Windows/System32/tar.exe" }
    _ = zipped
    if !runCommand({tar, "-xf", file}, folder) {
        setupSay(options, "could not unpack the archive")
        return false
    }
    os.remove(file)
    SetupLicense(options, base)
    return os.exists(cli)
}

// The license of the server that setup downloads: whoever passes the server on has to show it with every copy
ServerLicensePath :: proc(root: string = "") -> string {
    return fmt.tprintf("%s/LICENSE-SpacetimeDB.txt", ServerBinFolder(root))
}

// Gets the license of the release SPACETIMEDB_VERSION next to the server when it is not there. False: it could not be downloaded (the server works without it).
SetupLicense :: proc(options: SetupOptions = {}, root: string = "") -> bool {
    base: string = root if root != "" else SetupRoot()
    path: string = ServerLicensePath(base)
    if os.exists(path) { return true }
    os.make_directory_all(ServerBinFolder(base))
    part: string = fmt.tprintf("%s.part", path)
    url: string = fmt.tprintf("https://raw.githubusercontent.com/clockworklabs/SpacetimeDB/%s/LICENSE.txt", SPACETIMEDB_VERSION)
    setupSay(options, fmt.tprintf("downloading %s", url))
    if !runCommand({"curl", "-sL", "-f", "-o", part, url}) || os.rename(part, path) != nil {
        os.remove(part)
        setupSay(options, "the license of the server could not be downloaded: it has to go with every copy of the server that is passed on")
        return false
    }
    return true
}

// Is `built` older than a file it is made of: a file of `folders`, or of a package an Odin file of them imports by a relative path (and so on)
@(private)
outOfDate :: proc(built: string, folders: []string) -> bool {
    info, error := os.stat(built, context.temp_allocator)
    if error != nil { return true }
    seen: map[string]bool
    seen.allocator = context.temp_allocator
    for folder in folders {
        if newerIn(folder, info.modification_time, &seen) { return true }
    }
    return false
}

@(private)
newerIn :: proc(folder: string, since: time.Time, seen: ^map[string]bool) -> bool {
    full, path_error := os.get_absolute_path(folder, context.temp_allocator)
    if path_error != nil || full in seen^ { return false }
    seen[full] = true
    infos, error := os.read_all_directory_by_path(full, context.temp_allocator)
    if error != nil { return false }
    for info in infos {
        if info.type != .Regular { continue }
        if time.diff(since, info.modification_time) > 0 { return true }
        if !strings.has_suffix(info.name, ".odin") { continue }
        data, read_error := os.read_entire_file(info.fullpath, context.temp_allocator)
        if read_error != nil { continue }
        text: string = string(data)
        for line in strings.split_lines_iterator(&text) {
            if !strings.has_prefix(line, "import ") { continue }
            open: int = strings.index(line, "\".")
            if open < 0 { continue }
            relative: string = line[open + 1:]
            end: int = strings.index_byte(relative, '"')
            if end < 0 { continue }
            if newerIn(fmt.tprintf("%s/%s", full, relative[:end]), since, seen) { return true }
        }
    }
    return false
}

// The module written in Odin of `module/example/<name>`, built into bin/<name>-odin.wasm when it is not there or older than its sources (the compiler is the one that runs setup: `odin` in the PATH)
SetupOdinModule :: proc(options: SetupOptions, name: string, root: string = "") -> bool {
    base: string = root if root != "" else SetupRoot()
    out: string = fmt.tprintf("%s/%s-odin.wasm", ServerBinFolder(base), name)
    package_path: string = fmt.tprintf("%s/spacetimedb/module/example/%s", base, name)
    if !os.exists(package_path) { package_path = fmt.tprintf("%s/spacetimedb/%s/module", base, name) }       // a game: spacetimedb/arena/module
    if os.exists(out) && !outOfDate(out, {package_path}) { return true }
    setupSay(options, fmt.tprintf("building the module %s in Odin", name))
    os.make_directory_all(ServerBinFolder(base))
    os.remove(out)      // a build that fails must not leave the old module behind as if it were this one
    return BuildModule(package_path, out)
}

// The namespaces of host functions that a SpacetimeDB module may import (the ABI versions of the server of SPACETIMEDB_VERSION): a module that imports another one does not load
MODULE_IMPORT_MODULES :: [?]string{"spacetime_10.0", "spacetime_10.1", "spacetime_10.2", "spacetime_10.3", "spacetime_10.4", "spacetime_10.5", "spacetime_10.6"}

// Builds a module written in Odin (a package that uses spacetimedb/module) to WebAssembly with `web_build.WasmBuild` (`-target:freestanding_wasm32 -no-entry-point`) and checks the result: it
// exports `__describe_module__`, `__call_reducer__` and its memory, and imports only from the namespaces of the ABI. The module has no heap and no entry point; the host calls its exports.
// `extra` are more flags (`-o:size`, `-debug`). The message of a failed build goes to stderr.
BuildModule :: proc(package_path: string, out: string, extra: []string = nil) -> bool {
    imports := MODULE_IMPORT_MODULES
    result: web_build.WasmBuildResult = web_build.WasmBuild({
        source_directory = package_path,
        output = out,
        strict = true,
        odin_arguments = extra,
        require_exports = {"__describe_module__", "__call_reducer__"},
        require_memory = true,
        allowed_import_modules = imports[:],
    })
    if !result.ok { fmt.eprintln(result.message) }
    return result.ok
}

// The path of the cloned reference, "" when it is not there (run setup). SpacetimeDB itself is in this library's folder, the others in references/.
ReferencePath :: proc(name: string, root: string = "") -> string {
    base: string = root if root != "" else SetupRoot()
    path: string = fmt.tprintf("%s/spacetimedb/%s", base, name) if name == "SpacetimeDB" else fmt.tprintf("%s/references/%s", base, name)
    return path if os.exists(path) else ""
}

// Whether a name is one of the references (for a tool that takes a name)
ReferenceKnown :: proc(name: string) -> bool {
    table := REFERENCES
    for reference in table {
        if strings.equal_fold(reference.name, name) { return true }
    }
    return false
}

// A device that only runs programs (a phone) has no compiler
odinRuns :: proc() -> bool {
    _, _, _, error := capture.Exec({command = {"odin", "version"}}, context.temp_allocator)
    return error == nil
}

// The modules are built once and kept (bin/*.wasm), so one that stopped compiling would go unnoticed: they are only type checked here, which needs no linker and no server
// tool/test: covers "module/example/auth" "module/example/basic" "module/example/rich" "arena/module"
@(test)
test_every_example_module_compiles :: proc(t: ^testing.T) {
    if !odinRuns() {
        fmt.println("SKIPPED: the odin compiler cannot be run here")
        return
    }
    for path in ([]string{"module/example/auth", "module/example/basic", "module/example/rich", "arena/module"}) {
        state, _, errors, error := capture.Exec({command = {"odin", "check", fmt.tprintf("%s%s", #directory, path), "-target:freestanding_wasm32", "-no-entry-point", "-strict-style", "-vet"}}, context.temp_allocator)
        testing.expectf(t, error == nil && state.exit_code == 0, "%s does not compile:\n%s", path, string(errors))
    }
}

@(test)
test_a_module_is_rebuilt_when_a_source_or_an_import_is_newer :: proc(t: ^testing.T) {
    root, error := os.make_directory_temp("", "outofdate_*", context.temp_allocator)
    testing.expect(t, error == nil)
    defer os.remove_all(root)
    built: string = fmt.tprintf("%s/out.wasm", root)
    app: string = fmt.tprintf("%s/app", root)
    used: string = fmt.tprintf("%s/used/main.odin", root)
    os.make_directory(app)
    os.make_directory(fmt.tprintf("%s/used", root))
    _ = os.write_entire_file(fmt.tprintf("%s/main.odin", app), "package app\nimport u \"../used\"\n")
    _ = os.write_entire_file(used, "package used\n")
    _ = os.write_entire_file(built, "x")
    now: time.Time = time.now()
    later: time.Time = time.time_add(now, time.Minute)
    testing.expect(t, os.change_times(built, later, later) == nil)
    testing.expect(t, !outOfDate(built, {app}))
    newer: time.Time = time.time_add(now, 2 * time.Minute)
    testing.expect(t, os.change_times(used, newer, newer) == nil)
    testing.expect(t, outOfDate(built, {app}), "an imported package changed")
    testing.expect(t, outOfDate(fmt.tprintf("%s/none.wasm", root), {app}))
}
