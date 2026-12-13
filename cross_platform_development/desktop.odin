#+build !js
// Programs that open a window (raylib, Karl2D and others): what this computer needs to build and run them, and getting what is missing. On Linux that is the window, input, graphics and
// sound libraries, the programs that compile and link, and the C libraries of Odin's vendor collection, which a compiler built from source comes without. Windows and macOS have them.
// Packages are installed without a question only where no password is asked (a container, root); else the person is shown the command and the setup looks again after it.
package cross_dev

import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

Package_Manager :: enum {
    NONE,
    PACMAN,
    APT,
    DNF,
}

// A library or a program, and the packages that bring it (names divided by spaces)
Desktop_Need :: struct {
    name:     string,
    packages: [Package_Manager]string,
}

// Loaded by a window program when it runs; the ".so" without a version is what linking looks for
DESKTOP_LIBRARIES := [?]Desktop_Need{
    {"libX11.so", {.NONE = "", .PACMAN = "libx11", .APT = "libx11-dev", .DNF = "libX11-devel"}},
    {"libX11.so.6", {.NONE = "", .PACMAN = "libx11", .APT = "libx11-dev", .DNF = "libX11-devel"}},
    {"libXcursor.so.1", {.NONE = "", .PACMAN = "libxcursor", .APT = "libxcursor-dev", .DNF = "libXcursor-devel"}},
    {"libXrandr.so.2", {.NONE = "", .PACMAN = "libxrandr", .APT = "libxrandr-dev", .DNF = "libXrandr-devel"}},
    {"libXi.so.6", {.NONE = "", .PACMAN = "libxi", .APT = "libxi-dev", .DNF = "libXi-devel"}},
    {"libXinerama.so.1", {.NONE = "", .PACMAN = "libxinerama", .APT = "libxinerama-dev", .DNF = "libXinerama-devel"}},
    {"libxkbcommon.so.0", {.NONE = "", .PACMAN = "libxkbcommon", .APT = "libxkbcommon-dev", .DNF = "libxkbcommon-devel"}},
    {"libwayland-client.so.0", {.NONE = "", .PACMAN = "wayland", .APT = "libwayland-dev", .DNF = "wayland-devel"}},
    {"libwayland-cursor.so.0", {.NONE = "", .PACMAN = "wayland", .APT = "libwayland-dev", .DNF = "wayland-devel"}},
    {"libwayland-egl.so.1", {.NONE = "", .PACMAN = "wayland", .APT = "libwayland-dev", .DNF = "wayland-devel"}},
    {"libEGL.so.1", {.NONE = "", .PACMAN = "libglvnd", .APT = "libegl-dev", .DNF = "libglvnd-devel"}},
    {"libGL.so.1", {.NONE = "", .PACMAN = "libglvnd", .APT = "libgl-dev", .DNF = "libglvnd-devel"}},
    // the driver side of the graphics card
    {"libgbm.so.1", {.NONE = "", .PACMAN = "mesa", .APT = "libgbm-dev libgl1-mesa-dri", .DNF = "mesa-libgbm mesa-dri-drivers"}},
    {"libudev.so.1", {.NONE = "", .PACMAN = "systemd-libs", .APT = "libudev-dev", .DNF = "systemd-devel"}},
    {"libasound.so.2", {.NONE = "", .PACMAN = "alsa-lib", .APT = "libasound2-dev", .DNF = "alsa-lib-devel"}},
    {"libdbus-1.so.3", {.NONE = "", .PACMAN = "dbus", .APT = "libdbus-1-dev", .DNF = "dbus-devel"}},
}

// odin links with clang (wasm-ld for the web); the vendor libraries are built with cc and ar
DESKTOP_PROGRAMS := [?]Desktop_Need{
    {"clang", {.NONE = "", .PACMAN = "clang", .APT = "clang", .DNF = "clang"}},
    {"cc", {.NONE = "", .PACMAN = "gcc", .APT = "build-essential", .DNF = "gcc"}},
    {"ar", {.NONE = "", .PACMAN = "binutils", .APT = "binutils", .DNF = "binutils"}},
    {"make", {.NONE = "", .PACMAN = "make", .APT = "make", .DNF = "make"}},
    {"wasm-ld", {.NONE = "", .PACMAN = "lld", .APT = "lld", .DNF = "lld"}},
    {"curl", {.NONE = "", .PACMAN = "curl", .APT = "curl", .DNF = "curl"}},
}

