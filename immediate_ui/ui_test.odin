#+build !js

package ui

import "core:fmt"
import "core:strings"
import "core:testing"

// A font where every character is half as wide as it is high: no framework needed to test a layout
@(private = "file", thread_local)
measure_calls: int          // how often the ui asked the measure proc (per test thread)

@(private = "file")
testMeasure :: proc(ctx: ^Context, text: string, font_size: f32) -> Vec2 {
    measure_calls += 1
    return {f32(len(text)) * font_size * 0.5, font_size}
}

@(private = "file")
TestStorage :: Storage(64, 128, 32, 1024)

// What the styles of the tests saw
@(private = "file")
Seen :: struct {
    kinds: [StyleKind]int,
    last: [StyleKind]DrawInfo,
    clip_begin: int,
    clip_end: int,
    focused: [64]Id,
    focused_count: int,
}

@(private = "file", thread_local)
seen: Seen            // per test thread: the tests run in parallel

@(private = "file")
testStyle :: proc(ctx: ^Context, info: ^DrawInfo) {
    seen.kinds[info.kind] += 1
    seen.last[info.kind] = info^
    if .FOCUSED in info.flags && seen.focused_count < len(seen.focused) {
        seen.focused[seen.focused_count] = info.id
        seen.focused_count += 1
    }
}

@(private = "file")
testClip :: proc(ctx: ^Context, rect: Rect, begin: bool) {
    if begin { seen.clip_begin += 1 } else { seen.clip_end += 1 }
}

@(private = "file")
makeStyle :: proc() -> Style {
    style: Style = {metrics = DEFAULT_METRICS, clip = testClip}
    for &entry in style.procs {
        entry = testStyle
    }
    return style
}

@(private = "file")
Harness :: struct {
    storage: TestStorage,
    ctx: Context,
    style: Style,
}

@(private = "file")
harnessInit :: proc(harness: ^Harness) {
    harness.style = makeStyle()
    UiInit(&harness.ctx, &harness.storage, testMeasure)
    seen = {}
}

@(private = "file")
frame :: proc(harness: ^Harness, input: Input = {}, screen: Vec2 = {400, 300}) {
    UiBegin(&harness.ctx, input, 1.0 / 60, screen, &harness.style)
}

@(private = "file")
pointerAt :: proc(position: Vec2, down: bool = false, pressed: bool = false, released: bool = false) -> Input {
    return {mouse_position = position, mouse_down = down, mouse_pressed = pressed, mouse_released = released}
}

@(private = "file")
near :: proc(a: f32, b: f32) -> bool {
    return abs(a - b) < 0.01
}

@(test)
test_ids_depend_on_the_name_and_the_seed :: proc(t: ^testing.T) {
    a: Id = IdFromString("Ok")
    testing.expect(t, a != 0)
    testing.expect_value(t, IdFromString("Ok"), a)
    testing.expect(t, IdFromString("Ok", 5) != a)
    testing.expect(t, IdFromString("Cancel") != a)
    testing.expect(t, IdFromIndex(0, a) != IdFromIndex(1, a))
    testing.expect_value(t, IdSplitName("Save##slot2"), "Save")
    testing.expect_value(t, IdSplitName("Save"), "Save")
    testing.expect_value(t, IdSplitName("##hidden"), "")
}

@(test)
test_column_places_children_with_padding_and_gap :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 10, layout = {padding = PaddingAll(5), gap = 3}})
    ElementOpen(&harness.ctx, {id = 11, layout = {size = {Fixed(40), Fixed(20)}}})
    ElementClose(&harness.ctx)
    ElementOpen(&harness.ctx, {id = 12, layout = {size = {Fixed(60), Fixed(10)}}})
    ElementClose(&harness.ctx)
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)

    outer, _ := UiElementRect(&harness.ctx, 10)
    first, _ := UiElementRect(&harness.ctx, 11)
    second, _ := UiElementRect(&harness.ctx, 12)
    testing.expect_value(t, outer, Rect{0, 0, 70, 43})                  // 60 wide + 2 * 5, 20 + 3 + 10 + 2 * 5 high
    testing.expect_value(t, first, Rect{5, 5, 40, 20})
    testing.expect_value(t, second, Rect{5, 28, 60, 10})
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_grow_shares_what_is_left :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 10, layout = {size = {Fixed(300), Fixed(50)}, direction = .LEFT_TO_RIGHT, gap = 10}})
    ElementOpen(&harness.ctx, {id = 11, layout = {size = {Fixed(100), Grow()}}})
    ElementClose(&harness.ctx)
    ElementOpen(&harness.ctx, {id = 12, layout = {size = {Grow(), Grow()}}})
    ElementClose(&harness.ctx)
    ElementOpen(&harness.ctx, {id = 13, layout = {size = {Grow(), Grow()}}})
    ElementClose(&harness.ctx)
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)

    fixed, _ := UiElementRect(&harness.ctx, 11)
    left, _ := UiElementRect(&harness.ctx, 12)
    right, _ := UiElementRect(&harness.ctx, 13)
    testing.expect_value(t, fixed.z, 100)
    testing.expect(t, near(left.z, 90), "the two grow elements share 300 - 100 - 2 * 10")
    testing.expect(t, near(right.z, 90))
    testing.expect_value(t, fixed.w, 50)                                // grow takes the height of the parent
    testing.expect(t, near(right.x, 210))
}

@(test)
test_percent_and_alignment :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 10, layout = {size = {Fixed(200), Fixed(100)}, align = {x = .CENTER, y = .CENTER}}})
    ElementOpen(&harness.ctx, {id = 11, layout = {size = {Percent(0.5), Fixed(20)}}})
    ElementClose(&harness.ctx)
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)

    child, _ := UiElementRect(&harness.ctx, 11)
    testing.expect_value(t, child, Rect{50, 40, 100, 20})               // centered on x and on y
}

@(test)
test_text_wraps_in_the_width_it_gets :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    // 16 px font: 8 px per character. "aaaa bbbb cccc" is 14 characters = 112 px, the box is 80 px (10 characters)
    ElementOpen(&harness.ctx, {id = 10, layout = {size = {Fixed(80), Fit()}}})
    TextOpen(&harness.ctx, "aaaa bbbb cccc", {wrap = .WORDS})
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)

    box, _ := UiElementRect(&harness.ctx, 10)
    testing.expect_value(t, box.w, 32)                                  // two lines of 16
    lines: int = 0
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .LABEL {
            lines += 1
            if lines == 1 { testing.expect_value(t, command.info.text, "aaaa bbbb") }
            if lines == 2 { testing.expect_value(t, command.info.text, "cccc") }
        }
    }
    testing.expect_value(t, lines, 2)
}

@(test)
test_text_without_wrap_keeps_one_line_and_newlines_break :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 10, layout = {size = {Fixed(80), Fit()}}})
    TextOpen(&harness.ctx, "aaaa bbbb cccc", {wrap = .NONE})
    TextOpen(&harness.ctx, "one\ntwo", {wrap = .NEWLINES})
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)

    texts: [dynamic]string
    defer delete(texts)
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .LABEL {
            append(&texts, command.info.text)
        }
    }
    testing.expect_value(t, len(texts), 3)
    if len(texts) == 3 {
        testing.expect_value(t, texts[0], "aaaa bbbb cccc")
        testing.expect_value(t, texts[1], "one")
        testing.expect_value(t, texts[2], "two")
    }
}

@(test)
test_floating_element_is_attached_under_its_parent :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 10, layout = {padding = PaddingAll(20)}})
    ElementOpen(&harness.ctx, {id = 11, layout = {size = {Fixed(100), Fixed(30)}}})
    ElementClose(&harness.ctx)
    ElementOpen(&harness.ctx, {
        id = 12,
        layout = {size = {Grow(), Fixed(50)}},
        floating = {attach_to = .ELEMENT_WITH_ID, parent = 11, parent_point = .LEFT_BOTTOM, element_point = .LEFT_TOP, offset = {0, 4}},
    })
    ElementClose(&harness.ctx)
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)

    popup, found := UiElementRect(&harness.ctx, 12)
    testing.expect(t, found)
    testing.expect_value(t, popup, Rect{20, 54, 100, 50})               // under the 100 x 30 element at (20, 20), 4 px lower, as wide as it
    parent, _ := UiElementRect(&harness.ctx, 10)
    testing.expect_value(t, parent.w, 70)                               // the floating element is not part of the layout of its parent
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_floating_without_a_parent_is_reported :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 12, floating = {attach_to = .ELEMENT_WITH_ID, parent = 999}})
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)
    testing.expect(t, .PARENT_NOT_FOUND in harness.ctx.problems)
}

// A dock or a desktop of windows: each resizable window is a root and eight more for its grips
@(test)
test_many_resizable_windows_fit_into_the_roots :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    storage: ^Storage(512, 1024, 128, 4096) = new(Storage(512, 1024, 128, 4096))
    defer free(storage)
    UiInit(&harness.ctx, storage, testMeasure)
    frame(harness)
    names: [8]string = {"one", "two", "three", "four", "five", "six", "seven", "eight"}
    for name in names {
        if UiWindowResizable(&harness.ctx, name) { UiLabel(&harness.ctx, "inside") }
    }
    UiEnd(&harness.ctx)
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

// What does not fit is the problem that is reported: the containers that could not be closed any more are not a second one
@(test)
test_a_full_storage_is_reported_as_that_alone :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    if UiColumn(&harness.ctx) {
        for _ in 0 ..< 100 { UiLabel(&harness.ctx, "row") }
    }
    UiEnd(&harness.ctx)
    testing.expect_value(t, harness.ctx.problems, Problems{.ELEMENTS_FULL})
}

@(test)
test_clip_container_scrolls_and_pairs_its_clip_commands :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 10, layout = {size = {Fixed(100), Fixed(50)}}, clip = {vertical = true, offset = {0, -30}}})
    for i in 0 ..< 5 {
        ElementOpen(&harness.ctx, {id = Id(100 + i), layout = {size = {Grow(), Fixed(20)}}})
        ElementClose(&harness.ctx)
    }
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)

    area, _ := UiElementRect(&harness.ctx, 10)
    testing.expect_value(t, area.w, 50)                                 // the content (100 high) does not make a clipping container bigger
    second, _ := UiElementRect(&harness.ctx, 101)
    testing.expect_value(t, second.y, 20 - 30)                          // moved by the scroll offset
    testing.expect_value(t, seen.clip_begin, 1)
    testing.expect_value(t, seen.clip_end, 1)
}

@(test)
test_button_is_clicked_by_press_and_release_on_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    clicks: int = 0
    // frame 1 lays it out, 2 moves the pointer on it, 3 presses, 4 lets go
    inputs: [4]Input = {
        pointerAt({-100, -100}),
        pointerAt({20, 12}),
        pointerAt({20, 12}, down = true, pressed = true),
        pointerAt({20, 12}, released = true),
    }
    for input in inputs {
        frame(harness, input)
        if UiButton(&harness.ctx, "Ok") { clicks += 1 }
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect_value(t, clicks, 1)
    testing.expect(t, seen.kinds[.BUTTON] >= 4)
    testing.expect_value(t, seen.last[.BUTTON].name, "Ok")
    testing.expect(t, UiPointerOverUi(&harness.ctx) == false || UiPointerOverUi(&harness.ctx) == true)
}

@(test)
test_button_is_not_clicked_when_the_press_leaves_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    clicks: int = 0
    inputs: [4]Input = {
        pointerAt({-100, -100}),
        pointerAt({20, 12}),
        pointerAt({20, 12}, down = true, pressed = true),
        pointerAt({300, 250}, released = true),         // let go somewhere else
    }
    for input in inputs {
        frame(harness, input)
        if UiButton(&harness.ctx, "Ok") { clicks += 1 }
        UiEnd(&harness.ctx)
    }
    testing.expect_value(t, clicks, 0)
}

@(test)
test_slider_with_an_empty_format_shows_no_text :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    value: f32 = 1
    frame(harness, pointerAt({-100, -100}))
    UiSlider(&harness.ctx, "Volume", &value, 0, 1, format = "")
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    testing.expect_value(t, seen.last[.SLIDER].text, "")
}

@(test)
test_slider_shows_a_given_text_in_place_of_the_number :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    value: f32 = 0.5
    frame(harness, pointerAt({-100, -100}))
    buffer: [8]u8 = {'-', '3', ' ', 'd', 'B', 0, 0, 0}
    UiSlider(&harness.ctx, "Level", &value, 0, 1, text = string(buffer[:5]))
    buffer = {}      // the widget keeps its own copy
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    testing.expect_value(t, seen.last[.SLIDER].text, "-3 dB")
}

@(test)
test_slider_follows_the_pointer_while_dragged :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    value: f32 = 0
    // a slider 160 wide at x 0: x = 80 is half
    inputs: [4]Input = {
        pointerAt({-100, -100}),
        pointerAt({80, 12}),
        pointerAt({80, 12}, down = true, pressed = true),
        pointerAt({120, 12}, down = true),
    }
    for input in inputs {
        frame(harness, input)
        UiSlider(&harness.ctx, "Volume", &value, 0, 200)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect(t, near(value, 150), "x 120 of 160 is 0.75 of 200")
    info: DrawInfo = seen.last[.SLIDER]
    testing.expect(t, near(info.value, 0.75))
    testing.expect(t, near(info.actual, 150))
    testing.expect_value(t, info.maximum, 200)
    testing.expect_value(t, info.text, "150.00")
    testing.expect(t, .PRESSED in info.flags)
}

@(test)
test_toggle_and_progress_give_the_style_their_values :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    on: bool = false
    inputs: [4]Input = {
        pointerAt({-100, -100}),
        pointerAt({10, 10}),
        pointerAt({10, 10}, down = true, pressed = true),
        pointerAt({10, 10}, released = true),
    }
    for input in inputs {
        frame(harness, input)
        UiToggle(&harness.ctx, "Music", &on)
        UiProgress(&harness.ctx, "Loading", 30, 0, 120)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect(t, on)
    testing.expect(t, .ON in seen.last[.TOGGLE].flags)
    testing.expect(t, near(seen.last[.PROGRESS].value, 0.25))
    testing.expect(t, near(seen.last[.PROGRESS].actual, 30))
    testing.expect_value(t, seen.last[.PROGRESS].name, "Loading")
}

@(test)
test_text_field_edits_its_buffer :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [16]u8
    length: int = 0
    typed: Input = pointerAt({20, 12})
    typed.text[0] = 'h'
    typed.text[1] = 'i'
    typed.text_count = 2
    backspace: Input = pointerAt({20, 12})
    backspace.keys = {.BACKSPACE}
    backspace.actions = {.TEXT_BACKSPACE}
    enter: Input = pointerAt({20, 12})
    enter.keys = {.ENTER}
    inputs: [6]Input = {
        pointerAt({-100, -100}),
        pointerAt({20, 12}),
        pointerAt({20, 12}, down = true, pressed = true),   // click: it gets the focus
        typed,
        backspace,
        enter,
    }
    submitted_seen: bool = false
    for input in inputs {
        frame(harness, input)
        _, submitted := UiTextField(&harness.ctx, "Name", buffer[:], &length)
        if submitted { submitted_seen = true }
        UiEnd(&harness.ctx)
    }
    testing.expect_value(t, string(buffer[:length]), "h")
    testing.expect(t, submitted_seen)
}

@(test)
test_dropdown_opens_and_selects :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [3]string = {"Low", "Medium", "High"}
    selected: int = 0
    changed_seen: bool = false
    run :: proc(harness: ^Harness, input: Input, options: []string, selected: ^int, changed_seen: ^bool) {
        frame(harness, input)
        if UiDropdown(&harness.ctx, "Quality", options, selected) { changed_seen^ = true }
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    // the box is 160 wide at the top left. Open it with a click, then click the third option (rows of 28 under the box, 2 px padding)
    run(harness, pointerAt({-100, -100}), options[:], &selected, &changed_seen)
    run(harness, pointerAt({20, 12}), options[:], &selected, &changed_seen)
    run(harness, pointerAt({20, 12}, down = true, pressed = true), options[:], &selected, &changed_seen)
    run(harness, pointerAt({20, 12}, released = true), options[:], &selected, &changed_seen)
    run(harness, pointerAt({20, 12}), options[:], &selected, &changed_seen)
    testing.expect(t, seen.kinds[.DROPDOWN_ITEM] > 0, "the list is shown")
    third_y: f32 = 28 + 2 + 28 * 2 + 14
    run(harness, pointerAt({20, third_y}), options[:], &selected, &changed_seen)
    run(harness, pointerAt({20, third_y}, down = true, pressed = true), options[:], &selected, &changed_seen)
    run(harness, pointerAt({20, third_y}, released = true), options[:], &selected, &changed_seen)
    testing.expect_value(t, selected, 2)
    testing.expect(t, changed_seen)
    seen.kinds[.DROPDOWN_ITEM] = 0
    run(harness, pointerAt({20, third_y}), options[:], &selected, &changed_seen)
    testing.expect_value(t, seen.kinds[.DROPDOWN_ITEM], 0)              // the list closed
}

@(private = "file")
dropListFrame :: proc(harness: ^Harness, input: Input, options: []string, selected: ^int, screen: Vec2 = {400, 300}) -> (changed: bool) {
    frame(harness, input, screen)
    // the box sits at the right of the screen, like a menu of a plugin window
    if UiRow(&harness.ctx, {size = {Grow(), Fixed(28)}, align = {x = .RIGHT}}) {
        changed = UiDropList(&harness.ctx, "Preset", options, selected, {Fixed(60), {}})
    }
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return
}

@(private = "file")
dropListOpen :: proc(harness: ^Harness, options: []string, selected: ^int, screen: Vec2 = {400, 300}) -> (popup: Rect, ok: bool) {
    box: Vec2 = {screen.x - 20, 14}
    dropListFrame(harness, pointerAt({-1, -1}), options, selected, screen)
    dropListFrame(harness, pointerAt(box), options, selected, screen)
    dropListFrame(harness, pointerAt(box, true, true), options, selected, screen)
    dropListFrame(harness, pointerAt(box, false, false, true), options, selected, screen)
    dropListFrame(harness, pointerAt({-1, -1}), options, selected, screen)
    dropListFrame(harness, pointerAt({-1, -1}), options, selected, screen)
    return UiElementRect(&harness.ctx, IdFromString("popup", UiIdPath("Preset")))
}

@(test)
test_a_drop_list_opens_as_wide_as_its_longest_option_inside_of_the_screen :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [4]string = {"Reset", "Tube Crunch", "Dan Worall's Loudness War", "Roar"}
    selected: int = 0
    popup, ok := dropListOpen(harness, options[:], &selected)
    if !testing.expect(t, ok, "the list is open") { return }
    testing.expect(t, popup.z >= UiDropListWidth(&harness.ctx, options[2:3]) - 40, "the longest name fits")
    testing.expect(t, popup.z < 300, "the list is not as wide as the screen")
    testing.expect(t, popup.x >= 0 && popup.x + popup.z <= 400, "inside of the screen")
    testing.expect(t, abs(popup.x + popup.z - 400) < 1, "a box at the right edge: the list is joined at its right edge")
    testing.expect(t, popup.y >= 27, "under the box")
}

@(test)
test_a_drop_list_in_a_low_screen_scrolls_and_stays_inside :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [12]string = {"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l"}
    selected: int = 0
    popup, ok := dropListOpen(harness, options[:], &selected, {400, 120})
    if !testing.expect(t, ok, "the list is open") { return }
    testing.expect(t, popup.y + popup.w <= 120, "the list ends inside of the screen")
    testing.expect(t, popup.w < 12 * 28, "it is lower than all of its options: the rest scrolls")
    testing.expect(t, seen.kinds[.SCROLLBAR] > 0, "with a bar")
}

@(test)
test_the_arrows_walk_a_drop_list_and_enter_takes_the_option :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [5]string = {"a", "b", "c", "d", "e"}
    selected: int = 1
    _, ok := dropListOpen(harness, options[:], &selected)
    if !testing.expect(t, ok, "the list is open") { return }
    key :: proc(action: Action) -> Input {
        input: Input = pointerAt({-1, -1})
        input.actions += {action}
        return input
    }
    dropListFrame(harness, key(.DOWN), options[:], &selected)
    dropListFrame(harness, key(.DOWN), options[:], &selected)
    dropListFrame(harness, key(.UP), options[:], &selected)
    testing.expect_value(t, selected, 1)                    // walking does not choose
    changed: bool = dropListFrame(harness, key(.END), options[:], &selected)
    testing.expect(t, !changed)
    changed = dropListFrame(harness, key(.ACCEPT), options[:], &selected)
    testing.expect_value(t, selected, 4)
    testing.expect(t, changed, "Enter takes the option")
    dropListFrame(harness, pointerAt({-1, -1}), options[:], &selected)
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Preset"))
    testing.expect(t, state != nil && !state.open, "and closes the list")
}

@(test)
test_scroll_container_takes_the_wheel :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    wheel: Input = pointerAt({50, 50})
    wheel.wheel = {0, -1}
    inputs: [4]Input = {pointerAt({50, 50}), pointerAt({50, 50}), wheel, pointerAt({50, 50})}
    for input in inputs {
        frame(harness, input)
        if UiScroll(&harness.ctx, "List", {Fixed(100), Fixed(100)}) {
            for i in 0 ..< 10 {
                UiLabel(&harness.ctx, "item")
                _ = i
            }
        }
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect(t, UiScrollGet(&harness.ctx, UiIdPath("List")) > 0)
    testing.expect(t, seen.kinds[.SCROLLBAR] > 0)
    testing.expect(t, UiPointerOverUi(&harness.ctx))
}

@(test)
test_a_scroll_container_keeps_a_lane_for_its_bar :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    right: f32
    for i in 0 ..< 4 {
        frame(harness, pointerAt({500, 500}))
        if UiScroll(&harness.ctx, "List", {Fixed(100), Fixed(100)}, {exact = true, direction = .TOP_TO_BOTTOM}) {
            for k in 0 ..< 10 { UiButton(&harness.ctx, UiFormat(&harness.ctx, "b%d", k), {Grow(), {}}) }
        }
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
        _ = i
    }
    button, found := UiElementRect(&harness.ctx, UiIdPath("List", "b0"))
    testing.expect(t, found)
    right = button.x + button.z
    testing.expect(t, right <= 100 - DEFAULT_METRICS.scrollbar_width + 0.5, "the bar does not cover the children")
}

@(test)
test_sideways_scroll_takes_the_wheel_and_shows_a_bar :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    wheel: Input = pointerAt({50, 30})
    wheel.wheel = {0, -1}
    inputs: [4]Input = {pointerAt({50, 30}), pointerAt({50, 30}), wheel, pointerAt({50, 30})}
    for input in inputs {
        frame(harness, input)
        if UiScrollX(&harness.ctx, "Cards", {Fixed(100), Fixed(60)}, {direction = .LEFT_TO_RIGHT, exact = true}) {
            for k in 0 ..< 6 { UiButton(&harness.ctx, UiFormat(&harness.ctx, "card%d", k), {Fixed(60), {}}) }
        }
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    state: ^WidgetState = stateFind(&harness.ctx, IdFromString("##area", UiIdPath("Cards")))
    testing.expect(t, state != nil && state.scroll.x < 0, "the wheel moved the content to the left")
}

@(test)
test_a_context_menu_opens_at_a_point_and_closes_on_use_and_on_a_press_elsewhere :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    open: bool = true
    used: int
    entry :: proc(harness: ^Harness, open: ^bool, used: ^int) {
        if UiContextMenu(&harness.ctx, "ctx", open, {100, 100}) {
            if UiMenuItem(&harness.ctx, "Delete") { used^ += 1 }
        }
    }
    for _ in 0 ..< 3 {
        frame(harness, pointerAt({300, 300}))
        entry(harness, &open, &used)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    item, found := UiElementRect(&harness.ctx, UiIdPath("ctx", "Delete"))
    testing.expect(t, found && item.x >= 100 && item.y >= 100, "the entry is at the point")
    center: Vec2 = {item.x + item.z * 0.5, item.y + item.w * 0.5}
    click: [3]Input = {pointerAt(center), pointerAt(center), pointerAt(center)}
    click[1].mouse_down, click[1].mouse_pressed = true, true
    click[2].mouse_released = true
    for input in click {
        frame(harness, input)
        entry(harness, &open, &used)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect_value(t, used, 1)
    testing.expect(t, !open, "using an entry closes the menu")
    // a press elsewhere closes it too
    open = true
    outside: [3]Input = {pointerAt({600, 500}), pointerAt({600, 500}), pointerAt({600, 500})}
    outside[1].mouse_down, outside[1].mouse_pressed = true, true
    for input in outside {
        frame(harness, input)
        entry(harness, &open, &used)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect(t, !open, "a press elsewhere closes the menu")
    testing.expect_value(t, used, 1)
}

@(test)
test_state_of_widgets_that_are_gone_is_released :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    for i in 0 ..< 3 {
        frame(harness)
        UiButton(&harness.ctx, "A")
        UiButton(&harness.ctx, "B")
        UiEnd(&harness.ctx)
        _ = i
    }
    testing.expect(t, stateFind(&harness.ctx, UiIdIn(&harness.ctx, "A")) != nil)
    // B is left out: its state is kept for a frame or two (a widget that flickers keeps what it remembers), then forgotten
    for i in 0 ..< 2 {
        frame(harness)
        UiButton(&harness.ctx, "A")
        UiEnd(&harness.ctx)
        testing.expect(t, stateFind(&harness.ctx, UiIdIn(&harness.ctx, "B")) != nil, "B is still remembered after a frame or two")
        _ = i
    }
    frame(harness)
    UiButton(&harness.ctx, "A")
    UiEnd(&harness.ctx)
    testing.expect(t, stateFind(&harness.ctx, UiIdIn(&harness.ctx, "A")) != nil)
    testing.expect(t, stateFind(&harness.ctx, UiIdIn(&harness.ctx, "B")) == nil, "B was left out for too long")
}

// The id a widget gets when it is declared directly in the root of a frame
@(private = "file")
UiIdIn :: proc(ctx: ^Context, name: string) -> Id {
    return UiId(ctx, name)
}

@(test)
test_root_id_constant_matches_the_hash :: proc(t: ^testing.T) {
    testing.expect_value(t, ROOT_ID, IdFromString("ui_root"))
}

@(test)
test_full_storage_is_reported_not_crashed :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    for i in 0 ..< 100 {
        UiLabel(&harness.ctx, "x")
        _ = i
    }
    UiEnd(&harness.ctx)
    testing.expect(t, .ELEMENTS_FULL in harness.ctx.problems)
    frame(harness)                                  // the next frame works again
    UiLabel(&harness.ctx, "ok")
    UiEnd(&harness.ctx)
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_rounded_radius_is_a_part_of_the_shortest_side :: proc(t: ^testing.T) {
    rect: Rect = {0, 0, 200, 40}
    testing.expect_value(t, RoundedRadius(rect, 0), 0)
    testing.expect_value(t, RoundedRadius(rect, 1), 20)             // the full round: half of the shortest side
    testing.expect_value(t, RoundedRadius(rect, 0.5), 10)
    testing.expect_value(t, RoundedRadius(rect, 5), 20)             // over 1 is clamped
    testing.expect_value(t, RoundedRadius(rect, 1, 8), 8)           // and limited in pixels
    testing.expect_value(t, RoundedRadius(rect, -1), 0)
    radii: [4]f32 = RoundedRadii(rect, {100, 3, -2, 20})
    testing.expect_value(t, radii, [4]f32{20, 3, 0, 20})
}

@(test)
test_rounded_points_stay_inside_the_rectangle :: proc(t: ^testing.T) {
    rect: Rect = {10, 20, 100, 60}
    buffer: RoundedBuffer
    points: []Vec2 = RoundedPointsUniform(rect, 1, buffer[:])
    testing.expect(t, len(points) >= 8)
    for point in points {
        testing.expect(t, point.x >= rect.x - 0.01 && point.x <= rect.x + rect.z + 0.01)
        testing.expect(t, point.y >= rect.y - 0.01 && point.y <= rect.y + rect.w + 0.01)
    }
    // sharp: the four corners
    sharp: []Vec2 = RoundedPointsUniform(rect, 0, buffer[:])
    testing.expect_value(t, len(sharp), 8)                          // two points per corner, equal ones
    testing.expect_value(t, sharp[0], Vec2{10, 20})
}

@(private = "file")
navFrame :: proc(harness: ^Harness, body: proc(ctx: ^Context), direction: Maybe(Direction) = nil, activate: bool = false) {
    frame(harness, pointerAt({-100, -100}))
    if d, ok := direction.?; ok { UiNavigate(&harness.ctx, d) }
    if activate { UiActivate(&harness.ctx) }
    body(&harness.ctx)
    UiEnd(&harness.ctx)
}

@(private = "file")
navMenu :: proc(ctx: ^Context) {
    UiButton(ctx, "A")
    UiButton(ctx, "B")
    UiButton(ctx, "C")
}

@(test)
test_navigation_moves_to_the_nearest_widget_in_the_direction :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    navFrame(harness, navMenu)
    navFrame(harness, navMenu, .DOWN)                       // nothing was focused: the first one
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A"))
    navFrame(harness, navMenu, .DOWN)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("B"))
    navFrame(harness, navMenu, .DOWN)
    navFrame(harness, navMenu, .DOWN)                       // nothing under C: stays
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("C"))
    navFrame(harness, navMenu, .UP)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("B"))
    navFrame(harness, navMenu, .LEFT)                       // nothing on the left
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("B"))
}

@(test)
test_navigation_finds_the_widget_in_a_grid :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    grid :: proc(ctx: ^Context) {
        if UiRow(ctx) { UiButton(ctx, "A", {Fixed(60), {}}); UiButton(ctx, "B", {Fixed(60), {}}) }
        if UiRow(ctx) { UiButton(ctx, "C", {Fixed(60), {}}); UiButton(ctx, "D", {Fixed(60), {}}) }
    }
    navFrame(harness, grid)
    navFrame(harness, grid, .DOWN)
    navFrame(harness, grid, .RIGHT)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("B"))
    navFrame(harness, grid, .DOWN)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("D"))
    navFrame(harness, grid, .LEFT)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("C"))
    navFrame(harness, grid, .UP)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A"))
}

@(test)
test_navigation_links_and_blocks_override_the_nearest :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    menu :: proc(ctx: ^Context) {
        UiButton(ctx, "A")
        UiNavLink(ctx, .DOWN, UiId(ctx, "C"))               // jumps over B
        UiNavBlock(ctx, .UP)
        UiButton(ctx, "B")
        UiButton(ctx, "C")
    }
    navFrame(harness, menu)
    navFrame(harness, menu, .DOWN)
    navFrame(harness, menu, .UP)                            // blocked
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A"))
    navFrame(harness, menu, .DOWN)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("C"))
}

@(test)
test_activate_clicks_the_focused_widget_and_slider_takes_steps :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) clicks: int
    @(static) volume: f32
    clicks = 0
    volume = 0
    menu :: proc(ctx: ^Context) {
        if UiButton(ctx, "Go") { clicks += 1 }
        UiSlider(ctx, "Volume", &volume, 0, 100)
    }
    navFrame(harness, menu)
    navFrame(harness, menu, .DOWN)
    navFrame(harness, menu, activate = true)
    testing.expect_value(t, clicks, 1)
    navFrame(harness, menu, .DOWN)                          // on the slider
    navFrame(harness, menu, .RIGHT)
    navFrame(harness, menu)
    navFrame(harness, menu, .RIGHT)
    navFrame(harness, menu)
    testing.expect(t, near(volume, 10), "two steps of a twentieth")
    navFrame(harness, menu, .LEFT)
    navFrame(harness, menu)
    testing.expect(t, near(volume, 5))
    testing.expect(t, .FOCUSED in seenFocusFlag(harness))
}

