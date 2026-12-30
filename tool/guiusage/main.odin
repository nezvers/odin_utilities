// Which demos draw their controls with the simple widgets of demo_kit (`kit.Button`, `kit.Toggle`, ... : Tab, Space, Enter and arrows since the kit got a focus order, but only in the call order of the widgets) and which with the `ui` library (Tab, Shift+Tab, Space, Enter)?
// It decides where a keyboard check can be written today. Run it from odin_utilities:
//
//     odin run tool/guiusage
//
// It counts calls in the tracked .odin files, per library (the first folder of the path), so it is a guide, not a proof: a call in a helper counts for its library.
package guiusage

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// The families of immediate_ui that live in their own packages (immediate_ui/widgets/<name>)
UI_FAMILIES :: [?]string{"ui_timeline.Ui", "ui_graph.Ui", "ui_audio.Ui", "ui_text.Ui", "ui_rich.Ui", "ui_terminal.Ui", "ui_dock.Ui", "ui_tree.Ui", "ui_inspect.Ui", "ui_chart.Ui", "ui_color.Ui", "ui_date.Ui", "ui_picker.Ui", "ui_shortcut.Ui"}

// The widgets of demo_kit/gui.odin that react to the mouse only
KIT_WIDGETS :: [?]string{"kit.Button(", "kit.Toggle(", "kit.Slider(", "kit.Spinner(", "kit.TextField("}

Count :: struct {
    kit_calls: int,
    ui_calls: int,
}

main :: proc() {
    state, stdout, _, error := os.process_exec({command = {"git", "ls-files", "--", "*.odin"}}, context.allocator)
    if error != nil || state.exit_code != 0 {
        fmt.eprintln("run it from odin_utilities (git ls-files failed)")
        os.exit(1)
    }
    libraries: map[string]Count
    for line in strings.split_lines(string(stdout), context.temp_allocator) {
        path: string = strings.trim_space(line)
        if path == "" || strings.has_prefix(path, "karl2d/") || strings.has_prefix(path, "references/") || strings.has_prefix(path, "demo_kit/") || strings.has_prefix(path, "immediate_ui/") { continue }
        data, read_error := os.read_entire_file(path, context.temp_allocator)
        if read_error != nil { continue }
        text: string = string(data)
        kit_calls: int
        for widget in KIT_WIDGETS { kit_calls += strings.count(text, widget) }
        ui_calls: int = strings.count(text, "ui.Ui")
        for family in UI_FAMILIES { ui_calls += strings.count(text, family) }
        if kit_calls == 0 && ui_calls == 0 { continue }
        library: string = path[:strings.index_byte(path, '/')] if strings.contains(path, "/") else path
        entry: Count = libraries[library]
        entry.kit_calls += kit_calls
        entry.ui_calls += ui_calls
        libraries[library] = entry
    }

    names: [dynamic]string
    for name in libraries { append(&names, name) }
    slice.sort(names[:])
    fmt.printfln("%-28s %10s %10s   %s", "library", "kit widgets", "ui calls", "keyboard")
    for name in names {
        entry: Count = libraries[name]
        verdict: string
        switch {
        case entry.kit_calls > 0 && entry.ui_calls > 0: verdict = "mixed"
        case entry.kit_calls > 0: verdict = "mouse only (kit gui)"
        case: verdict = "ui: Tab, Space, Enter"
        }
        fmt.printfln("%-28s %10d %10d   %s", name, entry.kit_calls, entry.ui_calls, verdict)
    }
}
