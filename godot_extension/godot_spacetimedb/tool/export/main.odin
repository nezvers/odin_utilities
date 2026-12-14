package main

// Exports the arena as a game that can host, for the system this runs on:
//
//     odin run tool/export -- <folder>
//
// The folder gets the game (Godot's release export) and `server/` beside it: the two programs of the SpacetimeDB server, the module of the game and the license of the server. A pack of a game
// cannot hold a program to run or a file to publish, and the built ones of the library are only there on the computer that built them.
//
// Needs Godot with its export templates in PATH and the server and module of `odin run spacetimedb/tool/setup`.

import "core:fmt"
import "core:os"
import "core:strings"
import spacetimedb "../../../../spacetimedb"

LIBRARY :: #directory + "../.."
PROJECT :: LIBRARY + "/arena_project"

when ODIN_OS == .Windows {
    EXTENSION :: "godot_spacetimedb.dll"
    PRESET :: "Windows Desktop"
    GAME :: "arena.exe"
} else when ODIN_OS == .Darwin {
    EXTENSION :: "libgodot_spacetimedb.dylib"
    PRESET :: "macOS"
    GAME :: "arena.zip"
} else {
    EXTENSION :: "libgodot_spacetimedb.so"
    PRESET :: "Linux"
    GAME :: "arena.x86_64"
}

fail :: proc(message: string) {
    fmt.eprintln(message)
    os.exit(1)
}

run :: proc(command: []string) -> (text: string, ok: bool) {
    state, output, errors, error := os.process_exec({command = command}, context.temp_allocator)
    return strings.concatenate({string(output), string(errors)}, context.temp_allocator), error == nil && state.exit_code == 0
}

main :: proc() {
    if len(os.args) != 2 { fail("usage: odin run tool/export -- <folder>") }
    out, path_error := os.get_absolute_path(os.args[1], context.allocator)
    if path_error != nil {
        // a folder that is not there yet
        if os.make_directory_all(os.args[1]) != nil { fail(fmt.tprintf("cannot make %s", os.args[1])) }
        out, path_error = os.get_absolute_path(os.args[1], context.allocator)
        if path_error != nil { fail(fmt.tprintf("cannot find %s", os.args[1])) }
    }
    server: string = fmt.tprintf("%s/server", out)
    if !os.exists(server) && os.make_directory_all(server) != nil { fail(fmt.tprintf("cannot make %s", server)) }

    module: string = spacetimedb.FixturePath("arena-odin")
    if module == "" || !os.exists(spacetimedb.ServerCliPath()) || !os.exists(spacetimedb.ServerBinaryPath()) {
        fail("the server or the module is not built: run `odin run spacetimedb/tool/setup`")
    }

    built, built_ok := run({"odin", "build", LIBRARY, "-build-mode:dll", "-strict-style", "-vet", "-o:speed", "-out:" + PROJECT + "/bin/" + EXTENSION})
    if !built_ok { fail(fmt.tprintf("the extension does not build:\n%s", built)) }
    // Godot lists the extension of the project when it imports it (it may crash while closing after the first import, the list is written by then)
    run({"godot", "--headless", "--path", PROJECT, "--import"})

    game: string = fmt.tprintf("%s/%s", out, GAME)
    os.remove(game)
    exported, _ := run({"godot", "--headless", "--path", PROJECT, "--export-release", PRESET, game})
    if !os.exists(game) {
        missing: bool = strings.contains(exported, "export template")
        fail(fmt.tprintf("%sthe export failed:\n%s", "no export templates (Godot: Editor > Manage Export Templates)\n" if missing else "", exported))
    }

    copies: [3][2]string = {
        {spacetimedb.ServerCliPath(), spacetimedb.SERVER_CLI_FILE},
        {spacetimedb.ServerBinaryPath(), spacetimedb.SERVER_STANDALONE_FILE},
        {module, "arena-odin.wasm"},
    }
    for entry in copies {
        if os.copy_file(fmt.tprintf("%s/%s", server, entry[1]), entry[0]) != nil { fail(fmt.tprintf("cannot copy %s", entry[0])) }
    }
    license: string = spacetimedb.SetupRoot()
    license = fmt.tprintf("%s/spacetimedb/SpacetimeDB/licenses/BSL.txt", license)
    if os.copy_file(fmt.tprintf("%s/LICENSE-SpacetimeDB.txt", server), license) != nil {
        fmt.println("note: add the license of SpacetimeDB to", server, "before you give the game to anybody (it asks to be shown with every copy)")
    }
    fmt.println("exported", game)
}
