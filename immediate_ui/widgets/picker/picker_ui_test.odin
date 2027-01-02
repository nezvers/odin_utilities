#+build !js

package ui_picker

import "core:testing"
import th "../../harness"
import ui "../.."

@(test)
test_picker_filter_ranks_and_needs_every_word :: proc(t: ^testing.T) {
    items: []PickerItem = {{"Filter Cutoff", "Synth"}, {"Cutoff", "Filter"}, {"Resonance", "Filter"}, {"Gain", "Output"}, {"Low Cut", "EQ"}}
    matches: [8]int
    count: int = PickerFilter(items, "cut", matches[:])
    testing.expect_value(t, count, 3)
    testing.expect_value(t, matches[0], 1)             // "Cutoff" starts with it
    testing.expect_value(t, matches[1], 0)             // a part of "Filter Cutoff" starts with it (the order of the items inside a score)
    testing.expect_value(t, matches[2], 4)             // "Low Cut": a part of the name too, after the one that came first
    testing.expect_value(t, PickerFilter(items, "filter cut", matches[:]), 2)         // both words: the name or the detail
    testing.expect_value(t, PickerFilter(items, "out", matches[:]), 1)                // Gain, by its detail ("Output")
    testing.expect_value(t, PickerFilter(items, "zzz", matches[:]), 0)
    testing.expect_value(t, PickerFilter(items, "", matches[:]), 5)
    small: [2]int
    testing.expect_value(t, PickerFilter(items, "", small[:]), 2)
    best: int = PickerFilter(items, "cutoff", small[:])
    testing.expect(t, best == 2 && small[0] == 1, "a short list keeps the best")
}

@(private = "file")
PickerState :: struct {
    open: bool,
    query: [32]u8,
    length: int,
    matches: [16]int,
    chosen: int,
}

@(private = "file")
pickerFrame :: proc(harness: ^th.Harness, input: ui.Input, s: ^PickerState, anchor: ui.Rect = {}, width: f32 = 0) {
    items: []PickerItem = {{"Cutoff", "Filter"}, {"Resonance", "Filter"}, {"Gain", "Output"}, {"Pan", "Output"}}
    th.frame(harness, input)
    chosen: int = UiPicker(&harness.ctx, "Parameters", &s.open, items, s.query[:], &s.length, s.matches[:], anchor, width)
    if chosen >= 0 { s.chosen = chosen }
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
}

@(test)
test_picker_opens_filters_walks_and_picks :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PickerState = {chosen = -1}
    pickerFrame(harness, th.pointerAt({-100, -100}), &s)
    s.open = true
    pickerFrame(harness, th.pointerAt({-100, -100}), &s)
    pickerFrame(harness, th.pointerAt({-100, -100}), &s)
    testing.expect_value(t, harness.ctx.focus, ui.UiIdPath("Parameters", "##query"))
    // the arrows walk the list, Enter picks: the second item of the whole list is Resonance
    pickerFrame(harness, (ui.Input){mouse_position = {-100, -100}, actions = {.DOWN}}, &s)
    pickerFrame(harness, (ui.Input){mouse_position = {-100, -100}, keys = {.ENTER}}, &s)
    testing.expect_value(t, s.chosen, 1)
    testing.expect(t, !s.open, "a pick closes it")

    // typing narrows the list: "out" matches the two Output parameters, Enter takes the first of them
    s.open, s.chosen = true, -1
    pickerFrame(harness, th.pointerAt({-100, -100}), &s)
    pickerFrame(harness, th.pointerAt({-100, -100}), &s)
    typed: ui.Input = th.pointerAt({-100, -100})
    copy(typed.text[:], "out")
    typed.text_count = 3
    pickerFrame(harness, typed, &s)
    testing.expect_value(t, s.length, 3)
    pickerFrame(harness, (ui.Input){mouse_position = {-100, -100}, keys = {.ENTER}}, &s)
    testing.expect_value(t, s.chosen, 2)

    // Escape closes without a pick; the next opening starts with an empty query
    s.open, s.chosen = true, -1
    pickerFrame(harness, th.pointerAt({-100, -100}), &s)
    testing.expect_value(t, s.length, 0)
    pickerFrame(harness, (ui.Input){mouse_position = {-100, -100}, keys = {.ESCAPE}}, &s)
    testing.expect(t, !s.open && s.chosen == -1)
    testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
}

