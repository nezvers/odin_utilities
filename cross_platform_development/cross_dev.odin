#+build !js
// Finds the compilers and emulators that building and testing for other systems needs: where each one is looked for, whether it answers, and which targets this computer can do with what
// it has. Getting what is missing is setup.odin. Nothing is stored in a repository: downloads and remembered folders go to the per user folder of `ToolsDir`.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import pcap "../process_capture"

Tool_Kind :: enum {
    DOWNLOAD,       // an archive this library fetches and checks itself (tool.downloads); without one for this system it is a manual step
    COMMAND,        // the person runs a command (a package manager, something that needs rights)
    MANUAL,         // the person gets it from a web page (a licence to accept) and unpacks it
    PROBE,          // not a folder of programs: asked with a command (the Linux side)
}

// One archive of a tool for one system
Download :: struct {
    os:     runtime_os,
    arch:   runtime_arch,
    url:    string,
    sha256: string,
}

runtime_os :: type_of(ODIN_OS)
runtime_arch :: type_of(ODIN_ARCH)

Tool :: struct {
    id:        string,          // the folder under ToolsDir and the key of a remembered folder
    name:      string,
    purpose:   string,
    kind:      Tool_Kind,
    programs:  []string,        // all of them have to be in one folder (without .exe)
    variables: []string,        // environment variables that name that folder
    standard:  []string,        // folders the installers use
    version:   string,          // the argument that makes the first program say its version, "" when being there is enough
    pinned:    string,          // the version of the downloads
    downloads: []Download,
    page:      string,          // where a person gets it
    command:   string,          // what a person runs
}

// Where the builds of the Arm compilers come from, and their checksums as Arm publishes them beside each file (`<url>.sha256asc`)
ARM_PINNED :: "15.2.rel1"
ARM_BASE :: "https://developer.arm.com/-/media/Files/downloads/gnu/15.2.rel1/binrel/arm-gnu-toolchain-15.2.rel1-"
ARM_PAGE :: "https://developer.arm.com/downloads/-/arm-gnu-toolchain-downloads"

@(rodata)
ARM_NONE_EABI_DOWNLOADS := [?]Download{
    {.Windows, .amd64, ARM_BASE + "mingw-w64-x86_64-arm-none-eabi.zip", "7936cac895611023ffb22a64b8e426098c7104cb689778c1894572ca840b9ece"},
    {.Linux, .amd64, ARM_BASE + "x86_64-arm-none-eabi.tar.xz", "597893282ac8c6ab1a4073977f2362990184599643b4c5ee34870a8215783a16"},
    {.Linux, .arm64, ARM_BASE + "aarch64-arm-none-eabi.tar.xz", "d061559d814b205ed30c5b7c577c03317ec447ca51cd5a159d26b12a5bbeb20c"},
    {.Darwin, .arm64, ARM_BASE + "darwin-arm64-arm-none-eabi.tar.xz", "1938a84b7105c192e3fb4fa5e893ba25f425f7ddab40515ae608cd40f68669a8"},
}

@(rodata)
AARCH64_NONE_ELF_DOWNLOADS := [?]Download{
    {.Windows, .amd64, ARM_BASE + "mingw-w64-i686-aarch64-none-elf.zip", "107812f74680d37a9943e7d5f324f588c3572ede7c37ed13a8711568b4cc3857"},
    {.Linux, .amd64, ARM_BASE + "x86_64-aarch64-none-elf.tar.xz", "66f7ce7c1bf662f589a4caf440812375f3cd8000a033ccf0971127a0726d6921"},
    {.Linux, .arm64, ARM_BASE + "aarch64-aarch64-none-elf.tar.xz", "46195685b6aec1077e3f1b7706b43a6aa1fef4d8d3bff3a411b7dad1c5b1196b"},
    {.Darwin, .arm64, ARM_BASE + "darwin-arm64-aarch64-none-elf.tar.xz", "37084c99bc05fda43a6c48900c638ae4fd6d93e2287ceb3e9bcda55437f1aadd"},
}