@(private = "file")
seenFocusFlag :: proc(harness: ^Harness) -> Flags {
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .SLIDER { return command.info.flags }
    }
    return {}
}

@(test)
test_accept_opens_the_dropdown_on_the_chosen_option_and_cancel_closes_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [3]string = {"Low", "Medium", "High"}
    selected: int = 1
    @(static) shared_options: [3]string
    @(static) shared_selected: ^int
    shared_options = options
    shared_selected = &selected
    defer shared_selected = nil
    run :: proc(harness: ^Harness, actions: Actions) {
        input: Input = pointerAt({-100, -100})
        input.actions = actions
        frame(harness, input)
        UiDropdown(&harness.ctx, "Quality", shared_options[:], shared_selected)
        UiEnd(&harness.ctx)
    }
    run(harness, {})
    run(harness, {.DOWN})                                        // focuses the box
    box: Id = UiIdPath("Quality")
    testing.expect_value(t, UiFocused(&harness.ctx), box)
    run(harness, {.ACCEPT})
    popup: Id = IdFromString("popup", box)
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(1, popup))      // on the chosen option
    run(harness, {})
    run(harness, {.DOWN})
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(2, popup))
    run(harness, {.CANCEL})                                      // closes it, nothing is chosen, the focus is back on the box
    testing.expect_value(t, UiFocused(&harness.ctx), box)
    testing.expect_value(t, selected, 1)
    run(harness, {.ACCEPT})
    run(harness, {})
    run(harness, {.DOWN})
    run(harness, {.ACCEPT})                                      // chooses the option under the focus
    testing.expect_value(t, selected, 2)
    testing.expect_value(t, UiFocused(&harness.ctx), box)
}

@(private = "file")
actionFrame :: proc(harness: ^Harness, body: proc(ctx: ^Context), actions: Actions = {}) {
    input: Input = pointerAt({-100, -100})
    input.actions = actions
    frame(harness, input)
    body(&harness.ctx)
    UiEnd(&harness.ctx)
}

@(test)
test_focus_next_and_previous_wrap_around_and_home_end_jump :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    actionFrame(harness, navMenu)
    actionFrame(harness, navMenu, {.FOCUS_NEXT})                 // nothing focused: the first
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A"))
    actionFrame(harness, navMenu, {.FOCUS_NEXT})
    actionFrame(harness, navMenu, {.FOCUS_NEXT})
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("C"))
    actionFrame(harness, navMenu, {.FOCUS_NEXT})                 // around the end
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A"))
    actionFrame(harness, navMenu, {.FOCUS_PREV})                 // and back
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("C"))
    actionFrame(harness, navMenu, {.HOME})
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A"))
    actionFrame(harness, navMenu, {.END})
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("C"))
}

@(test)
test_cancel_is_taken_by_a_text_field_then_left_for_the_program :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) buffer: [8]u8
    @(static) length: int
    length = 0
    field :: proc(ctx: ^Context) { _, _ = UiTextField(ctx, "Name", buffer[:], &length) }
    actionFrame(harness, field)
    actionFrame(harness, field, {.DOWN})                         // the field has the focus
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("Name"))
    cancelled: bool
    frame(harness, Input{mouse_position = {-100, -100}, actions = {.CANCEL}})
    field(&harness.ctx)
    cancelled = UiCancelled(&harness.ctx)
    UiEnd(&harness.ctx)
    testing.expect(t, !cancelled, "the text field took it")
    testing.expect_value(t, UiFocused(&harness.ctx), Id(0))
    frame(harness, Input{mouse_position = {-100, -100}, actions = {.CANCEL}})
    field(&harness.ctx)
    cancelled = UiCancelled(&harness.ctx)
    UiEnd(&harness.ctx)
    testing.expect(t, cancelled, "nothing is left to take it: the program closes its dialog")
}

@(test)
test_keyboard_focus_scrolls_the_container_to_show_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    list :: proc(ctx: ^Context) {
        if UiScroll(ctx, "list", {Fixed(120), Fixed(100)}) {
            for i in 0 ..< 20 { UiButton(ctx, UiFormat(ctx, "Item %d##%d", i, i), {Grow(), {}}) }
        }
    }
    actionFrame(harness, list)
    actionFrame(harness, list, {.END})
    actionFrame(harness, list)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("list", "Item 19##19"))
    testing.expect(t, UiScrollGet(&harness.ctx, UiIdPath("list")) > 300, "the last item is shown")
    actionFrame(harness, list, {.PAGE_UP})
    actionFrame(harness, list)
    testing.expect(t, UiFocused(&harness.ctx) != UiIdPath("list", "Item 19##19") && UiFocused(&harness.ctx) != UiIdPath("list", "Item 18##18"))
    actionFrame(harness, list, {.HOME})
    actionFrame(harness, list)
    actionFrame(harness, list)
    testing.expect(t, UiScrollGet(&harness.ctx, UiIdPath("list")) < 10, "and back at the top (the first item shown with a margin)")
}

@(test)
test_every_widget_leaves_the_containers_balanced :: proc(t: ^testing.T) {
    storage: ^Storage(512, 512, 128, 4096) = new(Storage(512, 512, 128, 4096))
    defer free(storage)
    big: ^Context = new(Context)
    defer free(big)
    style: Style = makeStyle()
    UiInit(big, storage, testMeasure)
    seen = {}
    c: ^Context = big
    @(static) a: bool
    @(static) number: int
    @(static) real: f32
    @(static) color: [3]f32
    @(static) buffer: [8]u8
    @(static) length: int
    @(static) open: bool
    @(static) position: Vec2
    items: [2]string = {"x", "y"}
    values: [4]f32 = {0, 1, 0.5, 0.2}
    open = true
    checks: [32]string
    UiBegin(c, {}, 1.0 / 60, {400, 300}, &style)
    base: int = c.open_count
    count: int = 0
    check :: proc(t: ^testing.T, c: ^Context, base: int, name: string) {
        testing.expectf(t, c.open_count == base, "%s left %d containers open", name, c.open_count - base)
    }
    if UiCollapsing(c, "h") { UiLabel(c, "x") }
    check(t, c, base, "collapsing")
    if UiTreeNode(c, "n", true) { UiLabel(c, "x") }
    check(t, c, base, "tree")
    UiRadio(c, "r", &number, 1); check(t, c, base, "radio")
    UiSelectable(c, "s", true); check(t, c, base, "selectable")
    selected: int
    UiListBox(c, "l", items[:], &selected); check(t, c, base, "listbox")
    UiTabBar(c, "t", items[:], &selected); check(t, c, base, "tabs")
    UiArrowButton(c, "a", .LEFT, true); check(t, c, base, "arrow")
    UiDrag(c, "d", &real); check(t, c, base, "drag")
    UiDragInt(c, "di", &number); check(t, c, base, "drag int")
    UiSliderInt(c, "si", &number, 0, 3); check(t, c, base, "slider int")
    UiSliderAngle(c, "sa", &real); check(t, c, base, "slider angle")
    UiInputInt(c, "ii", &number); check(t, c, base, "input int")
    UiInputFloat(c, "if", &real); check(t, c, base, "input float")
    UiPlotLines(c, "p", values[:]); check(t, c, base, "plot")
    UiPlotHistogram(c, "ph", values[:]); check(t, c, base, "histogram")
    UiColorEdit3(c, "c", &color); check(t, c, base, "color edit")
    UiColorButton(c, "cb", color); check(t, c, base, "color button")
    UiLabelColored(c, "x", {255, 0, 0, 255}); check(t, c, base, "colored label")
    UiBullet(c, "b"); check(t, c, base, "bullet")
    UiLabelText(c, "n", "v"); check(t, c, base, "label text")
    UiSeparatorText(c, "s"); check(t, c, base, "separator text")
    UiButton(c, "tip"); UiTooltip(c, "x"); check(t, c, base, "tooltip")
    if UiMenuBar(c) {
        if UiMenu(c, "m") { UiMenuItem(c, "i"); if UiMenu(c, "sub") { UiMenuItem(c, "j") } }
    }
    check(t, c, base, "menus")
    if UiModal(c, "dlg", &open) { UiLabel(c, "x") }
    check(t, c, base, "modal")
    open = false
    if UiModal(c, "dlg2", &open) { UiLabel(c, "x") }
    check(t, c, base, "closed modal")
    if UiWindowTitled(c, "w", &position) { UiLabel(c, "x") }
    check(t, c, base, "window")
    _ = a; _ = checks; _ = count; _ = buffer; _ = length
    UiEnd(c)
    testing.expect_value(t, c.problems, Problems{})
}

@(test)
test_opening_a_header_at_the_bottom_shows_its_body :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    list :: proc(ctx: ^Context) {
        if UiScroll(ctx, "list", {Fixed(200), Fixed(120)}) {
            for i in 0 ..< 6 { UiButton(ctx, UiFormat(ctx, "Item %d##%d", i, i), {Grow(), {}}) }
            if UiCollapsing(ctx, "More") {
                for i in 0 ..< 4 { UiLabelf(ctx, "line %d", i) }
            }
        }
    }
    actionFrame(harness, list)
    actionFrame(harness, list, {.END})                           // the last widget: the header, at the bottom of the scroll
    actionFrame(harness, list)
    focused: Id = UiFocused(&harness.ctx)
    testing.expect_value(t, focused, UiIdPath("list", "More"))
    before: f32 = UiScrollGet(&harness.ctx, UiIdPath("list"))
    actionFrame(harness, list, {.ACCEPT})
    for _ in 0 ..< 4 { actionFrame(harness, list) }
    testing.expect(t, UiIsOpen(&harness.ctx, UiIdPath("list", "More")))
    after: f32 = UiScrollGet(&harness.ctx, UiIdPath("list"))
    testing.expect(t, after > before + 20, "the list scrolled down to show what the header opened")
    // the last line of the body is inside of the view
    body, found := UiElementRect(&harness.ctx, UiBodyId(UiIdPath("list", "More")))
    view, _ := UiElementRect(&harness.ctx, UiIdPath("list"))
    header, _ := UiElementRect(&harness.ctx, UiIdPath("list", "More"))
    testing.expect(t, found && body.y + 20 < view.y + view.w, "the body starts inside of the view, with room for lines")
    testing.expect(t, header.y >= view.y - 1, "and the header stays in view (the body is taller than the view)")
}

@(test)
test_a_disabled_scope_takes_no_pointer_and_no_focus :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    clicks: int
    body :: proc(ctx: ^Context, clicks: ^int, off: bool) {
        if UiDisabled(ctx, off) {
            if UiButton(ctx, "Go") { clicks^ += 1 }
        }
    }
    inputs: [4]Input = {pointerAt({-100, -100}), pointerAt({20, 12}), pointerAt({20, 12}, down = true, pressed = true), pointerAt({20, 12}, released = true)}
    for input in inputs {
        frame(harness, input)
        body(&harness.ctx, &clicks, true)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect_value(t, clicks, 0)
    testing.expect(t, .DISABLED in seen.last[.BUTTON].flags, "drawn disabled")
    testing.expect_value(t, UiCursor(&harness.ctx), Cursor.ARROW)
    // not focusable by navigation either
    harness.ctx.focus = 0
    testing.expect(t, !UiNavigate(&harness.ctx, .DOWN))
    // with the scope off it is a normal button again
    for input in inputs {
        frame(harness, input)
        body(&harness.ctx, &clicks, false)
        UiEnd(&harness.ctx)
    }
    testing.expect_value(t, clicks, 1)
    testing.expect_value(t, harness.ctx.disabled_depth, 0)
}

@(test)
test_double_click_and_cursor_and_usage :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    doubles: int
    clicked_names: int
    @(static) text: [8]u8
    @(static) length: int
    one :: proc(ctx: ^Context, doubles: ^int) {
        id: Id = UiId(ctx, "Go")
        _ = stateGet(ctx, id)
        interaction: Interaction = widgetBehavior(ctx, id)
        if interaction.double_clicked { doubles^ += 1 }
        ElementOpen(ctx, {id = id, layout = {size = {Fixed(100), Fixed(30)}}, hit = {.INTERACTIVE}, draw = {kind = .BUTTON}})
        ElementClose(ctx)
        _, _ = UiTextField(ctx, "Name", text[:], &length)
    }
    press :: proc(harness: ^Harness, doubles: ^int, input: Input) {
        frame(harness, input)
        one(&harness.ctx, doubles)
        UiEnd(&harness.ctx)
    }
    press(harness, &doubles, pointerAt({-100, -100}))
    press(harness, &doubles, pointerAt({20, 12}))
    press(harness, &doubles, pointerAt({20, 12}, down = true, pressed = true))
    press(harness, &doubles, pointerAt({20, 12}, released = true))
    press(harness, &doubles, pointerAt({20, 12}, down = true, pressed = true))        // the second press, a few frames later
    testing.expect_value(t, doubles, 1)
    // the text field gives the text cursor
    press(harness, &doubles, pointerAt({20, 45}))
    press(harness, &doubles, pointerAt({20, 45}))
    testing.expect_value(t, UiCursor(&harness.ctx), Cursor.TEXT)
    now, peak := UiUsage(&harness.ctx)
    testing.expect(t, now.elements >= 3 && peak.elements >= now.elements)
    testing.expect(t, peak.states >= 2)
    _ = clicked_names
}

@(test)
test_fades_are_frame_rate_independent_and_report_animating :: proc(t: ^testing.T) {
    // two frames of 1/120 s arrive where one of 1/60 s does
    one: f32 = animationStep(1.0 / 60, ANIMATION_RATE)
    two: f32 = 1 - (1 - animationStep(1.0 / 120, ANIMATION_RATE)) * (1 - animationStep(1.0 / 120, ANIMATION_RATE))
    testing.expect(t, abs(one - two) < 0.0001)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    hover: Input = pointerAt({20, 12})
    for i in 0 ..< 3 {
        frame(harness, pointerAt({-100, -100}))
        UiButton(&harness.ctx, "Go")
        UiEnd(&harness.ctx)
        _ = i
    }
    testing.expect(t, !UiAnimating(&harness.ctx), "nothing moves")
    frame(harness, hover)
    UiButton(&harness.ctx, "Go")
    UiEnd(&harness.ctx)
    frame(harness, hover)
    UiButton(&harness.ctx, "Go")
    UiEnd(&harness.ctx)
    testing.expect(t, UiAnimating(&harness.ctx), "the hover fade is on its way")
    for i in 0 ..< 120 {
        frame(harness, hover)
        UiButton(&harness.ctx, "Go")
        UiEnd(&harness.ctx)
        _ = i
    }
    testing.expect(t, !UiAnimating(&harness.ctx), "and it arrived")
}

@(test)
test_a_tooltip_stays_inside_of_the_right_edge :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    ctx: ^Context = &harness.ctx
    screen: Vec2 = {300, 200}
    shown: Rect
    for _ in 0 ..< 3 {
        frame(harness, {mouse_position = {250, 20}}, screen)
        if UiColumn(ctx, {padding = {left = 200, top = 10}}) {
            UiButton(ctx, "Delete", {Fixed(90), {}})
            UiTooltip(ctx, "a text that is too long for here")
        }
        UiEnd(ctx)
        for &element in ctx.elements[:ctx.element_count] { if element.decl.draw.name == "tooltip" { shown = element.rect } }
        UiRender(ctx)
    }
    testing.expect(t, shown.z > 50 && shown.x >= 0 && shown.x + shown.z <= screen.x && shown.y > 20)
}

@(test)
test_a_truncated_text_ends_in_dots_and_shows_itself_in_a_tooltip :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    // 8 px per character: 15 characters are 120 px, the box is 80 px (10 characters, 7 of the text and "...")
    label :: proc(ctx: ^Context) {
        if UiBox(ctx, {layout = {size = {Fixed(80), Fit()}}}) {
            UiLabelTruncated(ctx, "abcdefghijklmno")
        }
    }
    for i in 0 ..< 3 {
        frame(harness, pointerAt({10, 8}))
        label(&harness.ctx)
        UiEnd(&harness.ctx)
        _ = i
    }
    saw_tooltip: bool
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .LABEL {
            if .TRUNCATED in command.info.flags {
                testing.expect_value(t, command.info.text, "abcdefg...")
                testing.expect_value(t, command.info.name, "abcdefghijklmno")
            } else if command.info.text == "abcdefghijklmno" {
                saw_tooltip = true                              // the whole text in the tooltip
            }
        }
    }
    testing.expect(t, saw_tooltip, "the whole text is shown while the pointer is on it")
    // wide enough: the text as it is, no tooltip
    wide :: proc(ctx: ^Context) {
        if UiBox(ctx, {layout = {size = {Fixed(200), Fit()}}}) { UiLabelTruncated(ctx, "abcdefghijklmno") }
    }
    for i in 0 ..< 3 {
        frame(harness, pointerAt({10, 8}))
        wide(&harness.ctx)
        UiEnd(&harness.ctx)
        _ = i
    }
    count: int
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .LABEL {
            count += 1
            testing.expect(t, .TRUNCATED not_in command.info.flags)
        }
    }
    testing.expect_value(t, count, 1)
}

@(test)
test_tags_reach_the_style_and_nest :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    UiButton(&harness.ctx, "plain")
    if UiTagged(&harness.ctx, "danger") {
        UiButton(&harness.ctx, "delete")
        if UiTagged(&harness.ctx, "flat") { UiButton(&harness.ctx, "both") }
    }
    UiButton(&harness.ctx, "after")
    UiEnd(&harness.ctx)
    found: [4]bool
    for command in UiCommands(&harness.ctx) {
        if command.kind != .DRAW || command.info.kind != .BUTTON { continue }
        info: DrawInfo = command.info
        switch info.name {
        case "plain": found[0] = !DrawInfoHasTag(&info, "danger")
        case "delete": found[1] = DrawInfoHasTag(&info, "danger") && !DrawInfoHasTag(&info, "flat")
        case "both": found[2] = DrawInfoHasTag(&info, "danger") && DrawInfoHasTag(&info, "flat")
        case "after": found[3] = !DrawInfoHasTag(&info, "danger")
        }
    }
    testing.expect_value(t, found, [4]bool{true, true, true, true})
}

@(test)
test_shrink_priority_decides_who_gives_way_first :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    // a row of 200 with two containers of a text of 6 words (136 px each, a word is 16): both have to shrink 72 together, and the one with the higher
    // shrink number only after the other is at its minimum
    ElementOpen(&harness.ctx, {id = 10, layout = {size = {Fixed(200), Fixed(30)}, direction = .LEFT_TO_RIGHT}})
    ElementOpen(&harness.ctx, {id = 11, layout = {size = {{kind = .FIT, shrink = 1}, Fit()}}})
    TextOpen(&harness.ctx, "aa aa aa aa aa aa", {wrap = .WORDS})
    ElementClose(&harness.ctx)
    ElementOpen(&harness.ctx, {id = 12, layout = {size = {{kind = .FIT, shrink = 0}, Fit()}}})
    TextOpen(&harness.ctx, "aa aa aa aa aa aa", {wrap = .WORDS})
    ElementClose(&harness.ctx)
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)
    keeps, _ := UiElementRect(&harness.ctx, 11)
    gives, _ := UiElementRect(&harness.ctx, 12)
    testing.expect(t, near(gives.z, 64), "the element with the lower number shrank until the row fits (136 - 72)")
    testing.expect(t, near(keeps.z, 136), "the one with the higher number kept its size")
}

@(test)
test_drag_and_drop_moves_a_payload_between_widgets :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) dropped_value: int
    @(static) dragging_seen: bool
    dropped_value = -1
    dragging_seen = false
    build :: proc(ctx: ^Context) {
        ElementOpen(ctx, {layout = {direction = .LEFT_TO_RIGHT, gap = 20}})
        UiButton(ctx, "Item", {Fixed(80), Fixed(30)})
        item: int = 42
        if UiDragSourceValue(ctx, "item", &item) { dragging_seen = true }
        UiButton(ctx, "Slot", {Fixed(80), Fixed(30)})
        if payload, dropped := UiDropTarget(ctx, "item"); dropped { dropped_value = (^int)(raw_data(payload))^ }
        UiButton(ctx, "Other", {Fixed(80), Fixed(30)})
        if _, dropped := UiDropTarget(ctx, "something else"); dropped { dropped_value = -2 }      // another kind: never
        ElementClose(ctx)
    }
    inputs: [8]Input = {
        pointerAt({-100, -100}),
        pointerAt({20, 12}),
        pointerAt({20, 12}, down = true, pressed = true),
        pointerAt({40, 12}, down = true),                           // 20 px away: the drag starts
        pointerAt({120, 12}, down = true),                          // over the slot
        pointerAt({120, 12}, released = true),                      // let go: dropped
        pointerAt({120, 12}),
        pointerAt({120, 12}),
    }
    for input in inputs {
        frame(harness, input)
        build(&harness.ctx)
        UiEnd(&harness.ctx)
    }
    testing.expect(t, dragging_seen, "the source knew it was dragged")
    testing.expect_value(t, dropped_value, 42)
    _, still_dragging := UiDragging(&harness.ctx)
    testing.expect(t, !still_dragging, "the drag ended with the button")
}

@(test)
test_focus_returns_to_the_remembered_widget_of_a_window :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    two_windows :: proc(ctx: ^Context) {
        if UiWindow(ctx, "A", {0, 0}, {Fixed(100), {}}) {
            UiButton(ctx, "a1")
            UiButton(ctx, "a2")
        }
        if UiWindow(ctx, "B", {200, 0}, {Fixed(100), {}}) {
            UiButton(ctx, "b1")
            UiButton(ctx, "b2")
        }
    }
    actionFrame(harness, two_windows)
    actionFrame(harness, two_windows, {.FOCUS_NEXT})            // a1
    actionFrame(harness, two_windows, {.FOCUS_NEXT})            // a2
    actionFrame(harness, two_windows, {.FOCUS_NEXT})            // b1: the first of window B (nothing remembered there)
    actionFrame(harness, two_windows, {.FOCUS_NEXT})            // b2
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("B", "b2"))
    actionFrame(harness, two_windows, {.FOCUS_NEXT})            // around the end: window A again, at the widget that had the focus there: a2
    actionFrame(harness, two_windows)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A", "a2"))
    actionFrame(harness, two_windows, {.FOCUS_PREV})            // a1
    actionFrame(harness, two_windows, {.FOCUS_PREV})            // around the start into window B, at its b2 (the last widget that had the focus there)
    actionFrame(harness, two_windows)
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("B", "b2"))
    UiFocusRoot(&harness.ctx, UiIdPath("A"))
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("A", "a1"))     // window A: where its focus was last
}

// ------------------------------------------------------------------------------------------------------------------------
// Resizing: UiSplit (two sections and the handle between them) and the window that is resized by its edges

@(private = "file")
ResizeCase :: struct {
    vertical: bool,
    mode: int,                  // 0 a normal split, 1 only the second section, 2 only the first, 3 neither, 4 the first twice, 5 a section outside of a split, 6 a three way split
    width: f32,                 // of the container
    owned: bool,                // a window whose position and size the program keeps
    win_position: Vec2,
    win_size: Vec2,
}

@(private = "file")
caseOf :: proc(ctx: ^Context) -> ^ResizeCase {
    return cast(^ResizeCase)ctx.user
}

@(private = "file")
box :: proc(ctx: ^Context, name: string, size: Size, direction: LayoutDirection = .TOP_TO_BOTTOM) {
    id: Id = UiId(ctx, name)
    _ = stateGet(ctx, id)
    ElementOpen(ctx, {id = id, layout = {size = size, direction = direction}})
}

@(private = "file")
splitBody :: proc(ctx: ^Context) {
    state: ^ResizeCase = caseOf(ctx)
    direction: SplitDirection = .VERTICAL if state.vertical else .HORIZONTAL
    box(ctx, "area", {Fixed(state.width), Fixed(200)})
    switch state.mode {
    case 0:
        if UiSplit(ctx, "split", direction, 0.4, {}, 40, 30) {
            if UiSplitFirst(ctx) { UiButton(ctx, "a", {Grow(), Grow()}) }
            if UiSplitSecond(ctx) { UiButton(ctx, "b", {Grow(), Grow()}) }
        }
    case 1:
        if UiSplit(ctx, "split", direction, 0.4, {}, 40, 30) {
            if UiSplitSecond(ctx) { UiButton(ctx, "b", {Grow(), Grow()}) }
        }
    case 2:
        if UiSplit(ctx, "split", direction, 0.4, {}, 40, 30) {
            if UiSplitFirst(ctx) { UiButton(ctx, "a", {Grow(), Grow()}) }
        }
    case 3:
        if UiSplit(ctx, "split", direction, 0.4, {}, 40, 30) {}
    case 4:
        if UiSplit(ctx, "split", direction, 0.4, {}, 40, 30) {
            if UiSplitFirst(ctx) { UiButton(ctx, "a", {Grow(), Grow()}) }
            if UiSplitFirst(ctx) { UiButton(ctx, "again", {Grow(), Grow()}) }
            if UiSplitSecond(ctx) { UiButton(ctx, "b", {Grow(), Grow()}) }
        }
    case 5:
        if UiSplitFirst(ctx) { UiButton(ctx, "alone", {Grow(), Grow()}) }
    case 8:
        // a start size in pixels
        if UiSplit(ctx, "split", direction, 0.5, {}, 40, 30, 100) {
            if UiSplitFirst(ctx) { UiButton(ctx, "a", {Grow(), Grow()}) }
            if UiSplitSecond(ctx) { UiButton(ctx, "b", {Grow(), Grow()}) }
        }
    case 7:
        // content wider than its section: the sections still add up to the container
        if UiSplit(ctx, "split", direction, 0.9, {}, 40, 30) {
            if UiSplitFirst(ctx) { UiButton(ctx, "a", {Grow(), Grow()}) }
            if UiSplitSecond(ctx) {
                UiButton(ctx, "b", {Grow(), Grow()})
                ElementOpen(ctx, {layout = {size = {Fixed(500), Fixed(10)}}})       // wider than the section
                ElementClose(ctx)
            }
        }
    case 6:
        // the second section is split again: three sections side by side
        if UiSplit(ctx, "split", direction, 0.3, {}, 40, 40) {
            if UiSplitFirst(ctx) { UiButton(ctx, "a", {Grow(), Grow()}) }
            if UiSplitSecond(ctx) {
                if UiSplit(ctx, "inner", direction, 0.5, {}, 40, 40) {
                    if UiSplitFirst(ctx) { UiButton(ctx, "b", {Grow(), Grow()}) }
                    if UiSplitSecond(ctx) { UiButton(ctx, "c", {Grow(), Grow()}) }
                }
            }
        }
    }
    ElementClose(ctx)
}

@(private = "file")
dragFrames :: proc(harness: ^Harness, body: proc(ctx: ^Context), from: Vec2, to: Vec2) {
    frame(harness, pointerAt(from)); body(&harness.ctx); UiEnd(&harness.ctx)
    frame(harness, pointerAt(from, true, true)); body(&harness.ctx); UiEnd(&harness.ctx)
    for step in 1 ..= 6 {
        frame(harness, pointerAt(from + (to - from) * (f32(step) / 6), true)); body(&harness.ctx); UiEnd(&harness.ctx)
    }
    frame(harness, pointerAt(to, false, false, true)); body(&harness.ctx); UiEnd(&harness.ctx)
    frame(harness, pointerAt({-100, -100})); body(&harness.ctx); UiEnd(&harness.ctx)
}

@(private = "file")
rectOf :: proc(harness: ^Harness, path: ..string) -> Rect {
    rect, _ := UiElementRect(&harness.ctx, UiIdPath(..path))
    return rect
}

@(private = "file")
handleOf :: proc(harness: ^Harness, path: ..string) -> Rect {
    rect, _ := UiElementRect(&harness.ctx, IdFromString("handle", UiIdPath(..path)))
    return rect
}

@(test)
test_a_split_keeps_its_proportion_and_the_handle_moves_the_border :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    cs: ResizeCase = {width = 300}
    harness.ctx.user = &cs
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    a: Rect = rectOf(harness, "area", "split", "a")
    b: Rect = rectOf(harness, "area", "split", "b")
    handle: Rect = handleOf(harness, "area", "split")
    testing.expect(t, near(a.z, 120), "the first section has its part (0.4 of 300) from the very first frames")
    testing.expect(t, near(handle.x, 120) && near(handle.z, 6), "the handle sits right after it")
    testing.expect(t, near(b.x, 126) && near(b.z, 174), "the second takes the rest")

    // the pointer moves the border by what it moved
    dragFrames(harness, splitBody, RectCenter(handle), RectCenter(handle) + {50, 0})
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 170))
    testing.expect(t, near(rectOf(harness, "area", "split", "b").z, 124))

    // the container gets bigger and smaller: the proportion stays, the sections never go below their minimum
    cs.width = 600
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 600 * 170.0 / 300), "twice the container, twice the section")
    cs.width = 100
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    a = rectOf(harness, "area", "split", "a")
    b = rectOf(harness, "area", "split", "b")
    testing.expect(t, a.z >= 40 - 0.01 && b.z >= 30 - 0.01, "both keep their minimum")
    cs.width = 300
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 170), "and the proportion was not lost when the container was small")

    // pushed past the limits: the border stops where a section keeps its minimum, and follows the pointer again from there
    handle = handleOf(harness, "area", "split")
    dragFrames(harness, splitBody, RectCenter(handle), RectCenter(handle) + {500, 0})
    testing.expect(t, near(rectOf(harness, "area", "split", "b").z, 30), "the second keeps its minimum")
    handle = handleOf(harness, "area", "split")
    dragFrames(harness, splitBody, RectCenter(handle), RectCenter(handle) - {500, 0})
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 40), "the first keeps its minimum")
    handle = handleOf(harness, "area", "split")
    dragFrames(harness, splitBody, RectCenter(handle), RectCenter(handle) + {20, 0})
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 60), "it comes back with the pointer, not from where the pointer went")

    // the ratio can be read and set
    split: Id = UiIdPath("area", "split")
    testing.expect(t, near(UiSplitRatio(&harness.ctx, split), 60.0 / 300))
    UiSplitSetRatio(&harness.ctx, split, 0.5)
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 150))

    // the keyboard: the handle has the focus after a press, an arrow key is a step
    handle = handleOf(harness, "area", "split")
    dragFrames(harness, splitBody, RectCenter(handle), RectCenter(handle))
    before: f32 = rectOf(harness, "area", "split", "a").z
    actionFrame(harness, splitBody, {.RIGHT})
    actionFrame(harness, splitBody)
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, before + SPLITTER_KEY_STEP), "an arrow key moves the border by a step")
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_a_split_of_stacked_sections_moves_up_and_down :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    cs: ResizeCase = {width = 300, vertical = true}
    harness.ctx.user = &cs
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    handle: Rect = handleOf(harness, "area", "split")
    testing.expect(t, near(handle.y, 80) && near(handle.w, 6) && near(handle.z, 300), "a bar across the container, after 0.4 of the 200 high container")
    dragFrames(harness, splitBody, RectCenter(handle), RectCenter(handle) + {0, 40})
    testing.expect(t, near(rectOf(harness, "area", "split", "a").w, 120))
    testing.expect(t, near(rectOf(harness, "area", "split", "b").w, 200 - 120 - 6))
    actionFrame(harness, splitBody, {.UP})
    actionFrame(harness, splitBody)
    testing.expect(t, near(rectOf(harness, "area", "split", "a").w, 120 - SPLITTER_KEY_STEP), "up and down move the border of stacked sections")
}

