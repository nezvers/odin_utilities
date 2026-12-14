package main

// Builds the demos and adds them to Steam as non-Steam games (Linux, a Steam Deck in Desktop mode), so that they start from the library and in Gaming Mode with a gamepad layout.
// One entry per library ("Odin: quadtree"), its Karl2D demo, else its raylib one. Running it again builds anew and adds only what Steam does not have. Steam has to be running.
// Built inside a container (distrobox) the entry starts the program in that container. Entries are removed in Steam.
//
//   odin run tool/steam                          every library with a demo
//   odin run tool/steam -- quadtree tilemap      only these
//   odin run tool/steam -- --list                says what would be added, changes nothing
//   odin run tool/steam -- --start quadtree      starts an added one through Steam, as from its library (wakes a powered down screen first)

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import kit "../../demo_kit"

Demo :: struct {
    library: string,        // folder under the repository, "quadtree", "spacetimedb/arena"
    folder:  string,        // the demo package in it
}

PREFIX :: "Odin: "

main :: proc() {
    list, start: bool
    wanted: [dynamic]string
    for argument in os.args[1:] {
        switch {
        case argument == "--list": list = true
        case argument == "--start": start = true
        case argument[0] != '-': append(&wanted, strings.trim_right(argument, "/\\"))
        case:
            fmt.eprintln("usage: odin run tool/steam -- [--list | --start] [<library> ...]")
            os.exit(2)
        }
    }
    if ODIN_OS != .Linux {
        fmt.eprintln("this adds programs to Steam on Linux (a Steam Deck)")
        os.exit(2)
    }
    if start {
        if len(wanted) != 1 {
            fmt.eprintln("--start takes one library")
            os.exit(2)
        }
        os.exit(0 if startInSteam(os.get_env("HOME", context.allocator), wanted[0]) else 1)
    }
    if !os.exists("tool/steam") {
        fmt.eprintln("run this from the odin_utilities folder: odin run tool/steam")
        os.exit(2)
    }
    repository, directory_error := os.get_working_directory(context.allocator)
    home: string = os.get_env("HOME", context.allocator)
    if directory_error != nil || home == "" { os.exit(1) }

    demos: [dynamic]Demo = findDemos()
    for name in wanted {
        found: bool
        for demo in demos { found ||= demo.library == name }
        if !found {
            fmt.eprintfln("no demo in %s", name)
            os.exit(2)
        }
    }
    programs: string = fmt.aprintf("%s/.local/share/odin_demos", home)
    entries: string = fmt.aprintf("%s/.local/share/applications", home)
    container: string = containerName()
    if !list {
        for folder in ([]string{programs, entries}) {
            if !os.exists(folder) && os.make_directory_all(folder) != nil {
                fmt.eprintln("cannot make", folder)
                os.exit(1)
            }
        }
    }
    known: string = steamShortcuts(home)
    added, built, failed: int
    for demo in demos {
        if len(wanted) > 0 && !slice.contains(wanted[:], demo.library) { continue }
        name: string = flatName(demo.library)
        program: string = fmt.tprintf("%s/%s", programs, name)
        launcher: string = fmt.tprintf("%s/%s.sh", programs, name)
        entry: string = fmt.tprintf("%s/odin-demo-%s.desktop", entries, name)
        have: bool = strings.contains(known, launcher)
        if list {
            fmt.printfln("%s%s  %s/%s%s", PREFIX, demo.library, demo.library, demo.folder, "  (in Steam)" if have else "")
            continue
        }
        fmt.printfln("building %s", demo.library)
        state, said, errors, run_error := os.process_exec({command = {"odin", "build", fmt.tprintf("%s/%s", demo.library, demo.folder), "-o:speed", fmt.tprintf("-out:%s", program)}}, context.temp_allocator)
        if run_error != nil || state.exit_code != 0 {
            fmt.printfln("  FAIL %s does not build:\n%s%s", demo.library, strings.trim_space(string(said)), strings.trim_space(string(errors)))
            failed += 1
            continue
        }
        built += 1
        text: string = launcherText(fmt.tprintf("%s/%s", repository, demo.library), program, container)
        desktop: string = fmt.tprintf("[Desktop Entry]\nType=Application\nName=%s%s\nExec=%s\nTerminal=false\nCategories=Game;\n", PREFIX, demo.library, launcher)
        if os.write_entire_file(launcher, text, os.perm(0o755)) != nil || os.write_entire_file(entry, desktop, os.perm(0o755)) != nil {
            fmt.printfln("  FAIL cannot write %s", launcher)
            failed += 1
            continue
        }
        if have { continue }
        if !addToSteam(entry, container != "") {
            fmt.println("  FAIL Steam did not take it (is Steam running?)")
            failed += 1
            continue
        }
        added += 1
    }
    if !list { fmt.printfln("%d built, %d added to Steam, %d failed", built, added, failed) }
    if failed > 0 { os.exit(1) }
}

