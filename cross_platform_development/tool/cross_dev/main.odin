package main

// The command line of cross_dev: what this computer can build and test for other systems, and getting what is missing.
//
//   odin run tool/cross_dev -- status
//   odin run tool/cross_dev -- setup                    walks through what is missing, waits for the manual steps
//   odin run tool/cross_dev -- setup --no-input         asks nothing: lists the steps, exit 1 when something is missing
//   odin run tool/cross_dev -- setup --interactive      asks even when the input does not look like a terminal (Git Bash's own window)
//   odin run tool/cross_dev -- desktop [--check]        installs and builds what a window program needs here (Linux libraries, compilers, Odin's vendor libraries)
//   odin run tool/cross_dev -- linux-test <package> ... [--arch amd64]     the unit tests on Linux (ARM64 under QEMU), built here
//   odin run tool/cross_dev -- vm setup | start | stop | status            the Linux ARM64 machine
//   odin run tool/cross_dev -- vm run <command>         a command in the machine
//   odin run tool/cross_dev -- vm exec <command>        copies the project this runs in into the machine, then runs the command in it
//   odin run tool/cross_dev -- board                    the board on a debug probe: walks through what keeps it from answering, says what it is, keeps a copy of its flash
//   odin run tool/cross_dev -- run <program.elf>        loads a program that is linked to RAM and starts it (the flash is not touched)
//   odin run tool/cross_dev -- flash <file> [address]   an .elf or an address in the internal flash: through the probe; else to QSPI through the Daisy bootloader on the board's own USB (the probe
//                                                       resets the board; without a probe press RESET, then BOOT while the LED pulses)
//   odin run tool/cross_dev -- bootloader [--quick] [--external]  puts the Daisy bootloader on a board through the probe (what was in the internal flash is kept); --quick: the build that
//                                                       waits 10 ms instead of 2 s, a program starts at once; --external: the upload comes over external USB pins (D29, D30)
//   odin run tool/cross_dev -- peek <address> [words]   reads memory of the running chip
//   odin run tool/cross_dev -- clock                    measures how fast the core runs
//
//   --target target/stm32f4x.cfg   for board, run, flash and peek of another chip than the STM32H7 (a script of openocd)

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:time"
import "core:strconv"
import "core:strings"

import cross "../.."
import dm "../../../device_monitoring"

main :: proc() {
    command: string = os.args[1] if len(os.args) > 1 else "status"
    tools: []cross.Tool = cross.Tools()
    dir: string = cross.ToolsDir()
    if dir == "" {
        fmt.eprintln("no folder for the tools: set CROSS_DEV_DIR")
        os.exit(1)
    }
    switch command {
    case "status":
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        cross.Status(tools, dir, &out)
        fmt.print(strings.to_string(out))
    case "setup":
        interactive, quiet: bool
        for argument in os.args[2:] {
            switch argument {
            case "--no-input": quiet = true
            case "--interactive": interactive = true
            case:
                fmt.eprintln("unknown option", argument)
                os.exit(2)
            }
        }
        options: cross.Setup_Options = cross.ConsoleOptions(dir, interactive)
        if quiet { options.interactive = false }
        result: cross.Setup_Result = cross.Setup(tools, &options)
        os.exit(1 if result.missing > 0 else 0)
    case "fetch":
        // one downloadable tool without the walk through of setup: `fetch adb`
        if len(os.args) != 3 { usage() }
        os.exit(fetch(os.args[2], tools, dir))
    case "android":
        os.exit(android(os.args[2:], tools, dir))
    case "desktop":
        check_only: bool = len(os.args) > 2 && os.args[2] == "--check"
        if len(os.args) > 3 || len(os.args) == 3 && !check_only { usage() }
        computer: cross.Computer = cross.ThisComputer()
        options: cross.Setup_Options = cross.ConsoleOptions(dir, false)
        os.exit(0 if cross.DesktopSetup(&computer, &options, check_only) else 1)
    case "linux-build":
        os.exit(linux_build(os.args[2:], dir))
    case "linux-test":
        os.exit(linux_test(os.args[2:], dir))
    case "linux-arm-root":
        // the ARM64 tools without administrator rights: unpacked into a folder of the Linux side, remembered for linux-test
        root: string = os.args[2] if len(os.args) > 2 else "~/cross_dev_arm_root"
        if !os.exists(dir) && os.make_directory_all(dir) != nil { os.exit(1) }
        ran: cross.Ran = cross.LinuxArmRootMake(fmt.tprintf("%s/arm_root.sh", dir), root)
        fmt.println(ran.text)
        if ran.code != 0 { os.exit(1) }
        cross.Remember(dir, "linux_arm64", root)
        os.exit(0)
    case "vm":
        os.exit(machine(os.args[2:], tools, dir))
    case "flash":
        os.exit(flash(os.args[2:], tools, dir))
    case "board", "run", "peek", "clock", "bootloader":
        os.exit(on_probe(command, os.args[2:], tools, dir))
    case:
        usage()
    }
}

