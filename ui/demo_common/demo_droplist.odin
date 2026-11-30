#+private file
package demo_common

// A choice box with one column and no search (UiDropList): as wide as its longest option, scrolling when the options do not fit the screen, the keys walk it. The script opens it, walks
// with the arrows and takes an option with Enter.

import ui ".."
import kit "../../demo_kit"

@(private="package")
demo_droplist: kit.Demo = {
    name = "droplist",
    init = init,
    draw = draw,
    script = script,
}

state: UiDemo
selected: int
changed_count: int

NAMES: []string = {
    "Reset", "Almost FM", "Dirt Layer", "Roar", "Tube Crunch", "Bass Grit", "Dynamic Collapse", "Dan Worall's Loudness War", "Farty Gate", "Soft Saturation", "Tape Warmth", "Fuzz Face",
    "Octave Up", "Octave Down", "Ring Mod", "Bit Crusher", "Sample Rate Drop", "Wave Folder", "Asymmetric Clip", "Hard Gate", "Pump", "Wide Stereo", "Mono Sub", "Telephone",
}

init :: proc(ctx: ^kit.Context) {
    ui_demo_init(&state)
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme (ui_default.THEME_DARK)
    selected = 0
    changed_count = 0
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state, ctx)
    c: ^ui.Context = &state.ctx
    if ui.UiWindow(c, "Drop list", {40, 40}, {ui.Fixed(300), {}}) {
        if ui.UiDropList(c, "Preset", NAMES, &selected) { changed_count += 1 }
        ui.UiLabelf(c, "chosen: %s", NAMES[selected])
    }
    ui_demo_end(&state)
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Click({100, 70}),
    kit.Wait(3),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Wait(2),
    kit.Capture("droplist_open"),
    kit.Wait(2),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected == 2 }, "two steps down and Enter chose the third option"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return changed_count == 1 }, "the change was told once"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&state.ctx) == {} }, "the frames had no problems"),
}
