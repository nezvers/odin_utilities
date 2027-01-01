#+build !js
// Programs for Linux made on this computer: the compiler runs here at full speed and only writes objects, the Linux side (WSL on Windows) links them and runs them, ARM64 under
// qemu-aarch64. Much faster than a whole emulated machine; what depends on the real system (another kernel, its services) needs that machine (machine.odin).
package cross_dev

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

Linux_Arch :: enum {
    AMD64,
    ARM64,
}

// A path of this computer as the Linux side sees it: unchanged on Linux, /mnt/<drive>/... for WSL
LinuxPath :: proc(path: string, allocator := context.temp_allocator) -> string {
    forward, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
    if len(forward) >= 3 && forward[1] == ':' && forward[2] == '/' {
        return fmt.aprintf("/mnt/%s%s", strings.to_lower(forward[:1], context.temp_allocator), forward[2:], allocator = allocator)
    }
    return strings.clone(forward, allocator)
}

// The first lines of a script for the Linux side: stop at the first failure and set CC (the compiler and linker) and QEMU (what runs a program of this arch, empty for this machine's own).
// `arm_root` is where the ARM tools were unpacked without rights, "" for the distribution's packages (and as the fallback).
LinuxPrelude :: proc(arch: Linux_Arch, arm_root: string, allocator := context.temp_allocator) -> string {
    if arch == .AMD64 { return strings.clone("set -e\nCC=gcc\nQEMU=\n", allocator) }
    root: string = arm_root
    if strings.contains_any(root, "\"`$\n") { root = "" }
    return fmt.aprintf(`set -e
R="%s"; R="${{R/#\~/$HOME}}"
if [ -n "$R" ] && [ -x "$R/usr/bin/qemu-aarch64" ]; then
    export LD_LIBRARY_PATH="$R/usr/lib/x86_64-linux-gnu"
    CC="$R/usr/bin/aarch64-linux-gnu-gcc --sysroot=$R"
    QEMU="$R/usr/bin/qemu-aarch64 -L $R/usr/aarch64-linux-gnu"
else
    CC=aarch64-linux-gnu-gcc
    QEMU="qemu-aarch64 -L /usr/aarch64-linux-gnu"
fi
`, root, allocator = allocator)
}

// The folder of the unpacked ARM tools on the Linux side, "" for the distribution's packages
LinuxArmRoot :: proc(tools_dir: string, allocator := context.temp_allocator) -> string {
    if set := os.get_env("CROSS_DEV_ARM_ROOT", allocator); set != "" { return set }
    return Remembered(tools_dir, "linux_arm64", allocator)
}

// Writes `script` to `script_path` (a file of this computer) and runs it on the Linux side. Arguments that are paths go through `LinuxPath` first.
LinuxScript :: proc(script_path, script: string, arguments: []string, options := Run_Options{}, allocator := context.temp_allocator) -> Ran {
    if os.write_entire_file(script_path, transmute([]u8)script) != nil { return {code = -1, text = fmt.aprintf("cannot write %s", script_path, allocator = allocator)} }
    absolute, _ := filepath.abs(script_path, context.temp_allocator)
    command: [dynamic]string
    command.allocator = context.temp_allocator
    when ODIN_OS == .Windows {
        append(&command, "wsl", "-d", LinuxDistro(), "--cd", "~", "--exec", "bash", LinuxPath(absolute))
    } else {
        append(&command, "bash", absolute)
    }
    append(&command, ..arguments)
    return Run(command[:], options, allocator)
}

// The ARM64 tools without administrator rights: the packages (qemu-user, the aarch64 cross compiler and what they need that the system lacks) are downloaded with `apt-get download`
// (no rights, no change of the system) and unpacked with `dpkg -x` into `root`, a folder of the Linux side (`~` is the home). `LinuxPrelude` uses such a root first. Debian and Ubuntu
// only; nothing outside `root` is written. Takes a minute or two (about 100 MB downloaded the first time).
LinuxArmRootMake :: proc(script_path, root: string, allocator := context.temp_allocator) -> Ran {
    if strings.contains_any(root, "\"`$\n'") { return {code = -1, text = "the folder name has a character that is not allowed"} }
    script: string = `set -e
R="$1"; R="${R/#\~/$HOME}"
mkdir -p "$R/debs" "$R/apt/lists/partial" "$R/apt/cache/archives/partial"; cd "$R/debs"
# the package lists of the system may be stale (a 404 for a replaced version) and cannot be updated without rights: own lists in the folder
A="-o Dir::State::lists=$R/apt/lists -o Dir::Cache=$R/apt/cache -o Debug::NoLocking=1"
apt-get $A update -qq
all=$(apt-cache $A depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances qemu-user gcc-aarch64-linux-gnu libc6-dev-arm64-cross | grep '^[a-z0-9]' | sort -u)
need=""
for p in $all; do dpkg -s "$p" >/dev/null 2>&1 || need="$need $p"; done
[ -n "$need" ] && apt-get $A download -qq $need
for f in *.deb; do dpkg -x "$f" "$R"; done
test -x "$R/usr/bin/qemu-aarch64"
test -x "$R/usr/bin/aarch64-linux-gnu-gcc"
echo "ARM64 tools unpacked into $R"
`
    return LinuxScript(script_path, script, {root}, {timeout = 15 * time.Minute}, allocator)
}

