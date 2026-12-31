#+private file
package demo_common

// A real report on screen: the results of an audio DSP library against C references (`bench_results.report.json`, made from the notes of the project
// with `reports import`). Sections on the left; on the right tables whose headings sort them, ratio columns with a bar and a colour, notes and a
// filter that keeps the rows containing a text. The script chooses a section, sorts a table by its ratio and filters the rows.

import "core:strings"
import kit "../../demo_kit"
import ui "../../immediate_ui"
import reports ".."
import view_lib "../view"

@(private="package")
demo_viewer: kit.Demo = {
    name = "viewer",
    init = init,
    draw = draw,
    script = script,
}

screen: Screen
view: view_lib.View
report: reports.Report

SAMPLE :: #load("bench_results.report.json", string)

init :: proc(ctx: ^kit.Context) {
    screen_init(&screen)
    view_lib.ViewInit(&view)
    loaded, ok, message := reports.ReportFromJson(SAMPLE)
    assert(ok, message)
    report = loaded
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme (ui_default.THEME_DARK)
}

draw :: proc(ctx: ^kit.Context) {
    screen_begin(&screen, ctx)
    c: ^ui.Context = &screen.ctx
    if ui.UiWindow(c, "Report", {0, 0}, {ui.Grow(), ui.Grow()}, {padding = ui.PaddingAll(4)}) {
        view_lib.ViewDraw(c, &view, &report)
    }
    screen_end(&screen)
}

keyboard_from: int // the section before the keys of the script

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(report.sections) >= 10 && view.section == -1 }, "the whole report is loaded and all of it is shown"),
    // the section "oscillator" is the second entry of the list on the left (y 113 to 137)
    kit.Click({60, 125}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.section == 1 && report.sections[view.section].title == "oscillator" }, "a click on a section shows that section"),
    // the table of a section with a ratio column, as a picture that is kept (captures/): the bars are at the left in one size, the numbers are aligned to the right with the
    // same decimals in a column
    kit.Capture("ratio_oscillator"),
    kit.Wait(1),        // input of the same frame would be in the picture
    // the heading of the ratio column (headless x 821 to 965, in a window x 771 to 892 with the font of the demos: 855 is in both): a click sorts by it, a second click turns the order round, a third one restores the order of the report
    kit.Click({855, 50}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.sort_column == 3 && !view.sort_descending }, "a heading sorts the table by its column"),
    kit.Click({855, 50}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.sort_column == 3 && view.sort_descending }, "a second click on it reverses the order"),
    kit.Click({855, 50}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.sort_block == -1 && !view.sort_descending }, "a third click puts the table back in the order of the report"),
    // the keyboard sorts too: focus the ratio heading and press Space (the same as the click above)
    kit.Check(proc(ctx: ^kit.Context) -> bool { ui.UiFocus(&screen.ctx, view.heading_ids[3]); return true }, "focus the ratio heading"),
    kit.Wait(2),
    kit.Tap(.SPACE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.sort_column == 3 && !view.sort_descending }, "Space on a focused heading sorts the table"),
    // the arrow in the heading text is part of its id, so a sorted heading is another widget: focus it again
    kit.Check(proc(ctx: ^kit.Context) -> bool { ui.UiFocus(&screen.ctx, view.heading_ids[3]); return true }, "focus the heading again"),
    kit.Wait(2),
    kit.Tap(.ENTER), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.sort_column == 3 && view.sort_descending }, "Enter on it reverses the order"),
    kit.Click({855, 50}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.sort_block == -1 }, "the order of the report is back"),
    // a section whose numbers have different decimals ("8.3", "118") and notes in the cells
    kit.Click({60, 333}),
    kit.Wait(4),
    kit.Capture("numbers_convolution"),
    kit.Wait(1),        // input of the same frame would be in the picture
    // the keyboard: the click left the focus on this entry, Tab goes to the next one and Space picks it, Shift+Tab and Space come back
    kit.Check(proc(ctx: ^kit.Context) -> bool { keyboard_from = view.section; return keyboard_from >= 0 && keyboard_from + 1 < len(report.sections) }, "a section with a next one is shown"),
    kit.Tap(.TAB), kit.Wait(2),
    kit.Tap(.SPACE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.section == keyboard_from + 1 }, "Tab and Space pick the next section"),
    kit.KeyDownStep(.LEFT_SHIFT), kit.Tap(.TAB), kit.KeyUpStep(.LEFT_SHIFT), kit.Wait(2),
    kit.Tap(.SPACE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return view.section == keyboard_from }, "Shift+Tab and Space come back to the section before"),
    // the filter field of the left side
    // focused by id: a click at a fixed place misses the field on a page of another size (a phone)
    kit.Check(proc(ctx: ^kit.Context) -> bool { ui.UiFocus(&screen.ctx, view.filter_id); return true }, "focus the filter field"),
    kit.Wait(2),
    kit.Type("saw"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return string(view.filter[:view.filter_length]) == "saw" }, "what is typed in the filter field is the filter"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&screen.ctx) == {} }, "the frames had no problems"),
}

_ :: strings