// openocd as xPack builds it for every system, with the checksums they publish beside each file (`<url>.sha`)
OPENOCD_PINNED :: "0.12.0-7"
OPENOCD_BASE :: "https://github.com/xpack-dev-tools/openocd-xpack/releases/download/v0.12.0-7/xpack-openocd-0.12.0-7-"

@(rodata)
OPENOCD_DOWNLOADS := [?]Download{
    {.Windows, .amd64, OPENOCD_BASE + "win32-x64.zip", "6bfd3c97135aafef8affc9af1acf34fd0e2b9ca26044506f6abd7f95b7630052"},
    {.Linux, .amd64, OPENOCD_BASE + "linux-x64.tar.gz", "94b3790983beaf8ed57e646c0620dd66d705fddae03d290823a6ed3b439468d6"},
    {.Linux, .arm64, OPENOCD_BASE + "linux-arm64.tar.gz", "db73a3ab91c556ecec2405a7e02d404b11139df6aba1031cad94a7e6766d06cc"},
    {.Darwin, .amd64, OPENOCD_BASE + "darwin-x64.tar.gz", "668ad25350103a4357e11629ec833eae5982e973889ce25bad0c2963e37fa8bf"},
    {.Darwin, .arm64, OPENOCD_BASE + "darwin-arm64.tar.gz", "667342c086984f3e5a55b4e0d5f711add13fb04de040fca493303000e6c19327"},
}

// Google's platform-tools (adb) for every desktop system. Google publishes SHA-1 sums in repository2-3.xml (they match these files); the SHA-256 here are of the same files.
ADB_PINNED :: "1.0.41-37.0.4"
ADB_BASE :: "https://dl.google.com/android/repository/platform-tools_r37.0.4-"

@(rodata)
ADB_DOWNLOADS := [?]Download{
    {.Windows, .amd64, ADB_BASE + "win.zip", "03970b47fa3fa4115287c1ed1a47226bbee4d7af467abf42b31ddcdbac02722a"},
    {.Linux, .amd64, ADB_BASE + "linux.zip", "dc3b78d8707b2163a510bc6a4715315e7735df71282d5112544fceeb96ad9ec8"},
    {.Darwin, .amd64, ADB_BASE + "darwin.zip", "afc79bd65189cd57bbd55ee86cecbf5ceac7df986eb44c089fe20b2797112045"},
    {.Darwin, .arm64, ADB_BASE + "darwin.zip", "afc79bd65189cd57bbd55ee86cecbf5ceac7df986eb44c089fe20b2797112045"},
}

QEMU_COMMAND :: "winget install SoftwareFreedomConservancy.QEMU" when ODIN_OS == .Windows else ("brew install qemu" when ODIN_OS == .Darwin else "sudo apt-get install -y qemu-system-arm qemu-utils")

