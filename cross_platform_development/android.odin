#+build !js
// An Android phone as a test device, reached from this computer by adb over USB. What is not obvious:
// - Odin has no Android target (bionic libc), so programs run as Linux ARM64 programs through glibc-runner inside Termux, and the commands of this file talk
//   to the phone through `adb shell` (the phone's own shell, no Termux) or, for what has to run inside Termux, through ssh over an adb port forward (termux.odin).
// - "unauthorized" is the usual first state: the phone asks once whether this computer may debug it, and only the person can tap it.
// - Everything here takes the folder of adb as an argument (`Find` of the tool "adb"); nothing reads a global.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import pcap "../process_capture"

Android_State :: enum {
    NO_DEVICE,          // adb answers, no phone is listed
    UNAUTHORIZED,       // listed, but the person has not tapped "Allow USB debugging" on the phone
    OFFLINE,            // listed and not answering (cable, or adb restarted while the screen was locked)
    READY,
    OTHER,              // another state word (recovery, sideload, bootloader)
}

Android_Device :: struct {
    serial:  string,
    state:   Android_State,
    word:    string,    // the state as adb writes it
    model:   string,    // `model:` of the list, or ro.product.model once ready
    sdk:     int,       // ro.build.version.sdk
    release: string,    // ro.build.version.release (Android 11 = "11")
    abi:     string,    // ro.product.cpu.abi, "arm64-v8a" or "armeabi-v7a"
    rom:     string,    // ro.build.display.id, the ROM and its build
    termux:  bool,      // com.termux is installed
}

// `adb devices -l`: "serial   state key:value ..." per line after the header
AndroidParseDevices :: proc(text: string, allocator := context.temp_allocator) -> []Android_Device {
    devices: [dynamic]Android_Device
    devices.allocator = allocator
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        fields: []string = strings.fields(line, context.temp_allocator)
        if len(fields) < 2 || strings.has_prefix(line, "List of") || strings.has_prefix(line, "*") { continue }
        device: Android_Device = {serial = strings.clone(fields[0], allocator), word = strings.clone(fields[1], allocator)}
        switch fields[1] {
        case "device": device.state = .READY
        case "unauthorized": device.state = .UNAUTHORIZED
        case "offline": device.state = .OFFLINE
        case: device.state = .OTHER
        }
        for field in fields[2:] {
            if strings.has_prefix(field, "model:") { device.model = strings.clone(field[len("model:"):], allocator) }
        }
        append(&devices, device)
    }
    return devices[:]
}

// What the person does about a state ("" when nothing)
AndroidAdvice :: proc(state: Android_State) -> string {
    switch state {
    case .NO_DEVICE:
        return "no phone listed: connect the USB cable (a data cable, not charge only), set the USB mode to file transfer, and turn on Developer options > USB debugging"
    case .UNAUTHORIZED:
        return "the phone is asking whether this computer may debug it: unlock the screen and tap Allow (tick \"Always allow from this computer\")"
    case .OFFLINE:
        return "the phone is listed but offline: unlock it, unplug and plug the cable again, or toggle USB debugging off and on"
    case .OTHER:
        return "the phone is in a mode adb cannot use (recovery, sideload or bootloader): start Android normally"
    case .READY:
        return ""
    }
    return ""
}

// The chosen phone: `serial` when given, else the only one listed. ok is false (and `problem` says why) when there is none or several.
AndroidPick :: proc(devices: []Android_Device, serial := "") -> (device: Android_Device, problem: string) {
    if serial != "" {
        for entry in devices { if entry.serial == serial { return entry, "" } }
        return {}, fmt.tprintf("no phone with the serial %s is listed", serial)
    }
    // an emulator that something else on this computer runs (adb scans the ports 5555 to 5585) is not a phone on the cable
    phones: [dynamic]Android_Device
    phones.allocator = context.temp_allocator
    for entry in devices { if !strings.has_prefix(entry.serial, "emulator-") { append(&phones, entry) } }
    switch len(phones) {
    case 0: return {}, AndroidAdvice(.NO_DEVICE)
    case 1: return phones[0], ""
    }
    return {}, "several phones are listed: name one with --serial <serial>"
}

// `adb` with an optional serial: the command line of one call
AndroidCommand :: proc(adb, serial: string, arguments: ..string) -> []string {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, adb)
    if serial != "" { append(&command, "-s", serial) }
    append(&command, ..arguments)
    return command[:]
}