@(test)
test_a_split_stays_right_when_it_is_used_wrongly :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    cs: ResizeCase = {width = 300}
    harness.ctx.user = &cs
    // the first section left out: an empty one is made, the handle and the second are where they should be
    cs.mode = 1
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(handleOf(harness, "area", "split").x, 120), "the handle is after an empty first section")
    testing.expect(t, near(rectOf(harness, "area", "split", "b").x, 126))
    testing.expect_value(t, harness.ctx.problems, Problems{})
    // the second left out
    cs.mode = 2
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(handleOf(harness, "area", "split").x, 120) && near(rectOf(harness, "area", "split", "a").z, 120))
    testing.expect_value(t, harness.ctx.problems, Problems{})
    // both left out
    cs.mode = 3
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(handleOf(harness, "area", "split").x, 120) && near(handleOf(harness, "area", "split").z, 6))
    testing.expect_value(t, harness.ctx.problems, Problems{})
    // a third section: drawn in a plain box, and told
    cs.mode = 4
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, SPLIT_MISUSE_IS_SET(&harness.ctx))
    testing.expect(t, near(rectOf(harness, "area", "split", "b").z, 174), "the real second section is where it should be")
    _, again := UiElementRect(&harness.ctx, UiIdPath("area", "split", "again"))
    testing.expect(t, again, "what was declared in the extra section is still there")
    // a section outside of a split
    cs.mode = 5
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, SPLIT_MISUSE_IS_SET(&harness.ctx))
    _, alone := UiElementRect(&harness.ctx, UiIdPath("area", "alone"))
    testing.expect(t, alone)
}

@(private = "file")
SPLIT_MISUSE_IS_SET :: proc(ctx: ^Context) -> bool {
    return .SPLIT_MISUSE in ctx.problems
}

@(test)
test_a_split_can_start_with_a_size_in_pixels :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    cs: ResizeCase = {width = 300, mode = 8}
    harness.ctx.user = &cs
    actionFrame(harness, splitBody)
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 100), "the pixels are right in the very first frame")
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 100), "and after it became a proportion")
    testing.expect(t, near(UiSplitRatio(&harness.ctx, UiIdPath("area", "split")), 100.0 / 300))
    cs.width = 600
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 200), "from then on it is a proportion of the container")
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_content_wider_than_its_section_does_not_push_the_border :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    cs: ResizeCase = {width = 300, mode = 7}
    harness.ctx.user = &cs
    for _ in 0 ..< 4 { actionFrame(harness, splitBody) }
    handle: Rect = handleOf(harness, "area", "split")
    area: Rect = rectOf(harness, "area")
    testing.expect(t, near(handle.x + handle.z, area.x + area.z - 30), "the border stops where the second section keeps its minimum")
    testing.expect(t, near(rectOf(harness, "area", "split", "b").z, 30), "the second section is as wide as the room says, not as its content")
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_splits_inside_of_splits_make_three_sections :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    cs: ResizeCase = {width = 300, mode = 6}
    harness.ctx.user = &cs
    for _ in 0 ..< 3 { actionFrame(harness, splitBody) }
    a: Rect = rectOf(harness, "area", "split", "a")
    b: Rect = rectOf(harness, "area", "split", "inner", "b")
    c: Rect = rectOf(harness, "area", "split", "inner", "c")
    testing.expect(t, near(a.z, 90), "0.3 of 300")
    testing.expect(t, near(b.x, 96) && near(b.z + c.z + SPLITTER_THICKNESS, 204), "the rest of the container is split again")
    // the outer handle moves, the inner one is carried along and keeps its proportion
    outer: Rect = handleOf(harness, "area", "split")
    dragFrames(harness, splitBody, RectCenter(outer), RectCenter(outer) + {30, 0})
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 120))
    inner_before: f32 = UiSplitRatio(&harness.ctx, UiIdPath("area", "split", "inner"))
    testing.expect(t, near(inner_before, 0.5), "the inner split did not change")
    inner: Rect = handleOf(harness, "area", "split", "inner")
    dragFrames(harness, splitBody, RectCenter(inner), RectCenter(inner) + {20, 0})
    testing.expect(t, near(rectOf(harness, "area", "split", "a").z, 120), "the outer split did not change")
    testing.expect(t, UiSplitRatio(&harness.ctx, UiIdPath("area", "split", "inner")) > 0.5)
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(private = "file")
windowBody :: proc(ctx: ^Context) {
    state: ^ResizeCase = caseOf(ctx)
    if state.owned {
        if UiWindowResizable(ctx, "win", &state.win_position, &state.win_size, {100, 80}, {400, 0}) {
            UiButton(ctx, "fill", {Grow(), Grow()})
        }
    } else {
        if UiWindowResizable(ctx, "win", nil, nil, {100, 80}, {400, 0}, {}, 0, {40, 30}, {200, 150}) {
            UiButton(ctx, "fill", {Grow(), Grow()})
        }
    }
}

@(private = "file")
windowPosition :: proc(harness: ^Harness, cs: ^ResizeCase) -> Vec2 {
    return cs.win_position if cs.owned else UiWindowPosition(&harness.ctx, "win")
}

@(private = "file")
windowSize :: proc(harness: ^Harness, cs: ^ResizeCase) -> Vec2 {
    return cs.win_size if cs.owned else UiWindowSize(&harness.ctx, "win")
}

@(private = "file")
resizeWindowCase :: proc(t: ^testing.T, owned: bool) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    cs: ResizeCase = {owned = owned, win_position = {40, 30}, win_size = {200, 150}}
    harness.ctx.user = &cs
    for _ in 0 ..< 3 { actionFrame(harness, windowBody) }
    window: Id = UiIdPath("win")
    corner, found := UiElementRect(&harness.ctx, IdFromString("grip.bottom_right", window))
    testing.expect(t, found)
    testing.expect(t, near(corner.x + corner.z, 240) && near(corner.y + corner.w, 180), "the corner grip is in the corner of the window")

    dragFrames(harness, windowBody, RectCenter(corner), RectCenter(corner) + {40, 30})
    testing.expect(t, near(windowSize(harness, &cs).x, 240) && near(windowSize(harness, &cs).y, 180), "the corner took both sizes")
    testing.expect(t, near(windowPosition(harness, &cs).x, 40) && near(windowPosition(harness, &cs).y, 30), "the top left stays")
    button, _ := UiElementRect(&harness.ctx, UiIdPath("win", "fill"))
    testing.expect(t, button.z > 200, "what is Grow() inside took the room")

    // the right edge cannot take it past the largest width, the smallest stops at min_size
    right, _ := UiElementRect(&harness.ctx, IdFromString("grip.right", window))
    dragFrames(harness, windowBody, RectCenter(right), RectCenter(right) + {300, 0})
    testing.expect(t, near(windowSize(harness, &cs).x, 400), "the largest width")
    right, _ = UiElementRect(&harness.ctx, IdFromString("grip.right", window))
    dragFrames(harness, windowBody, RectCenter(right), RectCenter(right) - {900, 0})
    testing.expect(t, near(windowSize(harness, &cs).x, 100), "the smallest width")
    testing.expect(t, near(windowPosition(harness, &cs).x, 40), "the right edge never moves the left one")

    // the left edge moves the position by what the size lost: the right edge stays
    right_edge: f32 = windowPosition(harness, &cs).x + windowSize(harness, &cs).x
    left, _ := UiElementRect(&harness.ctx, IdFromString("grip.left", window))
    dragFrames(harness, windowBody, RectCenter(left), RectCenter(left) - {30, 0})
    testing.expect(t, near(windowSize(harness, &cs).x, 130) && near(windowPosition(harness, &cs).x, 10), "the left edge grew the window to the left")
    testing.expect(t, near(windowPosition(harness, &cs).x + windowSize(harness, &cs).x, right_edge), "and the right edge is where it was")

    // the top edge stops at the top of the screen
    top, _ := UiElementRect(&harness.ctx, IdFromString("grip.top", window))
    bottom_edge: f32 = windowPosition(harness, &cs).y + windowSize(harness, &cs).y
    dragFrames(harness, windowBody, RectCenter(top), RectCenter(top) - {0, 500})
    testing.expect(t, near(windowPosition(harness, &cs).y, 0), "not above the screen")
    testing.expect(t, near(windowPosition(harness, &cs).y + windowSize(harness, &cs).y, bottom_edge), "the bottom edge stays")

    // the title bar drags the window and does not change its size; it cannot be dragged off the screen
    size_before: Vec2 = windowSize(harness, &cs)
    title, _ := UiElementRect(&harness.ctx, IdFromString("title", window))
    dragFrames(harness, windowBody, RectCenter(title) + {0, 4}, RectCenter(title) + {30, 44})
    testing.expect(t, near(windowSize(harness, &cs).x, size_before.x) && near(windowSize(harness, &cs).y, size_before.y))
    title, _ = UiElementRect(&harness.ctx, IdFromString("title", window))
    dragFrames(harness, windowBody, RectCenter(title), RectCenter(title) + {2000, 2000})
    testing.expect(t, windowPosition(harness, &cs).x <= 400 - WINDOW_KEEP_VISIBLE + 0.01, "a part of the title bar stays on the screen at the right")
    testing.expect(t, windowPosition(harness, &cs).y <= 300 - 28 + 0.01, "and at the bottom")
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_a_window_that_keeps_its_own_position_and_size_is_resized_by_its_corner_and_edges :: proc(t: ^testing.T) {
    resizeWindowCase(t, false)
}

@(test)
test_a_window_whose_position_and_size_the_program_keeps_is_resized_the_same :: proc(t: ^testing.T) {
    resizeWindowCase(t, true)
}

@(private = "file")
hugeWindow :: proc(ctx: ^Context) {
    if UiWindowResizable(ctx, "huge", nil, nil, {100, 80}, {}, {}, 0, {-500, 900}, {3000, 2000}) {}
}

@(test)
test_a_window_is_pulled_back_when_it_does_not_fit_the_screen :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    actionFrame(harness, hugeWindow)
    actionFrame(harness, hugeWindow)
    size: Vec2 = UiWindowSize(&harness.ctx, "huge")
    testing.expect(t, near(size.x, 400) && near(size.y, 300), "not bigger than the screen")
    position: Vec2 = UiWindowPosition(&harness.ctx, "huge")
    testing.expect(t, position.x >= 80 - size.x - 0.01 && position.x <= 320.01 && position.y >= 0 && position.y <= 300 - 28 + 0.01, "its title bar is on the screen")
    // the screen shrinks: the window follows
    UiBegin(&harness.ctx, {}, 1.0 / 60, {200, 150}, &harness.style)
    hugeWindow(&harness.ctx)
    UiEnd(&harness.ctx)
    testing.expect(t, near(UiWindowSize(&harness.ctx, "huge").x, 200) && near(UiWindowSize(&harness.ctx, "huge").y, 150))
}

@(test)
test_an_absolute_child_is_out_of_the_flow_and_at_its_offset :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ElementOpen(&harness.ctx, {id = 10, layout = {padding = PaddingAll(5), gap = 3}})
    ElementOpen(&harness.ctx, {id = 11, layout = {size = {Fixed(40), Fixed(20)}}})
    ElementClose(&harness.ctx)
    // between two children of the flow: neither the gap nor the size of the parent knows it
    ElementOpen(&harness.ctx, {id = 12, layout = {size = {Fixed(300), Fixed(200)}}, absolute = {enabled = true, offset = {7, 9}}})
    ElementOpen(&harness.ctx, {id = 13, layout = {size = {Fixed(10), Fixed(10)}}})       // and it has children of its own
    ElementClose(&harness.ctx)
    ElementClose(&harness.ctx)
    ElementOpen(&harness.ctx, {id = 14, layout = {size = {Fixed(60), Fixed(10)}}})
    ElementClose(&harness.ctx)
    // grows to the size of the parent
    ElementOpen(&harness.ctx, {id = 15, layout = {size = {Grow(), Grow()}}, absolute = {enabled = true}})
    ElementClose(&harness.ctx)
    ElementClose(&harness.ctx)
    UiEnd(&harness.ctx)

    outer, _ := UiElementRect(&harness.ctx, 10)
    testing.expect_value(t, outer, Rect{0, 0, 70, 43})                  // as without the absolute children
    second, _ := UiElementRect(&harness.ctx, 14)
    testing.expect_value(t, second, Rect{5, 28, 60, 10})               // placed right after the first: no gap for the absolute one
    absolute, _ := UiElementRect(&harness.ctx, 12)
    testing.expect_value(t, absolute, Rect{7, 9, 300, 200})            // from the corner of the parent, the padding is not added, it may be bigger
    inner, _ := UiElementRect(&harness.ctx, 13)
    testing.expect_value(t, inner, Rect{7, 9, 10, 10})                 // its own children follow it
    grown, _ := UiElementRect(&harness.ctx, 15)
    testing.expect_value(t, grown, Rect{0, 0, 70, 43})
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(private = "file")
scrollFrame :: proc(harness: ^Harness, input: Input) {
    frame(harness, input)
    if UiScroll(&harness.ctx, "List", {Fixed(100), Fixed(100)}) {
        for _ in 0 ..< 20 { UiLabel(&harness.ctx, "item") }
    }
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(test)
test_the_scrollbar_is_dragged_by_its_thumb :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    for _ in 0 ..< 3 { scrollFrame(harness, pointerAt({95, 5})) }
    testing.expect_value(t, UiScrollGet(&harness.ctx, UiIdPath("List")), 0)
    scrollFrame(harness, pointerAt({95, 5}, true, true))
    // the pointer goes down the track: the content follows, the thumb stays under the pointer
    for y in 10 ..= 40 { scrollFrame(harness, pointerAt({95, f32(y)}, true)) }
    middle: f32 = UiScrollGet(&harness.ctx, UiIdPath("List"))
    testing.expect(t, middle > 50, "the content moved")
    scrollFrame(harness, pointerAt({95, 40}, false, false, true))
    held: f32 = UiScrollGet(&harness.ctx, UiIdPath("List"))
    testing.expect_value(t, held, middle)                       // letting go keeps it
    // all the way down, and past the end of the track
    scrollFrame(harness, pointerAt({95, 40}, true, true))
    for y in 41 ..= 140 { scrollFrame(harness, pointerAt({95, f32(y)}, true)) }
    scrollFrame(harness, pointerAt({95, 140}, false, false, true))
    end: f32 = UiScrollGet(&harness.ctx, UiIdPath("List"))
    scrollFrame(harness, pointerAt({95, 40}))
    testing.expect(t, end > middle, "the end of the track is the end of the content")
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("List"))
    testing.expect(t, abs(end - (state.content_size.y - state.rect.w)) < 0.5)
}

@(private = "file")
zoomFrame :: proc(harness: ^Harness, input: Input) {
    frame(harness, input)
    ctx: ^Context = &harness.ctx
    ElementOpen(ctx, {id = 9, layout = {padding = {20, 0, 30, 0}}})
    ElementOpen(ctx, {id = 10, layout = {size = {Fixed(200), Fixed(100)}}, zoom = 2, clip = {horizontal = true, vertical = true, cut = true}})
    ElementOpen(ctx, {id = 11, layout = {size = {Fixed(30), Fixed(20)}}, absolute = {enabled = true, offset = {10, 10}}, hit = {.INTERACTIVE}, draw = {kind = .BUTTON}})
    ElementClose(ctx)
    ElementOpen(ctx, {id = 12, layout = {size = {Grow(), Grow()}}})
    ElementClose(ctx)
    ElementClose(ctx)
    ElementClose(ctx)
    UiEnd(ctx)
}

@(test)
test_a_zoomed_container_lays_out_in_logical_units_and_is_shown_bigger :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    for _ in 0 ..< 2 { zoomFrame(harness, pointerAt({-5, -5})) }
    container, _ := UiElementRect(&harness.ctx, 10)
    testing.expect_value(t, container, Rect{20, 30, 200, 100})          // the container itself is not zoomed
    button, _ := UiElementRect(&harness.ctx, 11)
    testing.expect_value(t, button, Rect{40, 50, 60, 40})               // 10 logical units from its corner, twice as big
    grown, _ := UiElementRect(&harness.ctx, 12)
    testing.expect_value(t, grown, Rect{20, 30, 200, 100})              // it grew to the logical size (100 x 50), shown twice as big: all of the container
    // the pointer finds it where it is shown
    zoomFrame(harness, pointerAt({50, 60}))
    testing.expect_value(t, harness.ctx.hover, Id(11))
    zoomFrame(harness, pointerAt({35, 60}))                              // 15 logical units: left of it
    testing.expect_value(t, harness.ctx.hover, Id(0))
    // the commands: the zoom is announced with its origin and factor, the draw is in logical units, the clip is the container
    zoom_begin, zoom_end, draw: int
    draw_rect: Rect
    for command in UiCommands(&harness.ctx) {
        #partial switch command.kind {
        case .ZOOM_BEGIN:
            zoom_begin += 1
            testing.expect_value(t, command.info.rect, Rect{20, 30, 2, 0})
        case .ZOOM_END: zoom_end += 1
        case .DRAW:
            draw += 1
            draw_rect = command.info.rect
        }
    }
    testing.expect(t, zoom_begin == 1 && zoom_end == 1 && draw == 1)
    testing.expect_value(t, draw_rect, Rect{30, 40, 30, 20})             // logical: corner of the container plus 10, the size it was declared with
}

@(private = "file")
fieldFrame :: proc(harness: ^Harness, input: Input, buffer: []u8, length: ^int) -> bool {
    frame(harness, input)
    changed, _ := UiTextField(&harness.ctx, "Field", buffer, length, {Fixed(200), Fixed(28)})
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

@(private = "file")
fieldText :: proc(buffer: []u8, length: int) -> string {
    return string(buffer[:length])
}

@(test)
test_a_text_field_selects_copies_cuts_and_pastes :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [32]u8
    length: int
    // the field is focused by a click, then "hello world" is typed
    for _ in 0 ..< 2 { fieldFrame(harness, pointerAt({20, 10}), buffer[:], &length) }
    fieldFrame(harness, pointerAt({20, 10}, true, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({20, 10}, false, false, true), buffer[:], &length)
    typing: Input = pointerAt({20, 10})
    copy(typing.text[:], "hello world")
    typing.text_count = 11
    fieldFrame(harness, typing, buffer[:], &length)
    testing.expect_value(t, fieldText(buffer[:], length), "hello world")

    // shift + left: the selection grows from the cursor; ctrl + shift + left: by a word
    shift_left: Input = pointerAt({20, 10})
    shift_left.modifiers = {.SHIFT, .CTRL}
    shift_left.keys = {.LEFT}
    shift_left.actions = {.TEXT_WORD_LEFT}
    fieldFrame(harness, shift_left, buffer[:], &length)
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Field"))
    testing.expect_value(t, state.cursor, 6)                            // the start of "world"
    testing.expect_value(t, state.anchor, 11)
    // copy it, then type over it: the selection is replaced
    copy_input: Input = pointerAt({20, 10})
    copy_input.actions = {.COPY}
    fieldFrame(harness, copy_input, buffer[:], &length)
    replacement: Input = pointerAt({20, 10})
    copy(replacement.text[:], "there")
    replacement.text_count = 5
    fieldFrame(harness, replacement, buffer[:], &length)
    testing.expect_value(t, fieldText(buffer[:], length), "hello there")
    // select all, cut: the field is empty, the clipboard has it
    select_all: Input = pointerAt({20, 10})
    select_all.actions = {.SELECT_ALL, .CUT}
    fieldFrame(harness, select_all, buffer[:], &length)
    testing.expect_value(t, length, 0)
    clipboard: [32]u8
    count: int = UiClipboardGet(&harness.ctx, clipboard[:])
    testing.expect_value(t, string(clipboard[:count]), "hello there")
    // paste twice
    paste: Input = pointerAt({20, 10})
    paste.actions = {.PASTE}
    fieldFrame(harness, paste, buffer[:], &length)
    fieldFrame(harness, paste, buffer[:], &length)
    testing.expect_value(t, fieldText(buffer[:], length), "hello therehello there")
    // the buffer is full at 32 bytes: a paste that does not fit is cut, never in the middle of a rune
    for _ in 0 ..< 3 { fieldFrame(harness, paste, buffer[:], &length) }
    testing.expect_value(t, length, 32)
}

@(test)
test_a_text_field_moves_by_words_and_deletes_the_selection_with_the_keys :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [32]u8
    text: string = "one two  three"
    copy(buffer[:], text)
    length: int = len(text)
    for _ in 0 ..< 2 { fieldFrame(harness, pointerAt({500, 10}), buffer[:], &length) }
    // the focus comes with a press on the field
    fieldFrame(harness, pointerAt({195, 10}, true, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({195, 10}, false, false, true), buffer[:], &length)
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Field"))
    testing.expect_value(t, state.cursor, length)
    ctrl_left: Input = pointerAt({500, 10})
    ctrl_left.modifiers = {.CTRL}
    ctrl_left.keys = {.LEFT}
    ctrl_left.actions = {.TEXT_WORD_LEFT}
    fieldFrame(harness, ctrl_left, buffer[:], &length)
    testing.expect_value(t, state.cursor, 9)                            // before "three"
    fieldFrame(harness, ctrl_left, buffer[:], &length)
    testing.expect_value(t, state.cursor, 4)                            // before "two"
    // ctrl + backspace: the word before the cursor
    ctrl_backspace: Input = pointerAt({500, 10})
    ctrl_backspace.modifiers = {.CTRL}
    ctrl_backspace.keys = {.BACKSPACE}
    ctrl_backspace.actions = {.TEXT_BACKSPACE_WORD}
    fieldFrame(harness, ctrl_backspace, buffer[:], &length)
    testing.expect_value(t, fieldText(buffer[:], length), "two  three")
    // shift + end selects to the end, delete removes it
    shift_end: Input = pointerAt({500, 10})
    shift_end.modifiers = {.SHIFT}
    shift_end.keys = {.END}
    shift_end.actions = {.TEXT_LINE_END}
    fieldFrame(harness, shift_end, buffer[:], &length)
    testing.expect_value(t, state.anchor, 0)
    testing.expect_value(t, state.cursor, length)
    deleting: Input = pointerAt({500, 10})
    deleting.keys = {.DELETE}
    deleting.actions = {.TEXT_DELETE}
    fieldFrame(harness, deleting, buffer[:], &length)
    testing.expect_value(t, length, 0)
}

@(test)
test_dragging_in_a_text_field_selects_and_a_double_click_takes_a_word :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [32]u8
    text: string = "alpha beta"
    copy(buffer[:], text)
    length: int = len(text)
    for _ in 0 ..< 2 { fieldFrame(harness, pointerAt({100, 10}), buffer[:], &length) }
    // the test font is half as wide as it is high (16 px: 8 per letter), the text starts after the padding
    padding: f32 = DEFAULT_METRICS.padding.x
    fieldFrame(harness, pointerAt({padding + 8 * 2, 10}, true, true), buffer[:], &length)
    for x in 3 ..= 8 { fieldFrame(harness, pointerAt({padding + 8 * f32(x), 10}, true), buffer[:], &length) }
    fieldFrame(harness, pointerAt({padding + 8 * 8, 10}, false, false, true), buffer[:], &length)
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Field"))
    testing.expect_value(t, state.anchor, 2)
    testing.expect_value(t, state.cursor, 8)
    // a second press within the double click time takes the word under the pointer ("beta" is at 6 .. 10)
    fieldFrame(harness, pointerAt({padding + 8 * 7, 10}), buffer[:], &length)
    fieldFrame(harness, pointerAt({padding + 8 * 7, 10}, true, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({padding + 8 * 7, 10}, false, false, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({padding + 8 * 7, 10}, true, true), buffer[:], &length)
    testing.expect_value(t, state.anchor, 6)
    testing.expect_value(t, state.cursor, 10)
}

@(private = "file")
measureFrame :: proc(harness: ^Harness, label: string) {
    frame(harness)
    UiLabel(&harness.ctx, label)
    UiButton(&harness.ctx, "A button")
    UiLabel(&harness.ctx, "some words that are measured one by one")
    UiEnd(&harness.ctx)
}

@(test)
test_texts_are_measured_once_and_the_answer_is_kept_between_frames :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    measure_calls = 0
    measureFrame(harness, "first")
    first: int = measure_calls
    testing.expect(t, first > 0, "the first frame measures")
    hits_before, misses_before := UiMeasureCacheStats(&harness.ctx)
    measure_calls = 0
    measureFrame(harness, "first")
    testing.expect_value(t, measure_calls, 0)                           // the same texts: nothing is measured again
    hits_after, misses_after := UiMeasureCacheStats(&harness.ctx)
    testing.expect(t, hits_after > hits_before && misses_after == misses_before)
    // a text that changed is measured, the others are not
    measure_calls = 0
    measureFrame(harness, "second")
    testing.expect(t, measure_calls > 0 && measure_calls < first, "only the new text goes to the measure proc")
    // after the clear everything is measured again
    UiMeasureCacheClear(&harness.ctx)
    measure_calls = 0
    measureFrame(harness, "second")
    testing.expect_value(t, measure_calls, first)
    // the same text at another size is another answer
    big: Vec2 = measureText(&harness.ctx, "word", 32)
    small: Vec2 = measureText(&harness.ctx, "word", 16)
    testing.expect(t, big.x == 2 * small.x && big.y == 32 && small.y == 16)
}

@(test)
test_a_new_ui_scale_clears_the_measure_cache :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    UiMeasureCacheScale(&harness.ctx, 1)
    measure_calls = 0
    measureFrame(harness, "x")
    first: int = measure_calls
    measure_calls = 0
    UiMeasureCacheScale(&harness.ctx, 1)
    measureFrame(harness, "x")
    testing.expect_value(t, measure_calls, 0)                           // the same scale: kept
    UiMeasureCacheScale(&harness.ctx, 2)
    measure_calls = 0
    measureFrame(harness, "x")
    testing.expect_value(t, measure_calls, first)                       // another scale: measured again
}

@(private = "file")
LIST_ROWS :: 10000

@(private = "file")
listFrame :: proc(harness: ^Harness, list: ^VirtualList, input: Input) {
    frame(harness, input)
    UiButton(&harness.ctx, "Above")
    if UiVirtual(&harness.ctx, "L", list, LIST_ROWS, 20, {Fixed(200), Fixed(100)}) {
        for row in list.first ..< list.last {
            if UiVirtualRow(&harness.ctx, list, row) { UiLabel(&harness.ctx, "row") }
        }
    }
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(private = "file")
listClick :: proc(harness: ^Harness, list: ^VirtualList, at: Vec2) {
    listFrame(harness, list, pointerAt(at))
    listFrame(harness, list, pointerAt(at, true, true))
    listFrame(harness, list, pointerAt(at, false, false, true))
}

@(private = "file")
listKey :: proc(harness: ^Harness, list: ^VirtualList, actions: Actions) {
    input: Input = pointerAt({-10, -10})
    input.actions = actions
    listFrame(harness, list, input)
}

@(test)
test_a_list_of_ten_thousand_rows_declares_only_the_rows_in_view :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    list: VirtualList = {selected = VIRTUAL_NONE}
    for _ in 0 ..< 3 { listFrame(harness, &list, pointerAt({-10, -10})) }
    testing.expect_value(t, harness.ctx.problems, Problems{})            // the storage holds 64 elements: all the rows would not fit
    testing.expect_value(t, list.first, 0)
    testing.expect(t, list.last >= 5 && list.last <= 8, "a hundred pixels of twenty pixel rows, and one more")
    // the wheel scrolls: the rows in view are others
    wheel: Input = pointerAt({100, 60})
    wheel.wheel = {0, -1}
    listFrame(harness, &list, pointerAt({100, 60}))
    for _ in 0 ..< 10 { listFrame(harness, &list, wheel) }
    testing.expect(t, list.first > 0 && list.last > list.first)
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_a_click_selects_a_row_a_double_click_and_enter_activate_it_and_the_keys_move_the_selection :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    list: VirtualList = {selected = VIRTUAL_NONE}
    for _ in 0 ..< 3 { listFrame(harness, &list, pointerAt({-10, -10})) }
    // the list is under the button (28 high): its first row is at y 28 .. 48, the fourth at 88 .. 108
    listClick(harness, &list, {100, 100})
    testing.expect_value(t, list.selected, 3)
    listFrame(harness, &list, pointerAt({100, 100}, true, true))
    listFrame(harness, &list, pointerAt({100, 100}, false, false, true))
    listFrame(harness, &list, pointerAt({100, 100}, true, true))
    testing.expect(t, list.activated, "a second press within the double click time")
    // the keys move the selection while the list has the focus, and the focus does not leave for the button above
    listKey(harness, &list, {.DOWN})
    testing.expect_value(t, list.selected, 4)
    testing.expect(t, list.changed)
    listKey(harness, &list, {.UP})
    listKey(harness, &list, {.UP})
    testing.expect_value(t, list.selected, 2)
    testing.expect_value(t, harness.ctx.focus, UiIdPath("L"))
    listKey(harness, &list, {.ACCEPT})
    testing.expect(t, list.activated && !list.changed)
    // the end and the home: the view follows the selection
    listKey(harness, &list, {.END})
    testing.expect_value(t, list.selected, LIST_ROWS - 1)
    listFrame(harness, &list, pointerAt({-10, -10}))
    testing.expect(t, list.first > LIST_ROWS - 10 && list.last == LIST_ROWS, "the last rows are in view")
    listKey(harness, &list, {.HOME})
    listFrame(harness, &list, pointerAt({-10, -10}))
    testing.expect_value(t, list.selected, 0)
    testing.expect_value(t, list.first, 0)
    listKey(harness, &list, {.PAGE_DOWN})
    testing.expect_value(t, list.selected, 4)                           // a page is the rows in view, less one
}

@(private = "file")
tableFrame :: proc(harness: ^Harness, table: ^Table, input: Input) {
    frame(harness, input)
    if UiTable(&harness.ctx, "T", table, 1000, 20, {Fixed(300), Fixed(120)}) {
        for row in table.list.first ..< table.list.last {
            if UiTableRow(&harness.ctx, table, row) {
                UiTableText(&harness.ctx, table, 0, "name")
                UiTableText(&harness.ctx, table, 1, "size")
            }
        }
    }
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(private = "file")
tableClick :: proc(harness: ^Harness, table: ^Table, at: Vec2) {
    tableFrame(harness, table, pointerAt(at))
    tableFrame(harness, table, pointerAt(at, true, true))
    tableFrame(harness, table, pointerAt(at, false, false, true))
}

@(test)
test_a_double_click_on_the_edge_of_a_header_asks_for_a_fit :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 100}, {name = "Size", width = 80}})
    for _ in 0 ..< 3 { tableFrame(harness, &table, pointerAt({-10, -10})) }
    testing.expect_value(t, table.fit, VIRTUAL_NONE)
    // the edge of "Name" (its last 6 pixels): two presses
    tableFrame(harness, &table, pointerAt({97, 14}))
    tableFrame(harness, &table, pointerAt({97, 14}, true, true))
    tableFrame(harness, &table, pointerAt({97, 14}, false, false, true))
    tableFrame(harness, &table, pointerAt({97, 14}, true, true))
    testing.expect_value(t, table.fit, 0)
    tableFrame(harness, &table, pointerAt({97, 14}, false, false, true))
    tableFrame(harness, &table, pointerAt({-10, -10}))
    testing.expect_value(t, table.fit, VIRTUAL_NONE)                          // told once
    TableFit(&table, 0, 50)
    testing.expect_value(t, table.columns[0].width, 66)                       // 50 and the padding of both sides
    TableFit(&table, 1, 4)
    testing.expect_value(t, table.columns[1].width, TABLE_MIN_COLUMN)         // never below the least
    TableFit(&table, 7, 100)                                                  // a column that is not there: nothing
    testing.expect(t, UiTextWidth(&harness.ctx, "abc") > 0)
}

