#+build !js
package godot_test

// The export check: a new project gets the library with `godot_extension/tool/build`, is exported as a game by Godot, and the exported program makes a client. No server is needed.
// tool/test: covers "../../tool/build"
// tool/test: covers "../tool/export"

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import spacetimedb "../../../spacetimedb"
import pcap "../../../process_capture"

when ODIN_OS == .Windows {
    PLATFORM :: "Windows Desktop"
    GAME :: "game.exe"
} else {
    PLATFORM :: "Linux"
    GAME :: "game.x86_64"
}

@(private)
MAIN_SCRIPT :: `extends Node

func _ready():
	var client = SpacetimeDBClient.new()
	print("PASS client" if client != null and not client.is_open() else "FAIL")
	get_tree().quit()
`

@(private)
MAIN_SCENE :: `[gd_scene format=3]

[ext_resource type="Script" path="res://main.gd" id="1"]

[node name="Main" type="Node"]
script = ExtResource("1")
`

@(private)
PROJECT_FILE :: `config_version=5

[application]
config/name="export_check"
run/main_scene="res://main.tscn"
`

@(private)
PRESETS :: `[preset.0]
name="check"
platform="%s"
runnable=true
export_filter="all_resources"
include_filter=""
exclude_filter=""
export_path=""

[preset.0.options]
binary_format/architecture="x86_64"
`

@(private)
write :: proc(t: ^testing.T, path, text: string) {
    testing.expect(t, os.write_entire_file(path, transmute([]u8)text) == nil, path)
}

@(private)
run :: proc(command: []string) -> (text: string, ok: bool) {
    state, output, errors, error := pcap.Exec({command = command}, context.temp_allocator)
    return strings.concatenate({string(output), string(errors)}, context.temp_allocator), error == nil && state.exit_code == 0
}

@(test)
test_an_exported_game_has_the_extension :: proc(t: ^testing.T) {
    if _, found := run({"godot", "--version"}); !found {
        fmt.println("SKIPPED: no godot in PATH")
        return
    }
    temp, _ := os.temp_dir(context.temp_allocator)
    root: string = fmt.tprintf("%s/godot_spacetimedb_export", strings.trim_right(temp, "/\\"))
    os.remove_all(root)
    defer os.remove_all(root)
    project: string = fmt.tprintf("%s/project", root)
    out: string = fmt.tprintf("%s/out", root)
    testing.expect(t, os.make_directory_all(project) == nil && os.make_directory_all(out) == nil)
    write(t, fmt.tprintf("%s/project.godot", project), PROJECT_FILE)
    write(t, fmt.tprintf("%s/main.gd", project), MAIN_SCRIPT)
    write(t, fmt.tprintf("%s/main.tscn", project), MAIN_SCENE)
    write(t, fmt.tprintf("%s/export_presets.cfg", project), fmt.tprintf(PRESETS, PLATFORM))

    built, built_ok := run({"odin", "run", #directory + "../../tool/build", "-out:" + #directory + "export_build_tool.exe", "--", #directory + "..", project, "--name", "godot_spacetimedb", "--import"})
    if !testing.expectf(t, built_ok, "tool/build:\n%s", built) { return }

    game: string = fmt.tprintf("%s/%s", out, GAME)
    exported, _ := run({"godot", "--headless", "--path", project, "--export-release", "check", game})
    if strings.contains(exported, "export template") && !os.exists(game) {
        fmt.println("SKIPPED: no export templates for this Godot (Editor > Manage Export Templates)")
        return
    }
    if !testing.expectf(t, os.exists(game), "the export:\n%s", exported) { return }
    played, played_ok := run({game, "--headless", "--quit-after", "600"})
    testing.expectf(t, played_ok && strings.contains(played, "PASS client"), "the exported game:\n%s", played)
}

// The arena with `tool/export`: the exported game hosts with the server and the module beside it, and not without them (it never takes the ones of the checkout).
@(test)
test_the_exported_arena_hosts_with_its_own_server :: proc(t: ^testing.T) {
    sync.mutex_lock(&arena_project_lock)
    defer sync.mutex_unlock(&arena_project_lock)
    if _, found := run({"godot", "--version"}); !found || spacetimedb.FixturePath("arena-odin") == "" || !os.exists(spacetimedb.ServerCliPath()) {
        fmt.println("SKIPPED: no godot in PATH, or no server and module (odin run spacetimedb/tool/setup)")
        return
    }
    temp, _ := os.temp_dir(context.temp_allocator)
    out: string = fmt.tprintf("%s/godot_spacetimedb_arena_export", strings.trim_right(temp, "/\\"))
    os.remove_all(out)
    defer os.remove_all(out)

    exported, exported_ok := run({"odin", "run", #directory + "../tool/export", "-out:" + #directory + "export_arena_tool.exe", "--", out})
    if strings.contains(exported, "no export templates") {
        fmt.println("SKIPPED: no export templates for this Godot (Editor > Manage Export Templates)")
        return
    }
    if !testing.expectf(t, exported_ok, "tool/export:\n%s", exported) { return }
    license, license_error := os.read_entire_file(fmt.tprintf("%s/server/LICENSE-SpacetimeDB.txt", out), context.temp_allocator)
    testing.expect(t, license_error == nil && strings.contains(string(license), "SPACETIMEDB BUSINESS SOURCE LICENSE"), "the license goes with the server")

    game: string = fmt.tprintf("%s/arena%s", out, ".exe" if ODIN_OS == .Windows else ".x86_64")
    play: []string = {game, "--headless", "--", "solo", "Exported", "--bot", "--seconds=3", "--port=3263", fmt.tprintf("--root=%s/database", out)}
    played, played_ok := run(play)
    testing.expectf(t, played_ok && strings.contains(played, "playing; Exported"), "the exported arena plays:\n%s", played)

    testing.expect(t, os.rename(fmt.tprintf("%s/server", out), fmt.tprintf("%s/gone", out)) == nil)
    bare, _ := run({game, "--headless", "--quit-after", "600", "--", "solo", "Exported", "--port=3263"})
    testing.expectf(t, strings.contains(bare, "Could not start"), "without its server folder it cannot host:\n%s", bare)
}