// The libraries with a demo, by name: one folder deep, and the examples in a folder of a library
findDemos :: proc() -> (demos: [dynamic]Demo) {
    add :: proc(demos: ^[dynamic]Demo, library: string) {
        for folder in ([]string{"demo_karl2d", "demo_raylib"}) {
            if os.exists(fmt.tprintf("%s/%s/main.odin", library, folder)) {
                append(demos, Demo{strings.clone(library), folder})
                return
            }
        }
    }
    for library in subFolders(".") {
        if library == "templates" || library == "references" || library == "karl2d" { continue }
        add(&demos, library)
        for inner in subFolders(library) { add(&demos, fmt.tprintf("%s/%s", library, inner)) }
    }
    slice.sort_by(demos[:], proc(a, b: Demo) -> bool { return a.library < b.library })
    return
}

subFolders :: proc(folder: string) -> (names: [dynamic]string) {
    infos, error := os.read_all_directory_by_path(folder, context.temp_allocator)
    if error != nil { return }
    for info in infos {
        if info.type == .Directory && info.name[0] != '.' { append(&names, strings.clone(info.name, context.temp_allocator)) }
    }
    return
}

flatName :: proc(library: string) -> string {
    flat, _ := strings.replace_all(library, "/", "_", context.temp_allocator)
    return flat
}

// "" outside of a container
containerName :: proc() -> string {
    data, error := os.read_entire_file("/run/.containerenv", context.temp_allocator)
    if error != nil { return "" }
    text: string = string(data)
    for line in strings.split_lines_iterator(&text) {
        if strings.has_prefix(line, "name=") { return strings.clone(strings.trim(line[len("name="):], "\"")) }
    }
    return ""
}

// What Steam starts. It unsets what Steam puts into the environment for its own libraries, and ends the program with itself: stopping the game in Steam ends only this script otherwise.
launcherText :: proc(folder, program, container: string) -> string {
    head: string = "#!/bin/sh\n# written by: odin run tool/steam\nunset LD_PRELOAD LD_LIBRARY_PATH\nexport DEMO_FULLSCREEN=1\n"
    if container == "" { return fmt.tprintf("%scd %s || exit 1\nexec %s\n", head, quoted(folder), quoted(program)) }
    return fmt.tprintf(
        "%scd %s || exit 1\n# the pattern is the whole command line: one that only contains the path (the pkill itself, what starts it) is left alone\ntrap 'distrobox enter -T %s -- pkill -f \"^%s$\"' TERM INT HUP\ndistrobox enter -T %s -- %s &\nwait $!\n",
        head, quoted(folder), container, program, container, quoted(program),
    )
}

// For sh
quoted :: proc(text: string) -> string {
    inner, _ := strings.replace_all(text, "'", `'\''`, context.temp_allocator)
    return fmt.tprintf("'%s'", inner)
}

// Every byte that is not plain becomes %XX, as Steam's address wants a path
urlEncode :: proc(text: string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< len(text) {
        c: u8 = text[i]
        switch c {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_', '.', '~': strings.write_byte(&builder, c)
        case: fmt.sbprintf(&builder, "%%%02X", c)
        }
    }
    return strings.to_string(builder)
}

// What Steam keeps of its non-Steam games, of every account of this computer: a launcher that is named there is added already
steamShortcuts :: proc(home: string) -> string {
    builder: strings.Builder = strings.builder_make()
    accounts: string = fmt.tprintf("%s/.local/share/Steam/userdata", home)
    for account in subFolders(accounts) {
        data, error := os.read_entire_file(fmt.tprintf("%s/%s/config/shortcuts.vdf", accounts, account), context.temp_allocator)
        if error == nil { strings.write_bytes(&builder, data) }
    }
    return strings.to_string(builder)
}