@(test)
test_a_header_dragged_to_another_place_moves_its_column_and_does_not_sort :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 100}, {name = "Size", width = 80}, {name = "Kind", width = 60}})
    table.reorderable = true
    for _ in 0 ..< 3 { tableFrame(harness, &table, pointerAt({-10, -10})) }
    // "Kind" (x 180 .. 240) dragged to the left, over "Name"
    tableFrame(harness, &table, pointerAt({210, 14}))
    tableFrame(harness, &table, pointerAt({210, 14}, true, true))
    for i in 1 ..= 5 { tableFrame(harness, &table, pointerAt({210 - f32(i) * 35, 14}, true)) }
    testing.expect(t, table.reorder_active && table.reorder_target == 0)
    tableFrame(harness, &table, pointerAt({35, 14}, false, false, true))
    testing.expect_value(t, table.moved, 2)
    testing.expect(t, TableColumnAt(&table, 0) == 2 && TableColumnAt(&table, 1) == 0 && TableColumnAt(&table, 2) == 1)
    testing.expect(t, !table.sort_changed && table.sort_column == VIRTUAL_NONE, "a drag is not a click")
    tableFrame(harness, &table, pointerAt({-10, -10}))
    testing.expect_value(t, table.moved, VIRTUAL_NONE)
    // Escape in the middle of a drag: nothing moves
    tableFrame(harness, &table, pointerAt({100, 14}))
    tableFrame(harness, &table, pointerAt({100, 14}, true, true))
    for i in 1 ..= 4 { tableFrame(harness, &table, pointerAt({100 + f32(i) * 30, 14}, true)) }
    cancel: Input = pointerAt({220, 14}, true)
    cancel.actions = {.CANCEL}
    tableFrame(harness, &table, cancel)
    tableFrame(harness, &table, pointerAt({220, 14}, false, false, true))
    testing.expect(t, TableColumnAt(&table, 0) == 2 && TableColumnAt(&table, 1) == 0 && TableColumnAt(&table, 2) == 1)
    // a table that is not reorderable keeps its columns
    other: Table
    TableInit(&other, {{name = "A", width = 100}, {name = "B", width = 80}})
    for _ in 0 ..< 3 { tableFrame(harness, &other, pointerAt({-10, -10})) }
    tableFrame(harness, &other, pointerAt({140, 14}))
    tableFrame(harness, &other, pointerAt({140, 14}, true, true))
    for i in 1 ..= 5 { tableFrame(harness, &other, pointerAt({140 - f32(i) * 25, 14}, true)) }
    tableFrame(harness, &other, pointerAt({15, 14}, false, false, true))
    testing.expect(t, TableColumnAt(&other, 0) == 0 && other.moved == VIRTUAL_NONE)
}

@(test)
test_a_table_sorts_by_a_click_on_a_header_and_resizes_a_column_by_its_edge :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 100}, {name = "Size", width = 80}})
    for _ in 0 ..< 3 { tableFrame(harness, &table, pointerAt({-10, -10})) }
    testing.expect_value(t, harness.ctx.problems, Problems{})
    // the header is 28 high; "Size" is at x 100 .. 174
    tableClick(harness, &table, {130, 14})
    testing.expect(t, table.sort_changed && table.sort_column == 1 && !table.sort_descending, "the first click: ascending")
    tableFrame(harness, &table, pointerAt({-10, -10}))
    testing.expect(t, !table.sort_changed, "it is told once")
    tableClick(harness, &table, {130, 14})
    testing.expect(t, table.sort_column == 1 && table.sort_descending, "the second: descending")
    tableClick(harness, &table, {130, 14})
    testing.expect_value(t, table.sort_column, VIRTUAL_NONE)               // the third: back to the order of the data
    tableClick(harness, &table, {30, 14})
    testing.expect_value(t, table.sort_column, 0)
    // the edge of the first column (its last 6 pixels) is dragged 40 pixels to the right
    tableFrame(harness, &table, pointerAt({97, 14}))
    tableFrame(harness, &table, pointerAt({97, 14}, true, true))
    for i in 1 ..= 4 { tableFrame(harness, &table, pointerAt({97 + f32(i) * 10, 14}, true)) }
    tableFrame(harness, &table, pointerAt({137, 14}, false, false, true))
    testing.expect_value(t, table.columns[0].width, 140)
    testing.expect_value(t, table.columns[1].width, 80)
    // never narrower than the minimum
    tableFrame(harness, &table, pointerAt({137, 14}))
    tableFrame(harness, &table, pointerAt({137, 14}, true, true))
    for i in 1 ..= 10 { tableFrame(harness, &table, pointerAt({137 - f32(i) * 20, 14}, true)) }
    tableFrame(harness, &table, pointerAt({-63, 14}, false, false, true))
    testing.expect_value(t, table.columns[0].width, TABLE_MIN_COLUMN)
    // a row is selected by a click in the body
    tableClick(harness, &table, {50, 28 + 20 * 2 + 5})
    testing.expect_value(t, table.list.selected, 2)
    // the cells of a row are side by side: the same y, the next one a column further
    tableFrame(harness, &table, pointerAt({-10, -10}))
    labels: [4]Rect
    count: int
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .LABEL && count < len(labels) {
            labels[count] = command.info.rect
            count += 1
        }
    }
    testing.expect(t, count == 4)
    testing.expect(t, abs(labels[0].y - labels[1].y) < 0.5 && labels[1].x - labels[0].x > 20, "two cells of one row: one line, one after the other")
    testing.expect(t, labels[2].y - labels[0].y > 15 && labels[2].y - labels[0].y < 25, "the next row is one row height below")
}

@(private = "file")
wideTableFrame :: proc(harness: ^Harness, table: ^Table, input: Input) {
    frame(harness, input)
    if UiTable(&harness.ctx, "T", table, 100, 20, {Fixed(200), Fixed(120)}) {
        for row in table.list.first ..< table.list.last {
            if UiTableRow(&harness.ctx, table, row) {
                UiTableText(&harness.ctx, table, 0, "name")
                UiTableText(&harness.ctx, table, 1, "size")
            }
        }
    }
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(test)
test_a_table_wider_than_its_room_scrolls_sideways_with_its_header :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 150}, {name = "Size", width = 150}})
    for _ in 0 ..< 3 { wideTableFrame(harness, &table, pointerAt({50, 80})) }
    testing.expect_value(t, harness.ctx.problems, Problems{})
    testing.expect_value(t, table.content_width, 300)
    header: Id = IdFromIndex(0, IdFromString("header", UiIdPath("T")))
    rect, _ := UiElementRect(&harness.ctx, header)
    testing.expect_value(t, rect.x, 0)
    row: Rect = {}
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .SELECTABLE && command.info.rect.y > 28 {
            row = command.info.rect
            break
        }
    }
    testing.expect_value(t, row.z, 300)                                 // a row is as wide as all the columns
    // shift and the wheel (or the sideways wheel) scroll the columns, the header goes with them
    wheel: Input = pointerAt({50, 80})
    wheel.wheel = {0, -1}
    wheel.modifiers = {.SHIFT}
    wideTableFrame(harness, &table, wheel)
    wideTableFrame(harness, &table, pointerAt({50, 80}))
    rect, _ = UiElementRect(&harness.ctx, header)
    testing.expect(t, rect.x < -20 && rect.x > -60, "the header moved with the rows")
    // the vertical wheel alone still scrolls the rows
    vertical: Input = pointerAt({50, 80})
    vertical.wheel = {0, -1}
    wideTableFrame(harness, &table, vertical)
    wideTableFrame(harness, &table, pointerAt({50, 80}))
    testing.expect(t, table.list.first >= 0)
    side: Id = UiIdPath("T")
    state: ^WidgetState = stateFind(&harness.ctx, side)
    before: f32 = state.scroll.x
    testing.expect(t, before < 0 && state.scroll.y < 0)
    // never past the end
    for _ in 0 ..< 10 { wideTableFrame(harness, &table, wheel) }
    wideTableFrame(harness, &table, pointerAt({50, 80}))
    testing.expect_value(t, state.scroll.x, -(300 - state.rect.z))
    // the bar under the rows: dragged back to the start
    bar, found := UiElementRect(&harness.ctx, IdFromString("sideways", UiIdPath("T")))
    testing.expect(t, found && bar.z > 100)
    end: Vec2 = {bar.x + bar.z - 4, bar.y + 4}
    wideTableFrame(harness, &table, pointerAt(end))
    wideTableFrame(harness, &table, pointerAt(end, true, true))
    for i in 1 ..= 10 { wideTableFrame(harness, &table, pointerAt({end.x - f32(i) * bar.z / 10, end.y}, true)) }
    wideTableFrame(harness, &table, pointerAt({bar.x - 4, end.y}, false, false, true))
    testing.expect_value(t, state.scroll.x, 0)
}

@(test)
test_the_last_column_fills_the_room_and_the_table_does_not_scroll_then :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 60}, {name = "Size", width = 60}})
    table.fill_last = true
    for _ in 0 ..< 4 { wideTableFrame(harness, &table, pointerAt({-10, -10})) }
    testing.expect(t, table.shown[0] == 60 && table.shown[1] > 100, "the last one took the room the first one left")
    testing.expect(t, table.content_width <= 200 && table.content_width > 150)
    testing.expect_value(t, stateFind(&harness.ctx, UiIdPath("T")).scroll.x, 0)
    testing.expect_value(t, table.columns[1].width, 60)                 // the width the person set is kept: it is the least
    // narrower than the room: the bar is not there
    _, found := UiElementRect(&harness.ctx, IdFromString("sideways", UiIdPath("T")))
    testing.expect(t, !found)
}

@(test)
test_the_keys_move_the_current_cell_of_a_table_and_a_click_sets_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 100}, {name = "Size", width = 80}, {name = "Kind", width = 60}})
    table.cells = true
    for _ in 0 ..< 3 { tableFrame(harness, &table, pointerAt({-10, -10})) }
    // a click on the "Size" cell of the third row (the header is 28 high, the rows 20): the row and the column
    tableClick(harness, &table, {140, 28 + 20 * 2 + 5})
    testing.expect_value(t, table.list.selected, 2)
    testing.expect_value(t, table.cell, 1)
    action :: proc(harness: ^Harness, table: ^Table, action: Action) {
        input: Input = pointerAt({-10, -10})
        input.actions = {action}
        tableFrame(harness, table, input)
    }
    action(harness, &table, .RIGHT)
    testing.expect_value(t, table.cell, 2)
    testing.expect(t, table.cell_changed)
    action(harness, &table, .RIGHT)
    testing.expect_value(t, table.cell, 2)                                       // the last one: it stays
    testing.expect(t, !table.cell_changed)
    action(harness, &table, .LEFT)
    action(harness, &table, .LEFT)
    testing.expect_value(t, table.cell, 0)
    action(harness, &table, .LEFT)
    testing.expect_value(t, table.cell, 0)
    // down moves the row and keeps the column; Enter tells the program which cell
    action(harness, &table, .RIGHT)
    action(harness, &table, .DOWN)
    testing.expect_value(t, table.list.selected, 3)
    testing.expect_value(t, table.cell, 1)
    action(harness, &table, .ACCEPT)
    testing.expect(t, table.cell_activated && table.cell == 1 && table.list.selected == 3, "Enter activates the current cell")
    tableFrame(harness, &table, pointerAt({-10, -10}))
    testing.expect(t, !table.cell_activated, "told once")
    // the places follow the order of the columns when they were moved
    table.reorderable = true
    table.order[0], table.order[1], table.order[2] = 2, 0, 1
    action(harness, &table, .RIGHT)                                              // the cell is column 1, at the place 2 now: the last one
    testing.expect_value(t, table.cell, 1)
    action(harness, &table, .LEFT)
    testing.expect_value(t, table.cell, 0)                                       // the column that is at the place before it
    // a table without cells ignores the keys
    plain: Table
    TableInit(&plain, {{name = "A", width = 100}, {name = "B", width = 80}})
    for _ in 0 ..< 3 { tableFrame(harness, &plain, pointerAt({-10, -10})) }
    tableClick(harness, &plain, {140, 28 + 5})
    action(harness, &plain, .RIGHT)
    testing.expect_value(t, plain.cell, 0)
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(private = "file")
zoomFloatFrame :: proc(harness: ^Harness, input: Input) {
    frame(harness, input)
    ctx: ^Context = &harness.ctx
    ElementOpen(ctx, {id = 9, layout = {padding = {20, 0, 30, 0}}})
    ElementOpen(ctx, {id = 10, layout = {size = {Fixed(200), Fixed(100)}, direction = .TOP_TO_BOTTOM}, zoom = 2, clip = {horizontal = true, vertical = true, cut = true}})
    ElementOpen(ctx, {id = 13, layout = {size = {Fixed(40), Fixed(20)}}, draw = {kind = .BUTTON}})
    // a popup under the box: attached to it, so it is laid out in the units of the container and shown zoomed with it
    ElementOpen(ctx, {id = 14, layout = {size = {Fixed(30), Fixed(10)}}, floating = {attach_to = .PARENT, parent_point = .LEFT_BOTTOM, element_point = .LEFT_TOP, offset = {0, 4}, capture = true}, hit = {.INTERACTIVE}, draw = {kind = .PANEL}})
    ElementClose(ctx)
    ElementClose(ctx)
    ElementClose(ctx)
    ElementClose(ctx)
    UiEnd(ctx)
}

@(test)
test_a_floating_element_in_a_zoomed_container_is_zoomed_with_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    for _ in 0 ..< 2 { zoomFloatFrame(harness, pointerAt({-5, -5})) }
    box, _ := UiElementRect(&harness.ctx, 13)
    testing.expect_value(t, box, Rect{20, 30, 80, 40})                          // 40 x 20 logical, twice as big
    popup, _ := UiElementRect(&harness.ctx, 14)
    // logical: under the box (its bottom is 20 below the corner) and 4 more; shown from the corner of the container twice as far, twice as big
    testing.expect_value(t, popup, Rect{20, 78, 60, 20})
    // the pointer finds it where it is shown, and it keeps the pointer from what is under it
    zoomFloatFrame(harness, pointerAt({40, 85}))
    testing.expect_value(t, harness.ctx.hover, Id(14))
    zoomFloatFrame(harness, pointerAt({40, 70}))                                 // between the box and the popup
    testing.expect(t, harness.ctx.hover != Id(14))
    // the commands: the zoom of the container and the zoom of the popup, each announced and closed
    begin, end: int
    draws: [2]Rect
    draw_count: int
    for command in UiCommands(&harness.ctx) {
        #partial switch command.kind {
        case .ZOOM_BEGIN:
            begin += 1
            testing.expect_value(t, command.info.rect, Rect{20, 30, 2, 0})
        case .ZOOM_END: end += 1
        case .DRAW:
            if draw_count < 2 { draws[draw_count] = command.info.rect }
            draw_count += 1
        }
    }
    testing.expect(t, begin == 2 && end == 2 && draw_count == 2)
    testing.expect_value(t, draws[1], Rect{20, 54, 30, 10})                      // the popup in logical units: the style draws it inside of its zoom
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_the_wheel_scrolls_a_zoomed_container_by_the_same_distance_on_the_screen :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame_with :: proc(harness: ^Harness, zoom: f32, input: Input) {
        frame(harness, input)
        ctx: ^Context = &harness.ctx
        ElementOpen(ctx, {id = 40, layout = {size = {Fixed(200), Fixed(100)}}, zoom = zoom})
        if UiScroll(ctx, "list", {Fixed(100), Fixed(50)}) {
            for _ in 0 ..< 20 { UiLabel(ctx, "row") }
        }
        ElementClose(ctx)
        UiEnd(ctx)
    }
    scrolled :: proc(harness: ^Harness, zoom: f32) -> f32 {
        for _ in 0 ..< 3 { frame_with(harness, zoom, pointerAt({20, 20})) }
        state: ^WidgetState = stateFind(&harness.ctx, harness.ctx.hover_scroll)
        before: f32 = state.scroll.y if state != nil else 0
        wheel: Input = pointerAt({20, 20})
        wheel.wheel = {0, -1}
        frame_with(harness, zoom, wheel)
        state = stateFind(&harness.ctx, harness.ctx.hover_scroll)
        return (state.scroll.y if state != nil else 0) - before
    }
    plain: f32 = scrolled(harness, 1)
    zoomed: f32 = scrolled(harness, 2)
    testing.expect(t, plain < 0 && zoomed < 0)
    testing.expect(t, abs(zoomed * 2 - plain) < 0.01, "in a container at zoom 2 the offset moves half as far, which is the same on the screen")
}

@(test)
test_rounded_geometry_stays_inside_the_rect_and_keeps_its_counts :: proc(t: ^testing.T) {
    rect: Rect = {10, 20, 100, 40}
    testing.expect_value(t, RoundedSegments(0), 1)
    testing.expect(t, RoundedSegments(8) < RoundedSegments(200), "a bigger corner gets more segments")
    testing.expect_value(t, RoundedSegments(100000), ROUNDED_MAX_SEGMENTS)
    testing.expect_value(t, RoundedPointCount(3), 16)
    buffer: RoundedBuffer
    points: []Vec2 = RoundedPoints(rect, {50, 8, 0, 8}, 4, buffer[:])
    testing.expect_value(t, len(points), RoundedPointCount(4))
    for point in points {
        inside: bool = point.x >= rect.x - 0.01 && point.x <= rect.x + rect.z + 0.01 && point.y >= rect.y - 0.01 && point.y <= rect.y + rect.w + 0.01
        testing.expect(t, inside, "every point is inside the rect, a radius over half the short side is clamped")
    }
    sharp_count: int = len(RoundedPointsUniform(rect, 0, buffer[:]))
    testing.expect_value(t, sharp_count, RoundedPointCount(1))
    testing.expect(t, near(RoundedRadius(rect, 1), 20), "full round is half of the short side")
    testing.expect(t, near(RoundedRadius(rect, 1, 5), 5), "the limit in pixels wins")
    testing.expect(t, len(RoundedPointsUniform(rect, 1, buffer[:])) > sharp_count)
}

@(test)
test_render_range_calls_only_the_commands_asked_for :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    UiButton(&harness.ctx, "One")
    UiButton(&harness.ctx, "Two")
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    all: int = seen.kinds[.BUTTON]
    testing.expect(t, all >= 2)
    seen = {}
    UiRenderRange(&harness.ctx, 0, 0)
    testing.expect_value(t, seen.kinds[.BUTTON], 0)
    UiRenderRange(&harness.ctx, 0, harness.ctx.command_count + 50)
    testing.expect_value(t, seen.kinds[.BUTTON], all)
}

@(test)
test_a_pushed_tag_reaches_the_widgets_until_it_is_popped :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    UiPushTag(&harness.ctx, "danger")
    UiButton(&harness.ctx, "delete")
    UiPopTag(&harness.ctx)
    UiPopTag(&harness.ctx)
    UiButton(&harness.ctx, "after")
    UiEnd(&harness.ctx)
    found: [2]bool
    for i in 0 ..< harness.ctx.command_count {
        info: DrawInfo = harness.ctx.commands[i].info
        if info.kind != .BUTTON { continue }
        if info.name == "delete" { found[0] = DrawInfoHasTag(&info, "danger") }
        if info.name == "after" { found[1] = !DrawInfoHasTag(&info, "danger") }
    }
    testing.expect(t, found[0], "the tag is on the widget declared while it was pushed")
    testing.expect(t, found[1], "and gone after the pop (a pop too many does nothing)")
}

@(test)
test_drag_payload_hover_and_preview_follow_a_drag :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) hover_seen: bool
    @(static) hover_other: bool
    @(static) payload_seen: int
    hover_seen = false
    hover_other = false
    payload_seen = -1
    build :: proc(ctx: ^Context) {
        ElementOpen(ctx, {layout = {direction = .LEFT_TO_RIGHT, gap = 20}})
        UiButton(ctx, "Item", {Fixed(80), Fixed(30)})
        item: int = 7
        UiDragSourceValue(ctx, "item", &item)
        UiButton(ctx, "Slot", {Fixed(80), Fixed(30)})
        if UiDropHover(ctx, "item") { hover_seen = true }
        if UiDropHover(ctx, "other kind") { hover_other = true }
        ElementClose(ctx)
        if _, active := UiDragging(ctx); active {
            payload_seen = (^int)(raw_data(UiDragPayload(ctx)))^
        }
        UiDragPreview(ctx, "carrying")
    }
    inputs: [5]Input = {
        pointerAt({-100, -100}),
        pointerAt({20, 12}),
        pointerAt({20, 12}, down = true, pressed = true),
        pointerAt({40, 12}, down = true),
        pointerAt({120, 12}, down = true),
    }
    previews: int
    for input in inputs {
        frame(harness, input)
        build(&harness.ctx)
        UiEnd(&harness.ctx)
        for i in 0 ..< harness.ctx.command_count {
            if harness.ctx.commands[i].info.name == "drag" { previews += 1 }
        }
    }
    testing.expect(t, hover_seen, "the target knows something of its kind is over it")
    testing.expect(t, !hover_other, "and not for another kind")
    testing.expect_value(t, payload_seen, 7)
    testing.expect(t, previews >= 1, "the preview is declared while dragging")
}

@(test)
test_scroll_set_moves_a_container_and_unknown_ids_are_ignored :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    list :: proc(harness: ^Harness) -> f32 {
        frame(harness, pointerAt({-100, -100}))
        id: Id = UiId(&harness.ctx, "list")
        if UiScroll(&harness.ctx, "list", {Fixed(100), Fixed(50)}) {
            for _ in 0 ..< 20 { UiLabel(&harness.ctx, "row") }
        }
        state: ^WidgetState = stateFind(&harness.ctx, id)
        offset: f32 = state.scroll.y if state != nil else 1
        UiEnd(&harness.ctx)
        return offset
    }
    list(harness)
    list(harness)
    UiScrollSet(&harness.ctx, 12345, 30)
    testing.expect_value(t, list(harness), 0)
    UiScrollSet(&harness.ctx, UiId(&harness.ctx, "list"), 30)
    testing.expect(t, near(list(harness), -30), "set to 30 pixels from the top: the offset is -30")
}

@(test)
test_clipboard_text_cursor_and_focus_helpers :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    ctx: ^Context = &harness.ctx
    buffer: [32]u8
    UiClipboardSet(ctx, "hello")
    count: int = UiClipboardGet(ctx, buffer[:])
    testing.expect_value(t, string(buffer[:count]), "hello")
    small: [2]u8
    testing.expect_value(t, UiClipboardGet(ctx, small[:]), 2)

    text: [16]u8
    length: int = 0
    field :: proc(harness: ^Harness, text: []u8, length: ^int, input: Input = {}) -> Id {
        frame(harness, input)
        _, _ = UiTextField(&harness.ctx, "Name", text, length, {Fixed(200), Fixed(28)})
        id: Id = harness.ctx.last_id
        UiEnd(&harness.ctx)
        return id
    }
    id: Id = field(harness, text[:], &length)
    _, _, found := UiTextCursor(ctx, 99999)
    testing.expect(t, !found, "an id nobody declared has no cursor")
    UiFocus(ctx, id)
    testing.expect(t, UiIsFocused(ctx, id))
    testing.expect_value(t, UiFocused(ctx), id)
    typed: Input
    typed.text[0] = 'a'
    typed.text[1] = 'b'
    typed.text_count = 2
    _ = field(harness, text[:], &length, typed)
    cursor, anchor, found_field := UiTextCursor(ctx, id)
    testing.expect(t, found_field)
    testing.expect_value(t, cursor, 2)
    testing.expect_value(t, anchor, 2)
}

@(test)
test_actions_move_the_focus_and_are_read_back :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    ctx: ^Context = &harness.ctx
    ids: [2]Id
    build :: proc(harness: ^Harness, ids: ^[2]Id, input: Input = {}) {
        frame(harness, input)
        UiButton(&harness.ctx, "a")
        ids[0] = harness.ctx.last_id
        UiButton(&harness.ctx, "b")
        ids[1] = harness.ctx.last_id
        UiEnd(&harness.ctx)
    }
    build(harness, &ids)
    build(harness, &ids)
    UiFocus(ctx, ids[0])
    testing.expect(t, UiAction(ctx, .DOWN), "down goes to the button below")
    testing.expect_value(t, UiFocused(ctx), ids[1])
    pressed: Input
    pressed.actions = {.ACCEPT}
    frame(harness, pressed)
    testing.expect(t, UiActionPressed(ctx, .ACCEPT))
    testing.expect(t, !UiActionPressed(ctx, .CANCEL))
    UiEnd(ctx)
    UiFocus(ctx, 0)
    testing.expect(t, !UiAction(ctx, .ACCEPT), "nothing focused: nothing to accept")
}

@(test)
test_a_text_field_undoes_and_redoes_by_words_and_by_edits :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [64]u8
    length: int
    for _ in 0 ..< 2 { fieldFrame(harness, pointerAt({20, 10}), buffer[:], &length) }
    fieldFrame(harness, pointerAt({20, 10}, true, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({20, 10}, false, false, true), buffer[:], &length)
    type :: proc(harness: ^Harness, buffer: []u8, length: ^int, text: string) {
        input: Input = pointerAt({20, 10})
        copy(input.text[:], text)
        input.text_count = u8(len(text))
        fieldFrame(harness, input, buffer, length)
    }
    press :: proc(harness: ^Harness, buffer: []u8, length: ^int, keys: Keys = {}, actions: Actions = {}) -> bool {
        input: Input = pointerAt({20, 10})
        input.keys, input.actions = keys, actions
        return fieldFrame(harness, input, buffer, length)
    }
    for letter in ([?]string{"h", "e", "y", " ", "y", "o", "u"}) { type(harness, buffer[:], &length, letter) }
    testing.expect_value(t, fieldText(buffer[:], length), "hey you")
    testing.expect(t, press(harness, buffer[:], &length, actions = {.UNDO}), "an undo tells the program the text changed")
    testing.expect_value(t, fieldText(buffer[:], length), "hey ")                    // "you" was one step
    press(harness, buffer[:], &length, actions = {.UNDO})
    testing.expect_value(t, fieldText(buffer[:], length), "")                        // "hey " (the space closes the word, it is part of it)
    press(harness, buffer[:], &length, actions = {.UNDO})
    testing.expect_value(t, fieldText(buffer[:], length), "")                        // the oldest
    press(harness, buffer[:], &length, actions = {.REDO})
    testing.expect_value(t, fieldText(buffer[:], length), "hey ")
    // an edit after an undo ends what a redo would bring
    type(harness, buffer[:], &length, "x")
    press(harness, buffer[:], &length, actions = {.REDO})
    testing.expect_value(t, fieldText(buffer[:], length), "hey x")
    // a run of backspaces is one step, a paste is a step of its own
    press(harness, buffer[:], &length, keys = {.BACKSPACE}, actions = {.TEXT_BACKSPACE})
    press(harness, buffer[:], &length, keys = {.BACKSPACE}, actions = {.TEXT_BACKSPACE})
    testing.expect_value(t, fieldText(buffer[:], length), "hey")
    press(harness, buffer[:], &length, actions = {.UNDO})
    testing.expect_value(t, fieldText(buffer[:], length), "hey x")
    // a text that the program set is the new beginning
    length = copy(buffer[:], "set by the program")
    type(harness, buffer[:], &length, "!")
    press(harness, buffer[:], &length, actions = {.UNDO})
    testing.expect_value(t, fieldText(buffer[:], length), "set by the program")
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_undo_belongs_to_the_field_that_has_the_focus_and_a_full_pool_drops_the_oldest :: proc(t: ^testing.T) {
    undo: ^TextUndo = new(TextUndo)
    defer free(undo)
    textUndoPush(undo, transmute([]u8)string("a"), 1, 1)
    for i in 0 ..< UI_TEXT_UNDO_STEPS + 10 {
        text: [8]u8
        count: int = copy(text[:], "state")
        text[count] = u8('0' + i % 10)
        textUndoPush(undo, text[:count + 1], 0, 0)
    }
    testing.expect_value(t, undo.count, UI_TEXT_UNDO_STEPS)
    testing.expect_value(t, undo.current, UI_TEXT_UNDO_STEPS - 1)
    testing.expect_value(t, string(textUndoText(undo, undo.current)), "state3")      // the newest is the last one pushed (73 % 10)
}

@(test)
test_the_match_of_a_search_ignores_case_and_wants_the_whole_text :: proc(t: ^testing.T) {
    testing.expect(t, UiMatchText("Fira Code", ""))
    testing.expect(t, UiMatchText("Fira Code", "code"))
    testing.expect(t, UiMatchText("Fira Code", "RA C"))
    testing.expect(t, !UiMatchText("Fira Code", "codex"))
    testing.expect(t, !UiMatchText("Fira Code", "fc"))
    testing.expect(t, !UiMatchText("ab", "abc"))
    testing.expect(t, UiMatchText("", ""))
}

// The pictures follow the matches, lie in their rows and take no click from them
@(test)
test_a_combo_box_shows_icons_in_its_rows :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    selected: int = 0
    combo :: proc(harness: ^Harness, selected: ^int, input: Input) -> bool {
        frame(harness, input)
        changed: bool = UiCombo(&harness.ctx, "Greek", {"Alpha", "Beta", "Gamma", "Delta"}, selected, {Fixed(150), {}}, 4, icons = {.NONE, .FILE, .CHECK})
        UiEnd(&harness.ctx)
        return changed
    }
    pictures :: proc(ctx: ^Context, rects: ^[4]Rect) -> (found: [4]Icon, count: int) {
        for &element in ctx.elements[:ctx.element_count] {
            if element.is_text || element.decl.draw.kind != .ICON { continue }
            found[count], rects[count] = cast(Icon)u16(element.decl.draw.actual), element.rect
            count += 1
        }
        return
    }
    rects: [4]Rect
    for _ in 0 ..< 3 { combo(harness, &selected, pointerAt({20, 10})) }
    combo(harness, &selected, pointerAt({20, 10}, true, true))
    combo(harness, &selected, pointerAt({20, 10}, false, false, true))
    combo(harness, &selected, pointerAt({-50, -50}))
    found, count := pictures(&harness.ctx, &rects)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, found, [4]Icon{.FILE, .CHECK, .NONE, .NONE})
    row, _ := UiElementRect(&harness.ctx, IdFromIndex(1, IdFromString("popup", UiIdPath("Greek"))))
    middle: Vec2 = {rects[0].x + rects[0].z * 0.5, rects[0].y + rects[0].w * 0.5}
    testing.expect(t, RectContains(row, middle) && abs(row.y + row.w * 0.5 - middle.y) < 1, "in its row")
    typed: Input = pointerAt({-50, -50})
    typed.text[0], typed.text_count = 'g', 1
    combo(harness, &selected, typed)
    combo(harness, &selected, pointerAt({-50, -50}))
    found, count = pictures(&harness.ctx, &rects)
    testing.expect(t, count == 1 && found[0] == .CHECK, "the one of Gamma")
    // a click on the picture is one on the row
    at: Vec2 = {rects[0].x + 2, rects[0].y + 2}
    combo(harness, &selected, pointerAt(at))
    changed: bool = combo(harness, &selected, pointerAt(at, true, true))
    changed |= combo(harness, &selected, pointerAt(at, false, false, true))
    testing.expect(t, changed && selected == 2)
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
}