@(test)
test_picker_closes_on_a_click_outside_and_picks_by_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PickerState = {chosen = -1}
    s.open = true
    for _ in 0 ..< 3 { pickerFrame(harness, th.pointerAt({-100, -100}), &s, {100, 50, 120, 24}) }
    // a click on the third row
    row, found := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(2, ui.UiId(&harness.ctx, "Parameters")))
    testing.expect(t, found)
    at: ui.Vec2 = {row.x + row.z * 0.5, row.y + row.w * 0.5}
    pickerFrame(harness, th.pointerAt(at), &s, {100, 50, 120, 24})
    pickerFrame(harness, th.pointerAt(at, down = true, pressed = true), &s, {100, 50, 120, 24})
    pickerFrame(harness, th.pointerAt(at, released = true), &s, {100, 50, 120, 24})
    testing.expect_value(t, s.chosen, 2)
    // a click far from the panel closes it
    s.open, s.chosen = true, -1
    for _ in 0 ..< 3 { pickerFrame(harness, th.pointerAt({-100, -100}), &s, {100, 50, 120, 24}) }
    far: ui.Vec2 = {5, 5}
    pickerFrame(harness, th.pointerAt(far), &s, {100, 50, 120, 24})
    pickerFrame(harness, th.pointerAt(far, down = true, pressed = true), &s, {100, 50, 120, 24})
    pickerFrame(harness, th.pointerAt(far, released = true), &s, {100, 50, 120, 24})
    testing.expect(t, !s.open && s.chosen == -1)
}

@(test)
test_dialogs_are_balanced_open_and_closed_and_answer_by_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    open: [5]bool
    page: int
    answer: int = -2
    run :: proc(harness: ^th.Harness, input: ui.Input, open: ^[5]bool, page: ^int, answer: ^int) {
        th.frame(harness, input, {700, 500})
        c: ^ui.Context = &harness.ctx
        names: [2]string = {"One", "Two"}
        if UiPreferences(c, "Prefs", &open[0], names[:], page) { ui.UiLabel(c, "page") }
        if result := UiConfirm(c, "Sure?", &open[1], "Really?", {"Yes", "No"}); result >= 0 { answer^ = result }
        UiAboutDialog(c, "About", &open[2], {name = "App", version = "1"})
        UiWelcome(c, "Welcome", &open[3], {headline = "App", actions = {"New"}})
        UiProgressDialog(c, "Busy", &open[4], "Working", 0.5)
        ui.UiEnd(c)
        ui.UiRender(c)
    }
    for _ in 0 ..< 3 { run(harness, th.pointerAt({-100, -100}), &open, &page, &answer) }
    testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
    for i in 0 ..< 5 {
        open[i] = true
        for _ in 0 ..< 4 { run(harness, th.pointerAt({-100, -100}), &open, &page, &answer) }
        testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
        // Escape closes whichever is open
        run(harness, (ui.Input){mouse_position = {-100, -100}, keys = {.ESCAPE}}, &open, &page, &answer)
        run(harness, th.pointerAt({-100, -100}), &open, &page, &answer)
        testing.expect(t, !open[i], "Escape closes the window")
    }
    // a click on the second button of the question answers 1 and closes it
    open[1] = true
    for _ in 0 ..< 4 { run(harness, th.pointerAt({-100, -100}), &open, &page, &answer) }
    rect, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Sure?", "No"))
    testing.expect(t, found)
    at: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    run(harness, th.pointerAt(at), &open, &page, &answer)
    run(harness, th.pointerAt(at, down = true, pressed = true), &open, &page, &answer)
    run(harness, th.pointerAt(at, released = true), &open, &page, &answer)
    testing.expect_value(t, answer, 1)
    testing.expect(t, !open[1])
}

