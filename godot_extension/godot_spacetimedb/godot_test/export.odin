#+build !js
package godot_test

// The export check: a new project gets the library with `godot_extension/tool/build`, is exported as a game by Godot, and the exported program makes a client. No server is needed.
// tool/test: covers "../../tool/build"

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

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
    state, output, errors, error := os.process_exec({command = command}, context.temp_allocator)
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