Linux_Test :: struct {
    package_:        string,            // the folder of the package
    arch:            Linux_Arch,
    out_dir:         string,            // objects, script and program go here
    arm_root:        string,            // LinuxArmRoot
    odin_flags:      []string,
    link_flags:      []string,          // after the objects, for example -lGL
    odin_root:       string,            // a copy of Odin with Linux libraries, "" for the normal one
    timeout_seconds: int,               // of the program; 0: 900
}

Linux_Result :: struct {
    ok:      bool,
    built:   bool,
    summary: string,        // the line of the test runner that says how many
    text:    string,        // all the output of the step that ran last
}

// The unit tests of a package on Linux, run from the folder this program runs in (the tests find their files as `odin test` does)
LinuxTest :: proc(test: Linux_Test, allocator := context.temp_allocator) -> (result: Linux_Result) {
    if !os.exists(test.out_dir) && os.make_directory_all(test.out_dir) != nil {
        result.text = fmt.aprintf("cannot make %s", test.out_dir, allocator = allocator)
        return
    }
    // objects of an earlier run must not be linked again
    if entries, error := os.read_all_directory_by_path(test.out_dir, context.temp_allocator); error == nil {
        for entry in entries { if strings.has_suffix(entry.name, ".o") { os.remove(entry.fullpath) } }
    }
    build: [dynamic]string
    build.allocator = context.temp_allocator
    append(&build, "odin", "test", test.package_, "-build-mode:obj", "-target:linux_arm64" if test.arch == .ARM64 else "-target:linux_amd64", fmt.tprintf("-out:%s/t", test.out_dir))
    append(&build, ..test.odin_flags)
    built: Ran = Run(build[:], {odin_root = test.odin_root}, allocator)
    // the compiler cannot link for another system and says so with a failing exit code: the objects are the product
    if entries, error := os.read_all_directory_by_path(test.out_dir, context.temp_allocator); error == nil {
        for entry in entries { if strings.has_suffix(entry.name, ".o") { result.built = true } }
    }
    if !result.built {
        result.text = built.text
        return
    }
    script: string = strings.concatenate({LinuxPrelude(test.arch, test.arm_root), `cd "$1"
d="$2"
shift 2
$CC "$d"/t*.o -o "$d"/t -lm -ldl -lpthread "$@"
timeout `, fmt.tprintf("%d", test.timeout_seconds if test.timeout_seconds > 0 else 900), ` $QEMU "$d"/t
`}, context.temp_allocator)
    here, _ := os.get_working_directory(context.temp_allocator)
    directory, _ := filepath.abs(test.out_dir, context.temp_allocator)
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, LinuxPath(here), LinuxPath(directory))
    append(&arguments, ..test.link_flags)
    ran: Ran = LinuxScript(fmt.tprintf("%s/run.sh", test.out_dir), script, arguments[:], {timeout = time.Duration(max(test.timeout_seconds, 900) + 60) * time.Second}, allocator)
    result.text = ran.text
    result.summary = TestSummary(ran.text)
    result.ok = ran.code == 0
    return
}

Linux_Build :: struct {
    package_:   string,         // the folder of the program
    arch:       Linux_Arch,
    out_dir:    string,         // objects, script and program go here
    arm_root:   string,         // LinuxArmRoot
    odin_flags: []string,
    link_flags: []string,       // after the objects
    tests:      bool,           // the unit tests of the package as a program (`odin test`), not the package itself
    odin_root:  string,         // a copy of Odin with the libraries for this system (AndroidOdinRoot), "" for the normal one
    archive_roots: []string,    // folders searched for the static libraries the build needs (NativeArchives); they are linked before link_flags
    cache:      bool,           // keep the program between builds of this out_dir: a build whose sources, libraries and command line did not change is not made again (build_cache.odin)
}