// Programs play sound through ALSA: where PipeWire is the sound server, ALSA needs its plug-in or there is silence (a fresh container has none)
PIPEWIRE_ALSA := Desktop_Need{"PipeWire's ALSA plug-in", {.NONE = "", .PACMAN = "pipewire-alsa", .APT = "pipewire-alsa", .DNF = "pipewire-alsa"}}
PIPEWIRE_ALSA_FILES := [?]string{
    "/usr/lib/alsa-lib/libasound_module_pcm_pipewire.so",
    "/usr/lib64/alsa-lib/libasound_module_pcm_pipewire.so",
    "/usr/lib/x86_64-linux-gnu/alsa-lib/libasound_module_pcm_pipewire.so",
    "/usr/lib/aarch64-linux-gnu/alsa-lib/libasound_module_pcm_pipewire.so",
}

// A C library of Odin's vendor collection: the file that has to be there and the script that makes it, both under the Odin folder
Vendor_Library :: struct {
    name, file, script: string,
}

VENDOR_LIBRARIES := [?]Vendor_Library{
    {"stb", "vendor/stb/lib/stb_truetype.a", "vendor/stb/src/build_stb.sh"},
    {"miniaudio", "vendor/miniaudio/lib/miniaudio.a", "vendor/miniaudio/src/build_miniaudio.sh"},
    {"cgltf", "vendor/cgltf/lib/cgltf.a", "vendor/cgltf/src/build_cgltf.sh"},
    {"box2d", "vendor/box2d/lib/box2d_other_amd64.a" when ODIN_ARCH == .amd64 else "vendor/box2d/lib/box2d_other.a", "vendor/box2d/build_box2d.sh"},
}

// What the setup asks about the computer and does to it; the tests play one
Computer :: struct {
    user:      rawptr,
    linux:     bool,        // else nothing is missing
    read_only: bool,        // an immutable system outside a container: packages cannot be installed here
    manager:   Package_Manager,
    pipewire:  bool,        // PipeWire is the sound server
    odin_root: string,
    library:   proc(user: rawptr, name: string) -> bool,
    file:      proc(user: rawptr, path: string) -> bool,
    run:       proc(user: rawptr, command: []string) -> Ran,
}

Desktop_Missing :: struct {
    names:    [dynamic]string,          // libraries and programs, for the person
    packages: [dynamic]string,          // what to install for them, each once
    vendors:  [dynamic]Vendor_Library,
}

ThisComputer :: proc() -> (computer: Computer) {
    computer.linux = ODIN_OS == .Linux
    computer.odin_root = strings.trim_right(ODIN_ROOT, "/\\")
    computer.library = proc(user: rawptr, name: string) -> bool {
        handle, ok := dynlib.load_library(name)
        if ok { dynlib.unload_library(handle) }
        return ok
    }
    computer.file = proc(user: rawptr, path: string) -> bool { return os.exists(path) }
    computer.run = proc(user: rawptr, command: []string) -> Ran { return Run(command) }
    if !computer.linux { return }
    computer.pipewire = os.exists(fmt.tprintf("%s/pipewire-0", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)))
    release, _ := os.read_entire_file("/etc/os-release", context.temp_allocator)
    contained: bool = os.exists("/run/.containerenv") || os.exists("/.dockerenv")
    computer.read_only = !contained && (strings.contains(string(release), "ID=steamos") || os.exists("/run/ostree-booted"))
    switch {
    case Run({"pacman", "--version"}).code == 0:  computer.manager = .PACMAN
    case Run({"apt-get", "--version"}).code == 0: computer.manager = .APT
    case Run({"dnf", "--version"}).code == 0:     computer.manager = .DNF
    }
    return
}

DesktopMissing :: proc(computer: ^Computer, allocator := context.temp_allocator) -> (missing: Desktop_Missing) {
    missing.names.allocator = allocator
    missing.packages.allocator = allocator
    missing.vendors.allocator = allocator
    if !computer.linux { return }
    need :: proc(missing: ^Desktop_Missing, item: Desktop_Need, manager: Package_Manager) {
        append(&missing.names, item.name)
        names: string = item.packages[manager]
        for name in strings.split_iterator(&names, " ") {
            if name != "" && !slice.contains(missing.packages[:], name) { append(&missing.packages, name) }
        }
    }
    for item in DESKTOP_LIBRARIES {
        if !computer.library(computer.user, item.name) { need(&missing, item, computer.manager) }
    }
    for item in DESKTOP_PROGRAMS {
        if computer.run(computer.user, {item.name, "--version"}).code < 0 { need(&missing, item, computer.manager) }
    }
    if computer.pipewire {
        found: bool
        for path in PIPEWIRE_ALSA_FILES { found ||= computer.file(computer.user, path) }
        if !found { need(&missing, PIPEWIRE_ALSA, computer.manager) }
    }
    for vendor in VENDOR_LIBRARIES {
        if !computer.file(computer.user, fmt.tprintf("%s/%s", computer.odin_root, vendor.file)) { append(&missing.vendors, vendor) }
    }
    return
}