// The tools, in the order setup asks for them. The Linux side depends on the system, so the table is made at run time.
Tools :: proc(allocator := context.temp_allocator) -> []Tool {
    tools: [dynamic]Tool
    tools.allocator = allocator
    append(&tools, Tool{
        id = "qemu", name = "QEMU", purpose = "emulates ARM computers and boards", kind = .COMMAND,
        programs = slice_of({"qemu-system-arm", "qemu-system-aarch64", "qemu-img"}, allocator),
        variables = slice_of({"CROSS_DEV_QEMU", "ODIN_QEMU_DIR"}, allocator),
        standard = slice_of({"C:/Program Files/qemu"}, allocator), version = "--version",
        page = "https://www.qemu.org/download/", command = QEMU_COMMAND,
    })
    append(&tools, Tool{
        id = "arm_none_eabi", name = "Arm compiler (arm-none-eabi)", purpose = "bare metal programs for Cortex-M", kind = .DOWNLOAD,
        programs = slice_of({"arm-none-eabi-gcc"}, allocator), variables = slice_of({"CROSS_DEV_ARM_NONE_EABI"}, allocator),
        version = "--version", pinned = ARM_PINNED, downloads = ARM_NONE_EABI_DOWNLOADS[:], page = ARM_PAGE,
    })
    append(&tools, Tool{
        id = "aarch64_none_elf", name = "Arm compiler (aarch64-none-elf)", purpose = "bare metal programs for 64 bit ARM", kind = .DOWNLOAD,
        programs = slice_of({"aarch64-none-elf-gcc"}, allocator), variables = slice_of({"CROSS_DEV_AARCH64_NONE_ELF"}, allocator),
        version = "--version", pinned = ARM_PINNED, downloads = AARCH64_NONE_ELF_DOWNLOADS[:], page = ARM_PAGE,
    })
    when ODIN_OS != .Darwin {
        append(&tools, Tool{
            id = "linux_arm64", name = "Linux ARM64 tools (gcc and qemu-aarch64)", purpose = "runs single ARM64 Linux programs", kind = .PROBE,
            variables = slice_of({"CROSS_DEV_ARM_ROOT"}, allocator),
            page = "https://learn.microsoft.com/windows/wsl/install" if ODIN_OS == .Windows else "",
        })
    }
    append(&tools, Tool{
        id = "intel_sde", name = "Intel SDE", purpose = "runs tests on older x86 processors", kind = .MANUAL,
        programs = slice_of({"sde64" if ODIN_OS != .Windows else "sde"}, allocator), variables = slice_of({"CROSS_DEV_SDE"}, allocator),
        page = "https://www.intel.com/content/www/us/en/download/684897/intel-software-development-emulator.html",
    })
    append(&tools, Tool{
        id = "dfu_util", name = "dfu-util", purpose = "writes programs to an STM32 board over USB (Daisy Seed)", kind = .COMMAND if ODIN_OS != .Windows else .MANUAL,
        programs = slice_of({"dfu-util"}, allocator), variables = slice_of({"CROSS_DEV_DFU_UTIL"}, allocator), version = "--version",
        page = "https://dfu-util.sourceforge.net/releases/",
        command = "" when ODIN_OS == .Windows else ("brew install dfu-util" when ODIN_OS == .Darwin else "sudo apt-get install -y dfu-util"),
    })
    append(&tools, Tool{
        id = "openocd", name = "openocd", purpose = "loads and debugs programs on a board through a debug probe (ST-Link)", kind = .DOWNLOAD,
        programs = slice_of({"openocd"}, allocator), variables = slice_of({"CROSS_DEV_OPENOCD"}, allocator), version = "--version",
        pinned = OPENOCD_PINNED, downloads = OPENOCD_DOWNLOADS[:], page = "https://github.com/xpack-dev-tools/openocd-xpack/releases",
    })
    append(&tools, Tool{
        id = "adb", name = "adb (Android platform-tools)", purpose = "talks to an Android phone over USB: shell, files, port forwarding", kind = .DOWNLOAD,
        programs = slice_of({"adb"}, allocator), variables = slice_of({"CROSS_DEV_ADB", "ANDROID_PLATFORM_TOOLS"}, allocator), version = "version",
        // the platform-tools of the Android SDK in the folder for compilers (android_sdk.odin) are the same program
        standard = slice_of({fmt.tprintf("%s/android/sdk/platform-tools", CompilersDir())}, allocator) if CompilersDir() != "" else nil,
        pinned = ADB_PINNED, downloads = ADB_DOWNLOADS[:], page = "https://developer.android.com/tools/releases/platform-tools",
    })
    append(&tools, Tool{
        id = "ssh", name = "ssh", purpose = "talks to the Linux machine", kind = .COMMAND, programs = slice_of({"ssh", "ssh-keygen"}, allocator),
        command = "Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0" when ODIN_OS == .Windows else "sudo apt-get install -y openssh-client",
    })
    return tools[:]
}

