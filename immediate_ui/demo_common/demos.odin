package demo_common

// The demos of this library, written once against the demo kit (odin_utilities/demo_kit): shapes, text and input through `kit.Context`.
// demo_raylib and demo_karl2d only start them on their framework, demo_common_test.odin plays their scripts headless.

import kit "../../demo_kit"
import ui_default "../default_style"
import ui_kit "../kit"

when ODIN_OS == .JS {
    demos: []kit.Demo = {demo_rebind, demo_gallery, demo_examples, demo_widgets, demo_layout, demo_styles, demo_navigation, demo_imgui, demo_resize, demo_graph, demo_audio, demo_scale, demo_text, demo_textkeys, demo_timeline, demo_table, demo_inspector, demo_tree, demo_dock, demo_color, demo_combo, demo_droplist, demo_popups, demo_corners, demo_fade, demo_shell, demo_emoji, demo_windows, demo_smooth, demo_nota, demo_editors, demo_chain, demo_pads, demo_modulation, demo_history, demo_dialogs, demo_pictures, demo_outline, demo_touch}
} else {
    demos: []kit.Demo = {demo_rebind, demo_gallery, demo_examples, demo_widgets, demo_layout, demo_styles, demo_navigation, demo_imgui, demo_resize, demo_graph, demo_audio, demo_scale, demo_text, demo_textkeys, demo_timeline, demo_table, demo_inspector, demo_tree, demo_dock, demo_color, demo_combo, demo_droplist, demo_popups, demo_corners, demo_fade, demo_shell, demo_emoji, demo_windows, demo_smooth, demo_nota, demo_editors, demo_chain, demo_pads, demo_modulation, demo_history, demo_dialogs, demo_pictures, demo_skin, demo_outline, demo_touch}
}

// What a framework does for the demo "outline text" (demo_outline.odin): demo_raylib and demo_karl2d set it, nothing else has to
OutlineText :: struct {
    begin: proc(painter: ^ui_default.Painter, fallback: []u8, title: []u8) -> bool,     // makes the painter one that draws text from outlines; false: it cannot
    end: proc(),
}

outline_text: OutlineText

// What a framework does for the demo "pictures in dialogs" (demo_pictures.odin): a texture with smaller copies of itself (`TextureSmooth` of its glue), as a pointer for kit.TextureWrap; nil: it cannot
SmoothPicture :: struct {
    load: proc(rgba: []u8, width: int, height: int) -> rawptr,
    unload: proc(),
}

smooth_picture: SmoothPicture

// Whatever the input is, no frame of a demo may have a problem (storage that runs out, two widgets with one id, ...)
@(private="file")
rules: []kit.Step = {kit.Never(ui_kit.PROBLEM_EVENT, "no frame has a problem (ui.UiProblems)")}

@(init)
demoRules :: proc "contextless" () {
    for &demo in demos { demo.rules = rules }
}

// For demo_kit/tool/random: the file calls of this package are harmless here: demo_style keeps styles in a folder, which a headless run never does (demoStyleEnabled)
RANDOM_ALLOWS :: "immediate_ui/default_style"