// The command that installs `packages`, without the sudo in front
@(private)
install_command :: proc(manager: Package_Manager, packages: []string) -> []string {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    switch manager {
    case .PACMAN: append(&command, "pacman", "-S", "--needed", "--noconfirm")
    case .APT:    append(&command, "apt-get", "install", "-y")
    case .DNF:    append(&command, "dnf", "install", "-y")
    case .NONE:   return nil
    }
    append(&command, ..packages)
    return command[:]
}

@(private)
last_lines :: proc(text: string, count: int) -> string {
    lines: []string = strings.split_lines(strings.trim_space(text), context.temp_allocator)
    return strings.join(lines[max(0, len(lines) - count):], "\n", context.temp_allocator)
}

// Installs and builds what is missing; true when nothing is. `check_only` changes nothing and lists the steps.
DesktopSetup :: proc(computer: ^Computer, options: ^Setup_Options, check_only := false) -> bool {
    missing: Desktop_Missing = DesktopMissing(computer)
    if len(missing.names) == 0 && len(missing.vendors) == 0 {
        say(options, "desktop programs: everything needed is here")
        return true
    }
    if len(missing.names) > 0 {
        say(options, "missing: %s", strings.join(missing.names[:], ", ", context.temp_allocator))
        command: []string = install_command(computer.manager, missing.packages[:])
        switch {
        case computer.read_only:
            say(options, "  This system is read only: build and run inside a container (distrobox create, distrobox enter), then run this again there.")
            return false
        case command == nil:
            say(options, "  No package manager known here (pacman, apt-get, dnf): install these by hand and run this again.")
            return false
        }
        root: bool = strings.trim_space(computer.run(computer.user, {"id", "-u"}).text) == "0"
        free: bool = root || computer.run(computer.user, {"sudo", "-n", "true"}).code == 0
        line: string = strings.join(command, " ", context.temp_allocator)
        if free && !check_only {
            say(options, "  installing: %s", line)
            prefix: []string = {} if root else {"sudo", "-n"}
            if computer.manager == .APT { computer.run(computer.user, slice.concatenate([][]string{prefix, {"apt-get", "update"}}, context.temp_allocator)) }
            ran: Ran = computer.run(computer.user, slice.concatenate([][]string{prefix, command}, context.temp_allocator))
            if ran.code != 0 {
                say(options, "%s", last_lines(ran.text, 8))
                say(options, "  The installation failed. An old list of packages is the usual reason: update the system, then run this again.")
                return false
            }
        } else {
            say(options, "  %s:", "It installs these" if free else "It needs your password, so run it in a terminal of your own")
            say(options, "      %s%s", "" if root else "sudo ", line)
            if check_only || !options.interactive { return false }
            say(options, "  Enter when done (s: skip):")
            answer, ok := options.read_line(options.user)
            if !ok || strings.trim_space(answer) == "s" { return false }
        }
    }
    missing = DesktopMissing(computer)
    if len(missing.names) > 0 {
        say(options, "still missing: %s", strings.join(missing.names[:], ", ", context.temp_allocator))
        return false
    }
    for vendor in missing.vendors {
        script: string = fmt.tprintf("%s/%s", computer.odin_root, vendor.script)
        if check_only {
            say(options, "missing: Odin's %s library (bash \"%s\")", vendor.name, script)
            continue
        }
        say(options, "building Odin's %s library", vendor.name)
        ran: Ran = computer.run(computer.user, {"bash", script})
        if ran.code != 0 || !computer.file(computer.user, fmt.tprintf("%s/%s", computer.odin_root, vendor.file)) {
            say(options, "%s", last_lines(ran.text, 8))
            say(options, "  %s did not build. By hand: bash \"%s\"", vendor.name, script)
            return false
        }
    }
    return !check_only || len(missing.vendors) == 0
}

@(private = "file")
Played :: struct {
    here:  map[string]bool,         // libraries, programs and files that are there
    ran:   [dynamic]string,
    sudo:  bool,                    // without a password
}