@(private)
slice_of :: proc(items: []string, allocator := context.temp_allocator) -> []string {
    copied: []string = make([]string, len(items), allocator)
    copy(copied, items)
    return copied
}

// Where downloads and remembered folders are: CROSS_DEV_DIR, else `<user cache>/odin_utilities/cross_dev`
ToolsDir :: proc(override := "", allocator := context.temp_allocator) -> string {
    if override != "" { return strings.clone(override, allocator) }
    if set := os.get_env("CROSS_DEV_DIR", allocator); set != "" { return set }
    // the folder for compilers of this computer holds what is downloaded, beside the other compilers
    if compilers := CompilersDir(allocator); compilers != "" { return compilers }
    base, error := os.user_cache_dir(context.temp_allocator)
    if error != nil { return "" }
    return fmt.aprintf("%s/odin_utilities/cross_dev", base, allocator = allocator)
}

// The folder a person named once for a tool (`<tools>/folders.txt`, "id=folder" lines), "" when none
// The per user cache folder, where the tools were kept until 2027-01-01, is asked when `dir` knows nothing of the tool (the Linux side root of the ARM64 tools is made once and lives
// in the WSL home: the new folder has no reason to make it again).
Remembered :: proc(dir, id: string, allocator := context.temp_allocator) -> string {
    if found := rememberedIn(dir, id, allocator); found != "" { return found }
    base, error := os.user_cache_dir(context.temp_allocator)
    if error != nil { return "" }
    old: string = fmt.tprintf("%s/odin_utilities/cross_dev", base)
    if old == dir { return "" }
    return rememberedIn(old, id, allocator)
}

@(private)
rememberedIn :: proc(dir, id: string, allocator := context.temp_allocator) -> string {
    data, error := os.read_entire_file(fmt.tprintf("%s/folders.txt", dir), context.temp_allocator)
    if error != nil { return "" }
    rest: string = string(data)
    for line in strings.split_lines_iterator(&rest) {
        if len(line) > len(id) && strings.has_prefix(line, id) && line[len(id)] == '=' { return strings.clone(line[len(id) + 1:], allocator) }
    }
    return ""
}

Remember :: proc(dir, id, folder: string) -> bool {
    path: string = fmt.tprintf("%s/folders.txt", dir)
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    if data, error := os.read_entire_file(path, context.temp_allocator); error == nil {
        rest: string = string(data)
        for line in strings.split_lines_iterator(&rest) {
            if line == "" || (strings.has_prefix(line, id) && len(line) > len(id) && line[len(id)] == '=') { continue }
            fmt.sbprintf(&builder, "%s\n", line)
        }
    }
    fmt.sbprintf(&builder, "%s=%s\n", id, folder)
    if !os.exists(dir) && os.make_directory_all(dir) != nil { return false }
    return os.write_entire_file(path, strings.to_string(builder)) == nil
}

Found :: struct {
    ok:      bool,
    folder:  string,        // of the programs; for the Linux side where it runs
    version: string,        // the first line it says
}

// Is every program of the tool in `folder`
FolderHas :: proc(folder: string, programs: []string) -> bool {
    if folder == "" || len(programs) == 0 { return false }
    suffix: string = ".exe" if ODIN_OS == .Windows else ""
    for program in programs {
        if !os.is_file(fmt.tprintf("%s/%s%s", folder, program, suffix)) { return false }
    }
    return true
}

UNPACKING :: "unpacking"      // an archive that is not completely unpacked yet: never searched

// The folder with the programs under `root`: root itself, root/bin, or one folder deeper (archives differ in whether they hold a top folder)
FolderUnder :: proc(root: string, programs: []string, depth := 2, allocator := context.temp_allocator) -> string {
    if FolderHas(root, programs) { return strings.clone(root, allocator) }
    if depth == 0 { return "" }
    entries, error := os.read_directory_by_path(root, -1, context.temp_allocator)
    if error != nil { return "" }
    for entry in entries {
        if entry.type != .Directory || entry.name == UNPACKING { continue }
        if found := FolderUnder(fmt.tprintf("%s/%s", root, entry.name), programs, depth - 1, allocator); found != "" { return found }
    }
    return ""
}