@(test)
test_a_combo_box_narrows_its_options_by_typing_and_takes_enter_a_click_and_escape :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: []string = {"Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta"}
    selected: int = 0
    combo :: proc(harness: ^Harness, options: []string, selected: ^int, input: Input) -> bool {
        frame(harness, input)
        changed: bool = UiCombo(&harness.ctx, "Greek", options, selected, {Fixed(150), {}}, 4)
        UiEnd(&harness.ctx)
        return changed
    }
    press :: proc(harness: ^Harness, options: []string, selected: ^int, keys: Keys = {}, actions: Actions = {}, text: string = "") -> bool {
        input: Input = pointerAt({-50, -50})
        input.keys, input.actions = keys, actions
        copy(input.text[:], text)
        input.text_count = u8(len(text))
        return combo(harness, options, selected, input)
    }
    for _ in 0 ..< 3 { combo(harness, options, &selected, pointerAt({20, 10})) }
    combo(harness, options, &selected, pointerAt({20, 10}, true, true))
    combo(harness, options, &selected, pointerAt({20, 10}, false, false, true))
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Greek"))
    testing.expect(t, state.open, "a click opens the list")
    count_items :: proc(ctx: ^Context) -> (items: int) {
        for i in 0 ..< ctx.command_count {
            if ctx.commands[i].info.kind == .DROPDOWN_ITEM { items += 1 }
        }
        return
    }
    combo(harness, options, &selected, pointerAt({-50, -50}))
    testing.expect_value(t, count_items(&harness.ctx), 4)                    // six options, four rows
    // typing "ta" leaves Beta, Delta and Zeta
    press(harness, options, &selected, text = "ta")
    press(harness, options, &selected)
    testing.expect_value(t, count_items(&harness.ctx), 3)
    testing.expect_value(t, state.cursor, 0)
    press(harness, options, &selected, actions = {.DOWN})
    testing.expect_value(t, state.cursor, 1)
    press(harness, options, &selected, actions = {.DOWN})
    press(harness, options, &selected, actions = {.DOWN})
    testing.expect_value(t, state.cursor, 2)                                 // the last match: it stops there
    testing.expect(t, press(harness, options, &selected, keys = {.ENTER}), "enter takes the highlighted match")
    testing.expect_value(t, options[selected], "Zeta")
    testing.expect(t, !state.open)
    // open again: the text starts empty and escape closes without a change
    combo(harness, options, &selected, pointerAt({20, 10}, true, true))
    combo(harness, options, &selected, pointerAt({20, 10}, false, false, true))
    testing.expect(t, state.open)
    testing.expect_value(t, harness.ctx.combo_filter_length, 0)
    cancel: Input = pointerAt({-50, -50})
    cancel.actions = {.CANCEL}
    combo(harness, options, &selected, cancel)
    testing.expect(t, !state.open, "escape closes it")
    testing.expect_value(t, options[selected], "Zeta")
    // a click on an option: the list is open and shows the window around the chosen one (the last four: Gamma first)
    combo(harness, options, &selected, pointerAt({20, 10}, true, true))
    combo(harness, options, &selected, pointerAt({20, 10}, false, false, true))
    combo(harness, options, &selected, pointerAt({-50, -50}))
    first, found := UiElementRect(&harness.ctx, IdFromIndex(2, IdFromString("popup", UiIdPath("Greek"))))
    testing.expect(t, found)
    row: Vec2 = RectCenter(first)
    combo(harness, options, &selected, pointerAt(row))
    combo(harness, options, &selected, pointerAt(row, true, true))
    testing.expect(t, combo(harness, options, &selected, pointerAt(row, false, false, true)), "a click on a row takes it")
    testing.expect_value(t, options[selected], "Gamma")
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_the_program_scrolls_a_table_sideways_and_reads_where_it_is :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 150}, {name = "Size", width = 150}})
    for _ in 0 ..< 3 { wideTableFrame(harness, &table, pointerAt({-50, -50})) }
    testing.expect_value(t, UiTableScrollX(&harness.ctx, &table), 0)
    UiTableScrollSet(&harness.ctx, &table, 40)
    wideTableFrame(harness, &table, pointerAt({-50, -50}))
    testing.expect_value(t, UiTableScrollX(&harness.ctx, &table), 40)
    UiTableScrollSet(&harness.ctx, &table, 5000)
    wideTableFrame(harness, &table, pointerAt({-50, -50}))
    testing.expect_value(t, UiTableScrollX(&harness.ctx, &table), 300 - 200)           // kept within the table: the content minus the room
    UiTableScrollSet(&harness.ctx, &table, -20)
    wideTableFrame(harness, &table, pointerAt({-50, -50}))
    testing.expect_value(t, UiTableScrollX(&harness.ctx, &table), 0)
}

@(test)
test_hover_and_press_are_told_by_id_and_a_value_follows_its_target_in_time :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    button :: proc(harness: ^Harness, input: Input) {
        frame(harness, input)
        UiButton(&harness.ctx, "Go", {Fixed(80), Fixed(30)})
        UiEnd(&harness.ctx)
    }
    id: Id = UiIdPath("Go")
    for _ in 0 ..< 3 { button(harness, pointerAt({-50, -50})) }
    testing.expect(t, !UiIsHovered(&harness.ctx, id) && !UiIsPressed(&harness.ctx, id))
    button(harness, pointerAt({20, 10}))
    testing.expect(t, UiIsHovered(&harness.ctx, id))
    button(harness, pointerAt({20, 10}, true, true))
    testing.expect(t, UiIsPressed(&harness.ctx, id))
    button(harness, pointerAt({20, 10}, false, false, true))
    button(harness, pointerAt({20, 10}))
    testing.expect(t, !UiIsPressed(&harness.ctx, id) && UiIsHovered(&harness.ctx, id))

    ctx: ^Context = &harness.ctx
    frame(harness)
    first: f32 = UiAnimate(ctx, 777, 1)
    testing.expect_value(t, first, 1)                                       // the first call starts at the target
    UiEnd(ctx)
    frame(harness)
    value: f32 = UiAnimate(ctx, 777, 0)
    testing.expect(t, value > 0 && value < 1, "it moves towards the new target, not all at once")
    UiEnd(ctx)
    for _ in 0 ..< 600 {
        frame(harness)
        value = UiAnimate(ctx, 777, 0)
        UiEnd(ctx)
    }
    testing.expect(t, value < 0.001, "and gets there")
}

@(test)
test_the_screen_is_described_by_roles_names_and_states :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) flag: bool
    @(static) number: f32
    @(static) choice: int
    @(static) tab: int
    @(static) text: [16]u8
    @(static) text_length: int
    flag = true
    number = 0.5
    text_length = copy(text[:], "hello")
    options: []string = {"one", "two"}
    build :: proc(ctx: ^Context, options: []string) {
        UiLabel(ctx, "Settings")
        UiButton(ctx, "Save")
        UiToggle(ctx, "Mute", &flag)
        UiSlider(ctx, "Volume", &number)
        _, _ = UiTextField(ctx, "Name", text[:], &text_length)
        UiDropdown(ctx, "Kind", options, &choice)
        UiTabBar(ctx, "tabs", options, &tab)
        UiSeparator(ctx)
        UiSpacer(ctx)
    }
    for _ in 0 ..< 3 {
        frame(harness)
        build(&harness.ctx, options)
        UiEnd(&harness.ctx)
    }
    nodes: [64]AccessNode
    count: int = UiAccessNodes(&harness.ctx, nodes[:])
    testing.expect_value(t, nodes[0].role, AccessRole.TEXT)
    find :: proc(nodes: []AccessNode, name: string) -> (result: AccessNode, found: bool) {
        for node in nodes { if node.name == name { return node, true } }
        return
    }
    save, found := find(nodes[:count], "Save")
    testing.expect(t, found && save.role == .BUTTON && save.focusable && !save.focused)
    mute, _ := find(nodes[:count], "Mute")
    testing.expect(t, mute.role == .CHECKBOX && mute.on)
    volume, _ := find(nodes[:count], "Volume")
    testing.expect(t, volume.role == .SLIDER && abs(volume.value - 0.5) < 0.001)
    name, _ := find(nodes[:count], "Name")
    testing.expect(t, name.role == .TEXT_FIELD && name.text == "hello")
    kind, _ := find(nodes[:count], "Kind")
    testing.expect(t, kind.role == .COMBO_BOX && kind.text == "one" && !kind.open)
    // nothing that only decorates is listed
    for node in nodes[:count] { testing.expect(t, node.role != .OTHER) }
    // the focus is part of it
    UiFocus(&harness.ctx, save.id)
    frame(harness)
    build(&harness.ctx, options)
    UiEnd(&harness.ctx)
    focused, has := UiAccessFocused(&harness.ctx)
    testing.expect(t, has && focused.name == "Save")
    buffer: [1024]u8
    described: string = UiAccessDescribe(&harness.ctx, buffer[:])
    testing.expect(t, strings.contains(described, "button \"Save\" [focused]\n"), described)
    testing.expect(t, strings.contains(described, "checkbox \"Mute\" [on]\n"), described)
    testing.expect(t, strings.contains(described, "textbox \"Name\" = \"hello\"\n"), described)
    testing.expect(t, strings.has_prefix(described, "text \"Settings\"\n"), described)
    tiny: [20]u8
    cut: string = UiAccessDescribe(&harness.ctx, tiny[:])
    testing.expect(t, len(cut) <= len(tiny), "a small buffer is never overrun")
}

// Text that comes from the clipboard is checked at the edge: bad parts become U+FFFD, so a field never holds a broken character
@(test)
test_a_paste_of_bad_utf8_is_cleaned_at_the_edge :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [64]u8
    length: int
    for _ in 0 ..< 2 { fieldFrame(harness, pointerAt({20, 10}), buffer[:], &length) }
    fieldFrame(harness, pointerAt({20, 10}, true, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({20, 10}, false, false, true), buffer[:], &length)
    paste: Input = pointerAt({20, 10})
    paste.actions = {.PASTE}
    UiClipboardSet(&harness.ctx, "ab\xE2\x82cd\xFF\xC3\xA9")        // a cut euro sign, a stray byte, a good letter
    fieldFrame(harness, paste, buffer[:], &length)
    testing.expect_value(t, fieldText(buffer[:], length), "ab�cd�é")
    // good text is untouched
    length = 0
    UiClipboardSet(&harness.ctx, "café 日本 \U0001F600")
    fieldFrame(harness, paste, buffer[:], &length)
    testing.expect_value(t, fieldText(buffer[:], length), "café 日本 \U0001F600")
}

@(test)
test_edit_mode_keeps_presses_from_the_widgets_picks_the_element_and_covers_it_last :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    clicked: int
    page :: proc(harness: ^Harness, input: Input, clicked: ^int) {
        frame(harness, input)
        ctx: ^Context = &harness.ctx
        if UiWindow(ctx, "window", {0, 0}, {Fixed(300), {}}) {
            UiLabel(ctx, "a text")
            if UiButton(ctx, "Press", {Fixed(100), Fixed(28)}) { clicked^ += 1 }
        }
        UiEnd(ctx)
    }
    for _ in 0 ..< 3 { page(harness, pointerAt({-50, -50}), &clicked) }
    button, found := UiElementRect(&harness.ctx, UiIdPath("window", "Press"))
    testing.expect(t, found && button.z > 0)
    middle: Vec2 = {button.x + button.z * 0.5, button.y + button.w * 0.5}
    // without edit mode the click goes through
    page(harness, pointerAt(middle), &clicked)
    page(harness, pointerAt(middle, true, true), &clicked)
    page(harness, pointerAt(middle, false, false, true), &clicked)
    testing.expect_value(t, clicked, 1)
    // with it: the pointer over the button covers it, the press is the pick and the button does not get it
    panel: Rect = {500, 0, 200, 300}
    UiEditMode(&harness.ctx, true, panel)
    page(harness, pointerAt(middle), &clicked)
    hover, hovering := UiEditHover(&harness.ctx)
    testing.expect(t, hovering && hover.kind == .BUTTON && hover.rect == button, "the element under the pointer")
    covers: int
    last: Command
    for command in UiCommands(&harness.ctx) {
        if command.kind == .DRAW && command.info.kind == .EDIT_COVER { covers += 1 }
    }
    last = UiCommands(&harness.ctx)[len(UiCommands(&harness.ctx)) - 1]
    testing.expect_value(t, covers, 1)
    testing.expect(t, last.kind == .DRAW && last.info.kind == .EDIT_COVER && last.info.rect == button && .SELECTED not_in last.info.flags, "the cover is the last command: above everything")
    page(harness, pointerAt(middle, true, true), &clicked)
    page(harness, pointerAt(middle, false, false, true), &clicked)
    testing.expect_value(t, clicked, 1)                             // not clicked again
    picked, was_picked := UiEditPicked(&harness.ctx)
    testing.expect(t, was_picked && picked.kind == .BUTTON && picked.rect == button && EditTargetName(&picked) == "Press")
    last = UiCommands(&harness.ctx)[len(UiCommands(&harness.ctx)) - 1]
    testing.expect(t, last.info.kind == .EDIT_COVER && .SELECTED in last.info.flags, "the picked element has its own cover")
    // the panel is the panel's: a press there is not a pick and the pointer there covers nothing
    page(harness, pointerAt({550, 100}), &clicked)
    _, hovering = UiEditHover(&harness.ctx)
    testing.expect(t, !hovering)
    page(harness, pointerAt({550, 100}, true, true), &clicked)
    picked, _ = UiEditPicked(&harness.ctx)
    testing.expect(t, picked.rect == button, "the pick stays")
    // off: widgets work again and no cover is added
    UiEditMode(&harness.ctx, false)
    page(harness, pointerAt(middle), &clicked)
    page(harness, pointerAt(middle, true, true), &clicked)
    page(harness, pointerAt(middle, false, false, true), &clicked)
    testing.expect_value(t, clicked, 2)
    for command in UiCommands(&harness.ctx) { testing.expect(t, command.info.kind != .EDIT_COVER) }
}

// A text longer than the field: it moves to the left so that the caret stays in view, a click lands on the character that is under the pointer, and it goes back to its start when the focus is lost
@(test)
test_a_text_longer_than_the_field_scrolls_with_the_caret :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [256]u8
    length: int
    for _ in 0 ..< 2 { fieldFrame(harness, pointerAt({20, 10}), buffer[:], &length) }
    fieldFrame(harness, pointerAt({20, 10}, true, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({20, 10}, false, false, true), buffer[:], &length)
    chunk: Input = pointerAt({20, 10})
    copy(chunk.text[:], "0123456789")
    chunk.text_count = 10
    for _ in 0 ..< 8 { fieldFrame(harness, chunk, buffer[:], &length) }          // 80 characters
    testing.expect_value(t, length, 80)

    metrics: Metrics = DEFAULT_METRICS
    char_width: f32 = metrics.font_size * 0.5
    info: DrawInfo = seen.last[.TEXT_FIELD]
    visible: f32 = info.rect.z - 2 * metrics.padding.x
    caret: f32 = f32(info.cursor) * char_width
    testing.expect(t, caret > visible, "the text is longer than the field")
    testing.expect(t, info.scroll > 0, "the text moved to the left")
    testing.expect(t, caret - info.scroll <= visible && caret - info.scroll >= 0, "and the caret is in view")
    testing.expect(t, near(info.scroll, caret - visible + 2), "the caret is at the right edge: the least that shows it")

    // Home: the start is shown again; End: the end
    home: Input = pointerAt({20, 10})
    home.keys = {.HOME}
    home.actions = {.TEXT_LINE_START}
    fieldFrame(harness, home, buffer[:], &length)
    testing.expect(t, near(seen.last[.TEXT_FIELD].scroll, 0), "Home shows the start")
    end: Input = pointerAt({20, 10})
    end.keys = {.END}
    end.actions = {.TEXT_LINE_END}
    fieldFrame(harness, end, buffer[:], &length)
    scrolled: f32 = seen.last[.TEXT_FIELD].scroll
    testing.expect(t, scrolled > 0, "End shows the end")

    // a few steps left: the view stays until the caret would leave it on the left, then follows
    left: Input = pointerAt({20, 10})
    left.keys = {.LEFT}
    left.actions = {.TEXT_LEFT}
    for _ in 0 ..< 5 { fieldFrame(harness, left, buffer[:], &length) }
    testing.expect(t, near(seen.last[.TEXT_FIELD].scroll, scrolled), "a caret that is still in view does not move the text")
    for _ in 0 ..< 70 { fieldFrame(harness, left, buffer[:], &length) }
    info = seen.last[.TEXT_FIELD]
    testing.expect_value(t, info.cursor, 5)
    testing.expect(t, near(info.scroll, f32(info.cursor) * char_width), "walking left past the edge: the caret is at the left edge")

    // a click lands on the character that is at that place of the field, whatever the scroll is
    fieldFrame(harness, end, buffer[:], &length)
    info = seen.last[.TEXT_FIELD]
    shown_first: int = int((info.scroll / char_width) + 0.5)
    click_x: f32 = info.rect.x + metrics.padding.x + 10 * char_width + 1       // the 11th character that is shown
    fieldFrame(harness, pointerAt({click_x, 10}, true, true), buffer[:], &length)
    fieldFrame(harness, pointerAt({click_x, 10}, false, false, true), buffer[:], &length)
    testing.expect(t, abs(seen.last[.TEXT_FIELD].cursor - (shown_first + 10)) <= 1, "the click is mapped through the scroll")

    // a shorter text needs no scroll, and a field that has lost the focus shows its start
    length = 3
    fieldFrame(harness, pointerAt({20, 10}), buffer[:], &length)
    testing.expect(t, near(seen.last[.TEXT_FIELD].scroll, 0), "a text that fits is not moved")
    length = 80
    fieldFrame(harness, end, buffer[:], &length)
    testing.expect(t, seen.last[.TEXT_FIELD].scroll > 0)
    harness.ctx.focus = 0
    fieldFrame(harness, pointerAt({300, 250}), buffer[:], &length)
    testing.expect(t, near(seen.last[.TEXT_FIELD].scroll, 0), "without the focus the start is shown")
}

@(test)
test_exact_layout_keeps_zero_padding_and_gap :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    if UiPanel(&harness.ctx, "plain", {size = {Fixed(100), Fit()}}) {
        UiSpacer(&harness.ctx)
    }
    if UiPanel(&harness.ctx, "flush", {size = {Fixed(100), Fit()}, exact = true}) {
        ElementOpen(&harness.ctx, {id = 21, layout = {size = {Fixed(40), Fixed(20)}}})
        ElementClose(&harness.ctx)
        ElementOpen(&harness.ctx, {id = 22, layout = {size = {Fixed(40), Fixed(20)}}})
        ElementClose(&harness.ctx)
    }
    UiEnd(&harness.ctx)
    first, _ := UiElementRect(&harness.ctx, 21)
    second, _ := UiElementRect(&harness.ctx, 22)
    flush, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, "flush"))
    testing.expect(t, near(second.y, first.y + 20), "no gap between the children")
    testing.expect(t, near(flush.z, 100) && near(flush.w, 40), "no padding: the panel is as high as its two children")
}

@(test)
test_a_drag_past_the_edge_of_a_long_text_walks_the_cursor_along_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [128]u8
    text: string = "the quick brown fox jumps over the lazy dog and keeps running far away"
    copy(buffer[:], text)
    length: int = len(text)
    for _ in 0 ..< 2 { fieldFrame(harness, pointerAt({20, 10}), buffer[:], &length) }
    fieldFrame(harness, pointerAt({20, 10}, true, true), buffer[:], &length)
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Field"))
    start: int = state.cursor
    for _ in 0 ..< 30 { fieldFrame(harness, pointerAt({260, 10}, true), buffer[:], &length) }
    testing.expect(t, state.cursor > start + 2 && state.cursor < length - 10, "half a second past the edge: some letters, not the whole text")
    for _ in 0 ..< 600 { fieldFrame(harness, pointerAt({260, 10}, true), buffer[:], &length) }
    testing.expect_value(t, state.cursor, length)
    // back inside of the field: the cursor is where the pointer is, no longer walking
    fieldFrame(harness, pointerAt({100, 10}, true), buffer[:], &length)
    testing.expect(t, state.cursor > 0 && state.cursor < length, "the pointer inside of the field puts the cursor under it")
    fieldFrame(harness, pointerAt({100, 10}, false, false, true), buffer[:], &length)
}

// ---- popups stay inside the screen -------------------------------------------------------------------------------------------------------------------------

@(private = "file")
PopupCase :: struct {
    harness: ^Harness,
    options: []string,
    selected: int,
    top: f32,                   // where the box is: space above it
    left: f32,
    width: f32,                 // of the box, 0: what its options need
    combo: bool,
}

@(private = "file")
numberName :: proc(storage: ^[8]u8, number: int) -> string {
    copy(storage[:], "Item ")
    storage[5] = u8('0' + number / 10)
    storage[6] = u8('0' + number % 10)
    return string(storage[:7])
}

// One frame of a box at (left, top) that has a popup; the popup of the box is "popup" of its id
@(private = "file")
popupFrame :: proc(c: ^PopupCase, input: Input, screen: Vec2) {
    frame(c.harness, input, screen)
    ctx: ^Context = &c.harness.ctx
    if UiColumn(ctx, {padding = {left = c.left, top = c.top}}) {
        if c.combo {
            UiCombo(ctx, "Box", c.options, &c.selected, {}, 12)
        } else {
            UiDropdown(ctx, "Box", c.options, &c.selected, {Fixed(c.width) if c.width > 0 else Fit(), {}})
        }
    }
    UiEnd(ctx)
    UiRender(ctx)
}

// Open the popup of the box with a click on it
@(private = "file")
popupOpen :: proc(c: ^PopupCase, screen: Vec2) -> (box: Rect, popup: Rect, found: bool) {
    popupFrame(c, pointerAt({-100, -100}), screen)
    box, found = UiElementRect(&c.harness.ctx, UiIdPath("Box"))
    if !found { return }
    inside: Vec2 = {box.x + 10, box.y + 10}
    popupFrame(c, pointerAt(inside), screen)
    popupFrame(c, pointerAt(inside, down = true, pressed = true), screen)
    popupFrame(c, pointerAt(inside, released = true), screen)
    popupFrame(c, pointerAt(inside), screen)
    popupFrame(c, pointerAt(inside), screen)
    popup, found = UiElementRect(&c.harness.ctx, IdFromString("popup", UiIdPath("Box")))
    return
}

@(private = "file")
insideScreen :: proc(rect: Rect, screen: Vec2) -> bool {
    return rect.x >= -0.01 && rect.y >= -0.01 && rect.x + rect.z <= screen.x + 0.01 && rect.y + rect.w <= screen.y + 0.01
}

@(test)
test_popup_position_flips_to_the_side_with_room_and_is_pushed_inside :: proc(t: ^testing.T) {
    screen: Vec2 = {400, 300}
    parent: Rect = {100, 250, 80, 28}
    below: Vec2 = {0, 0}
    // under the box (LEFT_BOTTOM -> LEFT_TOP factors 0,1 and 0,0): the size 80 x 140 does not fit under y 278, but above
    position: Vec2 = popupInside({100, 278}, {80, 140}, parent, {0, 1}, {0, 0}, below, screen)
    testing.expect(t, near(position.y, 250 - 140), "it opens above the box")
    testing.expect(t, near(position.x, 100))
    // to the right of the parent (RIGHT_TOP -> LEFT_TOP) at the right edge: the left side
    position = popupInside({340, 50}, {100, 40}, {300, 50, 40, 28}, {1, 0}, {0, 0}, below, screen)
    testing.expect(t, near(position.x, 300 - 100), "a submenu goes to the left of its parent")
    // no side has the room: pushed to the screen, and a popup bigger than the screen is at the top
    position = popupInside({50, 100}, {100, 400}, {50, 72, 80, 28}, {0, 1}, {0, 0}, below, screen)
    testing.expect_value(t, position.y, f32(0))
    position = popupInside({350, 10}, {100, 20}, {20, 10, 30, 5}, {1, 0}, {0, 0}, below, screen)
    testing.expect(t, near(position.x, 300), "pushed in from the right edge")
    // a popup that fits stays where it was asked for
    position = popupInside({10, 40}, {50, 50}, {10, 12, 80, 28}, {0, 1}, {0, 0}, below, screen)
    testing.expect(t, near(position.x, 10) && near(position.y, 40))
}

@(test)
test_a_dropdown_at_the_bottom_opens_upwards_inside_of_the_screen :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [5]string = {"One", "Two", "Three", "Four", "Five"}
    c^ = {harness = harness, options = options[:], top = 250}
    screen: Vec2 = {400, 300}
    box, popup, found := popupOpen(c, screen)
    testing.expect(t, found, "the popup is open")
    testing.expect(t, insideScreen(popup, screen), "inside of the screen")
    testing.expect(t, popup.y + popup.w <= box.y + 0.01, "above the box, which is at the bottom")
}

@(test)
test_the_list_of_a_narrow_dropdown_is_as_wide_as_its_longest_option :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [2]string = {"One", "One that needs a lot more room than its box"}
    screen: Vec2 = {900, 300}
    c^ = {harness = harness, options = options[:], width = 80}
    box, popup, found := popupOpen(c, screen)
    needed: f32 = textWidth(&harness.ctx, options[1]) + harness.ctx.style.metrics.padding.x * 2
    testing.expect(t, found && near(box.z, 80) && popup.z >= needed, "the text is inside of the list")
    // at the right edge it is pushed in, and it is never wider than the screen
    harnessInit(harness)
    c^ = {harness = harness, options = options[:], width = 80, left = 810}
    _, popup, found = popupOpen(c, screen)
    testing.expect(t, found && insideScreen(popup, screen))
    // a box with room keeps its width
    harnessInit(harness)
    c^ = {harness = harness, options = options[:1], width = 200}
    box, popup, found = popupOpen(c, screen)
    testing.expect(t, found && near(popup.z, box.z))
}

@(test)
test_a_long_dropdown_is_split_into_columns_that_fit_the_height :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [30]string
    names: [30][8]u8
    for i in 0 ..< 30 { options[i] = numberName(&names[i], i) }
    c^ = {harness = harness, options = options[:], top = 100}
    screen: Vec2 = {900, 300}                           // wide: three columns of ten rows fit the width
    box, popup, found := popupOpen(c, screen)
    testing.expect(t, found)
    testing.expect(t, insideScreen(popup, screen), "the columns are inside of the screen")
    testing.expect(t, popup.w > box.z * 2, "three columns are wider than the box")
    testing.expect(t, popup.w <= screen.x, "and inside of the width")
}

@(test)
test_columns_wider_than_the_screen_scroll_sideways_with_the_wheel :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [40]string
    names: [40][8]u8
    for i in 0 ..< 40 { options[i] = numberName(&names[i], i) }
    c^ = {harness = harness, options = options[:], top = 20}
    screen: Vec2 = {400, 300}                           // four columns of 160 do not fit 400
    _, popup, found := popupOpen(c, screen)
    testing.expect(t, found)
    testing.expect(t, insideScreen(popup, screen), "the popup is inside of the screen")
    testing.expectf(t, near(popup.z, screen.x), "it is as wide as the screen: %v", popup)
    popup_id: Id = IdFromString("popup", UiIdPath("Box"))
    before: f32 = stateFind(&harness.ctx, popup_id).scroll.x
    wheel: Input = pointerAt({200, 150})
    wheel.wheel = {0, -1}
    popupFrame(c, pointerAt({200, 150}), screen)
    popupFrame(c, wheel, screen)
    popupFrame(c, pointerAt({200, 150}), screen)
    after: f32 = stateFind(&harness.ctx, popup_id).scroll.x
    testing.expect(t, before == 0 && after > 0, "the wheel moved the columns sideways")
}

@(test)
test_a_combo_at_the_bottom_shows_the_rows_that_fit :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [30]string
    names: [30][8]u8
    for i in 0 ..< 30 { options[i] = numberName(&names[i], i) }
    c^ = {harness = harness, options = options[:], top = 150, combo = true}
    screen: Vec2 = {400, 300}
    box, popup, found := popupOpen(c, screen)
    testing.expect(t, found)
    testing.expect(t, insideScreen(popup, screen), "twelve rows would leave the screen; the combo shows fewer")
    testing.expect(t, popup.w > 0 && box.z > 0)
}

@(private = "file")
popupKey :: proc(c: ^PopupCase, screen: Vec2, actions: Actions) {
    input: Input = pointerAt({-100, -100})
    input.actions = actions
    popupFrame(c, input, screen)
}

@(test)
test_the_keyboard_walks_across_the_columns_of_a_dropdown :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [30]string
    names: [30][8]u8
    for i in 0 ..< 30 { options[i] = numberName(&names[i], i) }
    c^ = {harness = harness, options = options[:], top = 100}
    screen: Vec2 = {900, 300}                           // three columns of ten
    popupKey(c, screen, {})
    popupKey(c, screen, {.DOWN})                        // the box
    popupKey(c, screen, {.ACCEPT})                      // opens on option 0
    popupKey(c, screen, {})
    popup: Id = IdFromString("popup", UiIdPath("Box"))
    focused :: proc(c: ^PopupCase, index: int, popup: Id, message: string, t: ^testing.T) {
        testing.expectf(t, UiFocused(&c.harness.ctx) == IdFromIndex(u32(index), popup), "%s (wanted option %d)", message, index)
    }
    focused(c, 0, popup, "opened on the chosen option", t)
    for _ in 0 ..< 9 { popupKey(c, screen, {.DOWN}) }
    focused(c, 9, popup, "down walks the column", t)
    popupKey(c, screen, {.DOWN})
    focused(c, 10, popup, "down at the bottom goes to the top of the next column", t)
    popupKey(c, screen, {.UP})
    focused(c, 9, popup, "up at the top goes to the bottom of the previous column", t)
    popupKey(c, screen, {.RIGHT})
    focused(c, 19, popup, "right keeps the row", t)
    popupKey(c, screen, {.LEFT})
    focused(c, 9, popup, "left keeps the row", t)
    popupKey(c, screen, {.PAGE_DOWN})
    focused(c, 10, popup, "page down goes to the top of the next column", t)
    popupKey(c, screen, {.PAGE_DOWN})
    focused(c, 20, popup, "and again", t)
    popupKey(c, screen, {.PAGE_DOWN})
    focused(c, 29, popup, "in the last column it goes to the last option", t)
    popupKey(c, screen, {.PAGE_UP})
    focused(c, 10, popup, "page up goes to the top of the previous column", t)
    popupKey(c, screen, {.PAGE_UP})
    focused(c, 0, popup, "and again", t)
    popupKey(c, screen, {.PAGE_UP})
    focused(c, 0, popup, "in the first column it stays on the first option", t)
    popupKey(c, screen, {.END})
    focused(c, 29, popup, "end goes to the last option", t)
    popupKey(c, screen, {.END})
    focused(c, 29, popup, "and stays there", t)
    popupKey(c, screen, {.HOME})
    focused(c, 0, popup, "home goes to the first option", t)
    popupKey(c, screen, {.PAGE_DOWN})
    popupKey(c, screen, {.HOME})
    focused(c, 0, popup, "home from another column", t)
}