@(test)
test_unseen_releases_are_the_ones_before_the_seen_version :: proc(t: ^testing.T) {
    releases: [3]Release = {{version = "3"}, {version = "2"}, {version = "1"}}
    testing.expect_value(t, WhatsNewUnseen(releases[:], "3"), 0)
    testing.expect_value(t, WhatsNewUnseen(releases[:], "2"), 1)
    testing.expect_value(t, WhatsNewUnseen(releases[:], ""), 3)
    testing.expect_value(t, WhatsNewUnseen(nil, "1"), 0)
}

@(test)
test_an_anchored_picker_at_the_corner_stays_inside_of_the_screen :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PickerState = {chosen = -1}
    anchor: ui.Rect = {320, 270, 80, 28}                  // at the bottom right corner of the 400 x 300 screen
    pickerFrame(harness, th.pointerAt({-100, -100}), &s, anchor, 200)
    s.open = true
    for _ in 0 ..< 3 { pickerFrame(harness, th.pointerAt({-100, -100}), &s, anchor, 200) }
    panel, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Parameters"))
    testing.expect(t, found && panel.z > 0, "the panel is open")
    testing.expect(t, th.insideScreen(panel, {400, 300}), "inside of the screen")
}

// A picture is shown in its own shape in the room a window has for it, takes the place of the icon, and one that is not loaded leaves the window as it was
@(test)
test_dialogs_show_a_picture_of_the_program :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    shown :: proc(harness: ^th.Harness, image: ui.Image, which: int) -> (images: int, icons: int, rect: ui.Rect, window: ui.Rect) {
        open: [3]bool
        open[which] = true
        for _ in 0 ..< 4 {
            th.frame(harness, th.pointerAt({-100, -100}), {900, 700})
            c: ^ui.Context = &harness.ctx
            UiConfirm(c, "Sure?", &open[0], "Really?", {"Yes", "No"}, icon = .FILE, image = image)
            UiAboutDialog(c, "About", &open[1], {name = "App", icon = .FILE, image = image})
            UiWelcome(c, "Welcome", &open[2], {headline = "App", actions = {"New"}, image = image})
            ui.UiEnd(c)
            ui.UiRender(c)
        }
        for command in ui.UiCommands(&harness.ctx) {
            if command.kind != .DRAW { continue }
            if command.info.kind == .IMAGE { images += 1; rect = command.info.rect }
            if command.info.kind == .ICON { icons += 1 }
        }
        names: [3]string = {"Sure?", "About", "Welcome"}
        window, _ = ui.UiElementRect(&harness.ctx, ui.UiIdPath(names[which]))
        return
    }
    picture: ui.Image = {texture = 3, size = {1000, 500}}
    wanted: [3]ui.Vec2 = {{152, 76}, {72, 36}, {320, 160}}
    for size, which in wanted {
        images, icons, rect, window := shown(harness, picture, which)
        testing.expect_value(t, images, 1)
        testing.expect_value(t, icons, 0)
        testing.expect_value(t, ui.Vec2{rect.z, rect.w}, size)
        testing.expect(t, window.z > 0 && rect.x >= window.x && rect.x + rect.z <= window.x + window.z && rect.y >= window.y && rect.y + rect.w <= window.y + window.w, "it is inside of the window")
        images, icons, _, _ = shown(harness, {size = {1000, 500}}, which)
        testing.expect_value(t, images, 0)
        testing.expect_value(t, icons, 0 if which == 2 else 1)
    }
    // a wide banner ends where the texts of the window end
    _, _, rect, window := shown(harness, {texture = 3, size = {2000, 200}}, 2)
    testing.expect(t, abs((rect.x - window.x) - (window.x + window.z - rect.x - rect.z)) < 1.5, "the same room on both sides")
}