@(private)
version_of :: proc(tool: Tool, folder: string) -> (line: string, ok: bool) {
    if tool.version == "" { return "", true }
    program: string = fmt.tprintf("%s/%s", folder, tool.programs[0])
    state, out, _, error := pcap.Exec({command = {program, tool.version}}, context.temp_allocator)
    if error != nil || state.exit_code != 0 { return "", false }
    text: string = string(out)
    first, _ := strings.split_lines_iterator(&text)
    return strings.trim_space(first), true
}

// Looks for a tool: the environment variable, the remembered folder, PATH, what was downloaded, the folders installers use. `dir` is ToolsDir.
Find :: proc(tool: Tool, dir: string, allocator := context.temp_allocator) -> Found {
    if tool.kind == .PROBE { return probe_linux(tool, dir, allocator) }
    candidates: [dynamic]string
    candidates.allocator = context.temp_allocator
    for variable in tool.variables {
        if set := os.get_env(variable, context.temp_allocator); set != "" { append(&candidates, set) }
    }
    if folder := Remembered(dir, tool.id); folder != "" { append(&candidates, folder) }
    path: string = os.get_env("PATH", context.temp_allocator)
    separator: string = ";" if ODIN_OS == .Windows else ":"
    for folder in strings.split_iterator(&path, separator) { append(&candidates, folder) }
    if under := FolderUnder(fmt.tprintf("%s/%s", dir, tool.id), tool.programs, 3); under != "" { append(&candidates, under) }
    for folder in tool.standard { append(&candidates, folder) }
    for folder in candidates {
        if !FolderHas(folder, tool.programs) { continue }
        if version, ok := version_of(tool, folder); ok {
            return {ok = true, folder = strings.clone(folder, allocator), version = strings.clone(version, allocator)}
        }
    }
    return {}
}

// The WSL distribution that does the Linux work on Windows
LinuxDistro :: proc(allocator := context.temp_allocator) -> string {
    if set := os.get_env("CROSS_DEV_WSL_DISTRO", allocator); set != "" { return set }
    return "Ubuntu"
}

// A command line for the Linux side: in WSL on Windows, the shell here on Linux
@(private)
linux_command :: proc(script: string) -> []string {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    when ODIN_OS == .Windows {
        // --cd ~: the shell never starts on a Windows path (WSL warns about slow file access there); --exec: without it a shell of the distribution reads the line first and expands the variables of the script
        append(&command, "wsl", "-d", LinuxDistro(), "--cd", "~", "--exec", "bash", "-c", script)
    } else {
        append(&command, "bash", "-c", script)
    }
    return command[:]
}

// gcc for aarch64 and qemu-aarch64 from the distribution's packages, or unpacked without rights into a folder (CROSS_DEV_ARM_ROOT or the remembered one, a Linux path with usr/bin in it)
@(private)
probe_linux :: proc(tool: Tool, dir: string, allocator := context.temp_allocator) -> Found {
    root: string = Remembered(dir, tool.id)
    for variable in tool.variables {
        if set := os.get_env(variable, context.temp_allocator); set != "" { root = set }
    }
    if strings.contains_any(root, "'\n") { return {} }
    script: string = fmt.tprintf(`R='%s'; R="${{R/#\~/$HOME}}"
if [ -n "$R" ] && [ -x "$R/usr/bin/qemu-aarch64" ]; then export LD_LIBRARY_PATH="$R/usr/lib/x86_64-linux-gnu"; "$R/usr/bin/qemu-aarch64" --version | head -1; test -x "$R/usr/bin/aarch64-linux-gnu-gcc"
else command -v aarch64-linux-gnu-gcc >/dev/null && qemu-aarch64 --version | head -1; fi`, root)
    state, out, _, error := pcap.Exec({command = linux_command(script)}, context.temp_allocator)
    if error != nil || state.exit_code != 0 { return {} }
    text: string = string(out)
    first, _ := strings.split_lines_iterator(&text)
    place: string = root if root != "" else (fmt.tprintf("WSL %s", LinuxDistro()) if ODIN_OS == .Windows else "the system")
    return {ok = true, folder = strings.clone(place, allocator), version = strings.clone(strings.trim_space(first), allocator)}
}