@(test)
test_a_prefix_typed_into_a_dropdown_scrolls_its_column_into_view :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [40]string
    names: [40][8]u8
    for i in 0 ..< 40 { options[i] = numberName(&names[i], i) }          // "Item 0" .. "Item 39"
    c^ = {harness = harness, options = options[:], top = 20}
    screen: Vec2 = {400, 300}                           // four columns of ten, 400 wide shows two and a half
    popupKey(c, screen, {})
    popupKey(c, screen, {.DOWN})
    popupKey(c, screen, {.ACCEPT})
    popupKey(c, screen, {})
    popup: Id = IdFromString("popup", UiIdPath("Box"))
    testing.expect_value(t, stateFind(&harness.ctx, popup).scroll.x, f32(0))
    type :: proc(c: ^PopupCase, letters: string, screen: Vec2, pause: bool) {
        input: Input = pointerAt({-100, -100})
        input.text_count = u8(copy(input.text[:], letters))
        if pause { c.harness.ctx.type_idle = 10 }
        popupFrame(c, input, screen)
        popupFrame(c, pointerAt({-100, -100}), screen)
    }
    // the names are "Item 00" .. "Item 39", ten to a column
    type(c, "item 1", screen, true)
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(10, popup))
    testing.expect_value(t, stateFind(&harness.ctx, popup).scroll.x, f32(0))      // the second column is in view already
    type(c, "item 3", screen, true)                                                // a new prefix: Item 30, the first of the fourth column, which is out of view
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(30, popup))
    testing.expect(t, stateFind(&harness.ctx, popup).scroll.x > 0, "the columns scrolled")
    item, found := UiElementRect(&harness.ctx, IdFromIndex(30, popup))
    testing.expect(t, found && item.x >= 0 && item.x + item.z <= screen.x + 0.01, "the column of the focused option is inside of the window")
    scrolled: f32 = stateFind(&harness.ctx, popup).scroll.x
    type(c, "5", screen, false)                                                    // "item 35": the same column, the prefix goes on
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(35, popup))
    testing.expect_value(t, stateFind(&harness.ctx, popup).scroll.x, scrolled)
    type(c, "item 0", screen, true)                                                // after the last option the search wraps to the first column: scrolled back
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(0, popup))
    testing.expect_value(t, stateFind(&harness.ctx, popup).scroll.x, f32(0))
}

@(test)
test_a_typed_letter_jumps_to_the_next_option_that_starts_with_it :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [6]string = {"Apple", "Avocado", "banana", "Cherry", "Cranberry", "Date"}
    c^ = {harness = harness, options = options[:], top = 20}
    screen: Vec2 = {400, 300}
    popupKey(c, screen, {})
    popupKey(c, screen, {.DOWN})
    popupKey(c, screen, {.ACCEPT})
    popupKey(c, screen, {})
    type :: proc(c: ^PopupCase, letter: string, screen: Vec2, index: int, message: string, t: ^testing.T) {
        input: Input = pointerAt({-100, -100})
        input.text_count = u8(copy(input.text[:], letter))
        c.harness.ctx.type_idle = 10                    // a pause: a new prefix
        popupFrame(c, input, screen)
        popupFrame(c, pointerAt({-100, -100}), screen)
        testing.expectf(t, UiFocused(&c.harness.ctx) == IdFromIndex(u32(index), IdFromString("popup", UiIdPath("Box"))), "%s (wanted option %d)", message, index)
    }
    type(c, "c", screen, 3, "c goes to Cherry", t)
    type(c, "C", screen, 4, "again (any case) goes to the next one, Cranberry", t)
    type(c, "c", screen, 3, "and wraps around", t)
    type(c, "b", screen, 2, "a lower case option matches too", t)
    type(c, "z", screen, 2, "no option starts with z: the focus stays", t)
    type(c, "d", screen, 5, "d goes to Date", t)
}

@(test)
test_a_typed_letter_selects_the_next_row_of_a_table_that_starts_with_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 100}, {name = "Size", width = 80}})
    // row n starts with the letter n mod 26: only the rows in view are ever declared, so the text of the others comes from the program
    // the second column starts with the letter n mod 26 and the first with the letter that follows it
    table.list.labels = proc(row: int, column: int, data: rawptr) -> string {
        letters: string = "abcdefghijklmnopqrstuvwxyz"
        return letters[(row + column) % 26:][:1]
    }
    table.type_column = 2                                                        // the second column: its number + 1
    for _ in 0 ..< 3 { tableFrame(harness, &table, pointerAt({-10, -10})) }
    tableClick(harness, &table, {20, 28 + 5})
    testing.expect_value(t, table.list.selected, 0)
    type :: proc(harness: ^Harness, table: ^Table, letter: string) {
        input: Input = pointerAt({-10, -10})
        input.text_count = u8(copy(input.text[:], letter))
        harness.ctx.type_idle = 10                      // a pause: a new prefix
        tableFrame(harness, table, input)
    }
    type(harness, &table, "c")
    testing.expect_value(t, table.list.selected, 1)
    testing.expect(t, table.list.changed)
    type(harness, &table, "C")
    testing.expect_value(t, table.list.selected, 27)                             // the next row that starts with it, far out of view: the table scrolled to it
    type(harness, &table, "a")
    testing.expect_value(t, table.list.selected, 51)
    // the sorted column is read when `type_column` is 0, the first one shown when not sorted
    table.type_column = 0
    type(harness, &table, "b")
    testing.expect_value(t, table.list.selected, 53)                             // the first column: row 53 starts with b
    table.sort_column = 1
    type(harness, &table, "b")
    testing.expect_value(t, table.list.selected, 78)                             // the sorted second column: row 78 starts with b
    table.sort_column = VIRTUAL_NONE
    // without labels the letter does nothing
    table.list.labels = nil
    type(harness, &table, "c")
    testing.expect_value(t, table.list.selected, 78)
}

@(test)
test_a_typed_letter_focuses_the_next_list_box_item_that_starts_with_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    items: [5]string = {"Apple", "Avocado", "banana", "Cherry", "Cranberry"}
    names: [5]string = {"Apple##0", "Avocado##1", "banana##2", "Cherry##3", "Cranberry##4"}
    boxFrame :: proc(harness: ^Harness, input: Input, items: []string) {
        frame(harness, input)
        selected: int
        UiListBox(&harness.ctx, "L", items, &selected, 5)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    boxFrame(harness, pointerAt({-100, -100}), items[:])
    first: Input = pointerAt({-100, -100})
    first.actions = {.FOCUS_NEXT}
    boxFrame(harness, first, items[:])
    boxFrame(harness, pointerAt({-100, -100}), items[:])
    type :: proc(harness: ^Harness, letter: string, items: []string, names: []string, index: int, t: ^testing.T) {
        input: Input = pointerAt({-100, -100})
        input.text_count = u8(copy(input.text[:], letter))
        harness.ctx.type_idle = 10                      // a pause: a new prefix
        boxFrame(harness, input, items)
        boxFrame(harness, pointerAt({-100, -100}), items)
        testing.expectf(t, UiFocused(&harness.ctx) == UiIdPath("L", names[index]), "typing %s: wanted item %d", letter, index)
    }
    type(harness, "c", items[:], names[:], 3, t)
    type(harness, "c", items[:], names[:], 4, t)
    type(harness, "c", items[:], names[:], 3, t)
    type(harness, "b", items[:], names[:], 2, t)
    type(harness, "a", items[:], names[:], 0, t)
}

@(test)
test_typed_letters_make_a_prefix_that_times_out :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [7]string = {"Apple", "Avocado", "Banana", "Cherry", "Cranberry", "Crab", "Date"}
    c^ = {harness = harness, options = options[:], top = 20}
    screen: Vec2 = {400, 300}
    popupKey(c, screen, {})
    popupKey(c, screen, {.DOWN})
    popupKey(c, screen, {.ACCEPT})
    popupKey(c, screen, {})
    type :: proc(c: ^PopupCase, letter: string, screen: Vec2, index: int, message: string, t: ^testing.T, pause: bool = false) {
        input: Input = pointerAt({-100, -100})
        input.text_count = u8(copy(input.text[:], letter))
        if pause { c.harness.ctx.type_idle = 10 }
        popupFrame(c, input, screen)
        popupFrame(c, pointerAt({-100, -100}), screen)
        testing.expectf(t, UiFocused(&c.harness.ctx) == IdFromIndex(u32(index), IdFromString("popup", UiIdPath("Box"))), "%s (wanted option %d)", message, index)
    }
    type(c, "c", screen, 3, "c: Cherry", t, true)
    type(c, "r", screen, 4, "cr: the next one that starts with it, Cranberry", t)
    type(c, "a", screen, 4, "cra: Cranberry still matches, it stays", t)
    type(c, "b", screen, 5, "crab: Crab", t)
    type(c, "x", screen, 5, "crabx: nothing matches, the focus stays", t)
    type(c, "d", screen, 5, "crabxd: still nothing", t)
    type(c, "d", screen, 6, "after a pause d starts a new prefix: Date", t, true)
    // more than a second without a letter: the next one is a new prefix, here a letter that no option starts with
    c.harness.ctx.type_idle = 1.5
    type(c, "r", screen, 6, "r alone matches nothing: the old prefix is gone, the focus stays", t)
    type(c, "a", screen, 6, "ra: no option starts with it", t)
    type(c, "a", screen, 0, "after a pause a is a new prefix: Apple", t, true)
}

@(private = "file")
rowLabel: [2]u8                                     // the text a label proc returns is used at once, so one buffer does

@(test)
test_typed_letters_make_a_prefix_in_a_virtual_list :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    table: Table
    TableInit(&table, {{name = "Name", width = 100}, {name = "Size", width = 80}})
    // row n is two letters: the first changes every 26 rows
    table.list.labels = proc(row: int, column: int, data: rawptr) -> string {
        rowLabel[0], rowLabel[1] = u8('a' + (row / 26) % 26), u8('a' + row % 26)
        return string(rowLabel[:])
    }
    for _ in 0 ..< 3 { tableFrame(harness, &table, pointerAt({-10, -10})) }
    tableClick(harness, &table, {20, 28 + 5})
    type :: proc(harness: ^Harness, table: ^Table, letter: string, pause: bool) {
        input: Input = pointerAt({-10, -10})
        input.text_count = u8(copy(input.text[:], letter))
        if pause { harness.ctx.type_idle = 10 }
        tableFrame(harness, table, input)
    }
    type(harness, &table, "b", true)
    testing.expect_value(t, table.list.selected, 26)                              // "ba"
    type(harness, &table, "c", false)
    testing.expect_value(t, table.list.selected, 28)                              // "bc"
    type(harness, &table, "d", false)
    testing.expect_value(t, table.list.selected, 28)                              // "bcd" matches no row (two letters): it stays
}

@(test)
test_a_typed_prefix_scrolls_a_list_box_to_show_the_focused_item :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    items: [30]string
    names: [30][8]u8
    for i in 0 ..< 30 { items[i] = numberName(&names[i], i) }                  // "Item 00" .. "Item 29"
    boxFrame :: proc(harness: ^Harness, input: Input, items: []string) {
        frame(harness, input)
        selected: int
        UiListBox(&harness.ctx, "L", items, &selected, 5)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    boxFrame(harness, pointerAt({-100, -100}), items[:])
    first: Input = pointerAt({-100, -100})
    first.actions = {.FOCUS_NEXT}
    boxFrame(harness, first, items[:])
    boxFrame(harness, pointerAt({-100, -100}), items[:])
    type :: proc(harness: ^Harness, letters: string, items: []string, pause: bool) {
        input: Input = pointerAt({-100, -100})
        input.text_count = u8(copy(input.text[:], letters))
        if pause { harness.ctx.type_idle = 10 }
        boxFrame(harness, input, items)
        for _ in 0 ..< 3 { boxFrame(harness, pointerAt({-100, -100}), items) }   // the scroll follows the focus a frame later
    }
    inView :: proc(harness: ^Harness, index: int, name: string) -> bool {
        item, found := UiElementRect(&harness.ctx, UiIdPath("L", name))
        view, view_found := UiElementRect(&harness.ctx, UiIdPath("L"))
        return found && view_found && item.y >= view.y - 0.5 && item.y + item.w <= view.y + view.w + 0.5
    }
    testing.expect_value(t, UiScrollGet(&harness.ctx, UiIdPath("L")), f32(0))
    type(harness, "item 2", items[:], true)                                      // Item 20: far below the five rows in view
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("L", "Item 20##20"))
    testing.expect(t, UiScrollGet(&harness.ctx, UiIdPath("L")) > 0, "the list scrolled")
    testing.expect(t, inView(harness, 20, "Item 20##20"), "the focused item is inside of the list box")
    type(harness, "item 0", items[:], true)                                      // back to the top
    testing.expect_value(t, UiFocused(&harness.ctx), UiIdPath("L", "Item 00##0"))
    testing.expect_value(t, UiScrollGet(&harness.ctx, UiIdPath("L")), f32(0))
}

@(test)
test_a_typed_letter_jumps_to_the_next_menu_entry_that_starts_with_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    screen: Vec2 = {400, 300}
    ids: [5]Id                    // Open, Save, Save as, Quit, and the title: the ids of the entries depend on the popup they are in, so they are stored while declaring
    menuFrame :: proc(harness: ^Harness, input: Input, screen: Vec2, ids: ^[5]Id) {
        frame(harness, input, screen)
        ctx: ^Context = &harness.ctx
        if UiMenuBar(ctx) {
            if UiMenu(ctx, "File") {
                ids[0] = UiId(ctx, "Open"); UiMenuItem(ctx, "Open")
                ids[1] = UiId(ctx, "Save"); UiMenuItem(ctx, "Save")
                UiMenuItem(ctx, "Sync", enabled = false)
                ids[2] = UiId(ctx, "Save as")
                if UiMenu(ctx, "Save as") { UiMenuItem(ctx, "Copy") }
                ids[3] = UiId(ctx, "Quit"); UiMenuItem(ctx, "Quit")
            }
        }
        UiEnd(ctx)
        UiRender(ctx)
    }
    title, _ := UiElementRect(&harness.ctx, UiIdPath("File"))
    menuFrame(harness, pointerAt({-100, -100}), screen, &ids)
    title, _ = UiElementRect(&harness.ctx, UiIdPath("File"))
    at: Vec2 = {title.x + 6, title.y + 6}
    menuFrame(harness, pointerAt(at), screen, &ids)
    menuFrame(harness, pointerAt(at, down = true, pressed = true), screen, &ids)
    menuFrame(harness, pointerAt(at, released = true), screen, &ids)
    key: Input = pointerAt({-100, -100})
    key.actions = {.DOWN}
    menuFrame(harness, key, screen, &ids)
    menuFrame(harness, pointerAt({-100, -100}), screen, &ids)
    type :: proc(harness: ^Harness, letter: string, screen: Vec2, ids: ^[5]Id, index: int, t: ^testing.T, pause: bool = true) {
        input: Input = pointerAt({-100, -100})
        input.text_count = u8(copy(input.text[:], letter))
        if pause { harness.ctx.type_idle = 10 }         // a pause: a new prefix
        menuFrame(harness, input, screen, ids)
        menuFrame(harness, pointerAt({-100, -100}), screen, ids)
        testing.expectf(t, UiFocused(&harness.ctx) == ids[index], "typing %s: wanted entry %d", letter, index)
    }
    type(harness, "s", screen, &ids, 1, t)
    type(harness, "S", screen, &ids, 2, t)
    type(harness, "s", screen, &ids, 1, t)
    type(harness, "q", screen, &ids, 3, t)
    type(harness, "o", screen, &ids, 0, t)
    type(harness, "z", screen, &ids, 0, t)
    // a prefix: letters typed one after the other; the focused entry stays while it matches
    type(harness, "s", screen, &ids, 1, t)
    type(harness, "a", screen, &ids, 1, t, false)
    type(harness, "v", screen, &ids, 1, t, false)
    type(harness, "e", screen, &ids, 1, t, false)
    type(harness, " ", screen, &ids, 2, t, false)                  // "save " no longer matches Save: on to Save as
    type(harness, "a", screen, &ids, 2, t, false)
}

// A press on an entry of a submenu is a press inside the menu: the entry is used (it used to close the menu before the entry saw the click)
@(test)
test_an_entry_of_a_submenu_can_be_clicked :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    screen: Vec2 = {400, 300}
    used: int
    menuFrame :: proc(harness: ^Harness, input: Input, screen: Vec2, used: ^int) {
        frame(harness, input, screen)
        ctx: ^Context = &harness.ctx
        if UiMenuBar(ctx) {
            if UiMenu(ctx, "File") {
                UiMenuItem(ctx, "Open")
                if UiMenu(ctx, "Recent") { if UiMenuItem(ctx, "song.plugsess") { used^ += 1 } }
            }
        }
        UiEnd(ctx)
        UiRender(ctx)
    }
    menuFrame(harness, pointerAt({-100, -100}), screen, &used)
    title, _ := UiElementRect(&harness.ctx, UiIdPath("File"))
    at: Vec2 = {title.x + 6, title.y + 6}
    menuFrame(harness, pointerAt(at), screen, &used)
    menuFrame(harness, pointerAt(at, down = true, pressed = true), screen, &used)
    menuFrame(harness, pointerAt(at, released = true), screen, &used)
    menuFrame(harness, pointerAt(at), screen, &used)
    recent, found := UiElementRect(&harness.ctx, IdFromString("Recent", IdFromString("menu", UiIdPath("File"))))
    testing.expect(t, found, "the File menu is open")
    over: Vec2 = {recent.x + 6, recent.y + 6}
    for _ in 0 ..< 3 { menuFrame(harness, pointerAt(over), screen, &used) }
    entry_id: Id = IdFromString("song.plugsess", IdFromString("menu", IdFromString("Recent", IdFromString("menu", UiIdPath("File")))))
    entry, found_entry := UiElementRect(&harness.ctx, entry_id)
    testing.expect(t, found_entry, "the submenu is open under the pointer")
    on: Vec2 = {entry.x + 6, entry.y + 6}
    menuFrame(harness, pointerAt(on), screen, &used)
    menuFrame(harness, pointerAt(on, down = true, pressed = true), screen, &used)
    menuFrame(harness, pointerAt(on, released = true), screen, &used)
    testing.expect_value(t, used, 1)
}

@(test)
test_the_focused_option_of_a_scrolling_dropdown_is_scrolled_into_view :: proc(t: ^testing.T) {
    c: ^PopupCase = new(PopupCase)
    defer free(c)
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [40]string
    names: [40][8]u8
    for i in 0 ..< 40 { options[i] = numberName(&names[i], i) }
    c^ = {harness = harness, options = options[:], top = 20}
    screen: Vec2 = {400, 300}                           // four columns of ten, 400 wide shows two and a half
    popupKey(c, screen, {})
    popupKey(c, screen, {.DOWN})
    popupKey(c, screen, {.ACCEPT})
    popupKey(c, screen, {})
    popup: Id = IdFromString("popup", UiIdPath("Box"))
    testing.expect_value(t, stateFind(&harness.ctx, popup).scroll.x, f32(0))
    for _ in 0 ..< 3 {
        popupKey(c, screen, {.RIGHT})
        popupKey(c, screen, {})
    }
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(30, popup))
    testing.expect(t, stateFind(&harness.ctx, popup).scroll.x > 0, "the last column was scrolled into view")
    for _ in 0 ..< 3 {
        popupKey(c, screen, {.LEFT})
        popupKey(c, screen, {})
    }
    testing.expect_value(t, UiFocused(&harness.ctx), IdFromIndex(0, popup))
    testing.expect_value(t, stateFind(&harness.ctx, popup).scroll.x, f32(0))
}

@(test)
test_a_root_popup_is_only_pushed_inside_never_mirrored :: proc(t: ^testing.T) {
    screen: Vec2 = {400, 300}
    // attached to the root the "parent" is the screen: mirroring would put it at the bottom right, so it is only moved in
    position: Vec2 = popupInside({350, 280}, {100, 50}, {0, 0, 400, 300}, {0, 0}, {0, 0}, {350, 280}, screen, false)
    testing.expect(t, near(position.x, 300) && near(position.y, 250), "pushed in from the corner")
    position = popupInside({10, 20}, {100, 50}, {0, 0, 400, 300}, {0, 0}, {0, 0}, {10, 20}, screen, false)
    testing.expect(t, near(position.x, 10) && near(position.y, 20), "a popup that fits stays")
}

@(test)
test_clicking_the_chosen_option_of_a_dropdown_is_reported_as_picked :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: [3]string = {"Low", "Medium", "High"}
    selected: int = 0
    changed_count: int
    picked_count: int
    run :: proc(harness: ^Harness, input: Input, options: []string, selected: ^int, changed_count: ^int, picked_count: ^int) {
        frame(harness, input)
        if UiDropdown(&harness.ctx, "Quality", options, selected) { changed_count^ += 1 }
        if UiDropdownPicked(&harness.ctx, "Quality") { picked_count^ += 1 }
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    run(harness, pointerAt({-100, -100}), options[:], &selected, &changed_count, &picked_count)
    run(harness, pointerAt({20, 12}), options[:], &selected, &changed_count, &picked_count)
    run(harness, pointerAt({20, 12}, down = true, pressed = true), options[:], &selected, &changed_count, &picked_count)
    run(harness, pointerAt({20, 12}, released = true), options[:], &selected, &changed_count, &picked_count)
    run(harness, pointerAt({20, 12}), options[:], &selected, &changed_count, &picked_count)
    testing.expect_value(t, picked_count, 0)
    first_y: f32 = 28 + 2 + 14                           // the first option, the one that is chosen
    run(harness, pointerAt({20, first_y}), options[:], &selected, &changed_count, &picked_count)
    run(harness, pointerAt({20, first_y}, down = true, pressed = true), options[:], &selected, &changed_count, &picked_count)
    run(harness, pointerAt({20, first_y}, released = true), options[:], &selected, &changed_count, &picked_count)
    run(harness, pointerAt({20, first_y}), options[:], &selected, &changed_count, &picked_count)
    testing.expect_value(t, changed_count, 0)
    testing.expect_value(t, picked_count, 1)
}

@(test)
test_a_combo_box_that_reports_the_same_option_does_so_for_enter_and_a_click_only_when_asked :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    options: []string = {"Alpha", "Beta", "Gamma"}
    selected: int = 1
    combo :: proc(harness: ^Harness, options: []string, selected: ^int, report_same: bool, input: Input) -> bool {
        frame(harness, input)
        changed: bool = UiCombo(&harness.ctx, "Greek", options, selected, {Fixed(150), {}}, 4, report_same = report_same)
        UiEnd(&harness.ctx)
        return changed
    }
    for report_same in ([?]bool{false, true}) {
        away: Input = pointerAt({-50, -50})
        enter: Input = away
        enter.keys = {.ENTER}
        open :: proc(harness: ^Harness, options: []string, selected: ^int, report_same: bool) -> (changed: bool) {
            for _ in 0 ..< 2 { changed |= combo(harness, options, selected, report_same, pointerAt({20, 10})) }
            changed |= combo(harness, options, selected, report_same, pointerAt({20, 10}, true, true))
            changed |= combo(harness, options, selected, report_same, pointerAt({20, 10}, false, false, true))
            changed |= combo(harness, options, selected, report_same, pointerAt({-50, -50}))
            return
        }
        testing.expect(t, !open(harness, options, &selected, report_same), "opening takes nothing")
        // the highlighted option is the chosen one
        testing.expect_value(t, combo(harness, options, &selected, report_same, enter), report_same)
        testing.expect_value(t, selected, 1)
        testing.expect(t, !combo(harness, options, &selected, report_same, away), "one frame only")
        open(harness, options, &selected, report_same)
        cancel: Input = away
        cancel.actions = {.CANCEL}
        testing.expect(t, !combo(harness, options, &selected, report_same, cancel), "escape takes nothing")
        combo(harness, options, &selected, report_same, away)
    }
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_a_program_gives_all_widgets_of_a_kind_its_own_layout :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    harness.style.parts.kinds = {.TOGGLE}
    value: bool
    toggle :: proc(harness: ^Harness, value: ^bool, input: Input) -> (changed: bool, elements: int) {
        frame(harness, input)
        changed = UiToggle(&harness.ctx, "own", value, text = "Own")
        UiEnd(&harness.ctx)
        return changed, harness.ctx.element_count
    }
    _, built_in := toggle(harness, &value, {})
    // without the mark, the text twice: the widget works as before
    harness.style.parts.layouts.toggle = proc(ctx: ^Context, s: ^ToggleState) {
        if UiWidget(ctx, &s.widget, s.box) {
            UiText(ctx, "first", s.text, s.label.own, s.label.base)
            UiText(ctx, "second", s.text)
        }
    }
    _, own := toggle(harness, &value, {})
    testing.expect_value(t, own, built_in)
    rect, found := UiElementRect(&harness.ctx, UiIdPath("own"))
    testing.expect(t, found)
    point: Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    toggle(harness, &value, pointerAt(point))
    toggle(harness, &value, pointerAt(point, true, true))
    changed, _ := toggle(harness, &value, pointerAt(point, false, false, true))
    testing.expect(t, changed && value)
}