@(private = "file")
played_computer :: proc(played: ^Played) -> Computer {
    return {
        user = played, linux = true, manager = .PACMAN, odin_root = "/odin",
        library = proc(user: rawptr, name: string) -> bool { return (^Played)(user).here[name] },
        file = proc(user: rawptr, path: string) -> bool { return (^Played)(user).here[path] },
        run = proc(user: rawptr, command: []string) -> Ran {
            played: ^Played = (^Played)(user)
            line: string = strings.join(command, " ", context.temp_allocator)
            if len(command) == 2 && command[1] == "--version" { return {code = 0 if played.here[command[0]] else -1} }
            if line == "id -u" { return {code = 0, text = "1000\n"} }
            if line == "sudo -n true" { return {code = 0 if played.sudo else 1} }
            append(&played.ran, line)
            if strings.has_prefix(line, "sudo -n pacman") {
                for item in DESKTOP_LIBRARIES { played.here[item.name] = true }
                for item in DESKTOP_PROGRAMS { played.here[item.name] = true }
                if strings.contains(line, "pipewire-alsa") { played.here[PIPEWIRE_ALSA_FILES[0]] = true }
            }
            if strings.has_prefix(line, "bash ") {
                for vendor in VENDOR_LIBRARIES {
                    if strings.has_suffix(line, vendor.script) { played.here[fmt.tprintf("/odin/%s", vendor.file)] = true }
                }
            }
            return {code = 0}
        },
    }
}

@(private = "file")
played_without :: proc(absent: ..string) -> (played: Played) {
    played.here = make(map[string]bool, context.temp_allocator)
    played.ran.allocator = context.temp_allocator
    for item in DESKTOP_LIBRARIES { played.here[item.name] = true }
    for item in DESKTOP_PROGRAMS { played.here[item.name] = true }
    for vendor in VENDOR_LIBRARIES { played.here[fmt.tprintf("/odin/%s", vendor.file)] = true }
    for name in absent { delete_key(&played.here, name) }
    return
}

@(test)
test_missing_libraries_are_installed_and_built_without_a_question :: proc(t: ^testing.T) {
    played: Played = played_without("libXcursor.so.1", "libwayland-client.so.0", "libwayland-egl.so.1", "/odin/vendor/stb/lib/stb_truetype.a")
    played.sudo = true
    computer: Computer = played_computer(&played)
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {out = &out}
    testing.expect(t, DesktopSetup(&computer, &options))
    testing.expect_value(t, len(played.ran), 2)
    // one package brings both wayland libraries: named once
    testing.expect_value(t, played.ran[0], "sudo -n pacman -S --needed --noconfirm libxcursor wayland")
    testing.expect_value(t, played.ran[1], "bash /odin/vendor/stb/src/build_stb.sh")
}

@(test)
test_a_password_is_never_asked_for_by_the_setup :: proc(t: ^testing.T) {
    played: Played = played_without("libxkbcommon.so.0")
    computer: Computer = played_computer(&played)
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {out = &out}
    testing.expect(t, !DesktopSetup(&computer, &options))
    testing.expect_value(t, len(played.ran), 0)
    testing.expect(t, strings.contains(strings.to_string(out), "sudo pacman -S --needed --noconfirm libxkbcommon"))
}

@(test)
test_checking_changes_nothing_and_a_complete_computer_is_ready :: proc(t: ^testing.T) {
    played: Played = played_without("/odin/vendor/cgltf/lib/cgltf.a")
    played.sudo = true
    computer: Computer = played_computer(&played)
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {out = &out}
    testing.expect(t, !DesktopSetup(&computer, &options, check_only = true))
    testing.expect_value(t, len(played.ran), 0)
    testing.expect(t, strings.contains(strings.to_string(out), "cgltf"))
    computer.linux = false
    testing.expect(t, DesktopSetup(&computer, &options, check_only = true))
}

@(test)
test_the_sound_plug_in_is_wanted_only_beside_pipewire :: proc(t: ^testing.T) {
    played: Played = played_without()
    played.sudo = true
    computer: Computer = played_computer(&played)
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {out = &out}
    testing.expect(t, DesktopSetup(&computer, &options))
    testing.expect_value(t, len(played.ran), 0)
    computer.pipewire = true
    testing.expect(t, DesktopSetup(&computer, &options))
    testing.expect_value(t, len(played.ran), 1)
    testing.expect_value(t, played.ran[0], "sudo -n pacman -S --needed --noconfirm pipewire-alsa")
}