// What can be built and tested with which tools
Target :: struct {
    name:  string,
    needs: []string,        // tool ids
}

@(rodata)
TARGETS := [?]Target{
    {"load and flash a board through a debug probe", {"openocd"}},
    {"single ARM64 Linux programs (unit tests)", {"linux_arm64"}},
    {"a Linux ARM64 machine", {"qemu", "ssh"}},
    {"bare metal Cortex-M, run in QEMU", {"arm_none_eabi", "qemu"}},
    {"bare metal 64 bit ARM, run in QEMU", {"aarch64_none_elf", "qemu"}},
    {"tests on older x86 processors", {"intel_sde"}},
    {"write a program to a Daisy Seed over USB", {"arm_none_eabi", "dfu_util"}},
    {"an Android phone over USB (adb)", {"adb"}},
}

// The ids of `target` that are not in `ready`
Missing :: proc(target: Target, ready: []string, allocator := context.temp_allocator) -> []string {
    missing: [dynamic]string
    missing.allocator = allocator
    for need in target.needs {
        have: bool
        for id in ready { if id == need { have = true } }
        if !have { append(&missing, need) }
    }
    return missing[:]
}

// The first "1.2.3" of a version line as its major number, 0 when there is none
MajorVersion :: proc(line: string) -> int {
    rest: string = line
    for word in strings.split_iterator(&rest, " ") {
        parts: []string = strings.split(word, ".", context.temp_allocator)
        if len(parts) != 3 { continue }
        major, major_ok := strconv.parse_int(parts[0], 10)
        _, minor_ok := strconv.parse_int(parts[1], 10)
        _, patch_ok := strconv.parse_int(parts[2], 10)
        if major_ok && minor_ok && patch_ok { return major }
    }
    return 0
}

// Is the found tool a major version behind the pinned one
Older :: proc(tool: Tool, found: Found) -> bool {
    if tool.pinned == "" || !found.ok { return false }
    dot: int = strings.index_byte(tool.pinned, '.')
    if dot < 0 { return false }
    pinned, ok := strconv.parse_int(tool.pinned[:dot], 10)
    major: int = MajorVersion(found.version)
    return ok && major > 0 && major < pinned
}