// The rectangles are the ones Chrome gives the same boxes in a flex container (box-sizing: border-box, what is fixed here has flex: none there)
@(test)
test_margins_place_children_as_css_does :: proc(t: ^testing.T) {
    Box :: struct { layout: Layout, rect: Rect }
    Case :: struct { parent: Box, children: []Box }
    sized :: proc(width: SizingAxis, height: SizingAxis, margin: Padding) -> Layout { return {size = {width, height}, margin = margin} }
    room: Size = {Fixed(200), Fixed(100)}
    row: LayoutDirection = .LEFT_TO_RIGHT
    cases: []Case = {
        // what grows takes what the margins leave
        {{{size = room, direction = row, padding = PaddingAll(5), gap = 10}, {0, 0, 200, 100}}, {{sized(Fixed(40), Fixed(20), {3, 4, 5, 6}), {8, 10, 40, 20}}, {sized(Grow(), Grow(), PaddingAll(2)), {64, 7, 129, 86}}}},
        // a parent that fits counts them
        {{{padding = PaddingAll(5), gap = 3}, {0, 0, 70, 54}}, {{sized(Fixed(40), Fixed(20), {4, 2, 1, 3}), {9, 6, 40, 20}}, {sized(Fixed(30), Fixed(10), {30, 0, 0, 7}), {35, 32, 30, 10}}}},
        {{{size = room, direction = row, align = {.CENTER, .CENTER}}, {0, 0, 200, 100}}, {{sized(Fixed(40), Fixed(20), {left = 20, top = 10}), {90, 45, 40, 20}}}},
        // two halves and their margins are more than there is
        {{{size = room, direction = row}, {0, 0, 200, 100}}, {{sized(Percent(0.5), Fixed(20), PaddingAll(10)), {10, 10, 80, 20}}, {sized(Percent(0.5), Fixed(20), PaddingAll(10)), {110, 10, 80, 20}}}},
        {{{size = room, direction = row}, {0, 0, 200, 100}}, {{sized(Percent(0.5), Fixed(20), PaddingAll(10)), {10, 10, 100, 20}}}},
        // one below zero pulls over the neighbor
        {{{size = room, direction = row}, {0, 0, 200, 100}}, {{sized(Fixed(40), Fixed(20), {}), {0, 0, 40, 20}}, {sized(Fixed(40), Fixed(20), {left = -10}), {30, 0, 40, 20}}}},
        {{{size = room, direction = row, align = {.RIGHT, .BOTTOM}}, {0, 0, 200, 100}}, {{sized(Fixed(40), Fixed(20), {right = 6, bottom = 8}), {154, 72, 40, 20}}}},
    }
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    for entry, number in cases {
        frame(harness)
        ElementOpen(&harness.ctx, {id = 10, layout = entry.parent.layout})
        for child, i in entry.children {
            ElementOpen(&harness.ctx, {id = Id(11 + i), layout = child.layout})
            ElementClose(&harness.ctx)
        }
        ElementClose(&harness.ctx)
        UiEnd(&harness.ctx)
        parent, _ := UiElementRect(&harness.ctx, 10)
        testing.expectf(t, parent == entry.parent.rect, "case %d: %v", number, parent)
        for child, i in entry.children {
            rect, _ := UiElementRect(&harness.ctx, Id(11 + i))
            testing.expectf(t, rect == child.rect, "case %d, child %d: %v, not %v", number, i, rect, child.rect)
        }
    }
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

// Boxes in a box, and where each has to be
@(private = "file")
PlacedBox :: struct { layout: Layout, rect: Rect }
@(private = "file")
PlacedCase :: struct { name: string, parent: PlacedBox, children: []PlacedBox }

@(private = "file")
expectPlaced :: proc(t: ^testing.T, cases: []PlacedCase) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    for entry in cases {
        frame(harness)
        ElementOpen(&harness.ctx, {id = 10, layout = entry.parent.layout})
        for child, i in entry.children {
            ElementOpen(&harness.ctx, {id = Id(11 + i), layout = child.layout})
            ElementClose(&harness.ctx)
        }
        ElementClose(&harness.ctx)
        UiEnd(&harness.ctx)
        parent, _ := UiElementRect(&harness.ctx, 10)
        testing.expectf(t, parent == entry.parent.rect, "%s: %v", entry.name, parent)
        for child, i in entry.children {
            rect, _ := UiElementRect(&harness.ctx, Id(11 + i))
            off: Rect = rect - child.rect
            testing.expectf(t, max(abs(off.x), abs(off.y), abs(off.z), abs(off.w)) < 0.01, "%s, child %d: %v, not %v", entry.name, i, rect, child.rect)
        }
    }
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

// The numbers are the ones of Chrome for the same boxes (`justify-content` and `margin: auto`)
@(test)
test_the_room_that_is_left_is_spread_as_css_does :: proc(t: ^testing.T) {
    box :: proc(width: f32 = 40, height: f32 = 20, auto_margin: PartEdges = {}) -> Layout { return {size = {Fixed(width), Fixed(height)}, auto_margin = auto_margin} }
    room: Size = {Fixed(200), Fixed(100)}
    row: LayoutDirection = .LEFT_TO_RIGHT
    expectPlaced(t, {
        {"between", {{size = room, direction = row, padding = PaddingAll(10), spread = .BETWEEN}, {0, 0, 200, 100}}, {{box(), {10, 10, 40, 20}}, {box(30), {95, 10, 30, 20}}, {box(20), {170, 10, 20, 20}}}},
        {"between, one grows", {{size = room, direction = row, gap = 10, spread = .BETWEEN}, {0, 0, 200, 100}}, {{box(), {0, 0, 40, 20}}, {{size = {Grow(), Fixed(20)}}, {50, 0, 150, 20}}}},
        {"between, one child", {{size = room, direction = row, spread = .BETWEEN}, {0, 0, 200, 100}}, {{box(), {0, 0, 40, 20}}}},
        {"around", {{size = room, direction = row, spread = .AROUND}, {0, 0, 200, 100}}, {{box(), {30, 0, 40, 20}}, {box(), {130, 0, 40, 20}}}},
        {"evenly", {{size = room, direction = row, gap = 6, spread = .EVENLY}, {0, 0, 200, 100}}, {{box(), {38, 0, 40, 20}}, {box(), {122, 0, 40, 20}}}},
        {"between, too much", {{size = room, direction = row, spread = .BETWEEN}, {0, 0, 200, 100}}, {{box(150), {0, 0, 150, 20}}, {box(150), {150, 0, 150, 20}}}},
        {"between, a column", {{size = room, align = {.CENTER, .TOP}, spread = .BETWEEN}, {0, 0, 200, 100}}, {{box(), {80, 0, 40, 20}}, {box(40, 30), {80, 70, 40, 30}}}},
        {"auto, all sides", {{size = room, direction = row}, {0, 0, 200, 100}}, {{box(auto_margin = {.LEFT, .TOP, .RIGHT, .BOTTOM}), {80, 40, 40, 20}}}},
        {"auto, left", {{size = room, direction = row, gap = 10, align = {.LEFT, .CENTER}}, {0, 0, 200, 100}}, {{box(), {0, 40, 40, 20}}, {box(auto_margin = {.LEFT}), {110, 40, 40, 20}}, {box(), {160, 40, 40, 20}}}},
        {"auto before the spread", {{size = room, direction = row, spread = .BETWEEN}, {0, 0, 200, 100}}, {{box(), {0, 0, 40, 20}}, {box(auto_margin = {.RIGHT}), {40, 0, 40, 20}}, {box(), {120, 0, 40, 20}}, {box(), {160, 0, 40, 20}}}},
        {"auto, a column", {{size = room}, {0, 0, 200, 100}}, {{box(auto_margin = {.LEFT, .RIGHT}), {80, 0, 40, 20}}, {box(auto_margin = {.LEFT, .TOP}), {160, 80, 40, 20}}}},
        {"auto, a page of a greatest width", {{size = room}, {0, 0, 200, 100}}, {{{size = {Grow(0, 120), Fixed(20)}, auto_margin = {.LEFT, .RIGHT}}, {40, 0, 120, 20}}}},
        {"auto, too wide", {{size = room}, {0, 0, 200, 100}}, {{box(240, 20, {.LEFT, .RIGHT}), {0, 0, 240, 20}}}},
    })
}

// The numbers are the ones of Chrome for the same boxes (`flex-wrap: wrap`), but for the shares in percent: see `Layout.wrap`
@(test)
test_a_row_wraps_as_css_does :: proc(t: ^testing.T) {
    box :: proc(width: f32, height: f32 = 20, auto_margin: PartEdges = {}, margin: Padding = {}) -> Layout { return {size = {Fixed(width), Fixed(height)}, auto_margin = auto_margin, margin = margin} }
    wide: Size = {width = Fixed(200)}
    room: Size = {Fixed(200), Fixed(100)}
    row: LayoutDirection = .LEFT_TO_RIGHT
    grows: Layout = {size = {Grow(60), Fixed(20)}}
    quarter: Layout = {size = {Percent(0.25), Fixed(20)}}
    expectPlaced(t, {
        {"wrap", {{size = wide, direction = row, wrap = true, gap = 10}, {0, 0, 200, 60}}, {{box(90), {0, 0, 90, 20}}, {box(90), {100, 0, 90, 20}}, {box(90, 30), {0, 30, 90, 30}}, {box(50), {100, 30, 50, 20}}}},
        {"lines further apart", {{size = wide, direction = row, wrap = true, gap = 10, line_gap = 25}, {0, 0, 200, 65}}, {{box(120), {0, 0, 120, 20}}, {box(120), {0, 45, 120, 20}}}},
        {"lines that touch", {{size = wide, direction = row, wrap = true, gap = 10, line_gap = -1}, {0, 0, 200, 40}}, {{box(95), {0, 0, 95, 20}}, {box(95), {105, 0, 95, 20}}, {box(95), {0, 20, 95, 20}}}},
        {"lines share what the gap leaves", {{size = room, direction = row, wrap = true, gap = 10, line_gap = 30}, {0, 0, 200, 100}}, {{box(120), {0, 0, 120, 20}}, {box(120), {0, 65, 120, 20}}}},
        {"lines share the height", {{size = room, direction = row, wrap = true, gap = 10, align = {.LEFT, .CENTER}}, {0, 0, 200, 100}}, {{box(120), {0, 10, 120, 20}}, {box(120, 30), {0, 60, 120, 30}}, {box(60, 10), {130, 70, 60, 10}}}},
        {"each line grows", {{size = wide, direction = row, wrap = true, gap = 10}, {0, 0, 200, 50}}, {{grows, {0, 0, 60, 20}}, {grows, {70, 0, 60, 20}}, {grows, {140, 0, 60, 20}}, {grows, {0, 30, 95, 20}}, {grows, {105, 30, 95, 20}}}},
        {"each line spreads", {{size = wide, direction = row, wrap = true, gap = 10, spread = .BETWEEN}, {0, 0, 200, 50}}, {{box(80), {0, 0, 80, 20}}, {box(80), {120, 0, 80, 20}}, {box(80), {0, 30, 80, 20}}}},
        {"auto margins", {{size = wide, direction = row, wrap = true}, {0, 0, 200, 40}}, {{box(80), {0, 0, 80, 20}}, {box(80, 20, {.LEFT}), {120, 0, 80, 20}}, {box(80, 20, {.LEFT, .RIGHT}), {60, 20, 80, 20}}}},
        {"margins", {{size = wide, direction = row, wrap = true, padding = PaddingAll(5)}, {0, 0, 200, 70}}, {{box(80, margin = PaddingAll(5)), {10, 10, 80, 20}}, {box(80, margin = PaddingAll(5)), {100, 10, 80, 20}}, {box(80, margin = PaddingAll(5)), {10, 40, 80, 20}}}},
        {"one as high as its line", {{size = room, direction = row, wrap = true, gap = 10}, {0, 0, 200, 100}}, {{{size = {Fixed(120), Grow(20)}}, {0, 0, 120, 45}}, {box(120), {0, 55, 120, 20}}}},
        {"one too wide", {{size = wide, direction = row, wrap = true}, {0, 0, 200, 60}}, {{box(40), {0, 0, 40, 20}}, {box(240), {0, 20, 240, 20}}, {box(40), {0, 40, 40, 20}}}},
        {"four quarters fill a line", {{size = wide, direction = row, wrap = true, gap = 8}, {0, 0, 200, 48}}, {{quarter, {0, 0, 44, 20}}, {quarter, {52, 0, 44, 20}}, {quarter, {104, 0, 44, 20}}, {quarter, {156, 0, 44, 20}}, {quarter, {0, 28, 44, 20}}}},
        {"nothing to wrap", {{size = wide, direction = row, wrap = true, gap = 8}, {0, 0, 200, 20}}, {{box(40), {0, 0, 40, 20}}}},
    })
}

// The numbers are the ones of Chrome for the same boxes (`align-content`)
@(test)
test_the_lines_are_placed_as_css_does :: proc(t: ^testing.T) {
    box :: proc(width: f32, height: f32 = 20) -> Layout { return {size = {Fixed(width), Fixed(height)}} }
    lines :: proc(place: AlignLines, height: f32 = 100, direction: LayoutDirection = .LEFT_TO_RIGHT) -> PlacedBox {
        size: Size = {Fixed(200), Fixed(height)} if direction == .LEFT_TO_RIGHT else {Fixed(height), Fixed(200)}
        return {{size = size, direction = direction, wrap = true, gap = 10, align_lines = place}, {0, 0, size.width.min, size.height.min}}
    }
    expectPlaced(t, {
        {"start", lines(.START), {{box(120), {0, 0, 120, 20}}, {box(120, 30), {0, 30, 120, 30}}}},
        {"center", lines(.CENTER), {{box(120), {0, 20, 120, 20}}, {box(120, 30), {0, 50, 120, 30}}}},
        {"end", lines(.END), {{box(120), {0, 40, 120, 20}}, {box(120, 30), {0, 70, 120, 30}}}},
        {"between", lines(.BETWEEN), {{box(120), {0, 0, 120, 20}}, {box(120, 30), {0, 70, 120, 30}}}},
        {"between, one line", lines(.BETWEEN), {{box(120), {0, 0, 120, 20}}}},
        {"around", lines(.AROUND), {{box(120), {0, 10, 120, 20}}, {box(120, 30), {0, 60, 120, 30}}}},
        {"evenly", lines(.EVENLY, 105), {{box(120), {0, 15, 120, 20}}, {box(120, 30), {0, 60, 120, 30}}}},
        {"center, one line", lines(.CENTER), {{box(120), {0, 40, 120, 20}}}},
        {"a row that does not wrap has none", {{size = {Fixed(200), Fixed(100)}, direction = .LEFT_TO_RIGHT, align_lines = .END}, {0, 0, 200, 100}}, {{box(120), {0, 0, 120, 20}}}},
        {"too high", lines(.EVENLY, 40), {{box(120), {0, 0, 120, 20}}, {box(120), {0, 30, 120, 20}}}},
        {"what grows is as high as its line", lines(.CENTER), {{{size = {Fixed(80), Grow()}}, {0, 30, 80, 40}}, {box(80, 40), {90, 30, 80, 40}}}},
        {"columns in the middle", lines(.CENTER, 100, .TOP_TO_BOTTOM), {{box(20, 120), {20, 0, 20, 120}}, {box(30, 120), {50, 0, 30, 120}}}},
        {"columns at the ends", lines(.BETWEEN, 100, .TOP_TO_BOTTOM), {{box(20, 120), {0, 0, 20, 120}}, {box(30, 120), {70, 0, 30, 120}}}},
    })
}

// The numbers are the ones of Chrome for the same boxes (`flex-flow: column wrap`), but for the shares in percent
@(test)
test_a_column_wraps_as_css_does :: proc(t: ^testing.T) {
    box :: proc(width: f32, height: f32, align_self: AlignSelf = .AUTO, auto_margin: PartEdges = {}, margin: Padding = {}) -> Layout { return {size = {Fixed(width), Fixed(height)}, align_self = align_self, auto_margin = auto_margin, margin = margin} }
    room: Size = {Fixed(200), Fixed(100)}
    half: Layout = {size = {Fixed(40), Percent(0.5)}}
    expectPlaced(t, {
        {"wrap", {{size = room, wrap = true, gap = 10, align_lines = .START}, {0, 0, 200, 100}}, {{box(40, 45), {0, 0, 40, 45}}, {box(60, 45), {0, 55, 60, 45}}, {box(30, 45), {70, 0, 30, 45}}}},
        {"lines further apart", {{size = room, wrap = true, gap = 10, line_gap = 25, align_lines = .START}, {0, 0, 200, 100}}, {{box(40, 60), {0, 0, 40, 60}}, {box(40, 60), {65, 0, 40, 60}}}},
        {"lines share the width", {{size = room, wrap = true, gap = 10, align = {.CENTER, .TOP}}, {0, 0, 200, 100}}, {{box(40, 60), {27.5, 0, 40, 60}}, {box(40, 60), {132.5, 0, 40, 60}}}},
        {"as wide as its line", {{size = room, wrap = true, gap = 10}, {0, 0, 200, 100}}, {{{size = {Grow(), Fixed(60)}}, {0, 0, 75, 60}}, {{size = {height = Fixed(60)}, align_self = .STRETCH}, {85, 0, 115, 60}}, {box(40, 30), {85, 70, 40, 30}}}},
        {"no wider than it may be", {{size = room, wrap = true}, {0, 0, 200, 100}}, {{{size = {Grow(0, 50), Fixed(60)}}, {0, 0, 50, 60}}, {box(0, 60), {100, 0, 0, 60}}}},
        {"each line grows", {{size = room, wrap = true, gap = 10, align_lines = .START}, {0, 0, 200, 100}}, {{{size = {Fixed(40), Grow(40)}}, {0, 0, 40, 45}}, {{size = {Fixed(40), Grow(40)}}, {0, 55, 40, 45}}, {{size = {Fixed(40), Grow(40)}}, {50, 0, 40, 100}}}},
        {"each line spreads", {{size = room, wrap = true, spread = .BETWEEN, align_lines = .START}, {0, 0, 200, 100}}, {{box(40, 40), {0, 0, 40, 40}}, {box(40, 40), {0, 60, 40, 40}}, {box(40, 40), {40, 0, 40, 40}}}},
        {"auto margins", {{size = room, wrap = true, align_lines = .START}, {0, 0, 200, 100}}, {{box(40, 60), {0, 0, 40, 60}}, {box(40, 60, auto_margin = {.TOP}), {40, 40, 40, 60}}}},
        {"margins and a padding", {{size = room, wrap = true, padding = PaddingAll(5), align_lines = .START}, {0, 0, 200, 100}}, {{box(40, 50, margin = PaddingAll(5)), {10, 10, 40, 50}}, {box(40, 50, margin = PaddingAll(5)), {60, 10, 40, 50}}}},
        {"at the end of its line", {{size = room, wrap = true, align_lines = .START}, {0, 0, 200, 100}}, {{box(40, 50), {0, 0, 40, 50}}, {box(20, 50, .END), {20, 50, 20, 50}}, {box(40, 50), {40, 0, 40, 50}}}},
        {"one too high", {{size = room, wrap = true, align_lines = .START}, {0, 0, 200, 100}}, {{box(40, 40), {0, 0, 40, 40}}, {box(40, 140), {40, 0, 40, 140}}, {box(40, 40), {80, 0, 40, 40}}}},
        {"a height that is not limited", {{size = {width = Fixed(200)}, wrap = true}, {0, 0, 200, 120}}, {{box(40, 60), {0, 0, 40, 60}}, {box(40, 60), {0, 60, 40, 60}}}},
        {"a greatest height", {{size = {Fixed(200), Fit(0, 100)}, wrap = true, align_lines = .START}, {0, 0, 200, 60}}, {{box(40, 60), {0, 0, 40, 60}}, {box(40, 60), {40, 0, 40, 60}}}},
        {"as wide as its lines", {{size = {height = Fixed(100)}, wrap = true, gap = 10, padding = PaddingAll(5)}, {0, 0, 90, 100}}, {{box(40, 60), {5, 5, 40, 60}}, {box(30, 60), {55, 5, 30, 60}}}},
        {"as wide and as high as its lines", {{size = {height = Fit(0, 100)}, wrap = true}, {0, 0, 60, 90}}, {{box(40, 30), {0, 0, 40, 30}}, {box(40, 60), {0, 30, 40, 60}}, {box(20, 70), {40, 0, 20, 70}}}},
        {"two halves fill a line", {{size = room, wrap = true, gap = 10, align_lines = .START}, {0, 0, 200, 100}}, {{half, {0, 0, 40, 45}}, {half, {0, 55, 40, 45}}, {half, {50, 0, 40, 45}}}},
    })
}

// What has the width of its line gives it to what is in it, a text breaks for the width there is before the lines do, and a column gets only the height its parent has left
@(test)
test_what_is_in_a_column_that_wraps_follows_its_line :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ctx: ^Context = &harness.ctx
    ElementOpen(ctx, {id = 10, layout = {size = {Fixed(200), Fixed(120)}}})
    ElementOpen(ctx, {id = 11, layout = {size = {Fixed(200), Fixed(20)}}})
    ElementClose(ctx)
    ElementOpen(ctx, {id = 12, layout = {size = {width = Grow(), height = Grow()}, wrap = true, stretch = true}})
    for i in 0 ..< 3 {
        ElementOpen(ctx, {id = Id(20 + i), layout = {direction = .LEFT_TO_RIGHT}})
        ElementOpen(ctx, {id = Id(30 + i), layout = {size = {Fixed(10), Fixed(50)}}})
        ElementClose(ctx)
        ElementOpen(ctx, {id = Id(40 + i), layout = {size = {width = Grow(), height = Grow()}}})
        ElementClose(ctx)
        ElementClose(ctx)
    }
    ElementOpen(ctx, {id = 50, layout = {size = {Fixed(90), Fixed(90)}}, absolute = {enabled = true}})
    ElementClose(ctx)
    ElementClose(ctx)
    ElementClose(ctx)
    UiEnd(ctx)
    for wanted in ([]struct { id: Id, rect: Rect }{{12, {0, 20, 200, 100}}, {20, {0, 20, 100, 50}}, {21, {0, 70, 100, 50}}, {22, {100, 20, 100, 50}}, {40, {10, 20, 90, 50}}, {42, {110, 20, 90, 50}}, {50, {0, 20, 90, 90}}}) {
        rect, _ := UiElementRect(ctx, wanted.id)
        testing.expect_value(t, rect, wanted.rect)
    }

    // the font of the tests: a letter is 5 wide at 10
    @(static, rodata) columns := BoxStyle{wrap = .YES, align_lines = .START, width = {kind = .FIXED, min = 60, max = 60}, height = {kind = .FIXED, min = 30, max = 30}, zero = {.GAP, .PADDING}}
    @(static, rodata) words := TextStyle{size = 10, wrap = .WORDS}
    frame(harness)
    if UiContainer(ctx, "columns", &columns) {
        UiText(ctx, "two lines", "aaaa bbbb cccc", &words)
        UiText(ctx, "one", "aaaa", &words)
        UiText(ctx, "next", "aaaa", &words)
    }
    UiEnd(ctx)
    texts: []Element = ctx.elements[ctx.element_count - 3:ctx.element_count]
    testing.expect_value(t, texts[0].text.line_count, 2)
    testing.expect_value(t, texts[1].rect, Rect{0, 20, 20, 10})
    testing.expect_value(t, texts[2].rect, Rect{60, 0, 20, 10})
    testing.expect_value(t, ctx.problems, Problems{})
}

// The gap of the lines is the one of the children until a style says it, and a nearer `gap` is one for both
@(test)
test_a_style_gives_the_lines_a_gap :: proc(t: ^testing.T) {
    base: BoxStyle = {gap = 4, line_gap = 9}
    zero: BoxStyle = {zero = {.LINE_GAP}}
    layout: Layout
    layoutOver(&layout, &base)
    testing.expect_value(t, lineGap(&layout), 9)
    layoutOver(&layout, &zero)
    testing.expect_value(t, lineGap(&layout), 0)
    layoutOver(&layout, &BoxStyle{gap = 6})
    testing.expect_value(t, lineGap(&layout), 6)
    testing.expect_value(t, BoxResolve({&BoxStyle{gap = 6}, &base}, {}).line_gap, 0)
    testing.expect_value(t, BoxResolve({&zero, &base}, {}).line_gap, 0)
    UiStyleOver(&zero, &base)
    testing.expect(t, zero.line_gap == 9 && zero.zero == {})
}

// What is around the row: a column that fits counts the lines, a text wraps before the lines break, a child of its own place is in no line, and a scrolling box knows how far it goes
@(test)
test_the_lines_of_a_row_make_what_holds_it_higher :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ctx: ^Context = &harness.ctx
    ElementOpen(ctx, {id = 10, layout = {size = {width = Fixed(100)}}, clip = {vertical = true}})
    ElementOpen(ctx, {id = 11, layout = {size = {width = Grow()}, direction = .LEFT_TO_RIGHT, wrap = true, gap = 4}})
    for i in 0 ..< 5 {
        ElementOpen(ctx, {id = Id(20 + i), layout = {size = {Fixed(30), Fixed(10)}}})
        ElementClose(ctx)
    }
    ElementOpen(ctx, {id = 30, layout = {size = {Fixed(90), Fixed(90)}}, absolute = {enabled = true}})
    ElementClose(ctx)
    ElementClose(ctx)
    ElementOpen(ctx, {id = 12, layout = {size = {Fixed(10), Fixed(10)}}})
    ElementClose(ctx)
    ElementClose(ctx)
    UiEnd(ctx)
    inner, _ := UiElementRect(ctx, 11)
    testing.expect_value(t, inner, Rect{0, 0, 100, 24})
    last, _ := UiElementRect(ctx, 24)
    testing.expect_value(t, last, Rect{34, 14, 30, 10})
    after, _ := UiElementRect(ctx, 12)
    testing.expect_value(t, after, Rect{0, 24, 10, 10})
}

// The font of the tests: a letter is 5 wide at 10
@(test)
test_a_style_gives_a_text_its_lines_its_letters_and_its_wrapping :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    ctx: ^Context = &harness.ctx
    @(static, rodata) page := BoxStyle{width = {kind = .FIXED, min = 60, max = 60}, zero = {.GAP, .PADDING}}
    @(static, rodata) shared := TextStyle{size = 10, wrap = .WORDS, line_height = 1.5, letter_spacing = 1}
    @(static, rodata) plain := TextStyle{wrap = .NO, line_height = 1, zero = {.LETTER_SPACING}}
    @(static, rodata) dots := TextStyle{size = 10, wrap = .DOTS, letter_spacing = -1}
    @(static, rodata) right := TextStyle{size = 10, align = .RIGHT, letter_spacing = 1, line_height = 2}
    frame(harness)
    if UiContainer(ctx, "page", &page) {
        UiText(ctx, "spaced", "aaaa bbbb cccc", &shared)               // 6 a letter: nine of them and a space are 54
        UiText(ctx, "plain", "aaaa bbbb cccc", &plain, &shared)        // what the shared style has is taken away: one line of 70
        UiText(ctx, "dots", "abcdefghijklmnopqrstuvwxyz", &dots)       // 4 a letter: 12 for the dots and twelve letters
        UiText(ctx, "right", "ab\nabcd", &right)
        UiText(ctx, "call", "aaaa bbbb cccc", nil, nil, .WORDS)
    }
    UiEnd(ctx)
    texts: []Element = ctx.elements[ctx.element_count - 5:ctx.element_count]
    line :: proc(ctx: ^Context, element: ^Element, number: int) -> string {
        found: TextLine = ctx.lines[int(element.text.line_start) + number]
        return element.text.text[found.start:found.start + found.length]
    }
    testing.expect_value(t, texts[0].rect, Rect{0, 0, 60, 30})
    testing.expect_value(t, texts[0].text.line_count, 2)
    testing.expect_value(t, line(ctx, &texts[0], 0), "aaaa bbbb")
    testing.expect_value(t, ctx.lines[texts[0].text.line_start].width, 54)
    testing.expect_value(t, texts[1].rect, Rect{0, 30, 70, 10})
    testing.expect_value(t, texts[1].text.line_count, 1)
    testing.expect_value(t, line(ctx, &texts[2], 0), "abcdefghijkl")
    testing.expect_value(t, ctx.lines[texts[2].text.line_start].width, 60)
    testing.expect_value(t, texts[3].rect.w, 40)
    testing.expect(t, texts[4].text.line_count > 1, "the call decides where no style does")
    // the glyphs are in the middle of the height of a line, as of CSS, and a line ends at the right with the room of its last letter
    drawn: int
    for command in ctx.commands[:ctx.command_count] {
        if command.info.name != "ab\nabcd" { continue }
        wanted: Rect = {texts[3].rect.x + texts[3].rect.z - (12 if drawn == 0 else 24), texts[3].rect.y + 5 + f32(drawn) * 20, 12 if drawn == 0 else 24, 10}
        testing.expect_value(t, command.info.rect, wanted)
        drawn += 1
    }
    testing.expect_value(t, drawn, 2)
    testing.expect_value(t, ctx.problems, Problems{})
}

@(test)
test_a_shared_text_style_takes_the_letters_of_another :: proc(t: ^testing.T) {
    under: TextStyle = {letter_spacing = 2, line_height = 1.2}
    UiStyleOver(&under, &TextStyle{zero = {.LETTER_SPACING}, wrap = .WORDS})
    testing.expect(t, under.letter_spacing == 0 && .LETTER_SPACING in under.zero && under.line_height == 1.2 && under.wrap == .WORDS)
    UiStyleOver(&under, &TextStyle{letter_spacing = 3, line_height = 2})
    testing.expect(t, under.letter_spacing == 3 && under.zero == {} && under.line_height == 2 && under.wrap == .WORDS)
}

@(test)
test_a_style_spreads_wraps_and_centers :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static, rodata) page := BoxStyle{direction = .HORIZONTAL, wrap = .YES, spread = .BETWEEN, width = {kind = .FIXED, min = 100, max = 100}, zero = {.GAP, .PADDING}}
    @(static, rodata) item := BoxStyle{width = {kind = .FIXED, min = 40, max = 40}, height = {kind = .FIXED, min = 10, max = 10}, auto_margin = {.LEFT, .RIGHT}}
    @(static, rodata) plain := BoxStyle{zero = {.AUTO_MARGIN}}
    @(static, rodata) sign := IconStyle{size = 10, auto_margin = {.LEFT}}
    frame(harness)
    if UiContainer(&harness.ctx, "page", &page) {
        if UiContainer(&harness.ctx, "a", &plain, &item) {}
        if UiContainer(&harness.ctx, "b", &plain, &item) {}
        if UiContainer(&harness.ctx, "c", &item) {}
        UiPicture(&harness.ctx, "sign", .FOLDER, &sign)
    }
    UiEnd(&harness.ctx)
    // the third line of room is in three equal shares: two at the box, one before the sign
    third: f32 = 50.0 / 3
    rects: [5]Rect = {{0, 0, 100, 20}, {0, 0, 40, 10}, {60, 0, 40, 10}, {third, 10, 40, 10}, {90, 10, 10, 10}}
    first: int = harness.ctx.element_count - len(rects)
    for wanted, i in rects {
        off: Rect = harness.ctx.elements[first + i].rect - wanted
        testing.expectf(t, max(abs(off.x), abs(off.y), abs(off.z), abs(off.w)) < 0.01, "%d: %v, not %v", i, harness.ctx.elements[first + i].rect, wanted)
    }
}

@(test)
test_a_style_gives_a_box_a_text_and_a_line_their_margins :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static, rodata) box := BoxStyle{width = {kind = .FIXED, min = 100, max = 100}}
    @(static, rodata) words := TextStyle{margin = {4, 0, 2, 0}}
    @(static, rodata) sign := IconStyle{margin = {5, 0, 1, 0}, size = 10}
    @(static, rodata) thick := BoxStyle{height = {kind = .FIXED, min = 6, max = 6}, margin = {10, 10, 3, 3}}
    @(static, rodata) over := BoxStyle{place = .OVER, anchor = .RIGHT_BOTTOM, width = {kind = .FIXED, min = 10, max = 10}, height = {kind = .FIXED, min = 10, max = 10}, margin = {0, 2, 0, 3}}
    @(static, rodata) none := BoxStyle{zero = {.MARGIN}}
    @(static, rodata) shared := BoxStyle{margin = {9, 9, 9, 9}}
    frame(harness)
    if UiContainer(&harness.ctx, "box", &box) {
        UiText(&harness.ctx, "words", "ab", &words)
        UiPicture(&harness.ctx, "sign", .FOLDER, &sign)
        UiSeparator(&harness.ctx, &thick)
        if UiContainer(&harness.ctx, "over", &over) {}
        if UiContainer(&harness.ctx, "none", &none, &shared, {Fixed(1), Fixed(1)}) {}
    }
    UiEnd(&harness.ctx)
    rects: [6]Rect = {{0, 0, 100, 42}, {4, 2, 16, 16}, {5, 19, 10, 10}, {10, 32, 80, 6}, {88, 29, 10, 10}, {0, 41, 1, 1}}
    first: int = harness.ctx.element_count - len(rects)
    for wanted, i in rects { testing.expect_value(t, harness.ctx.elements[first + i].rect, wanted) }
}

// Every container that fades is announced with its own opacity, the style hears of the one of all around it, and it ends also when the commands are full
@(test)
test_containers_fade_with_what_is_in_them :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) heard: [dynamic; 16]f32
    clear(&heard)
    harness.style.fade = proc(ctx: ^Context, opacity: f32) { append(&heard, opacity) }
    @(static, rodata) half := BoxStyle{opacity = 0.5, fill = {role = .SURFACE}}
    @(static, rodata) none := BoxStyle{zero = {.OPACITY}}
    @(static, rodata) solid := BoxStyle{opacity = 1}
    frame(harness, {})
    ctx: ^Context = &harness.ctx
    if UiContainer(ctx, "a", &half) {
        if UiContainer(ctx, "b", nil, &half) {}
        if UiContainer(ctx, "c", &none, &half) {}
        if UiContainer(ctx, "d", &solid, &half) {}
    }
    UiEnd(ctx)
    begins, ends: int
    for command in UiCommands(ctx) {
        #partial switch command.kind {
        case .FADE_BEGIN: begins += 1
        case .FADE_END: ends += 1
        }
    }
    testing.expect(t, begins == 3 && ends == 3)
    UiRender(ctx)
    expected: [6]f32 = {0.5, 0.25, 0.5, 0, 0.5, 1}
    testing.expect_value(t, len(heard), len(expected))
    for value, i in expected { testing.expect_value(t, heard[i], value) }
    // the last end is missing
    clear(&heard)
    UiRenderRange(ctx, 0, ctx.command_count - 1)
    testing.expect_value(t, heard[len(heard) - 1], f32(1))
}

// A container with several drawings is blended as one picture where the style can do it, in the rectangle that holds them all, and is not made fainter a second time
@(test)
test_a_container_that_fades_is_one_picture :: proc(t: ^testing.T) {
    Heard :: struct { rect: Rect, opacity: f32, begin: bool }
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) groups: [dynamic; 16]Heard
    @(static) fades: [dynamic; 16]f32
    @(static) refuse: bool
    clear(&groups)
    clear(&fades)
    refuse = false
    harness.style.fade = proc(ctx: ^Context, opacity: f32) { append(&fades, opacity) }
    harness.style.group = proc(ctx: ^Context, rect: Rect, opacity: f32, begin: bool) -> bool {
        if begin && refuse { return false }
        append(&groups, Heard{rect, opacity, begin})
        return true
    }
    @(static, rodata) box := BoxStyle{width = {kind = .FIXED, min = 100, max = 100}, height = {kind = .FIXED, min = 40, max = 40}, fill = {role = .SURFACE}}
    @(static, rodata) half := BoxStyle{opacity = 0.5}
    @(static, rodata) fifth := BoxStyle{opacity = 0.2}
    @(static, rodata) none := BoxStyle{zero = {.OPACITY}}
    frame(harness, {})
    ctx: ^Context = &harness.ctx
    if UiContainer(ctx, "a", &half, &box) {
        if UiContainer(ctx, "b", &fifth, &box) {}
    }
    if UiContainer(ctx, "unseen", &none, &box) {}
    if UiContainer(ctx, "text", &half) { UiText(ctx, "words", "ab") }
    UiEnd(ctx)
    UiRender(ctx)
    M :: GROUP_MARGIN
    expected := []Heard{
        {{-M, -M, 100 + 2 * M, 40 + 2 * M}, 0.5, true}, {{-M, -M, 100 + 2 * M, 40 + 2 * M}, 0.2, true}, {{}, 0.2, false}, {{}, 0.5, false},
    }
    testing.expect_value(t, len(groups), len(expected))
    for wanted, i in expected[:min(len(groups), len(expected))] {
        testing.expect(t, groups[i].rect == wanted.rect && groups[i].begin == wanted.begin && near(groups[i].opacity, wanted.opacity))
    }
    // not seen: left out; one text: fainter by itself
    faint := []f32{0, 1, 0.5, 1}
    testing.expect_value(t, len(fades), len(faint))
    for wanted, i in faint[:min(len(fades), len(faint))] { testing.expect_value(t, fades[i], wanted) }
    // both ends are missing
    clear(&groups)
    last: int
    for command, i in UiCommands(ctx) { if command.kind == .FADE_END { last = i; break } }
    UiRenderRange(ctx, 0, last)
    testing.expect_value(t, len(groups), 4)
    testing.expect(t, !groups[2].begin && near(groups[2].opacity, 0.2) && !groups[3].begin && groups[3].opacity == 0.5)
    // it cannot be done: each drawing is fainter
    clear(&groups)
    clear(&fades)
    refuse = true
    UiRender(ctx)
    testing.expect(t, len(groups) == 0 && len(fades) == 8 && fades[0] == 0.5 && near(fades[1], 0.1))
}

