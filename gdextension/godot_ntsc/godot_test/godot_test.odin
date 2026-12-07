#+build !js
package godot_ntsc_test

// Builds the extension and runs godot_project/test_cpu.gd and the demo scene in a headless Godot (4.4 or newer, `godot` in PATH). Skipped when there is no Godot.
// The two GPU front ends need a window: godot_project/test_gpu.tscn, run by hand (see README).

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

PROJECT :: #directory + "../godot_project"

@(test)
test_the_ntsc_extension_works_in_godot :: proc(t: ^testing.T) {
    version, _, _, version_error := os.process_exec({command = {"godot", "--version"}}, context.temp_allocator)
    if version_error != nil || version.exit_code != 0 {
        fmt.println("[godot_ntsc] no godot in PATH: skipped")
        return
    }
    if !os.exists(PROJECT + "/bin") { os.make_directory_all(PROJECT + "/bin") }
    when ODIN_OS == .Windows {
        library: string = PROJECT + "/bin/ntsc.dll"
    } else when ODIN_OS == .Darwin {
        library: string = PROJECT + "/bin/libntsc.dylib"
    } else {
        library: string = PROJECT + "/bin/libntsc.so"
    }
    build, _, build_errors, build_error := os.process_exec({command = {"odin", "build", #directory + "..", "-build-mode:dll", "-o:speed", "-strict-style", "-vet", fmt.tprintf("-out:%s", library)}}, context.temp_allocator)
    testing.expectf(t, build_error == nil && build.exit_code == 0, "the extension builds: %s", string(build_errors))

    // the first run of a project imports it: that writes the list of extensions and of the class names of the addon
    _, _, _, _ = os.process_exec({command = {"godot", "--headless", "--path", PROJECT, "--import"}}, context.temp_allocator)
    state, output, errors, run_error := os.process_exec({command = {"godot", "--headless", "--quit-after", "600", "--path", PROJECT, "--script", "test_cpu.gd"}}, context.temp_allocator)
    text: string = strings.concatenate({string(output), string(errors)}, context.temp_allocator)
    testing.expectf(t, run_error == nil && state.exit_code == 0 && strings.contains(text, "PASS"), "test_cpu.gd passes:\n%s", text)

    // the demo scene has to load and run without a script error (headless nothing is drawn)
    scene, scene_output, scene_errors, scene_error := os.process_exec({command = {"godot", "--headless", "--quit-after", "120", "--path", PROJECT}}, context.temp_allocator)
    scene_text: string = strings.concatenate({string(scene_output), string(scene_errors)}, context.temp_allocator)
    testing.expectf(t, scene_error == nil && scene.exit_code == 0 && !strings.contains(scene_text, "ERROR"), "main.tscn runs:\n%s", scene_text)
}