// The report of what is here: a line per tool, then per target
Status :: proc(tools: []Tool, dir: string, out: ^strings.Builder) {
    ready: [dynamic]string
    ready.allocator = context.temp_allocator
    fmt.sbprintfln(out, "tools folder: %s", dir)
    for tool in tools {
        found: Found = Find(tool, dir)
        if found.ok {
            append(&ready, tool.id)
            fmt.sbprintfln(out, "ok       %s: %s%s%s", tool.name, found.folder, "  |  " if found.version != "" else "", found.version)
            if Older(tool, found) { fmt.sbprintfln(out, "         older than %s, which setup can download", tool.pinned) }
        } else {
            fmt.sbprintfln(out, "missing  %s: %s", tool.name, tool.purpose)
        }
    }
    fmt.sbprintfln(out, "")
    for target in TARGETS {
        missing: []string = Missing(target, ready[:])
        // a tool that does not exist for this system makes the target one that cannot be done here
        here: bool = true
        for need in missing {
            known: bool
            for tool in tools { if tool.id == need { known = true } }
            if !known { here = false }
        }
        switch {
        case len(missing) == 0: fmt.sbprintfln(out, "can      %s", target.name)
        case !here: fmt.sbprintfln(out, "cannot   %s: not on this system", target.name)
        case: fmt.sbprintfln(out, "needs    %s: %s", target.name, strings.join(missing, ", ", context.temp_allocator))
        }
    }
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_a_folder_is_remembered_and_replaced :: proc(t: ^testing.T) {
    dir: string = "cross_dev_test_remember"
    os.remove_all(dir)
    defer os.remove_all(dir)
    testing.expect_value(t, Remembered(dir, "qemu"), "")
    testing.expect(t, Remember(dir, "qemu", "C:/a b/qemu") && Remember(dir, "qemu_img", "/x") && Remember(dir, "qemu", "D:/q=2"))
    testing.expect_value(t, Remembered(dir, "qemu"), "D:/q=2")
    testing.expect_value(t, Remembered(dir, "qemu_img"), "/x")
}

@(test)
test_programs_are_found_in_an_unpacked_archive :: proc(t: ^testing.T) {
    dir: string = "cross_dev_test_under"
    os.remove_all(dir)
    defer os.remove_all(dir)
    testing.expect(t, os.make_directory_all(fmt.tprintf("%s/top-1.0/bin", dir)) == nil)
    program: string = "tool.exe" if ODIN_OS == .Windows else "tool"
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/top-1.0/bin/%s", dir, program), "x") == nil)
    testing.expect_value(t, FolderUnder(dir, {"tool"}), fmt.tprintf("%s/top-1.0/bin", dir))
    testing.expect_value(t, FolderUnder(dir, {"tool", "other"}), "")
    testing.expect(t, os.rename(fmt.tprintf("%s/top-1.0", dir), fmt.tprintf("%s/%s", dir, UNPACKING)) == nil)
    testing.expect_value(t, FolderUnder(dir, {"tool"}), "")      // half unpacked
    testing.expect(t, os.rename(fmt.tprintf("%s/%s", dir, UNPACKING), fmt.tprintf("%s/top-1.0", dir)) == nil)
    fake: Tool = {id = "fake", programs = {"tool"}, standard = {fmt.tprintf("%s/top-1.0/bin", dir)}}
    testing.expect(t, Find(fake, "cross_dev_test_nothing").ok)
}

@(test)
test_the_downloads_and_targets_name_real_things :: proc(t: ^testing.T) {
    tools: []Tool = Tools()
    for tool in tools {
        for download in tool.downloads {
            testing.expectf(t, len(download.sha256) == 64, "%s: a checksum of %d characters", tool.id, len(download.sha256))
            testing.expectf(t, strings.has_prefix(download.url, "https://"), "%s: %s", tool.id, download.url)
        }
    }
    when ODIN_OS != .Darwin {
        for target in TARGETS {
            for need in target.needs {
                known: bool
                for tool in tools { if tool.id == need { known = true } }
                testing.expectf(t, known, "%s needs %s", target.name, need)
            }
        }
    }
    testing.expect_value(t, len(Missing(TARGETS[2], {"qemu"})), 1)
}

@(test)
test_an_older_compiler_is_told_apart :: proc(t: ^testing.T) {
    old: string = "arm-none-eabi-gcc (GNU Tools for Arm Embedded Processors 8-2018-q4-major) 8.2.1 20181213 (release)"
    new_: string = "aarch64-none-elf-gcc (Arm GNU Toolchain 15.2.Rel1 (Build arm-15.86)) 15.2.1 20251203"
    testing.expect_value(t, MajorVersion(old), 8)
    testing.expect_value(t, MajorVersion(new_), 15)
    testing.expect_value(t, MajorVersion("no number here"), 0)
    tool: Tool = {pinned = "15.2.rel1"}
    testing.expect(t, Older(tool, {ok = true, version = old}))
    testing.expect(t, !Older(tool, {ok = true, version = new_}))
}