// One number for all sides and one for each: the style that is nearer wins, and in one style the four do
@(test)
test_a_border_is_one_width_or_four :: proc(t: ^testing.T) {
    base: BoxStyle = {border_widths = {1, 2, 3, 4}, radii = {5, 0, 0, 0}, opacity = 0.5}
    own: BoxStyle = {border_width = 6, zero = {.RADIUS}}
    result: BoxStyle = BoxResolve({&own, &base}, {})
    testing.expect(t, result.border_width == 6 && result.border_widths == {} && result.radii == {} && result.opacity == 0.5)
    result = BoxResolve({&base, &own}, {})
    testing.expect(t, result.border_widths == {1, 2, 3, 4} && result.radii == {5, 0, 0, 0})
    // put over a shared style
    under: BoxStyle = {border_widths = {left = 1}, zero = {.RADIUS, .OPACITY}}
    UiStyleOver(&under, &BoxStyle{border_width = 2, radii = {right_top = 3}, opacity = 0.2})
    testing.expect(t, under.border_widths == {} && under.border_width == 2 && under.radii == {0, 3, 0, 0} && under.opacity == 0.2 && under.zero == {})
}

// A color for the border is one for all sides and goes over the ones of the sides in the style below it; in one style the sides go before it
@(test)
test_a_border_has_a_color_for_each_side :: proc(t: ^testing.T) {
    red, green, blue: Paint = {color = {255, 0, 0, 255}}, {color = {0, 255, 0, 255}}, {role = .ACCENT}
    base: BoxStyle = {border = red, border_colors = {top = green, left = blue}}
    result: BoxStyle = BoxResolve({nil, &base}, {})
    testing.expect(t, result.border == red && result.border_colors == {top = green, left = blue})
    result = BoxResolve({&BoxStyle{border_colors = {top = blue}}, &base}, {})
    testing.expect(t, result.border == red && result.border_colors == {top = blue, left = blue})
    result = BoxResolve({&BoxStyle{border = green, border_colors = {bottom = red}}, &base}, {})
    testing.expect(t, result.border == green && result.border_colors == {bottom = red})
}

// The numbers are the ones of Chrome for the same boxes (`align-self` and `align-items: stretch`)
@(test)
test_a_child_aligns_itself_as_css_does :: proc(t: ^testing.T) {
    box :: proc(self: AlignSelf = .AUTO, width: f32 = 40, height: f32 = 20, auto_margin: PartEdges = {}, margin: Padding = {}) -> Layout {
        return {size = {Fixed(width), Fixed(height)}, align_self = self, auto_margin = auto_margin, margin = margin}
    }
    high :: proc(least: f32 = 0, most: f32 = 0, self: AlignSelf = .AUTO, width: f32 = 40, auto_margin: PartEdges = {}) -> Layout { return {size = {Fixed(width), Fit(least, most)}, align_self = self, auto_margin = auto_margin} }
    room: Size = {Fixed(200), Fixed(100)}
    wide: Size = {width = Fixed(200)}
    row: LayoutDirection = .LEFT_TO_RIGHT
    expectPlaced(t, {
        {"a row", {{size = room, direction = row, gap = 10}, {0, 0, 200, 100}}, {{box(.START), {0, 0, 40, 20}}, {box(.CENTER), {50, 40, 40, 20}}, {box(.END), {100, 80, 40, 20}}, {high(self = .STRETCH), {150, 0, 40, 100}}}},
        {"before the parent", {{size = room, direction = row, align = {.LEFT, .CENTER}}, {0, 0, 200, 100}}, {{box(), {0, 40, 40, 20}}, {box(.START), {40, 0, 40, 20}}, {box(.END, margin = {bottom = 10}), {80, 70, 40, 20}}}},
        {"a column", {{size = room, padding = PaddingAll(10)}, {0, 0, 200, 100}}, {{box(), {10, 10, 40, 20}}, {box(.CENTER), {80, 30, 40, 20}}, {box(.END), {150, 50, 40, 20}}, {{size = {height = Fixed(20)}, align_self = .STRETCH, margin = {5, 5, 0, 0}}, {15, 70, 170, 20}}}},
        {"all stretched", {{size = room, direction = row, stretch = true, gap = 10}, {0, 0, 200, 100}}, {{high(), {0, 0, 40, 100}}, {box(), {50, 0, 40, 20}}, {high(20, self = .CENTER), {100, 40, 40, 20}}, {high(0, 50), {150, 0, 40, 50}}, {high(120), {200, 0, 40, 120}}}},
        {"as high as the highest", {{size = wide, direction = row, stretch = true}, {0, 0, 200, 60}}, {{high(20), {0, 0, 40, 60}}, {box(height = 60), {40, 0, 40, 60}}}},
        {"auto margins do not stretch", {{size = room, direction = row, stretch = true}, {0, 0, 200, 100}}, {{high(20, auto_margin = {.TOP}), {0, 80, 40, 20}}}},
        {"in its line", {{size = wide, direction = row, wrap = true, gap = 10}, {0, 0, 200, 80}}, {{box(width = 120, height = 40), {0, 0, 120, 40}}, {box(.END, 60), {130, 20, 60, 20}}, {box(width = 120, height = 30), {0, 50, 120, 30}}, {high(self = .STRETCH, width = 60), {130, 50, 60, 30}}}},
        {"auto margins before it", {{size = room, direction = row}, {0, 0, 200, 100}}, {{box(.END, auto_margin = {.BOTTOM}), {0, 0, 40, 20}}}},
        {"with the spread", {{size = room, direction = row, spread = .BETWEEN}, {0, 0, 200, 100}}, {{box(), {0, 0, 40, 20}}, {box(.CENTER), {160, 40, 40, 20}}}},
    })
}

// A text that is stretched has room to be aligned in, one that breaks too; the style of a widget and of a picture says it as well
@(test)
test_a_style_aligns_and_stretches :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static, rodata) column := BoxStyle{width = {kind = .FIXED, min = 200, max = 200}, height = {kind = .FIXED, min = 200, max = 200}, stretch = .YES}
    @(static, rodata) right := TextStyle{align = .RIGHT}
    @(static, rodata) breaks := TextStyle{align = .RIGHT, wrap = .WORDS}
    @(static, rodata) start := TextStyle{align = .RIGHT, align_self = .START}
    @(static, rodata) icon := IconStyle{size = 10, align_self = .END}
    harness.style.parts.kinds = {.BUTTON}
    @(static, rodata) button := ButtonStyle{box = {align_self = .CENTER, width = {kind = .FIXED, min = 50, max = 50}}}
    frame(harness)
    ctx: ^Context = &harness.ctx
    first: int
    if UiContainer(ctx, "column", &column) {
        first = ctx.element_count
        UiText(ctx, "a", "abc", &right)
        UiText(ctx, "b", "abc", &breaks)
        UiText(ctx, "c", "abc", &start)
        UiPicture(ctx, "d", .CHECK, &icon)
        UiButton(ctx, "e", style = &button)
        UiButton(ctx, "f")
    }
    UiEnd(ctx)
    lefts: [3]f32
    count: int
    for command in UiCommands(ctx) {
        if command.kind == .DRAW && command.info.kind == .PART_TEXT && command.info.text == "abc" {
            lefts[count] = command.info.rect.x
            count += 1
        }
    }
    width: f32 = ctx.elements[first].text.preferred.x
    testing.expect_value(t, lefts, [3]f32{200 - width, 200 - width, 0})
    testing.expect_value(t, ctx.elements[first + 3].rect.x, f32(190))
    centered, _ := UiElementRect(ctx, UiIdPath("column", "e"))
    testing.expectf(t, centered.x == 75 && centered.z == 50, "%v", centered)
    stretched, _ := UiElementRect(ctx, UiIdPath("column", "f"))
    testing.expectf(t, stretched.x == 0 && stretched.z == 200, "%v", stretched)
}

// ------------------------------------------------------------------------------------------------------------------------
// A finger (touch.odin)

@(private = "file")
TouchScene :: struct {
    clicks: int,
    slider: f32,
    right: bool,
}

@(private = "file")
touchFrame :: proc(harness: ^Harness, scene: ^TouchScene, input: Input) {
    input: Input = input
    input.touch = true
    frame(harness, input)
    ctx: ^Context = &harness.ctx
    scene.right = scene.right || ctx.input.right_pressed
    if UiScroll(ctx, "list", {Fixed(150), Fixed(120)}) {
        for i in 0 ..< 20 {
            if UiButton(ctx, fmt.tprintf("row %d", i)) { scene.clicks += 1 }
        }
    }
    _ = UiSlider(ctx, "volume", &scene.slider, 0, 1, {Fixed(150), Fixed(20)})
    UiEnd(ctx)
}

@(private = "file")
touchScroll :: proc(harness: ^Harness) -> f32 {
    state: ^WidgetState = stateFind(&harness.ctx, UiId(&harness.ctx, "list"))
    return state.scroll.y if state != nil else 0
}

@(test)
test_a_tap_clicks_and_leaves_the_scroll_area_where_it_is :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({40, 15})) }
    touchFrame(harness, &scene, pointerAt({40, 15}, true, true))
    touchFrame(harness, &scene, pointerAt({40, 15}, false, false, true))
    touchFrame(harness, &scene, pointerAt({40, 15}))
    testing.expect_value(t, scene.clicks, 1)
    testing.expect_value(t, touchScroll(harness), 0)
    testing.expect_value(t, harness.ctx.hover, Id(0))       // a finger that is up is over nothing
}

@(test)
test_a_finger_that_moves_over_buttons_scrolls_the_container_and_clicks_nothing :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({40, 100})) }
    touchFrame(harness, &scene, pointerAt({40, 100}, true, true))
    for y: f32 = 96; y >= 40; y -= 4 { touchFrame(harness, &scene, pointerAt({40, y}, true)) }
    touchFrame(harness, &scene, pointerAt({40, 40}, false, false, true))
    testing.expect_value(t, scene.clicks, 0)
    testing.expect(t, touchScroll(harness) < -40, "the content followed the finger up")
    testing.expect(t, touchScroll(harness) > -80, "and not much further")
}

@(test)
test_a_fling_goes_on_after_the_finger_leaves_and_stops :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({40, 110})) }
    touchFrame(harness, &scene, pointerAt({40, 110}, true, true))
    for y: f32 = 102; y >= 30; y -= 8 { touchFrame(harness, &scene, pointerAt({40, y}, true)) }
    touchFrame(harness, &scene, pointerAt({40, 30}, false, false, true))
    at_release: f32 = touchScroll(harness)
    for _ in 0 ..< 30 { touchFrame(harness, &scene, pointerAt({40, 30})) }
    testing.expect(t, touchScroll(harness) < at_release - 5, "the list kept going")
    settled: f32 = touchScroll(harness)
    for _ in 0 ..< 600 { touchFrame(harness, &scene, pointerAt({40, 30})) }
    testing.expect(t, touchScroll(harness) <= settled && !harness.ctx.touch.fling, "and came to rest")
    testing.expect_value(t, scene.clicks, 0)
}

@(test)
test_a_finger_on_a_slider_drags_the_slider_and_does_not_scroll :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    slider_y: f32 = 130
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({20, slider_y})) }
    touchFrame(harness, &scene, pointerAt({20, slider_y}, true, true))
    for x: f32 = 30; x <= 120; x += 10 { touchFrame(harness, &scene, pointerAt({x, slider_y}, true)) }
    touchFrame(harness, &scene, pointerAt({120, slider_y}, false, false, true))
    testing.expect(t, scene.slider > 0.6, "the slider followed the finger")
    testing.expect_value(t, touchScroll(harness), 0)
}

@(test)
test_a_long_press_is_a_right_press_and_no_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({40, 15})) }
    touchFrame(harness, &scene, pointerAt({40, 15}, true, true))
    for _ in 0 ..< 40 { touchFrame(harness, &scene, pointerAt({41, 15}, true)) }      // 0.67 s
    touchFrame(harness, &scene, pointerAt({41, 15}, false, false, true))
    testing.expect(t, scene.right, "the context menu of what is under the finger")
    testing.expect_value(t, scene.clicks, 0)
}

@(test)
test_the_mouse_has_hover_again_when_it_moves :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    touchFrame(harness, &scene, pointerAt({40, 15}))
    touchFrame(harness, &scene, pointerAt({40, 15}))
    mouse_frame :: proc(harness: ^Harness, scene: ^TouchScene, position: Vec2) {
        frame(harness, pointerAt(position))
        ctx: ^Context = &harness.ctx
        if UiScroll(ctx, "list", {Fixed(150), Fixed(120)}) {
            for i in 0 ..< 20 { _ = UiButton(ctx, fmt.tprintf("row %d", i)) }
        }
        UiEnd(ctx)
    }
    mouse_frame(harness, &scene, {40, 15})
    mouse_frame(harness, &scene, {42, 16})
    mouse_frame(harness, &scene, {43, 16})
    testing.expect(t, harness.ctx.hover != 0, "a moving mouse hovers")
}

// What is tapped is big enough for a finger (Settings.touch_size)

@(private = "file")
touchHigh :: proc(harness: ^Harness, name: string) -> f32 {
    rect, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, name))
    return rect.w
}

@(test)
test_controls_grow_for_a_finger_between_two_touches :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    ctx: ^Context = &harness.ctx
    Scene :: struct { clicks: int, value: f32, on: bool, text: [8]u8, length: int }
    scene: Scene
    step :: proc(harness: ^Harness, scene: ^Scene, input: Input, touch: bool = true) {
        input: Input = input
        input.touch = touch
        frame(harness, input)
        ctx: ^Context = &harness.ctx
        _ = UiButton(ctx, "above")
        if UiButton(ctx, "button") { scene.clicks += 1 }
        _ = UiSlider(ctx, "slider", &scene.value, 0, 1)
        _ = UiToggle(ctx, "toggle", &scene.on)
        _ = UiSelectable(ctx, "row", false)
        _ = UiChip(ctx, "chip", false)
        _, _ = UiTextField(ctx, "field", scene.text[:], &scene.length)
        _ = UiButton(ctx, "given", {{}, Fixed(20)})
        UiProgress(ctx, "progress", 0.5)
        UiEnd(ctx)
    }
    names: []string = {"button", "slider", "toggle", "row", "chip", "field"}
    for _ in 0 ..< 3 { step(harness, &scene, pointerAt({20, 45}), false) }
    plain: [6]f32
    for name, i in names { plain[i] = touchHigh(harness, name); testing.expect(t, plain[i] > 0 && plain[i] < TOUCH_HEIGHT, name) }
    progress: f32 = touchHigh(harness, "progress")
    place, _ := UiElementRect(ctx, UiId(ctx, "button"))
    at: Vec2 = {place.x + 10, place.y + place.w - 4}         // its lower edge: where the button would be gone when it grew now
    step(harness, &scene, pointerAt(at, true, true))
    for _ in 0 ..< 5 { step(harness, &scene, pointerAt(at, true)) }
    testing.expect_value(t, touchHigh(harness, "button"), plain[0])
    step(harness, &scene, pointerAt(at, false, false, true))
    testing.expect_value(t, scene.clicks, 1)
    step(harness, &scene, pointerAt(at))
    for name in names { testing.expect(t, touchHigh(harness, name) >= TOUCH_HEIGHT, name) }
    testing.expect_value(t, touchHigh(harness, "given"), 20)
    testing.expect_value(t, touchHigh(harness, "progress"), progress)
    testing.expect_value(t, UiProblems(ctx), Problems{})
    // the mouse is back
    step(harness, &scene, pointerAt({30, 60}), false)
    for name, i in names { testing.expect_value(t, touchHigh(harness, name), plain[i]) }
    // from the first frame, never, and another height
    UiSettings(ctx).touch_size = .ALWAYS
    UiSettings(ctx).touch_height = 60
    step(harness, &scene, pointerAt({30, 60}), false)
    for name in names { testing.expect_value(t, touchHigh(harness, name), 60) }
    UiSettings(ctx).touch_size = .NEVER
    for _ in 0 ..< 2 { step(harness, &scene, pointerAt({30, 60})) }
    for name, i in names { testing.expect_value(t, touchHigh(harness, name), plain[i]) }
}

@(test)
test_a_finger_drags_the_thumb_of_a_scroll_bar_and_taps_the_row_beside_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    UiSettings(&harness.ctx).touch_size = .ALWAYS
    scene: TouchScene
    // the list is 150 x 120 at the origin, its content about 1000 high: the thumb is at the top, 28 high
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({135, 12})) }
    touchFrame(harness, &scene, pointerAt({135, 12}, true, true))
    testing.expect_value(t, touchScroll(harness), 0)             // it is taken where the finger is
    for y: f32 = 16; y <= 60; y += 4 { touchFrame(harness, &scene, pointerAt({135, y}, true)) }
    touchFrame(harness, &scene, pointerAt({135, 60}, false, false, true))
    dragged: f32 = touchScroll(harness)
    testing.expect(t, dragged < -300, "the thumb followed the finger down, the content went up")
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({135, 60})) }
    testing.expect_value(t, touchScroll(harness), dragged)       // no fling
    testing.expect_value(t, scene.clicks, 0)
    // a tap in the lane of the bar, away from the thumb: the list stays
    touchFrame(harness, &scene, pointerAt({145, 6}, true, true))
    touchFrame(harness, &scene, pointerAt({145, 6}, false, false, true))
    testing.expect_value(t, touchScroll(harness), dragged)
}

@(test)
test_the_rows_of_a_list_fit_a_finger_and_read_rows_stay :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    ctx: ^Context = &harness.ctx
    UiSettings(ctx).touch_size = .ALWAYS
    picked, read: VirtualList
    read.text = true
    for _ in 0 ..< 3 {
        frame(harness)
        if UiVirtual(ctx, "picked", &picked, 100, 20, {Fixed(100), Fixed(100)}) { for row in picked.first ..< picked.last { if UiVirtualRow(ctx, &picked, row) {} } }
        if UiVirtual(ctx, "read", &read, 100, 20, {Fixed(100), Fixed(100)}) { for row in read.first ..< read.last { if UiVirtualRow(ctx, &read, row) {} } }
        UiEnd(ctx)
    }
    testing.expect_value(t, picked.row_height, TOUCH_HEIGHT)
    testing.expect_value(t, read.row_height, 20)
    testing.expect_value(t, UiProblems(ctx), Problems{})
}

// A split and the edges of a window are wide enough to take, and the two sides still fill the container
@(test)
test_the_handle_of_a_split_is_wider_for_a_finger :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    ctx: ^Context = &harness.ctx
    testing.expect_value(t, UiSplitterThickness(ctx), 6)
    testing.expect_value(t, touchOr(ctx, GRIP_CORNER, TOUCH_GRIP_CORNER), GRIP_CORNER)
    UiSettings(ctx).touch_size = .ALWAYS
    frame(harness)
    UiEnd(ctx)
    testing.expect_value(t, UiSplitterThickness(ctx), TOUCH_SPLITTER)
    testing.expect_value(t, touchOr(ctx, GRIP_CORNER, TOUCH_GRIP_CORNER), TOUCH_GRIP_CORNER)
}

// ------------------------------------------------------------------------------------------------------------------------
// The on-screen keyboard (touch.odin)

@(private = "file")
KeyboardScene :: struct {
    buffer: [32]u8,
    length: int,
    id: Id,
}

@(private = "file")
keyboardFrame :: proc(harness: ^Harness, scene: ^KeyboardScene, input: Input) {
    frame(harness, input)
    ctx: ^Context = &harness.ctx
    if UiScroll(ctx, "page", {Fixed(200), Fixed(ctx.screen.y)}) {
        for i in 0 ..< 12 { UiLabel(ctx, fmt.tprintf("line %d", i)) }
        scene.id = UiId(ctx, "name")
        _, _ = UiTextField(ctx, "name", scene.buffer[:], &scene.length, {Fixed(150), Fixed(24)})
    }
    UiEnd(ctx)
}

@(test)
test_a_text_field_asks_for_the_keyboard_and_closing_it_drops_the_focus :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: KeyboardScene
    for _ in 0 ..< 3 { keyboardFrame(harness, &scene, {touch = true}) }
    wanted, _ := UiKeyboardWanted(&harness.ctx)
    testing.expect(t, !wanted, "no field has the focus: no keyboard")
    harness.ctx.focus = scene.id
    keyboardFrame(harness, &scene, {touch = true})
    wanted, _ = UiKeyboardWanted(&harness.ctx)
    testing.expect(t, wanted, "a focused text field wants the keyboard")
    keyboardFrame(harness, &scene, {touch = true, keyboard_hide = true})
    wanted, _ = UiKeyboardWanted(&harness.ctx)
    testing.expect(t, !wanted, "the keyboard was closed: the field lets go")
    testing.expect_value(t, harness.ctx.focus, Id(0))
}

@(test)
test_escape_in_a_text_field_drops_the_keyboard :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: KeyboardScene
    keyboardFrame(harness, &scene, {})
    harness.ctx.focus = scene.id
    keyboardFrame(harness, &scene, {})
    keyboardFrame(harness, &scene, {actions = {.CANCEL}})
    wanted, _ := UiKeyboardWanted(&harness.ctx)
    keyboardFrame(harness, &scene, {})
    wanted, _ = UiKeyboardWanted(&harness.ctx)
    testing.expect(t, !wanted, "escape left the field")
}

@(test)
test_the_ui_lays_out_above_the_keyboard_and_shows_the_focused_field :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: KeyboardScene
    for _ in 0 ..< 3 { keyboardFrame(harness, &scene, {touch = true}) }
    harness.ctx.focus = scene.id
    for _ in 0 ..< 3 { keyboardFrame(harness, &scene, {touch = true, keyboard_height = 200}) }
    testing.expect_value(t, harness.ctx.screen.y, 100)
    field, found := UiElementRect(&harness.ctx, scene.id)
    testing.expect(t, found)
    testing.expectf(t, field.y + field.w <= 100.5 && field.y >= 0, "the field is above the keyboard: %v", field)
}

// Two fingers: `first` is the pointer, `second` the other one
@(private = "file")
twoFingers :: proc(harness: ^Harness, scene: ^TouchScene, first, second: Vec2, down: bool = true) -> Vec2 {
    input: Input = pointerAt(first, down, false, !down)
    input.touch_count, input.touch_second = 2 if down else 0, second
    touchFrame(harness, scene, input)
    return harness.ctx.input.wheel
}

@(test)
test_two_fingers_pinch_as_the_wheel_and_scroll_as_one_finger_does :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({60, 40})) }
    // a pinch: the fingers move apart, the distance 60 -> 120 is about five notches of the wheel
    wheel: f32
    for i in 0 ..< 6 {
        spread: f32 = f32(i) * 6
        wheel += twoFingers(harness, &scene, {60 - spread, 60}, {120 + spread, 60}).y
    }
    testing.expect(t, wheel > 3 && wheel < 7, "the distance 60 -> 96 is four notches")
    testing.expect_value(t, scene.clicks, 0)
    testing.expect_value(t, touchScroll(harness), 0)        // a pinch does not scroll
    // the fingers leave one after the other: what is left of the touch is no tap and no scroll
    touchFrame(harness, &scene, pointerAt({24, 60}, true))
    touchFrame(harness, &scene, pointerAt({24, 60}, false, false, true))
    testing.expect_value(t, scene.clicks, 0)
    // a two finger scroll: the middle moves down, the list follows it as it follows one finger
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({500, 500})) }
    moved: Vec2
    for i in 0 ..< 8 {
        down: f32 = f32(i) * 8
        moved += twoFingers(harness, &scene, {40, 30 + down}, {100, 30 + down})
    }
    testing.expect_value(t, scene.clicks, 0)
    testing.expect(t, moved.y > 1 && abs(moved.x) < 0.01, "the middle moved down: the wheel goes up by as much")
}

@(test)
test_a_long_press_selects_the_word_of_a_text_and_the_release_asks_for_its_menu :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [32]u8
    length: int = copy(buffer[:], "hello brave world")
    menu: bool
    step :: proc(harness: ^Harness, buffer: []u8, length: ^int, menu: ^bool, input: Input) {
        input: Input = input
        input.touch = true
        frame(harness, input)
        menu^ ||= harness.ctx.input.right_pressed
        _, _ = UiTextField(&harness.ctx, "field", buffer, length)
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { step(harness, buffer[:], &length, &menu, pointerAt({500, 200})) }
    rect, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, "field"))
    at: Vec2 = {rect.x + 70, rect.y + rect.w / 2}         // inside "brave"
    step(harness, buffer[:], &length, &menu, pointerAt(at, true, true))
    for _ in 0 ..< 40 { step(harness, buffer[:], &length, &menu, pointerAt(at, true)) }
    state: ^WidgetState = stateFind(&harness.ctx, UiId(&harness.ctx, "field"))
    lo, hi: int = min(state.anchor, state.cursor), max(state.anchor, state.cursor)
    testing.expect_value(t, string(buffer[lo:hi]), "brave")
    testing.expect(t, !menu, "the menu waits for the release")
    step(harness, buffer[:], &length, &menu, pointerAt(at, false, false, true))
    testing.expect(t, menu, "the release asks for the menu")
}

@(test)
test_the_handles_of_a_selected_word_move_its_ends_under_a_finger :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [32]u8
    length: int = copy(buffer[:], "hello brave world")
    step :: proc(harness: ^Harness, buffer: []u8, length: ^int, input: Input) {
        input: Input = input
        input.touch = true
        frame(harness, input)
        _, _ = UiTextField(&harness.ctx, "field", buffer, length)
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { step(harness, buffer[:], &length, pointerAt({500, 200})) }
    rect, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, "field"))
    at: Vec2 = {rect.x + 70, rect.y + rect.w / 2}
    step(harness, buffer[:], &length, pointerAt(at, true, true))
    for _ in 0 ..< 40 { step(harness, buffer[:], &length, pointerAt(at, true)) }
    step(harness, buffer[:], &length, pointerAt(at, false, false, true))
    for _ in 0 ..< 3 { step(harness, buffer[:], &length, pointerAt({500, 200})) }
    state: ^WidgetState = stateFind(&harness.ctx, UiId(&harness.ctx, "field"))
    lo, hi: int = min(state.anchor, state.cursor), max(state.anchor, state.cursor)
    testing.expect_value(t, string(buffer[lo:hi]), "brave")
    touch: ^TouchGrips = &harness.ctx.grips
    testing.expect(t, touch.handle_shown[0] && touch.handle_shown[1], "both ends of the selection have a handle")
    anchor: int = state.anchor
    // the handle of the cursor end goes right: the selection grows to the end of the text, the other end stays
    grip: Vec2 = touch.handle_at[1]
    step(harness, buffer[:], &length, pointerAt(grip, true, true))
    testing.expect_value(t, touch.grab, 2)
    for i in 1 ..= 20 { step(harness, buffer[:], &length, pointerAt(grip + {f32(i) * 8, 0}, true)) }
    step(harness, buffer[:], &length, pointerAt(grip + {160, 0}, false, false, true))
    testing.expect_value(t, touch.grab, 0)
    testing.expect_value(t, state.anchor, anchor)
    testing.expect(t, state.cursor > hi, "the end followed the finger along the text")
    testing.expect(t, harness.ctx.focus == UiId(&harness.ctx, "field"), "the field kept the focus while the handle was held")
}

@(test)
test_a_finger_held_on_a_slider_still_drags_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    scene: TouchScene
    for _ in 0 ..< 3 { touchFrame(harness, &scene, pointerAt({500, 500})) }
    rect, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, "volume"))
    at: Vec2 = {rect.x + 20, rect.y + rect.w / 2}
    touchFrame(harness, &scene, pointerAt(at, true, true))
    for _ in 0 ..< 40 { touchFrame(harness, &scene, pointerAt(at, true)) }      // held still for longer than a long press
    for i in 1 ..= 20 { touchFrame(harness, &scene, pointerAt(at + {f32(i) * 3, 0}, true)) }
    touchFrame(harness, &scene, pointerAt(at + {60, 0}, false, false, true))
    testing.expect(t, !scene.right, "a held slider is no right click")
    testing.expect(t, scene.slider > 0.3, "and it follows the finger after the wait")
}

@(test)
test_a_finger_at_the_end_of_an_inner_list_goes_on_with_the_page_around_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frames :: proc(harness: ^Harness, input: Input) {
        input: Input = input
        input.touch = true
        frame(harness, input)
        ctx: ^Context = &harness.ctx
        if UiScroll(ctx, "page", {Fixed(200), Fixed(120)}) {
            if UiScroll(ctx, "inner", {Fixed(180), Fixed(60)}) {
                for i in 0 ..< 4 { _ = UiButton(ctx, fmt.tprintf("inner %d", i)) }
            }
            for i in 0 ..< 12 { _ = UiButton(ctx, fmt.tprintf("below %d", i)) }
        }
        UiEnd(ctx)
    }
    for _ in 0 ..< 3 { frames(harness, pointerAt({500, 500})) }
    place, _ := UiElementRect(&harness.ctx, UiIdPath("page", "inner"))
    x, y: f32 = place.x + 20, place.y + 20
    frames(harness, pointerAt({x, y}, true, true))
    // the finger goes up by 300 pixels in steps: the inner list (four rows in a window of 60, 154 to scroll) reaches its end first, then the page moves
    for i in 1 ..= 60 { frames(harness, pointerAt({x, y - f32(i) * 5}, true)) }
    inner: ^WidgetState = stateFind(&harness.ctx, UiIdPath("page", "inner"))
    page: ^WidgetState = stateFind(&harness.ctx, UiId(&harness.ctx, "page"))
    testing.expect(t, inner.scroll.y < 0, "the inner list moved first")
    testing.expect(t, page.scroll.y < -5, "then the page around it")
}

@(test)
test_a_small_swatch_takes_a_finger_from_as_far_as_a_finger_is_big :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    UiSettings(&harness.ctx).touch_size = .ALWAYS
    clicks: int
    step :: proc(harness: ^Harness, clicks: ^int, input: Input) {
        input: Input = input
        input.touch = true
        frame(harness, input)
        if UiColorButton(&harness.ctx, "color", {1, 0, 0}, 20) { clicks^ += 1 }
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { step(harness, &clicks, pointerAt({300, 250})) }
    place, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, "color"))
    beside: Vec2 = {place.x + place.z + 8, place.y + place.w / 2}      // 8 pixels off the 20 pixel square: inside of the 44 of a finger
    step(harness, &clicks, pointerAt(beside, true, true))
    step(harness, &clicks, pointerAt(beside, false, false, true))
    testing.expect_value(t, clicks, 1)
    far: Vec2 = {place.x + place.z + 40, place.y + place.w / 2}
    step(harness, &clicks, pointerAt(far, true, true))
    step(harness, &clicks, pointerAt(far, false, false, true))
    testing.expect_value(t, clicks, 1)
}