AndroidRun :: proc(adb, serial: string, arguments: ..string) -> (output: string, ok: bool) {
    state, stdout, stderr, error := pcap.Exec({command = AndroidCommand(adb, serial, ..arguments)}, context.temp_allocator)
    if error != nil { return fmt.tprintf("cannot start adb: %v", error), false }
    text: string = strings.trim_space(string(stdout))
    if state.exit_code != 0 {
        text = strings.trim_space(string(stderr)) if len(stderr) > 0 else text
        return text, false
    }
    return text, true
}

AndroidList :: proc(adb: string) -> []Android_Device {
    text, ok := AndroidRun(adb, "", "devices", "-l")
    if !ok { return nil }
    devices: []Android_Device = AndroidParseDevices(text)
    // after a restart of the phone the adb server of this computer can keep showing nothing though the cable is fine: it is started once more (it only is our own helper)
    if AndroidPhones(devices) == 0 {
        AndroidRun(adb, "", "kill-server")
        again, again_ok := AndroidRun(adb, "", "devices", "-l")
        if again_ok { devices = AndroidParseDevices(again) }
    }
    return devices
}

// How many of the listed devices are phones (the emulators something else runs do not count)
AndroidPhones :: proc(devices: []Android_Device) -> int {
    count: int
    for device in devices { if !strings.has_prefix(device.serial, "emulator-") { count += 1 } }
    return count
}

// The properties of a phone that answers (`getprop` of its own shell) and whether Termux is on it
AndroidDescribe :: proc(adb: string, device: Android_Device) -> Android_Device {
    described: Android_Device = device
    if device.state != .READY { return described }
    prop :: proc(adb, serial, name: string) -> string {
        text, _ := AndroidRun(adb, serial, "shell", "getprop", name)
        return strings.clone(text, context.temp_allocator)
    }
    described.model = prop(adb, device.serial, "ro.product.model")
    described.release = prop(adb, device.serial, "ro.build.version.release")
    described.abi = prop(adb, device.serial, "ro.product.cpu.abi")
    described.rom = prop(adb, device.serial, "ro.build.display.id")
    sdk_text: string = prop(adb, device.serial, "ro.build.version.sdk")
    for char in sdk_text {
        if char < '0' || char > '9' { break }
        described.sdk = described.sdk * 10 + int(char - '0')
    }
    packages, _ := AndroidRun(adb, device.serial, "shell", "pm", "list", "packages", "com.termux")
    described.termux = strings.contains(packages, "package:com.termux\n") || strings.has_suffix(packages, "package:com.termux") || strings.contains(packages, "package:com.termux\r")
    return described
}

// The Termux app (GitHub release, signed with the project's debug key like every build there; F-Droid's builds are signed differently, so the two cannot be mixed
// with Termux:Boot and the other add-ons: take them all from one place). One APK per CPU, checksums from the release's own `sha256sums` file.
TERMUX_VERSION :: "v0.118.3"
TERMUX_BASE :: "https://github.com/termux/termux-app/releases/download/v0.118.3/termux-app_v0.118.3+github-debug_"

Termux_Apk :: struct {
    abi:    string, // ro.product.cpu.abi
    suffix: string, // the end of the file name
    sha256: string,
}

@(rodata)
TERMUX_APKS := [?]Termux_Apk{
    {"arm64-v8a", "arm64-v8a.apk", "72fdb596045116bf5ba1b5bdf5b26fddb9acc0bd074ad9f2da9eb0ae85e83a4e"},
    {"armeabi-v7a", "armeabi-v7a.apk", "89416397b70f9ff67a0044e8abe6ef82487cd48fcf543e2d23e02688cc541cf0"},
    {"x86_64", "x86_64.apk", "3550e61f4d9eb49b712fd1bd9519dc37085a4d8eb597c57a340f0a64859b7144"},
    {"x86", "x86.apk", "b6a980ac2fbda1c61edc7be389ce69da9a90af8444d27164b5e20b7a22442570"},
}

// The APK for a CPU as adb names it
TermuxApkFor :: proc(abi: string) -> (apk: Termux_Apk, ok: bool) {
    for candidate in TERMUX_APKS {
        if candidate.abi == abi { return candidate, true }
    }
    return {}, false
}