// The number Steam gave the entry `name` in shortcuts.vdf: the last `appid` before the name
shortcutId :: proc(shortcuts, name: string) -> (id: u32, ok: bool) {
    at: int = strings.index(shortcuts, fmt.tprintf("\x00%s\x00", name))
    if at < 0 { return }
    KEY :: "\x02appid\x00"
    key: int = strings.last_index(shortcuts[:at], KEY)
    if key < 0 || key + len(KEY) + 4 > len(shortcuts) { return }
    for i in 0 ..< 4 { id |= u32(shortcuts[key + len(KEY) + i]) << uint(8 * i) }
    return id, true
}

startInSteam :: proc(home, library: string) -> bool {
    id, found := shortcutId(steamShortcuts(home), fmt.tprintf("%s%s", PREFIX, library))
    if !found {
        fmt.eprintfln("%s%s is not in Steam: odin run tool/steam -- %s", PREFIX, library, library)
        return false
    }
    // Steam holds a launch while the screen is powered down
    if kit.ScreenWake() { fmt.println("woke the screen") }
    command: [dynamic]string
    command.allocator = context.temp_allocator
    if containerName() != "" { append(&command, "distrobox-host-exec", "--yes") }
    append(&command, "steam", fmt.tprintf("steam://rungameid/%d", u64(id) << 32 | 0x02000000))
    // not waited for: without a running Steam this becomes Steam
    _, error := os.process_start({command = command[:]})
    if error != nil {
        fmt.eprintfln("cannot run steam: %v", error)
        return false
    }
    fmt.printfln("asked Steam to start %s%s", PREFIX, library)
    return true
}

// As SteamOS's "Add to Steam" does it: a marker file, then an address Steam opens. From a container the host's steam is asked.
addToSteam :: proc(entry: string, contained: bool) -> bool {
    if os.write_entire_file("/tmp/addnonsteamgamefile", "") != nil { return false }
    command: [dynamic]string
    command.allocator = context.temp_allocator
    if contained { append(&command, "distrobox-host-exec", "--yes") }
    append(&command, "steam", fmt.tprintf("steam://addnonsteamgame/%s", urlEncode(entry)))
    state, _, _, error := os.process_exec({command = command[:]}, context.temp_allocator)
    // Steam takes the entries one at a time
    time.sleep(2 * time.Second)
    return error == nil && state.exit_code == 0
}

@(test)
test_the_number_of_a_shortcut :: proc(t: ^testing.T) {
    shortcuts: string = "\x02appid\x00\x01\x00\x00\x80\x01AppName\x00Odin: quadtree two\x00\x02appid\x00\x71\x0b\x7f\xbc\x01AppName\x00Odin: quadtree\x00"
    id, ok := shortcutId(shortcuts, "Odin: quadtree")
    testing.expect(t, ok)
    testing.expect_value(t, id, 0xbc7f0b71)
    _, ok = shortcutId(shortcuts, "Odin: quad")
    testing.expect(t, !ok)
}

@(test)
test_the_address_and_the_launcher :: proc(t: ^testing.T) {
    testing.expect_value(t, urlEncode("/home/a b/x.desktop"), "%2Fhome%2Fa%20b%2Fx.desktop")
    testing.expect_value(t, flatName("spacetimedb/arena"), "spacetimedb_arena")
    text: string = launcherText("/r/it's", "/p/quadtree", "dev")
    testing.expect(t, strings.contains(text, `cd '/r/it'\''s' || exit 1`))
    testing.expect(t, strings.contains(text, "export DEMO_FULLSCREEN=1\n"))
    testing.expect(t, strings.contains(text, "distrobox enter -T dev -- '/p/quadtree' &\n"))
    testing.expect(t, strings.contains(text, `pkill -f "^/p/quadtree$"' TERM INT HUP`))
    testing.expect(t, strings.has_suffix(launcherText("/r", "/p/q", ""), "exec '/p/q'\n"))
}
