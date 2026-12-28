// pair_windows: the rollback game in two or three real windows over the real relay. One program per player (demo_raylib with `--pair`), each plays scripted input inside the
// app (nobody's mouse or keyboard is used, the windows are passive, see demo_kit), the host's code goes through a shared folder, and at tick 900 every window writes the hash of
// its world there. Exit 0 when all hashes are equal.
//
//   odin run peer_to_peer/tool/pair_windows [-- [players 2..3] [--monitor name]]
//
// The display: --monitor, else DEMO_MONITOR, else `monitor` in demo_kit/test_settings.txt (as the captures tool).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import "../../../karl2d"
import kit "../../../demo_kit"
import pcap "../../../process_capture"

TIMEOUT_SECONDS :: 400

main :: proc() {
    os.set_working_directory(#directory + "../../..")      // the paths of the build are relative to odin_utilities
    players: int = 2
    monitor: string
    arguments: []string = os.args[1:]
    for index := 0; index < len(arguments); index += 1 {
        switch arguments[index] {
        case "--monitor":
            index += 1
            if index < len(arguments) { monitor = arguments[index] }
        case:
            value, ok := strconv.parse_int(arguments[index])
            if !ok || value < 2 || value > 3 {
                fmt.eprintln("pair_windows [2|3] [--monitor name]")
                os.exit(2)
            }
            players = value
        }
    }
    choose_display(monitor)
    temp, temp_err := os.temp_dir(context.temp_allocator)
    if temp_err != nil { fmt.eprintln("no temporary folder"); os.exit(2) }
    folder: string = fmt.tprintf("%s/pair_windows_%d", temp, os.get_pid())
    os.make_directory_all(folder)
    defer os.remove_all(folder)
    program: string = fmt.tprintf("%s/pair_windows_%d.exe", folder, os.get_pid())
    build, _, _, build_err := pcap.Exec({command = {"odin", "build", "peer_to_peer/demo_raylib", fmt.tprintf("-out:%s", program), "-define:DEMO_TEST=true", "-o:speed"}}, context.temp_allocator)
    if build_err != nil || build.exit_code != 0 { fmt.eprintln("the build failed"); os.exit(2) }

    roles: []string = {"host", "guest1", "guest2"}
    processes: [3]os.Process
    for index in 0 ..< players {
        log, _ := os.create(fmt.tprintf("%s/%s.log", folder, roles[index]))
        process, err := os.process_start({command = {program, "--pair", roles[index], folder, fmt.tprintf("%d", players)}, stdout = log, stderr = log})
        if err != nil { fmt.eprintfln("cannot start %s: %v", roles[index], err); os.exit(2) }
        processes[index] = process
    }
    failed: bool
    for index in 0 ..< players {
        state, err := os.process_wait(processes[index], TIMEOUT_SECONDS * time.Second)
        if err != nil {
            fmt.eprintfln("%s did not end in time", roles[index])
            _ = os.process_kill(processes[index])
            failed = true
            continue
        }
        if state.exit_code != 0 { failed = true }
        fmt.printfln("%s: exit code %d", roles[index], state.exit_code)
    }
    first: string
    for index in 0 ..< players {
        data, err := os.read_entire_file(fmt.tprintf("%s/%s.hash", folder, roles[index]), context.temp_allocator)
        if err != nil { fmt.printfln("%s: no hash", roles[index]); failed = true; continue }
        text: string = strings.trim_space(string(data))
        fmt.printfln("%s: %s", roles[index], text)
        hash: string = text[:min(16, len(text))]
        if first == "" { first = hash } else if hash != first { failed = true; fmt.println("DIFFERENT hash") }
    }
    if failed {
        for index in 0 ..< players {
            log, err := os.read_entire_file(fmt.tprintf("%s/%s.log", folder, roles[index]), context.temp_allocator)
            if err == nil { fmt.printfln("---- %s\n%s", roles[index], string(log)) }
        }
        os.exit(1)
    }
    fmt.printfln("all %d windows have the same world at tick 900", players)
}

// The display of the windows, as the captures tool does it: the programs read DEMO_MONITOR and DEMO_MONITOR_RECT.
choose_display :: proc(option: string) {
    name: string = strings.trim_space(option)
    if name == "" { name = strings.trim_space(os.get_env("DEMO_MONITOR", context.temp_allocator)) }
    if name == "" { name = kit.TestSetting("monitor") }
    if name == "" { return }
    monitors: []karl2d.Monitor_Info = karl2d.get_monitors(context.temp_allocator)
    for monitor in monitors {
        if !strings.contains(strings.to_lower(monitor.name, context.temp_allocator), strings.to_lower(name, context.temp_allocator)) { continue }
        os.set_env("DEMO_MONITOR", monitor.name)
        os.set_env("DEMO_MONITOR_RECT", fmt.tprintf("%d,%d,%d,%d", monitor.position[0], monitor.position[1], monitor.size[0], monitor.size[1]))
        return
    }
    fmt.eprintfln("no connected display has \"%s\" in its name", name)
    os.exit(2)
}