// Downloads an APK into `<dir>/<folder>/` (kept: a second phone needs it too), checks it and installs it. "" on success, else what failed.
AndroidInstallFile :: proc(adb: string, device: Android_Device, dir, folder_name, file, url, sha256: string) -> string {
    folder: string = fmt.tprintf("%s/%s", dir, folder_name)
    if !os.exists(folder) && os.make_directory_all(folder) != nil { return "the download folder could not be made" }
    path: string = fmt.tprintf("%s/%s", folder, file)
    if hex, ok := FileSha256(path); !ok || hex != sha256 {
        if problem := DownloadFile(url, sha256, path); problem != "" { return problem }
    }
    // -r: keep data when it is there already; a phone with Play Protect or an "install via USB" switch asks the person on the screen
    text, ok := AndroidRun(adb, device.serial, "install", "-r", path)
    if !ok { return fmt.tprintf("adb install failed: %s\nOn some ROMs the developer options need \"Install via USB\" (and the phone asks on its screen).", text) }
    return ""
}

// The Termux app for the CPU of the phone
AndroidTermuxInstall :: proc(adb: string, device: Android_Device, dir: string) -> string {
    apk, found := TermuxApkFor(device.abi)
    if !found { return fmt.tprintf("no Termux build for the CPU %q", device.abi) }
    return AndroidInstallFile(adb, device, dir, fmt.tprintf("termux/%s", TERMUX_VERSION), apk.suffix, fmt.tprintf("%s%s", TERMUX_BASE, apk.suffix), apk.sha256)
}

// The lines of `status` for a phone
AndroidReport :: proc(device: Android_Device, out: ^strings.Builder) {
    fmt.sbprintfln(out, "phone    %s  %s", device.serial, device.word)
    if device.state != .READY {
        fmt.sbprintfln(out, "         %s", AndroidAdvice(device.state))
        return
    }
    fmt.sbprintfln(out, "         %s, Android %s (API %d), %s", device.model, device.release, device.sdk, device.abi)
    fmt.sbprintfln(out, "         %s", device.rom)
    fmt.sbprintfln(out, "         Termux: %s", "installed" if device.termux else "not installed (odin run tool/cross_dev -- android termux-install)")
}

@(test)
test_the_device_list_is_read :: proc(t: ^testing.T) {
    text: string = "List of devices attached\n52105a21b402c4ab       unauthorized transport_id:1\nemulator-5554          device product:sdk model:Pixel_6 device:generic transport_id:2\n\n"
    devices: []Android_Device = AndroidParseDevices(text)
    testing.expect_value(t, len(devices), 2)
    testing.expect_value(t, devices[0].serial, "52105a21b402c4ab")
    testing.expect_value(t, devices[0].state, Android_State.UNAUTHORIZED)
    testing.expect_value(t, devices[1].state, Android_State.READY)
    testing.expect_value(t, devices[1].model, "Pixel_6")
    testing.expect_value(t, len(AndroidParseDevices("List of devices attached\n* daemon started successfully\n")), 0)
}

@(test)
test_a_termux_apk_is_chosen_by_cpu :: proc(t: ^testing.T) {
    apk, ok := TermuxApkFor("arm64-v8a")
    testing.expect(t, ok && strings.has_suffix(apk.suffix, ".apk") && len(apk.sha256) == 64)
    _, mips := TermuxApkFor("mips")
    testing.expect(t, !mips)
}

@(test)
test_one_phone_is_picked :: proc(t: ^testing.T) {
    two: []Android_Device = {{serial = "a", state = .READY}, {serial = "b", state = .READY}}
    _, problem := AndroidPick(two)
    testing.expect(t, problem != "")
    picked, named_problem := AndroidPick(two, "b")
    testing.expect_value(t, named_problem, "")
    testing.expect_value(t, picked.serial, "b")
    with_emulator: []Android_Device = {{serial = "emulator-5562", state = .OFFLINE}, {serial = "abc", state = .READY}}
    only_phone, emulator_problem := AndroidPick(with_emulator)
    testing.expect_value(t, emulator_problem, "")
    testing.expect_value(t, only_phone.serial, "abc")
    _, none := AndroidPick(nil)
    testing.expect_value(t, none, AndroidAdvice(.NO_DEVICE))
    testing.expect(t, AndroidAdvice(.READY) == "" && AndroidAdvice(.UNAUTHORIZED) != "")
    command: []string = AndroidCommand("adb", "x", "shell", "ls")
    testing.expect_value(t, strings.join(command, " ", context.temp_allocator), "adb -s x shell ls")
}