// A program (or the tests of a package) for Linux, linked against the system's glibc on the Linux side. ARM64 programs run on an Android phone through glibc-runner (`grun`) as well as
// under qemu. Returns the path of the executable on this computer; `text` holds what went wrong.
LinuxBuild :: proc(build: Linux_Build, allocator := context.temp_allocator) -> (path, text: string) {
    if !os.exists(build.out_dir) && os.make_directory_all(build.out_dir) != nil { return "", fmt.aprintf("cannot make %s", build.out_dir, allocator = allocator) }
    if build.cache {
        directory, _ := filepath.abs(build.out_dir, context.temp_allocator)
        kept: string = fmt.tprintf("%s/%s%s", directory, ProjectName(build.package_), "_test" if build.tests else "")
        if BuildIsCurrent(build, kept) { return fmt.aprintf("%s", kept, allocator = allocator), "" }
        os.remove(stampPath(build))
    }
    if entries, error := os.read_all_directory_by_path(build.out_dir, context.temp_allocator); error == nil {
        for entry in entries { if strings.has_suffix(entry.name, ".o") { os.remove(entry.fullpath) } }
    }
    name: string = ProjectName(build.package_)
    if build.tests { name = strings.concatenate({name, "_test"}, context.temp_allocator) }
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, "odin", "test" if build.tests else "build", build.package_, "-build-mode:obj", "-target:linux_arm64" if build.arch == .ARM64 else "-target:linux_amd64", fmt.tprintf("-out:%s/%s", build.out_dir, name))
    append(&command, ..build.odin_flags)
    // the source files of the build are written down: which libraries to link is found from them (NativeArchives)
    append(&command, "-export-dependencies:json", fmt.tprintf("-export-dependencies-file:%s/dependencies.json", build.out_dir))
    compiled: Ran = Run(command[:], {odin_root = build.odin_root}, allocator)
    objects: bool
    if entries, error := os.read_all_directory_by_path(build.out_dir, context.temp_allocator); error == nil {
        for entry in entries { if strings.has_suffix(entry.name, ".o") { objects = true } }
    }
    if !objects { return "", compiled.text }
    script: string = strings.concatenate({LinuxPrelude(build.arch, build.arm_root), `d="$1"
n="$2"
shift 2
$CC "$d"/"$n"*.o -o "$d"/"$n" -lm -ldl -lpthread "$@"
`}, context.temp_allocator)
    directory, _ := filepath.abs(build.out_dir, context.temp_allocator)
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, LinuxPath(directory), name)
    // after the first flag (the library that needs them first), before the rest
    if len(build.archive_roots) > 0 {
        archives: []string = NativeArchives(fmt.tprintf("%s/dependencies.json", build.out_dir), build.archive_roots)
        for archive in archives { append(&arguments, LinuxPath(archive)) }
        // the linker takes a library for what is undefined so far: the one in the script comes before the archives, which call into it (sqrtf of Box2D)
        if len(archives) > 0 { append(&arguments, "-lm") }
    }
    append(&arguments, ..build.link_flags)
    linked: Ran = LinuxScript(fmt.tprintf("%s/link.sh", build.out_dir), script, arguments[:], {timeout = 300 * time.Second}, allocator)
    if linked.code != 0 { return "", linked.text }
    if build.cache { BuildStamp(build) }
    return fmt.aprintf("%s/%s", directory, name, allocator = allocator), ""
}

// The "Finished N tests ..." line of the test runner, "" when the program did not get that far
TestSummary :: proc(text: string) -> string {
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        if at := strings.index(line, "Finished "); at >= 0 && strings.contains(line, " test") { return strings.trim_space(line[at:]) }
    }
    return ""
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_arm_root_refuses_odd_folder_names :: proc(t: ^testing.T) {
    testing.expect_value(t, LinuxArmRootMake("unused.sh", "a`b").code, -1)
    testing.expect_value(t, LinuxArmRootMake("unused.sh", "a$b").code, -1)
}

@(test)
test_paths_preludes_and_summaries :: proc(t: ^testing.T) {
    testing.expect_value(t, LinuxPath(`C:\a b\c`), "/mnt/c/a b/c")
    testing.expect_value(t, LinuxPath("/home/me/x"), "/home/me/x")
    testing.expect(t, strings.contains(LinuxPrelude(.AMD64, ""), "CC=gcc"))
    testing.expect(t, strings.contains(LinuxPrelude(.ARM64, "~/arm"), `R="~/arm"; R="${R/#\~/$HOME}"`))
    testing.expect(t, strings.contains(LinuxPrelude(.ARM64, "a\"; rm x"), `R=""`), "a folder that would end the quotes is not put into the script")
    testing.expect_value(t, TestSummary("[INFO] x\nFinished 3 tests in 1ms. All tests were successful.\n"), "Finished 3 tests in 1ms. All tests were successful.")
    testing.expect_value(t, TestSummary("Segmentation fault"), "")
}