usage :: proc() {
    fmt.eprintln("usage: odin run tool/cross_dev -- status | setup | fetch <tool> | android [--serial <serial>] toolchain [--setup] [--accept-licenses]|apk <karl2d program folder> [--keyboard|--script] [build arguments]|release-key --keystore <file> [--alias <name>] [--dname <DN>]|aab <karl2d program folder> --keystore <file> [--alias <name>] [build arguments]|status|stop [package]|monitor [seconds] [interval]|termux-install|firefox-install|page-check <built page folder> [picture.png]|termux-setup|termux-boot|x11-install|x11-check|native-libs|demo <package> [--script] [seconds]|test <package> ...|run <command in Termux>|put <local> <termux path>|shell <command>|push <local> <phone>|pull <phone> <local> | desktop [--check] | linux-build [--arch amd64|arm64] <package> [out folder] | linux-test [--arch amd64|arm64] [--verbose] <package> ... | linux-arm-root [folder] | vm <setup|start|stop|status|run|exec> | board | run <elf> | flash <file> [address] | bootloader [--quick] [--external] | peek <address> [words] | clock")
    os.exit(2)
}

// An Android phone over USB: status, shell, push, pull. `--serial <serial>` names one when several are listed.
android :: proc(arguments: []string, tools: []cross.Tool, dir: string) -> int {
    serial: string
    rest: [dynamic]string
    for i := 0; i < len(arguments); i += 1 {
        if arguments[i] == "--serial" && i + 1 < len(arguments) {
            i += 1
            serial = arguments[i]
        } else {
            append(&rest, arguments[i])
        }
    }
    command: string = rest[0] if len(rest) > 0 else "status"
    if command == "toolchain" {
        // the compilers an APK needs (JDK, Android SDK with NDK, debug key): what is there, and with --setup what is missing is downloaded into the folder for compilers
        setup, accept: bool
        for argument in rest[1:] {
            if argument == "--setup" { setup = true }
            if argument == "--accept-licenses" { accept = true }
        }
        report: strings.Builder = strings.builder_make(context.temp_allocator)
        if setup {
            if failed := cross.AndroidToolchainSetup(dir, accept, &report); failed != "" {
                fmt.print(strings.to_string(report))
                fmt.eprintln(failed)
                return 1
            }
        }
        chain: cross.Android_Toolchain = cross.AndroidToolchainFind(dir)
        cross.AndroidToolchainReport(chain, &report)
        fmt.print(strings.to_string(report))
        return 0 if len(chain.missing) == 0 else 1
    }
    if command == "release-key" || command == "aab" {
        // the upload of a program to Google Play: a release key (made once, password in CROSS_DEV_KEYSTORE_PASSWORD) and an .aab signed with it; no phone needed
        keystore, alias, dname: string
        alias = "upload"
        dname = "CN=Upload,O=Unknown,C=US"
        folder: string
        extra: [dynamic]string
        extra.allocator = context.temp_allocator
        given: []string = rest[1:]
        for i := 0; i < len(given); i += 1 {
            switch given[i] {
            case "--keystore": if i + 1 < len(given) { i += 1; keystore = given[i] }
            case "--alias": if i + 1 < len(given) { i += 1; alias = given[i] }
            case "--dname": if i + 1 < len(given) { i += 1; dname = given[i] }
            case: if strings.has_prefix(given[i], "-") { append(&extra, given[i]) } else { folder = given[i] }
            }
        }
        if keystore == "" || (command == "aab" && folder == "") { usage() }
        if command == "release-key" {
            if failed := cross.AndroidReleaseKeyMake(dir, keystore, alias, dname); failed != "" {
                fmt.eprintln(failed)
                return 1
            }
            fmt.printfln("made %s (alias %s): keep it and its password safe, outside of every repository; Google Play accepts only updates signed by it", keystore, alias)
            return 0
        }
        root: string = strings.trim_suffix(strings.trim_suffix(#directory, "/"), "\\")
        root, _ = filepath.abs(fmt.tprintf("%s/../../..", root), context.temp_allocator)
        report: strings.Builder = strings.builder_make(context.temp_allocator)
        aab, failed := cross.AndroidAabBuild(root, dir, folder, keystore, alias, &report, extra[:])
        fmt.print(strings.to_string(report))
        if failed != "" {
            fmt.eprintln(failed)
            return 1
        }
        fmt.printfln("the bundle is %s", aab)
        return 0
    }
    adb: string = fmt.tprintf("%s/adb", need(tools, "adb", dir))
    when ODIN_OS == .Windows { adb = fmt.tprintf("%s.exe", adb) }
    device, problem := cross.AndroidPick(cross.AndroidList(adb), serial)
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    if problem != "" {
        fmt.eprintln(problem)
        return 1
    }
    if command == "status" {
        cross.AndroidReport(cross.AndroidDescribe(adb, device), &out)
        fmt.print(strings.to_string(out))
        return 0 if device.state == .READY else 1
    }
    if device.state != .READY {
        fmt.eprintln(cross.AndroidAdvice(device.state))
        return 1
    }
    switch command {
    case "apk":
        // a Karl2D program (a folder of Odin files, relative to this checkout) built as an APK, installed, started and looked at on the phone: android apk karl2d/examples/touch
        // `--keyboard` runs the keyboard check of the touch demo (build it with -define:DEMO_FIRST=touch: further arguments go to the build)
        if len(rest) < 2 { usage() }
        keyboard: bool
        script_seconds: int
        extra: [dynamic]string
        extra.allocator = context.temp_allocator
        for argument in rest[2:] {
            if argument == "--keyboard" { keyboard = true } else if argument == "--script" { script_seconds = 600 } else if strings.has_prefix(argument, "--seconds:") { script_seconds, _ = strconv.parse_int(argument[len("--seconds:"):]) } else { append(&extra, argument) }
        }
        root: string = strings.trim_suffix(strings.trim_suffix(#directory, "/"), "\\")
        root, _ = filepath.abs(fmt.tprintf("%s/../../..", root), context.temp_allocator)
        if failed := cross.AndroidApkRun(adb, device, root, dir, rest[1], &out, extra[:], keyboard, script_seconds); failed != "" {
            fmt.print(strings.to_string(out))
            fmt.eprintln(failed)
            return 1
        }
        fmt.print(strings.to_string(out))
        return 0
    case "termux-install":
        described := cross.AndroidDescribe(adb, device)
        if described.termux {
            fmt.println("Termux is on the phone already")
            return 0
        }
        if failed := cross.AndroidTermuxInstall(adb, described, dir); failed != "" {
            fmt.eprintln(failed)
            return 1
        }
        fmt.println("Termux installed; open it once on the phone (it unpacks itself)")
        return 0
    case "firefox-install":
        described := cross.AndroidDescribe(adb, device)
        if cross.AndroidFirefoxThere(adb, described) {
            fmt.println("Firefox is on the phone already")
        } else if failed := cross.AndroidFirefoxInstall(adb, described, dir); failed != "" {
            fmt.eprintln(failed)
            return 1
        }
        if failed := cross.AndroidFirefoxFirstRun(adb, described); failed != "" {
            fmt.eprintln(failed)
            return 1
        }
        fmt.println("Firefox installed (android page-check <folder of a built page> loads a page in it)")
        return 0
    case "page-check":
        // a built web page (a folder with index.html) loaded in Firefox on the phone through the cable
        if len(rest) != 2 && len(rest) != 3 { usage() }
        passed, report, _ := cross.AndroidPageCheck(adb, cross.AndroidDescribe(adb, device), rest[1], rest[2] if len(rest) == 3 else "")
        fmt.println(report)
        return 0 if passed else 1
    case "monitor":
        // the health of the phone for a while: uptime, processor, memory, temperature, battery (device_monitoring); exit 1 when it restarted or stopped answering
        seconds: f64 = 10
        interval: f64 = 1
        if len(rest) > 1 { seconds, _ = strconv.parse_f64(rest[1]) }
        if len(rest) > 2 { interval, _ = strconv.parse_f64(rest[2]) }
        buffer: [512]dm.Sample
        history: dm.History
        dm.HistoryInit(&history, buffer[:])
        monitor: cross.Android_Monitor = {adb = adb, serial = device.serial}
        started: time.Tick = time.tick_now()
        for {
            now: f64 = time.duration_seconds(time.tick_since(started))
            events: dm.Events = dm.MonitorPoll(&history, cross.AndroidMonitorRunner, &monitor, now)
            line, words: [160]u8
            sample, has := dm.HistoryLast(&history)
            fmt.printfln("%6.1f s  %s%s", now, dm.SampleText(sample, line[:]) if has else "no answer", fmt.tprintf("   <- %s", dm.EventsText(events, words[:])) if events != {} else "")
            if now >= seconds { break }
            time.sleep(time.Duration(interval * f64(time.Second)))
        }
        summary: [200]u8
        fmt.println(dm.SummaryText(dm.HistorySummary(&history), summary[:]))
        return 1 if history.total[.RESTARTED] > 0 || history.total[.UNREACHABLE] > 0 else 0
    case "test":
        // the unit tests of packages on the phone: built here for Linux ARM64, copied into Termux, run with grun (a time limit of 10 minutes each)
        if len(rest) < 2 { usage() }
        link := termux_link(adb, device, dir)
        failed: int
        for package_ in rest[1:] {
            result := cross.AndroidTestPackage(link, package_)
            if !result.built {
                fmt.printfln("FAIL  %s  %s\n%s", package_, result.summary, result.output)
                failed += 1
                continue
            }
            fmt.printfln("%s  %s  %s", "ok  " if result.passed else "FAIL", package_, result.summary)
            if !result.passed {
                fmt.println(result.output)
                failed += 1
            }
        }
        return 1 if failed > 0 else 0
    case "termux-boot":
        // Termux:Boot and a boot script: sshd and the device's own start script come up after a restart of the phone
        link := termux_link(adb, device, dir)
        if failed := cross.TermuxBootSetup(link, cross.AndroidDescribe(adb, device), proc(line: string) { fmt.println(line) }); failed != "" {
            fmt.eprintln(failed)
            return 1
        }
        fmt.println("Termux:Boot is installed and opened, the boot script is in ~/.termux/boot (it runs after the next start of the phone and its first unlock)")
        return 0
    case "stop":
        // the programs of ours that are on the phone (`com.karl2d.*`, or the package named), stopped gently: never `adb shell am force-stop` on a program that draws
        if len(rest) > 1 { cross.AndroidAppStop(adb, device, rest[1]) } else { cross.AndroidStopOurs(adb, device) }
        fmt.println("stopped")
        return 0
    case "native-libs":
        // the libraries of this repository that a phone build links (Box3D, meshoptimizer): their build tools cross compile for ARM64 against the headers of the ARM64 root
        sysroot := cross.ArmSysroot(cross.LinuxArmRoot(dir))
        if sysroot == "" { fmt.eprintln("the ARM64 root is not there: odin run tool/cross_dev -- linux-arm-root"); return 1 }
        for tool in ([]string{"box3d_physics/box3d/tool/build_lib", "meshoptimizer/tool/build_lib"}) {
            out, _ := os.temp_dir(context.temp_allocator)
            ran := cross.Run({"odin", "run", tool, fmt.tprintf("-out:%s/cross_dev_build_lib_%d.exe", out, os.get_pid()), "--", "--arm64-linux", sysroot}, {timeout = 900 * time.Second})
            fmt.println(ran.text)
            if ran.code != 0 { return 1 }
        }
        return 0
    case "demo":
        // a raylib demo of the repository on the phone, in Termux:X11: `android demo <package> [--script] [seconds]`
        if len(rest) < 2 { usage() }
        seconds: int = 15
        script: bool = len(rest) > 2 && rest[2] == "--script"
        if script { seconds = 400 }
        if len(rest) > 2 + int(script) { seconds, _ = strconv.parse_int(rest[2 + int(script)]) }
        link := termux_link(adb, device, dir)
        result := cross.AndroidRunDemo(link, rest[1], seconds, script)
        fmt.println(result.output)
        if script {
            fmt.println("the script played to its end, every check passed" if result.ran else "the script did not pass")
        } else {
            fmt.println("still running when the time ended: the demo works" if result.ran else "the demo did not stay up")
        }
        return 0 if result.ran else 1
    case "x11-install", "x11-check":
        // Termux:X11 (the app and the X server) and the glibc X libraries; `x11-check` starts the server and connects a glibc client, and prints what OpenGL says
        link := termux_link(adb, device, dir)
        say := proc(line: string) { fmt.println(line) }
        if command == "x11-install" {
            if failed := cross.AndroidX11Install(link, cross.AndroidDescribe(adb, device), say); failed != "" {
                fmt.eprintln(failed)
                return 1
            }
            fmt.println("Termux:X11 and the X packages are installed (odin run tool/cross_dev -- android x11-check)")
            return 0
        }
        report, failed := cross.AndroidX11Check(link, say)
        fmt.println(report)
        if failed != "" {
            fmt.eprintln(failed)
            return 1
        }
        return 0
    case "termux-setup":
        link, failed := cross.TermuxSetup(adb, cross.AndroidDescribe(adb, device), dir, proc(line: string) { fmt.println(line) })
        if failed != "" {
            fmt.eprintln(failed)
            return 1
        }
        fmt.printfln("Termux answers over ssh as %s (adb forward tcp:%d)", link.user, cross.TERMUX_SSH_PORT)
        return 0
    case "run", "put":
        // inside Termux, over ssh: `run <command>`, `put <local file> <path in the Termux home>`
        link := termux_link(adb, device, dir)
        if command == "run" {
            if len(rest) < 2 { usage() }
            text, ok := cross.TermuxRun(link, strings.join(rest[1:], " ", context.temp_allocator))
            fmt.println(text)
            return 0 if ok else 1
        }
        if len(rest) != 3 { usage() }
        text, ok := cross.TermuxPut(link, rest[1], rest[2])
        if text != "" { fmt.println(text) }
        return 0 if ok else 1
    case "shell":
        if len(rest) < 2 { usage() }
        text, ok := cross.AndroidRun(adb, device.serial, "shell", strings.join(rest[1:], " ", context.temp_allocator))
        fmt.println(text)
        return 0 if ok else 1
    case "push", "pull":
        if len(rest) != 3 { usage() }
        text, ok := cross.AndroidRun(adb, device.serial, command, rest[1], rest[2])
        fmt.println(text)
        return 0 if ok else 1
    }
    usage()
    return 2
}

// The ssh link to Termux of a phone that `termux-setup` made ready (the forward is opened again: adb forgets it when its server restarts)
termux_link :: proc(adb: string, device: cross.Android_Device, dir: string) -> cross.Termux_Link {
    if problem := cross.TermuxForward(adb, device.serial); problem != "" {
        fmt.eprintln(problem)
        os.exit(1)
    }
    dumpsys, _ := cross.AndroidRun(adb, device.serial, "shell", "dumpsys", "package", "com.termux")
    user: string = cross.TermuxUserName(dumpsys)
    if user == "" {
        fmt.eprintln("Termux is not on the phone: odin run tool/cross_dev -- android termux-setup")
        os.exit(1)
    }
    return {adb = adb, serial = device.serial, dir = dir, user = user}
}

// Downloads, checks and unpacks the pinned archive of one tool (when it is not found already) and remembers its folder
fetch :: proc(id: string, tools: []cross.Tool, dir: string) -> int {
    for tool in tools {
        if tool.id != id { continue }
        if found := cross.Find(tool, dir); found.ok {
            fmt.printfln("%s is here already: %s", tool.name, found.folder)
            return 0
        }
        download, ok := cross.DownloadFor(tool)
        if !ok {
            fmt.eprintfln("%s has no download for this system: %s", tool.name, tool.page)
            return 1
        }
        if problem := cross.Fetch(tool, download, dir); problem != "" {
            fmt.eprintln(problem)
            return 1
        }
        folder: string = cross.FolderUnder(fmt.tprintf("%s/%s/%s", dir, tool.id, tool.pinned), tool.programs)
        if folder == "" || !cross.Remember(dir, tool.id, folder) {
            fmt.eprintln("unpacked, but the programs were not found in it")
            return 1
        }
        fmt.printfln("%s: %s", tool.name, folder)
        return 0
    }
    fmt.eprintfln("no tool called %s", id)
    return 2
}

// The folder of a tool, ends the program with what to do when it is missing
need :: proc(tools: []cross.Tool, id, dir: string) -> string {
    for tool in tools {
        if tool.id != id { continue }
        if found := cross.Find(tool, dir); found.ok { return found.folder }
        fmt.eprintfln("%s is missing: odin run tool/cross_dev -- setup", tool.name)
        os.exit(1)
    }
    fmt.eprintln("no such tool on this system:", id)
    os.exit(1)
}

linux_test :: proc(arguments: []string, dir: string) -> int {
    arch: cross.Linux_Arch = .ARM64
    packages: [dynamic]string
    verbose: bool
    for i := 0; i < len(arguments); i += 1 {
        if arguments[i] == "--verbose" {
            verbose = true
        } else if arguments[i] == "--arch" && i + 1 < len(arguments) {
            i += 1
            switch arguments[i] {
            case "amd64": arch = .AMD64
            case "arm64": arch = .ARM64
            case: usage()
            }
        } else {
            append(&packages, arguments[i])
        }
    }
    if len(packages) == 0 { usage() }
    out, _ := os.temp_dir(context.allocator)
    failed: int
    for package_ in packages {
        result: cross.Linux_Result = cross.LinuxTest({
            package_ = package_, arch = arch, arm_root = cross.LinuxArmRoot(dir), odin_flags = {"-strict-style", "-vet"},
            out_dir = fmt.tprintf("%s/cross_dev_linux/%s_%v", out, cross.ProjectName(package_), arch),
        })
        fmt.printfln("%s  %s  %s", "ok  " if result.ok else "FAIL", package_, result.summary if result.summary != "" else ("did not finish" if result.built else "does not build"))
        if !result.ok {
            failed += 1
            fmt.println(result.text)
        } else if verbose {
            fmt.println(result.text)
        }
    }
    return 1 if failed > 0 else 0
}

// A program for Linux (ARM64 by default), built here and linked on the Linux side; prints the path of the executable
linux_build :: proc(arguments: []string, dir: string) -> int {
    arch: cross.Linux_Arch = .ARM64
    rest: [dynamic]string
    for i := 0; i < len(arguments); i += 1 {
        if arguments[i] == "--arch" && i + 1 < len(arguments) {
            i += 1
            switch arguments[i] {
            case "amd64": arch = .AMD64
            case "arm64": arch = .ARM64
            case: usage()
            }
        } else {
            append(&rest, arguments[i])
        }
    }
    if len(rest) < 1 || len(rest) > 2 { usage() }
    out, _ := os.temp_dir(context.allocator)
    folder: string = rest[1] if len(rest) == 2 else fmt.tprintf("%s/cross_dev_linux/%s_%v", out, cross.ProjectName(rest[0]), arch)
    path, text := cross.LinuxBuild({package_ = rest[0], arch = arch, arm_root = cross.LinuxArmRoot(dir), out_dir = folder, odin_flags = {"-strict-style", "-vet"}})
    if path == "" {
        fmt.eprintln(text)
        return 1
    }
    fmt.println(path)
    return 0
}

machine :: proc(arguments: []string, tools: []cross.Tool, dir: string) -> int {
    if len(arguments) == 0 { usage() }
    vm: cross.Machine = {dir = cross.MachineDir(dir), qemu = need(tools, "qemu", dir)}
    switch arguments[0] {
    case "setup":
        return cross.MachineSetup(vm, cross.ReleaseOf(cross.Run({"odin", "version"}).text))
    case "start":
        return cross.MachineStart(vm)
    case "stop":
        return cross.MachineStop(vm)
    case "status":
        fmt.println("running" if cross.MachineAnswers(vm) else "not answering (vm start)", "-", vm.dir)
        return 0
    case "run":
        if len(arguments) < 2 { usage() }
        return cross.MachineRun(vm, strings.join(arguments[1:], " ", context.temp_allocator))
    case "exec":
        if len(arguments) < 2 { usage() }
        top: cross.Ran = cross.Run({"git", "rev-parse", "--show-toplevel"})
        root: string = strings.trim_space(top.text)
        if top.code != 0 {
            fmt.eprintln("run this inside the git project to copy")
            return 1
        }
        if !cross.MachineAnswers(vm) && cross.MachineStart(vm) != 0 { return 1 }
        if code := cross.MachineSync(vm, root); code != 0 { return code }
        return cross.MachineRun(vm, fmt.tprintf("cd ~/work/%s && %s", cross.ProjectName(root), strings.join(arguments[1:], " ", context.temp_allocator)))
    case:
        usage()
    }
    return 2
}

probe_fail :: proc(problem: cross.Problem, text: string) -> int {
    fmt.println(strings.trim_space(text))
    if problem != .OTHER { fmt.printfln("%v: %s", problem, cross.Advice(problem)) }
    return 1
}

number :: proc(text: string) -> u32 {
    value, ok := strconv.parse_u64(text)
    if !ok || value > u64(max(u32)) { usage() }
    return u32(value)
}

on_probe :: proc(command: string, arguments: []string, tools: []cross.Tool, dir: string) -> int {
    probe: cross.Probe
    rest: [dynamic]string
    interactive, quick, external: bool
    for i := 0; i < len(arguments); i += 1 {
        switch arguments[i] {
        case "--target":
            if i + 1 >= len(arguments) { usage() }
            i += 1
            probe.target = arguments[i]
        case "--under-reset": probe.under_reset = true
        case "--interactive": interactive = true
        case "--quick": quick = true
        case "--external": external = true
        case: append(&rest, arguments[i])
        }
    }
    options: cross.Setup_Options = cross.ConsoleOptions(dir, interactive)
    // a missing openocd or a board that does not answer is walked through here, then the command goes on
    chip, ready := cross.ProbeReady(&probe, &options)
    if !ready { return 1 }
    switch command {
    case "board":
        return 0 if cross.ProbeBoard(&probe, &options) else 1
    case "run":
        if len(rest) != 1 { usage() }
        pc, problem, text := cross.ProbeRunRam(probe, rest[0])
        if problem != .NONE { return probe_fail(problem, text) }
        fmt.printfln("running (at 0x%08x)", pc)
    case "flash":
        if len(rest) < 1 { usage() }
        address: u32 = number(rest[1]) if len(rest) > 1 else cross.INTERNAL_FLASH
        return 0 if cross.ProbeFlashKept(probe, chip, &options, rest[0], address) else 1
    case "bootloader":
        path, problem := cross.DaisyBootloader(dir, build = .QUICK_EXTERNAL if quick && external else .QUICK if quick else .EXTERNAL if external else .STANDARD)
        if problem != "" {
            fmt.println("the bootloader could not be downloaded:", problem)
            return 1
        }
        return 0 if cross.ProbeFlashKept(probe, chip, &options, path) else 1
    case "clock":
        hz, problem, text := cross.ProbeCoreHz(probe)
        if problem != .NONE { return probe_fail(problem, text) }
        fmt.printfln("%.1f MHz", f64(hz) / 1e6)
    case "peek":
        if len(rest) < 1 { usage() }
        words: []u32 = make([]u32, int(number(rest[1])) if len(rest) > 1 else 1)
        address: u32 = number(rest[0])
        if problem, text := cross.ProbePeek(probe, address, words); problem != .NONE { return probe_fail(problem, text) }
        for word, i in words { fmt.printfln("0x%08x: %08x", address + u32(4 * i), word) }
    }
    return 0
}

// An .elf, a copy kept by `board`, or an address in the internal flash goes through the probe; anything else to a board in its USB bootloader
flash :: proc(arguments: []string, tools: []cross.Tool, dir: string) -> int {
    if len(arguments) == 0 { usage() }
    file: string
    address: u32
    for argument in arguments {
        if strings.has_prefix(argument, "--") { continue }
        if file == "" { file = argument } else if address == 0 { address = number(argument) }
    }
    if strings.has_suffix(file, ".elf") || strings.contains(file, "backups") || address >= cross.INTERNAL_FLASH && address < cross.INTERNAL_FLASH + 0x0100_0000 {
        return on_probe("flash", arguments, tools, dir)
    }
    interactive: bool
    for argument in arguments { if argument == "--interactive" { interactive = true } }
    options: cross.Setup_Options = cross.ConsoleOptions(dir, interactive)
    probe, found := cross.ProbeIfThere(dir)       // with one the board is reset for us
    where_: string = fmt.tprintf("0x%08x", address) if address != 0 else cross.DAISY_QSPI_ADDRESS
    return 0 if cross.DaisyFlash(&probe if found else nil, need(tools, "dfu_util", dir), file, &options, where_) else 1
}
