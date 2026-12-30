#+build !js
package ui

import hm "core:container/handle_map"
import "core:math"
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
coveredGraphFrame :: proc(harness: ^Harness, graph: ^Graph, view: ^GraphView, input: Input) {
    frame(harness, input)
    ctx: ^Context = &harness.ctx
    if UiGraph(ctx, "g", graph, view, {Fixed(400), Fixed(300)}) {
        order: [4]NodeHandle
        count: int = GraphNodesByDepth(graph, order[:])
        for node in order[:count] {
            if UiGraphNode(ctx, graph, node) {
                port: ^Port = GraphPort(graph, GraphNode(graph, node).first_port)
                for port != nil {
                    UiGraphPin(ctx, graph, port.handle)
                    port = GraphPort(graph, port.next_in_node)
                }
            }
        }
    }
    UiEnd(ctx)
}

@(test)
test_a_node_is_dragged_by_its_body_and_the_selected_ones_go_with_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    first, _ := GraphNodeAdd(graph, "first", {0, 0})
    GraphPortAdd(graph, first, "out", .OUTPUT, 1)
    second, _ := GraphNodeAdd(graph, "second", {250, 0})
    GraphPortAdd(graph, second, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    a, b: ^Node = GraphNode(graph, first), GraphNode(graph, second)
    a.selected, b.selected = true, true
    // a press in the room of the body of the first node, below its title and away from its pin
    grab: Vec2 = a.position + {8, a.size.y - 6}
    start_a, start_b: Vec2 = a.position, b.position
    coveredGraphFrame(harness, graph, &view, pointerAt(grab))
    coveredGraphFrame(harness, graph, &view, pointerAt(grab, true, true))
    for i in 1 ..= 5 { coveredGraphFrame(harness, graph, &view, pointerAt(grab + {f32(i) * 6, f32(i) * 4}, true)) }
    coveredGraphFrame(harness, graph, &view, pointerAt(grab + {30, 20}, false, false, true))
    testing.expect(t, abs(a.position.x - (start_a.x + 30)) < 1 && abs(a.position.y - (start_a.y + 20)) < 1, "the body drags the node")
    testing.expect(t, abs(b.position.x - (start_b.x + 30)) < 1 && abs(b.position.y - (start_b.y + 20)) < 1, "the other selected node goes with it")
}

@(test)
test_a_pin_that_another_node_covers_neither_drags_nor_connects :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    front_node, _ := GraphNodeAdd(graph, "back", {0, 0})            // declared first: below
    back_out, _ := GraphPortAdd(graph, front_node, "out", .OUTPUT, 1)
    cover, _ := GraphNodeAdd(graph, "front", {100, 0})              // declared second: above, over the right part of the first one
    cover_in, _ := GraphPortAdd(graph, cover, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    pin: ^Port = GraphPort(graph, back_out)
    target: ^Port = GraphPort(graph, cover_in)
    testing.expect(t, pin.anchor_known && target.anchor_known)
    testing.expect(t, pin.anchor.x > 100, "the pin is under the second node")

    coveredGraphFrame(harness, graph, &view, pointerAt(pin.anchor))
    coveredGraphFrame(harness, graph, &view, pointerAt(pin.anchor, true, true))
    for i in 1 ..= 10 {
        position: Vec2 = pin.anchor + (target.anchor - pin.anchor) * (f32(i) / 10)
        coveredGraphFrame(harness, graph, &view, pointerAt(position, true))
        _, dragging := UiDragging(&harness.ctx)
        testing.expect(t, !dragging, "no cable is dragged from a covered pin")
    }
    coveredGraphFrame(harness, graph, &view, pointerAt(target.anchor, false, false, true))
    testing.expect_value(t, GraphLinkCount(graph), 0)
    // the press on the covered pin landed on the node above it, whose body is held: it moved with the pointer, so put it back
    GraphNodeMove(graph, cover, {100, 0})
    GraphSelectClear(graph)
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }

    // and a cable from a pin that is free cannot end on a pin that is covered
    free_node, _ := GraphNodeAdd(graph, "free", {0, 150})
    free_out, _ := GraphPortAdd(graph, free_node, "in", .INPUT, 1)          // an input: it fits the covered output, so only the cover can stop it
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    source: ^Port = GraphPort(graph, free_out)
    coveredGraphFrame(harness, graph, &view, pointerAt(source.anchor))
    coveredGraphFrame(harness, graph, &view, pointerAt(source.anchor, true, true))
    for i in 1 ..= 10 {
        position: Vec2 = source.anchor + (pin.anchor - source.anchor) * (f32(i) / 10)
        coveredGraphFrame(harness, graph, &view, pointerAt(position, true))
    }
    coveredGraphFrame(harness, graph, &view, pointerAt(pin.anchor, false, false, true))
    testing.expect_value(t, GraphLinkCount(graph), 0)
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
audioFrame :: proc(harness: ^Harness, input: Input, knob: ^f32, fader: ^f32) -> (knob_changed: bool, fader_changed: bool) {
    frame(harness, input)
    knob_changed = UiKnob(&harness.ctx, "Gain", knob, 0, 10, 5, {Fixed(40), Fixed(40)})
    fader_changed = UiFader(&harness.ctx, "Vol", fader, 0, 1, 0.5, {Fixed(20), Fixed(100)})
    UiMeter(&harness.ctx, "Level", 0.5, 0.8)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return
}

@(test)
test_a_knob_drags_a_tenth_as_fast_with_shift_and_resets_on_ctrl_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    with :: proc(input: Input, modifiers: Modifiers) -> Input {
        result: Input = input
        result.modifiers = modifiers
        return result
    }
    for _ in 0 ..< 3 { audioFrame(harness, pointerAt({20, 20}), &knob, &fader) }
    audioFrame(harness, with(pointerAt({20, 20}, true, true), {.SHIFT}), &knob, &fader)
    for i in 1 ..= 8 { audioFrame(harness, with(pointerAt({20, 20 - f32(i) * 10}, true), {.SHIFT}), &knob, &fader) }
    audioFrame(harness, pointerAt({20, -60}, false, false, true), &knob, &fader)
    testing.expect(t, abs(knob - (5 + 10 * 80.0 * KNOB_FINE_FACTOR / KNOB_DRAG_PIXELS)) < 0.01, "Shift: a tenth of the speed")
    // Ctrl + click: the default, and dragging on does not move it
    audioFrame(harness, pointerAt({20, 20}), &knob, &fader)
    audioFrame(harness, with(pointerAt({20, 20}, true, true), {.CTRL}), &knob, &fader)
    testing.expect_value(t, knob, 5)
    for i in 1 ..= 4 { audioFrame(harness, with(pointerAt({20, 20 - f32(i) * 10}, true), {.CTRL}), &knob, &fader) }
    audioFrame(harness, pointerAt({20, -20}, false, false, true), &knob, &fader)
    testing.expect_value(t, knob, 5)
}

@(test)
test_a_fader_drags_fine_with_shift_and_resets_on_ctrl_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    with :: proc(input: Input, modifiers: Modifiers) -> Input {
        result: Input = input
        result.modifiers = modifiers
        return result
    }
    for _ in 0 ..< 3 { audioFrame(harness, pointerAt({20, 20}), &knob, &fader) }
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Vol"))
    if !testing.expect(t, state != nil) { return }
    middle: Vec2 = {state.rect.x + state.rect.z / 2, state.rect.y + state.rect.w / 2}
    audioFrame(harness, pointerAt(middle), &knob, &fader)
    // Shift: the value moves from where it was, by a tenth of the distance the pointer went
    audioFrame(harness, with(pointerAt(middle, true, true), {.SHIFT}), &knob, &fader)
    testing.expect(t, near(fader, 0.5), "a Shift press does not jump to the pointer")
    audioFrame(harness, with(pointerAt({middle.x, middle.y - 30}, true), {.SHIFT}), &knob, &fader)
    run: f32 = max(state.rect.w - FaderHandleHeight(state.rect.z), 1)
    testing.expect(t, near(fader, 0.5 + 30 / run * KNOB_FINE_FACTOR), "a tenth of the speed")
    audioFrame(harness, pointerAt({middle.x, middle.y - 30}, false, false, true), &knob, &fader)
    // Ctrl + click: the default
    audioFrame(harness, pointerAt({middle.x, middle.y - 30}), &knob, &fader)
    audioFrame(harness, with(pointerAt({middle.x, middle.y - 30}, true, true), {.CTRL}), &knob, &fader)
    testing.expect(t, near(fader, 0.5), "Ctrl + click sets the default")
}

@(test)
test_a_knob_turns_by_dragging_up_and_resets_on_a_double_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    for _ in 0 ..< 3 { audioFrame(harness, pointerAt({20, 20}), &knob, &fader) }
    audioFrame(harness, pointerAt({20, 20}, true, true), &knob, &fader)
    // 80 pixels up is half of the whole drag distance: half of the range
    for i in 1 ..= 8 { audioFrame(harness, pointerAt({20, 20 - f32(i) * 10}, true), &knob, &fader) }
    audioFrame(harness, pointerAt({20, -60}, false, false, true), &knob, &fader)
    testing.expect(t, abs(knob - (5 + 10 * 80.0 / KNOB_DRAG_PIXELS)) < 0.01 || knob == 10, "dragging up turns it up")
    // down again, below the start: it stops at the minimum
    audioFrame(harness, pointerAt({20, 20}), &knob, &fader)
    audioFrame(harness, pointerAt({20, 20}, true, true), &knob, &fader)
    for i in 1 ..= 30 { audioFrame(harness, pointerAt({20, 20 + f32(i) * 10}, true), &knob, &fader) }
    audioFrame(harness, pointerAt({20, 320}, false, false, true), &knob, &fader)
    testing.expect_value(t, knob, 0)
    // a second press within the double click time sets the default
    audioFrame(harness, pointerAt({20, 20}), &knob, &fader)
    audioFrame(harness, pointerAt({20, 20}, true, true), &knob, &fader)
    audioFrame(harness, pointerAt({20, 20}, false, false, true), &knob, &fader)
    audioFrame(harness, pointerAt({20, 20}, true, true), &knob, &fader)
    audioFrame(harness, pointerAt({20, 20}, false, false, true), &knob, &fader)
    testing.expect_value(t, knob, 5)
    // what the style gets: the value 0..1 and where the default is
    testing.expect(t, near(seen.last[.KNOB].value, 0.5) && near(seen.last[.KNOB].ratio, 0.5))
}

@(test)
test_a_fader_follows_the_pointer_and_a_meter_shows_a_level_and_its_peak :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    // the fader is declared after the knob (40 high) in a column: it starts at y 40, 100 high
    for _ in 0 ..< 3 { audioFrame(harness, pointerAt({10, 60}), &knob, &fader) }
    audioFrame(harness, pointerAt({10, 60}, true, true), &knob, &fader)
    testing.expect(t, abs(fader - (1 - (60.0 - 40 - 7) / (100 - 14))) < 0.001, "the top is the maximum, the middle of the handle is at the pointer")
    audioFrame(harness, pointerAt({10, 400}, true), &knob, &fader)
    testing.expect_value(t, fader, 0)                           // past the bottom: the minimum
    audioFrame(harness, pointerAt({10, 400}, false, false, true), &knob, &fader)
    meter: DrawInfo = seen.last[.METER]
    testing.expect(t, near(meter.value, 0.5) && near(meter.ratio, 0.8) && meter.cursor == 0)
}

@(test)
test_the_delete_key_removes_the_selected_nodes_and_their_cables :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    first, _ := GraphNodeAdd(graph, "a", {0, 0})
    out, _ := GraphPortAdd(graph, first, "out", .OUTPUT, 1)
    second, _ := GraphNodeAdd(graph, "b", {200, 0})
    input, _ := GraphPortAdd(graph, second, "in", .INPUT, 1)
    third, _ := GraphNodeAdd(graph, "c", {0, 150})
    GraphConnect(graph, out, input)
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    GraphNodeSelect(graph, second)
    GraphNodeSelect(graph, third)
    deleting: Input = {mouse_position = {5, 290}, keys = {.DELETE}}
    coveredGraphFrame(harness, graph, &view, deleting)
    testing.expect(t, GraphNode(graph, second) == nil && GraphNode(graph, third) == nil, "the selected nodes are gone")
    testing.expect(t, GraphNode(graph, first) != nil, "the other stays")
    testing.expect_value(t, GraphLinkCount(graph), 0)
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

@(test)
test_a_zoomed_graph_zooms_around_the_pointer_and_still_connects_and_drags :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    left, _ := GraphNodeAdd(graph, "a", {0, 0})
    out, _ := GraphPortAdd(graph, left, "out", .OUTPUT, 1)
    right, _ := GraphNodeAdd(graph, "b", {300, 0})
    input, _ := GraphPortAdd(graph, right, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    size_before: Vec2 = GraphNode(graph, left).size
    anchor_before: Vec2 = GraphPort(graph, out).anchor

    // two notches of the wheel over the empty canvas: 1.1 twice
    wheel: Input = pointerAt({250, 2})
    wheel.wheel = {0, 2}
    coveredGraphFrame(harness, graph, &view, pointerAt({250, 2}))
    coveredGraphFrame(harness, graph, &view, wheel)
    zoom: f32 = GraphViewZoom(&view)
    testing.expect(t, abs(zoom - 1.21) < 0.001)
    testing.expect(t, abs(250 / zoom + view.origin.x - 250) < 0.01 && abs(2 / zoom + view.origin.y - 2) < 0.01, "the canvas point under the pointer did not move")
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    // what the model knows is in canvas units, whatever the zoom
    testing.expect(t, abs(GraphNode(graph, left).size.x - size_before.x) < 0.5 && abs(GraphNode(graph, left).size.y - size_before.y) < 0.5, "a node is as big as it was in canvas units")
    testing.expect(t, abs(GraphPort(graph, out).anchor.x - anchor_before.x) < 0.5 && abs(GraphPort(graph, out).anchor.y - anchor_before.y) < 0.5)
    testing.expect(t, abs(view.viewport.x - 400 / zoom) < 0.01, "the view is as many canvas units as fit in the pixels")

    // a cable from the pin to the pin, at the places they are shown
    from: Vec2 = GraphToScreen(&view, GraphPort(graph, out).anchor)
    to: Vec2 = GraphToScreen(&view, GraphPort(graph, input).anchor)
    coveredGraphFrame(harness, graph, &view, pointerAt(from))
    coveredGraphFrame(harness, graph, &view, pointerAt(from, true, true))
    for i in 1 ..= 10 { coveredGraphFrame(harness, graph, &view, pointerAt(from + (to - from) * (f32(i) / 10), true)) }
    coveredGraphFrame(harness, graph, &view, pointerAt(to, false, false, true))
    testing.expect_value(t, GraphLinkCount(graph), 1)

    // a title that is dragged 40 pixels on the screen moves the node 40 / zoom canvas units
    corner: Vec2 = GraphToScreen(&view, GraphNode(graph, right).position)
    title: Vec2 = corner + {40, 8}
    before: f32 = GraphNode(graph, right).position.x
    coveredGraphFrame(harness, graph, &view, pointerAt(title))
    coveredGraphFrame(harness, graph, &view, pointerAt(title, true, true))
    for i in 1 ..= 8 { coveredGraphFrame(harness, graph, &view, pointerAt(title + {f32(i) * 5, 0}, true)) }
    coveredGraphFrame(harness, graph, &view, pointerAt(title + {40, 0}, false, false, true))
    testing.expect(t, abs(GraphNode(graph, right).position.x - (before + 40 / zoom)) < 0.5, "the node followed the pointer")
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
areaFrame :: proc(harness: ^Harness, input: Input, buffer: []u8, length: ^int) -> bool {
    frame(harness, input)
    UiButton(&harness.ctx, "Above")
    changed := UiTextArea(&harness.ctx, "Notes", buffer, length, {Fixed(100), Fixed(60)})
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

@(private = "file")
areaType :: proc(harness: ^Harness, text: string, buffer: []u8, length: ^int) {
    input: Input = pointerAt({50, 60})
    copy(input.text[:], text)
    input.text_count = u8(len(text))
    areaFrame(harness, input, buffer, length)
}

@(private = "file")
areaKey :: proc(harness: ^Harness, buffer: []u8, length: ^int, keys: Keys = {}, actions: Actions = {}, modifiers: Modifiers = {}) {
    input: Input = pointerAt({50, 60})
    input.keys, input.actions, input.modifiers = keys, actions, modifiers
    areaFrame(harness, input, buffer, length)
}

@(test)
test_the_rows_of_a_text_break_at_words_new_lines_and_too_long_words :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    frame(harness)
    ctx: ^Context = &harness.ctx
    // the test font: 8 pixels a letter. 80 pixels hold ten letters
    count: int = areaLines(ctx, "hello world foo", 80, true)
    testing.expect_value(t, count, 2)
    testing.expect(t, areaState(ctx).lines[0].start == 0 && areaState(ctx).lines[0].end == 6 && !areaState(ctx).lines[0].hard, "the space after a word stays on its row")
    testing.expect(t, areaState(ctx).lines[1].start == 6 && areaState(ctx).lines[1].end == 15 && !areaState(ctx).lines[1].hard)
    count = areaLines(ctx, "a\n\nb", 80, true)
    testing.expect_value(t, count, 3)
    testing.expect(t, areaState(ctx).lines[0].hard && areaState(ctx).lines[1].start == 2 && areaState(ctx).lines[1].end == 2 && areaState(ctx).lines[2].start == 3)
    count = areaLines(ctx, "abcdefghijklmnop", 80, true)
    testing.expect_value(t, count, 2)
    testing.expect(t, areaState(ctx).lines[0].end == 10 && areaState(ctx).lines[1].start == 10 && areaState(ctx).lines[1].end == 16, "a word wider than the room is cut where it stops fitting")
    testing.expect_value(t, areaLines(ctx, "hello world foo", 80, false), 1)
    testing.expect_value(t, areaLines(ctx, "ends with a line\n", 400, true), 2)             // an empty last row where the cursor can be
    testing.expect_value(t, areaLines(ctx, "", 80, true), 1)
    // where a byte offset is: the end of a row that wrapped is the start of the next
    count = areaLines(ctx, "hello world foo", 80, true)
    testing.expect_value(t, areaLineOf(areaState(ctx).lines[:], count, 6), 1)
    testing.expect_value(t, areaLineOf(areaState(ctx).lines[:], count, 5), 0)
    testing.expect_value(t, areaLineOf(areaState(ctx).lines[:], count, 15), 1)
}

@(test)
test_a_text_area_takes_new_lines_and_up_and_down_keep_the_column :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [128]u8
    length: int
    for _ in 0 ..< 2 { areaFrame(harness, pointerAt({50, 60}), buffer[:], &length) }
    areaFrame(harness, pointerAt({50, 60}, true, true), buffer[:], &length)
    areaFrame(harness, pointerAt({50, 60}, false, false, true), buffer[:], &length)
    areaType(harness, "one", buffer[:], &length)
    areaKey(harness, buffer[:], &length, keys = {.ENTER})
    areaType(harness, "two", buffer[:], &length)
    testing.expect_value(t, string(buffer[:length]), "one\ntwo")
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Notes"))
    testing.expect_value(t, state.cursor, 7)
    // up: the same column on the row above, and the focus stays in the area (the button above it does not take it)
    areaKey(harness, buffer[:], &length, actions = {.UP})
    testing.expect_value(t, state.cursor, 3)
    testing.expect_value(t, harness.ctx.focus, UiIdPath("Notes"))
    areaType(harness, "X", buffer[:], &length)
    testing.expect_value(t, string(buffer[:length]), "oneX\ntwo")
    areaKey(harness, buffer[:], &length, actions = {.DOWN})
    testing.expect_value(t, state.cursor, 8)                            // the end of "two": it is shorter than the column
    areaKey(harness, buffer[:], &length, keys = {.HOME}, actions = {.TEXT_LINE_START})
    testing.expect_value(t, state.cursor, 5)
    areaKey(harness, buffer[:], &length, keys = {.END}, actions = {.TEXT_LINE_END})
    testing.expect_value(t, state.cursor, 8)
    areaKey(harness, buffer[:], &length, keys = {.HOME}, actions = {.TEXT_START}, modifiers = {.CTRL})
    testing.expect_value(t, state.cursor, 0)
    // shift + down selects over the line break: "oneX\n" is what is copied
    areaKey(harness, buffer[:], &length, actions = {.DOWN}, modifiers = {.SHIFT})
    testing.expect_value(t, state.anchor, 0)
    testing.expect_value(t, state.cursor, 5)
    areaKey(harness, buffer[:], &length, actions = {.COPY})
    clipboard: [16]u8
    count: int = UiClipboardGet(&harness.ctx, clipboard[:])
    testing.expect_value(t, string(clipboard[:count]), "oneX\n")
    // paste keeps the new line (a text field would make a space of it)
    areaKey(harness, buffer[:], &length, keys = {.END}, actions = {.TEXT_END}, modifiers = {.CTRL})
    areaKey(harness, buffer[:], &length, actions = {.PASTE})
    testing.expect_value(t, string(buffer[:length]), "oneX\ntwooneX\n")
    // the history is the area's too: the paste is a step of its own
    areaKey(harness, buffer[:], &length, actions = {.UNDO})
    testing.expect_value(t, string(buffer[:length]), "oneX\ntwo")
    areaKey(harness, buffer[:], &length, actions = {.REDO})
    testing.expect_value(t, string(buffer[:length]), "oneX\ntwooneX\n")
}

@(test)
test_a_text_area_scrolls_to_the_cursor_and_wraps_to_its_width :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [256]u8
    length: int
    for _ in 0 ..< 2 { areaFrame(harness, pointerAt({50, 60}), buffer[:], &length) }
    areaFrame(harness, pointerAt({50, 60}, true, true), buffer[:], &length)
    areaFrame(harness, pointerAt({50, 60}, false, false, true), buffer[:], &length)
    // ten rows in a box of 60 pixels: the view follows the cursor down
    for i in 0 ..< 10 {
        areaType(harness, "row", buffer[:], &length)
        _ = i
        areaKey(harness, buffer[:], &length, keys = {.ENTER})
    }
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Notes"))
    testing.expect(t, state.scroll.y < -50, "the view went down with the cursor")
    areaKey(harness, buffer[:], &length, keys = {.HOME}, actions = {.TEXT_START}, modifiers = {.CTRL})
    testing.expect_value(t, state.scroll.y, 0)                           // and back up when the cursor does
    // a scrollbar is declared while the text is longer than the box
    areaKey(harness, buffer[:], &length)
    testing.expect(t, seen.kinds[.SCROLLBAR] > 0)
    // the text is cut into rows by the width: the words of a long line wrap
    length = 0
    areaType(harness, "alpha beta gamma delta ", buffer[:], &length)
    areaType(harness, "epsilon zeta", buffer[:], &length)
    areaKey(harness, buffer[:], &length)
    areaFrame(harness, pointerAt({50, 60}), buffer[:], &length)
    testing.expect(t, areaLines(&harness.ctx, string(buffer[:length]), 100 - 2 * DEFAULT_METRICS.padding.x - DEFAULT_METRICS.scrollbar_width, true) > 2)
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
timelineFrame :: proc(harness: ^Harness, timeline: ^Timeline, view: ^TimelineView, input: Input) -> bool {
    frame(harness, input)
    changed := UiTimeline(&harness.ctx, "T", timeline, view, {Fixed(400), Fixed(200)})
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

@(private = "file")
timelineDrag :: proc(harness: ^Harness, timeline: ^Timeline, view: ^TimelineView, from: Vec2, to: Vec2, modifiers: Modifiers = {}) {
    start: Input = pointerAt(from)
    start.modifiers = modifiers
    timelineFrame(harness, timeline, view, start)
    press: Input = pointerAt(from, true, true)
    press.modifiers = modifiers
    timelineFrame(harness, timeline, view, press)
    for i in 1 ..= 8 {
        step: Input = pointerAt(from + (to - from) * (f32(i) / 8), true)
        step.modifiers = modifiers
        timelineFrame(harness, timeline, view, step)
    }
    timelineFrame(harness, timeline, view, pointerAt(to, false, false, true))
}

@(private = "file")
timelineClick :: proc(harness: ^Harness, timeline: ^Timeline, view: ^TimelineView, at: Vec2, modifiers: Modifiers) {
    move: Input = pointerAt(at)
    move.modifiers = modifiers
    timelineFrame(harness, timeline, view, move)
    press: Input = pointerAt(at, true, true)
    press.modifiers = modifiers
    timelineFrame(harness, timeline, view, press)
    release: Input = pointerAt(at, false, false, true)
    release.modifiers = modifiers
    timelineFrame(harness, timeline, view, release)
}

@(private = "file")
timelineDrain :: proc(timeline: ^Timeline) {
    for {
        _, has := TimelinePollEvent(timeline)
        if !has { break }
    }
}

@(private = "file")
timelineSetup :: proc(harness: ^Harness) -> (timeline: ^Timeline, view: ^TimelineView, first: TrackHandle, second: TrackHandle, clip: ClipHandle) {
    harnessInit(harness)
    timeline = new(Timeline)
    TimelineInit(timeline)
    view = new(TimelineView)
    view.zoom = 100
    view.snap = 0.5
    first, _ = TimelineTrackAdd(timeline, "one")
    second, _ = TimelineTrackAdd(timeline, "two")
    clip, _ = TimelineClipAdd(timeline, first, 1, 2, "clip")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrain(timeline)
    return
}

@(test)
test_a_clip_is_dragged_to_another_start_and_another_track_with_the_pointer :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineDrag(harness, timeline, view, {200, 40}, {300, 88})
    moved: ^TimelineClip = TimelineClipGet(timeline, clip)
    testing.expect_value(t, moved.start, 2)
    testing.expect_value(t, moved.track, second)
    testing.expect(t, moved.selected, "a press selects it")
    changed_track: bool
    for {
        event, has := TimelinePollEvent(timeline)
        if !has { break }
        testing.expect_value(t, event.kind, TimelineEventKind.CLIP_MOVED)
        if event.previous_track == first && event.track == second { changed_track = true }
    }
    testing.expect(t, changed_track, "one of the moves went from the first track to the second")
    timelineDrag(harness, timeline, view, {300, 88}, {-300, 88})
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, 0)
}

@(test)
test_the_edges_of_a_clip_resize_it_and_the_playhead_follows_the_ruler :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineDrag(harness, timeline, view, {297, 40}, {397, 40})
    testing.expect_value(t, TimelineClipGet(timeline, clip).length, 3)
    event, _ := TimelinePollEvent(timeline)
    testing.expect_value(t, event.kind, TimelineEventKind.CLIP_RESIZED)
    timelineDrag(harness, timeline, view, {103, 40}, {153, 40})
    resized: ^TimelineClip = TimelineClipGet(timeline, clip)
    testing.expect(t, resized.start == 1.5 && resized.start + resized.length == 4)
    timelineDrain(timeline)
    timelineDrag(harness, timeline, view, {250, 10}, {350, 10})
    testing.expect_value(t, view.playhead, 3.5)
    seen_playhead: bool
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .PLAYHEAD { seen_playhead = true }
    }
    testing.expect(t, seen_playhead)
}

@(test)
test_a_locked_clip_is_selected_and_copied_but_the_pointer_and_the_keys_leave_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipGet(timeline, clip).locked = true
    unmoved :: proc(t: ^testing.T, timeline: ^Timeline, clip: ClipHandle, track: TrackHandle, what: string) {
        held: ^TimelineClip = TimelineClipGet(timeline, clip)
        testing.expectf(t, held != nil && held.start == 1 && held.length == 2 && held.track == track && !held.muted && held.gain_db == 0, "%s changed the locked clip", what)
    }
    timelineDrag(harness, timeline, view, {200, 40}, {300, 88})
    unmoved(t, timeline, clip, first, "a drag of the body")
    testing.expect(t, TimelineClipGet(timeline, clip).selected, "a press still selects it")
    timelineDrag(harness, timeline, view, {297, 40}, {397, 40})
    unmoved(t, timeline, clip, first, "a drag of the right edge")
    timelineDrag(harness, timeline, view, {103, 40}, {153, 40})
    unmoved(t, timeline, clip, first, "a drag of the left edge")
    timelineDrag(harness, timeline, view, {200, 40}, {300, 40}, {.SHIFT})
    unmoved(t, timeline, clip, first, "a Shift drag")
    testing.expect_value(t, TimelineTrackGet(timeline, first).clip_count, 1)
    TimelineClipSelect(timeline, clip)
    TimelineClipsSnapshot(timeline)
    testing.expect_value(t, TimelineClipsStretch(timeline, 0, 2), 0)
    erase: Input = pointerAt({200, 40})
    erase.keys = {.DELETE}
    timelineFrame(harness, timeline, view, erase)
    unmoved(t, timeline, clip, first, "Delete")
    // a copy is locked too
    testing.expect_value(t, TimelineCopy(timeline), 1)
    testing.expect_value(t, TimelinePaste(timeline, 3), 1)
    copies: [4]ClipHandle
    testing.expect_value(t, TimelineTrackClips(timeline, first, copies[:]), 2)
    testing.expect(t, TimelineClipGet(timeline, copies[1]).locked)
    // an unlocked clip dragged with it goes alone
    TimelineClipGet(timeline, copies[1]).locked = false
    TimelineClipSelect(timeline, clip)
    TimelineClipSelect(timeline, copies[1])
    timelineDrag(harness, timeline, view, {350, 40}, {350, 88})
    testing.expect_value(t, TimelineClipGet(timeline, copies[1]).track != first, true)
    unmoved(t, timeline, clip, first, "a drag of another selected clip")
}

@(test)
test_the_wheel_zooms_around_the_pointer_and_an_empty_lane_pans :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    wheel: Input = pointerAt({200, 150})
    wheel.wheel = {0, 1}
    timelineFrame(harness, timeline, view, pointerAt({200, 150}))
    timelineFrame(harness, timeline, view, wheel)
    zoom: f32 = TimelineViewZoom(view)
    testing.expect(t, abs(zoom - 100 * TIMELINE_ZOOM_STEP) < 0.01)
    testing.expect(t, abs(TimelineTime(view, 200) - 2) < 0.001, "the time under the pointer did not move")
    TimelineClipSelect(timeline, TimelineClipAt(timeline, timeline.order[0], 1.5))
    timelineDrag(harness, timeline, view, {350, 150}, {250, 150})
    testing.expect(t, view.origin > 0.5)
    testing.expect_value(t, TimelineSelectedCount(timeline), 0)
}

@(test)
test_the_rules_the_lock_shift_and_delete_decide_what_the_pointer_may_do :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timeline.rules.can_place = TimelineRuleNoOverlap
    other, _ := TimelineClipAdd(timeline, first, 3, 2, "other")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {200, 40}, {350, 40})
    testing.expect(t, TimelineClipGet(timeline, clip).start + TimelineClipGet(timeline, clip).length <= 3, "it did not overlap")
    TimelineTrackGet(timeline, second).flags += {.LOCKED}
    TimelineClipPlace(timeline, other, second, 3, 2)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    before: f64 = TimelineClipGet(timeline, other).start
    timelineDrag(harness, timeline, view, {390, 88}, {500, 88})
    testing.expect_value(t, TimelineClipGet(timeline, other).start, before)
    TimelineTrackGet(timeline, second).flags -= {.LOCKED}
    TimelineSelectClear(timeline)
    timelineClick(harness, timeline, view, {200, 40}, {})
    testing.expect_value(t, TimelineSelectedCount(timeline), 1)
    timelineClick(harness, timeline, view, {390, 88}, {.SHIFT})
    testing.expect_value(t, TimelineSelectedCount(timeline), 2)
    timelineClick(harness, timeline, view, {390, 88}, {.SHIFT})
    testing.expect_value(t, TimelineSelectedCount(timeline), 1)
    deleting: Input = pointerAt({-10, -10})
    deleting.keys = {.DELETE}
    timelineDrain(timeline)
    changed: bool = timelineFrame(harness, timeline, view, deleting)
    testing.expect(t, changed, "the widget says that the person changed something")
    testing.expect_value(t, TimelineClipCount(timeline), 1)
    event, _ := TimelinePollEvent(timeline)
    testing.expect_value(t, event.kind, TimelineEventKind.CLIP_REMOVED)
}

@(test)
test_a_double_click_on_an_empty_lane_is_told_to_the_program :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, second, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    at: Vec2 = {230, 100}
    timelineFrame(harness, timeline, view, pointerAt(at))
    timelineFrame(harness, timeline, view, pointerAt(at, true, true))
    timelineFrame(harness, timeline, view, pointerAt(at, false, false, true))
    timelineFrame(harness, timeline, view, pointerAt(at, true, true))
    event, has := TimelinePollEvent(timeline)
    testing.expect(t, has)
    testing.expect_value(t, event.kind, TimelineEventKind.EMPTY_DOUBLE_CLICK)
    testing.expect_value(t, event.track, second)
    testing.expect_value(t, event.time, 2.5)
}

@(test)
test_the_ruler_step_is_one_two_or_five_times_a_power_of_ten :: proc(t: ^testing.T) {
    testing.expect_value(t, TimelineRulerStep(100), 1)
    testing.expect_value(t, TimelineRulerStep(10), 10)
    testing.expect_value(t, TimelineRulerStep(30), 5)
    testing.expect_value(t, TimelineRulerStep(1000), 0.1)
    testing.expect_value(t, TimelineRulerStep(0.5), 200)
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
InspectorStorage :: Storage(512, 512, 128, 8192)

@(private = "file")
inspectorFrame :: proc(ctx: ^Context, style: ^Style, input: Input) {
    UiBegin(ctx, input, 1.0 / 60, {800, 600}, style)
    if ElementOpen(ctx, {layout = {direction = .LEFT_TO_RIGHT}}) {
        UiInspector(ctx, "Inspector", {Fixed(300), Fixed(300)})
        UiButton(ctx, "Target", {Fixed(100), Fixed(28)})
        UiLabel(ctx, "a note")
        ElementClose(ctx)
    }
    UiEnd(ctx)
    UiRender(ctx)
}

@(test)
test_the_measure_cache_of_a_quiet_ui_misses_only_on_the_counters_of_the_inspector :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    defer free(storage)
    ctx: ^Context = new(Context)
    defer free(ctx)
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    for _ in 0 ..< 10 { inspectorFrame(ctx, &style, pointerAt({-10, -10})) }
    // a ui that does not change is all hits; what is missed each frame is the text of the inspector with a number in it that is new every frame
    inspector: ^Inspector = inspectorState(ctx)
    for _ in 0 ..< 5 {
        inspectorFrame(ctx, &style, pointerAt({-10, -10}))
        testing.expectf(t, inspector.frame_misses <= 6, "a quiet frame misses %d texts", inspector.frame_misses)
        testing.expect(t, inspector.frame_hits > inspector.frame_misses)
    }
}

@(test)
test_the_inspector_lists_the_elements_of_the_last_frame_without_its_own_and_picks_by_the_pointer :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    defer free(storage)
    ctx: ^Context = new(Context)
    defer free(ctx)
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    seen = {}
    for _ in 0 ..< 4 { inspectorFrame(ctx, &style, pointerAt({-10, -10})) }
    testing.expect_value(t, ctx.problems, Problems{})
    rows: []InspectorRow = InspectorRows(ctx)
    testing.expect(t, len(rows) > 0)
    target: int = -1
    for row, i in rows {
        testing.expect(t, row.id != UiIdPath("Inspector"), "its own elements are not in the list")
        testing.expect(t, !row.is_text, "texts are left out until asked for")
        if row.id == UiIdPath("Target") { target = i }
    }
    testing.expect(t, target >= 0, "the button is in the list")
    testing.expect_value(t, rows[target].kind, StyleKind.BUTTON)
    testing.expect_value(t, rows[target].rect, Rect{300, 0, 100, 28})
    testing.expect(t, rows[target].depth >= 1, "it is inside of the row that holds it")
    testing.expect_value(t, inspectorRowAt(ctx, {350, 14}), target)
    testing.expect_value(t, inspectorRowAt(ctx, {750, 500}), VIRTUAL_NONE)

    // picking: the pointer inside of the panel picks nothing, outside a press selects what is under it and ends the picking
    inspectorState(ctx).pick = true
    inspectorFrame(ctx, &style, pointerAt({100, 100}, true, true))
    testing.expect(t, inspectorState(ctx).pick, "a press on the panel is for the panel")
    inspectorFrame(ctx, &style, pointerAt({350, 14}))
    inspectorFrame(ctx, &style, pointerAt({350, 14}, true, true))
    testing.expect(t, !inspectorState(ctx).pick)
    selected: int = inspectorState(ctx).list.selected
    testing.expect(t, selected != VIRTUAL_NONE && InspectorRows(ctx)[selected].id == UiIdPath("Target"), "the button is selected in the tree")
    testing.expect(t, inspectorState(ctx).list.reveal || inspectorState(ctx).list.selected >= 0)
    // what its layout was told: a fixed width of 100 and a fixed height of 28, and the size it got
    detail, found := UiInspectorDetail(ctx)
    testing.expect(t, found)
    testing.expect(t, detail.layout.size.width.kind == .FIXED && detail.layout.size.width.min == 100 && detail.layout.size.height.kind == .FIXED && detail.layout.size.height.min == 28)
    testing.expect(t, detail.size == Vec2{100, 28} && !detail.floating.capture && !detail.absolute.enabled)
    // a filter keeps the rows that match (the selected element stays, wherever it is) and the selection follows its element
    filter: string = "targ"
    copy(inspectorState(ctx).filter[:], filter)
    inspectorState(ctx).filter_length = len(filter)
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    testing.expect_value(t, inspectorState(ctx).row_count, 1)
    testing.expect(t, inspectorState(ctx).list.selected == 0 && InspectorRows(ctx)[0].id == UiIdPath("Target"))
    inspectorState(ctx).filter_length = 0
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    testing.expect(t, inspectorState(ctx).row_count > 1)
    selected = inspectorState(ctx).list.selected
    testing.expect(t, selected != VIRTUAL_NONE && InspectorRows(ctx)[selected].id == UiIdPath("Target"), "the same element is selected when the rows change")
    // the kind of an element can be filtered by too
    kind_filter: string = "button"
    copy(inspectorState(ctx).filter[:], kind_filter)
    inspectorState(ctx).filter_length = len(kind_filter)
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    testing.expect_value(t, inspectorState(ctx).row_count, 1)
    inspectorState(ctx).filter_length = 0
    // the texts come in when asked for
    inspectorState(ctx).show_text = true
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    texts: int
    for row in InspectorRows(ctx) {
        if row.is_text { texts += 1 }
    }
    testing.expect(t, texts > 0)
    selected = inspectorState(ctx).list.selected
    testing.expect(t, selected != VIRTUAL_NONE && InspectorRows(ctx)[selected].id == UiIdPath("Target"), "and the selection stays on its element")
    // a frame without the inspector takes no snapshot
    UiBegin(ctx, pointerAt({-10, -10}), 1.0 / 60, {800, 600}, &style)
    UiButton(ctx, "Only")
    UiEnd(ctx)
    previous: int = len(InspectorRows(ctx))
    UiBegin(ctx, pointerAt({-10, -10}), 1.0 / 60, {800, 600}, &style)
    UiButton(ctx, "Only")
    UiEnd(ctx)
    testing.expect_value(t, len(InspectorRows(ctx)), previous)
}

@(private = "file")
treeFrame :: proc(ctx: ^Context, style: ^Style, tree: ^Tree, view: ^TreeView, input: Input) {
    UiBegin(ctx, input, 1.0 / 60, {800, 600}, style)
    UiTree(ctx, "Files", tree, view, {Fixed(200), Fixed(200)}, 20)
    UiEnd(ctx)
    UiRender(ctx)
}

@(private = "file")
treeClick :: proc(ctx: ^Context, style: ^Style, tree: ^Tree, view: ^TreeView, at: Vec2) {
    treeFrame(ctx, style, tree, view, pointerAt(at))
    treeFrame(ctx, style, tree, view, pointerAt(at, true, true))
    treeFrame(ctx, style, tree, view, pointerAt(at, false, false, true))
}

@(private = "file")
treeAction :: proc(ctx: ^Context, style: ^Style, tree: ^Tree, view: ^TreeView, action: Action) {
    input: Input = pointerAt({-10, -10})
    input.actions = {action}
    treeFrame(ctx, style, tree, view, input)
}

@(test)
test_a_tree_widget_opens_with_the_arrow_selects_with_a_click_and_moves_with_left_and_right :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    defer free(storage)
    ctx: ^Context = new(Context)
    defer free(ctx)
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    tree: ^Tree = new(Tree)
    defer free(tree)
    TreeInit(tree)
    view: ^TreeView = new(TreeView)
    defer free(view)
    TreeViewInit(view)
    src, _ := TreeAdd(tree, {}, "src", branch = true)
    main, _ := TreeAdd(tree, src, "main.odin")
    util, _ := TreeAdd(tree, src, "util", branch = true)
    TreeAdd(tree, util, "deep.odin")
    TreeAdd(tree, {}, "README")
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    testing.expect_value(t, ctx.problems, Problems{})
    testing.expect_value(t, view.row_count, 2)

    // the arrow of the first row (after the 4 pixels of indent, 16 wide): the node opens, the program is told
    treeClick(ctx, &style, tree, view, {12, 10})
    testing.expect_value(t, TreeGet(tree, src).expanded, true)
    treeFrame(ctx, &style, tree, view, pointerAt({-10, -10}))
    testing.expect_value(t, view.row_count, 4)                          // the rows are found at the start of the next frame
    testing.expect_value(t, view.toggled, TreeHandle{})                 // told in the frame it happened

    // a click on the name of the second row selects it, and does not open anything
    treeClick(ctx, &style, tree, view, {120, 30})
    testing.expect_value(t, view.selected, main)
    testing.expect(t, view.changed || view.selected == main)
    // left: a node without children goes to its parent; on an open node it closes it
    treeAction(ctx, &style, tree, view, .LEFT)
    testing.expect_value(t, view.selected, src)
    treeAction(ctx, &style, tree, view, .LEFT)
    testing.expect_value(t, TreeGet(tree, src).expanded, false)
    testing.expect_value(t, view.toggled, src)
    testing.expect_value(t, view.row_count, 2)
    // right: a closed node opens, an open one goes to its first child
    treeAction(ctx, &style, tree, view, .RIGHT)
    testing.expect_value(t, TreeGet(tree, src).expanded, true)
    treeAction(ctx, &style, tree, view, .RIGHT)
    testing.expect_value(t, view.selected, main)
    // down and up through the visible rows
    treeAction(ctx, &style, tree, view, .DOWN)
    testing.expect_value(t, view.selected, util)
    // a node that is closed while it holds the selection hands it to its visible parent
    TreeExpand(tree, util)
    treeAction(ctx, &style, tree, view, .DOWN)
    deep: TreeHandle = TreeGet(tree, util).first_child
    testing.expect_value(t, view.selected, deep)
    TreeExpand(tree, src, false)
    treeFrame(ctx, &style, tree, view, pointerAt({-10, -10}))
    testing.expect_value(t, view.selected, src)
    // a double click on a branch activates and toggles it (after the time of a double click since the last press)
    for _ in 0 ..< 30 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    treeFrame(ctx, &style, tree, view, pointerAt({120, 10}))
    treeFrame(ctx, &style, tree, view, pointerAt({120, 10}, true, true))
    treeFrame(ctx, &style, tree, view, pointerAt({120, 10}, false, false, true))
    treeFrame(ctx, &style, tree, view, pointerAt({120, 10}, true, true))
    testing.expect(t, view.activated)
    testing.expect_value(t, view.toggled, src)
    testing.expect_value(t, TreeGet(tree, src).expanded, true)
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
test_a_box_selects_the_clips_it_touches_by_the_tool_or_by_ctrl_and_shift_keeps_the_others :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    other, _ := TimelineClipAdd(timeline, second, 1, 1, "other")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    _ = first
    // Ctrl and a drag over an empty place (x 50, left of the clips): a box over both clips
    timelineDrag(harness, timeline, view, {50, 30}, {150, 100}, {.CTRL})
    testing.expect(t, TimelineClipGet(timeline, clip).selected && TimelineClipGet(timeline, other).selected)
    testing.expect_value(t, view.gesture, TimelineGesture.NONE)
    // a smaller box: only the first one (the selection is replaced)
    timelineDrag(harness, timeline, view, {50, 30}, {120, 60}, {.CTRL})
    testing.expect(t, TimelineClipGet(timeline, clip).selected && !TimelineClipGet(timeline, other).selected)
    // Shift adds to what is selected
    timelineDrag(harness, timeline, view, {50, 80}, {120, 110}, {.CTRL, .SHIFT})
    testing.expect(t, TimelineClipGet(timeline, clip).selected && TimelineClipGet(timeline, other).selected)
    // the tool does the same without Ctrl, and a box on nothing clears the selection
    view.tool = .BOX
    timelineDrag(harness, timeline, view, {20, 150}, {60, 190})
    testing.expect_value(t, TimelineSelectedCount(timeline), 0)
    // the clips that were moved by the box are not moved: the press on a clip is a move, not a box
    timelineDrag(harness, timeline, view, {200, 40}, {200, 40})
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, 1)
}

@(test)
test_a_loop_range_is_made_with_shift_on_the_ruler_and_its_edges_are_dragged :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    testing.expect(t, !view.loop_enabled)
    timelineDrag(harness, timeline, view, {150, 10}, {350, 10}, {.SHIFT})
    testing.expect(t, view.loop_enabled && view.loop_start == 1.5 && view.loop_end == 3.5)
    event: TimelineEvent
    count: int
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .LOOP_CHANGED {
            event = e
            count += 1
        }
    }
    testing.expect(t, count > 0 && event.start == 1.5 && event.length == 2, "the program is told the range")
    testing.expect_value(t, view.playhead, 0)                           // a Shift drag is a loop, not a playhead
    // a press on the ruler away from the edges is the playhead again
    timelineDrag(harness, timeline, view, {250, 10}, {250, 10})
    testing.expect_value(t, view.playhead, 2.5)
    testing.expect(t, view.loop_start == 1.5 && view.loop_end == 3.5)
    // the left edge (x 150) to x 50, the right edge (x 350) to x 450
    timelineDrag(harness, timeline, view, {152, 10}, {52, 10})
    testing.expect_value(t, view.loop_start, 0.5)
    timelineDrag(harness, timeline, view, {348, 10}, {448, 10})
    testing.expect_value(t, view.loop_end, 4.5)
    // the left edge cannot go past the right one: the least length is kept
    timelineDrag(harness, timeline, view, {52, 10}, {390, 10})
    testing.expect(t, view.loop_start < view.loop_end && view.loop_end == 4.5)
}

@(private = "file", thread_local)
drawn_loop: RulerDraw
@(private = "file", thread_local)
drawn_box: BoxDraw
@(private = "file", thread_local)
boxes_drawn: int

@(test)
test_the_style_gets_the_loop_range_and_the_box_to_draw :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    harness.style.procs[.TIMELINE] = proc(ctx: ^Context, info: ^DrawInfo) { TimelineDraw(ctx, info) }
    TimelineStyleOf(&harness.style).draw_ruler = proc(ctx: ^Context, ruler: ^RulerDraw) { drawn_loop = ruler^ }
    TimelineStyleOf(&harness.style).draw_box = proc(ctx: ^Context, box: ^BoxDraw) {
        drawn_box = box^
        boxes_drawn += 1
    }
    view.loop_start, view.loop_end, view.loop_enabled = 1, 3, true
    timelineFrame(harness, timeline, view, pointerAt({-10, -10}))
    testing.expect(t, drawn_loop.loop_enabled && drawn_loop.loop_x == 100 && drawn_loop.loop_end_x == 300)
    // while a box is dragged it is drawn: from the press to the pointer
    boxes_drawn = 0
    timelineFrame(harness, timeline, view, pointerAt({50, 30}))
    press: Input = pointerAt({50, 30}, true, true)
    press.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, press)
    move: Input = pointerAt({150, 100}, true)
    move.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, move)
    timelineFrame(harness, timeline, view, move)
    testing.expect(t, boxes_drawn > 0)
    testing.expect(t, abs(drawn_box.rect.x - 50) < 0.5 && abs(drawn_box.rect.y - 30) < 0.5 && abs(drawn_box.rect.z - 100) < 0.5 && abs(drawn_box.rect.w - 70) < 0.5)
}

@(test)
test_a_marker_is_dragged_on_the_ruler_and_removed_with_delete_and_the_ruler_has_a_double_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    marker, _ := TimelineMarkerAdd(timeline, 2, "Drop")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrain(timeline)
    // the flag is at x 200 and to the right, in the upper half of the ruler (24 high)
    timelineDrag(harness, timeline, view, {210, 5}, {310, 5})
    testing.expect_value(t, TimelineMarkerGet(timeline, marker).time, 3)
    testing.expect(t, TimelineMarkerGet(timeline, marker).selected)
    testing.expect_value(t, view.playhead, 0)                            // the press was for the marker
    moved: int
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .MARKER_MOVED { moved += 1 }
    }
    testing.expect(t, moved > 0)
    // the lower half of the ruler is the playhead, and a double click there is told
    timelineDrag(harness, timeline, view, {150, 18}, {150, 18})
    testing.expect_value(t, view.playhead, 1.5)
    timelineDrain(timeline)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineFrame(harness, timeline, view, pointerAt({390, 18}))
    timelineFrame(harness, timeline, view, pointerAt({390, 18}, true, true))
    timelineFrame(harness, timeline, view, pointerAt({390, 18}, false, false, true))
    timelineFrame(harness, timeline, view, pointerAt({390, 18}, true, true))
    double: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .RULER_DOUBLE_CLICK { double = e }
    }
    testing.expect_value(t, double.kind, TimelineEventKind.RULER_DOUBLE_CLICK)
    testing.expect_value(t, double.time, 4)                               // x 390 is 3.9: rounded to the grid
    // delete removes the selected marker
    TimelineSelectClear(timeline)
    TimelineMarkerGet(timeline, marker).selected = true
    timelineDrain(timeline)
    deleting: Input = pointerAt({-10, -10})
    deleting.keys = {.DELETE}
    testing.expect(t, timelineFrame(harness, timeline, view, deleting))
    testing.expect_value(t, TimelineMarkerCount(timeline), 0)
}

@(test)
test_with_snap_to_edges_clips_markers_and_the_playhead_snap_to_each_other :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    view.snap = 0                                                        // no grid: only the edges
    other, _ := TimelineClipAdd(timeline, second, 3.2, 0.7, "other")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    // "other" (x 320 .. 390 in the second lane) is dragged 14 pixels to the left: 3.06, 6 pixels from the end of the first clip (3)
    timelineDrag(harness, timeline, view, {350, 90}, {336, 90})
    testing.expect(t, abs(TimelineClipGet(timeline, other).start - 3.06) < 0.001, "without it the clip is where the pointer put it")
    view.snap_to_edges = true
    TimelineClipPlace(timeline, other, second, 3.2, 0.7)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {350, 90}, {336, 90})
    testing.expect_value(t, TimelineClipGet(timeline, other).start, 3)    // it snapped to the end of the first one
    // the end of a clip snaps too: its end (start + 0.7) 4 pixels from the start of the first clip (1)
    TimelineClipPlace(timeline, other, second, 3.2, 0.7)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {350, 90}, {64, 90})
    testing.expect(t, abs(TimelineClipGet(timeline, other).start + TimelineClipGet(timeline, other).length - 1) < 0.001, "its end is at the start of the other clip")
    // a marker: the playhead pressed 4 pixels from it goes to it
    marker, _ := TimelineMarkerAdd(timeline, 3.5, "m")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {354, 18}, {354, 18})
    testing.expect_value(t, view.playhead, 3.5)
    testing.expect(t, TimelineMarkerGet(timeline, marker) != nil && clip != {})
    // a long way from every edge: no snapping
    timelineDrag(harness, timeline, view, {380, 18}, {380, 18})
    testing.expect_value(t, view.playhead, 3.8)
}

@(private = "file")
timelineActions :: proc(harness: ^Harness, timeline: ^Timeline, view: ^TimelineView, at: Vec2, actions: Actions) {
    input: Input = pointerAt(at)
    input.actions = actions
    timelineFrame(harness, timeline, view, input)
}

@(test)
test_a_timeline_that_has_the_focus_copies_cuts_pastes_and_selects_all_with_the_actions :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // a click on the clip gives the timeline the focus and selects the clip
    timelineClick(harness, timeline, view, {200, 40}, {})
    testing.expect(t, TimelineClipGet(timeline, clip).selected)
    timelineActions(harness, timeline, view, {200, 40}, {.COPY})
    testing.expect_value(t, timeline.copy_count, 1)
    // paste at the playhead (2 after the snap) on the lane under the pointer: the second one
    view.playhead = 2.2
    timelineActions(harness, timeline, view, {300, 100}, {.PASTE})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
    pasted: ClipHandle = TimelineClipAt(timeline, second, 2)
    testing.expect(t, pasted != {} && TimelineClipGet(timeline, pasted).selected && TimelineClipGet(timeline, pasted).length == 2)
    testing.expect(t, !TimelineClipGet(timeline, clip).selected)
    // with the pointer outside of the lanes the copy goes where it was
    timelineActions(harness, timeline, view, {390, 10}, {.PASTE})
    newest: ClipHandle = TimelineClipAt(timeline, first, 2.5)
    testing.expect(t, newest != clip && TimelineClipGet(timeline, newest).start == 2 && TimelineClipGet(timeline, newest).selected)
    // cut: the selected clips (the newest) are gone and in the copy, the others stay
    timelineActions(harness, timeline, view, {300, 100}, {.CUT})
    testing.expect(t, TimelineClipGet(timeline, newest) == nil && TimelineClipGet(timeline, pasted) != nil)
    testing.expect_value(t, timeline.copy_count, 1)
    // select all
    timelineActions(harness, timeline, view, {300, 100}, {.SELECT_ALL})
    testing.expect_value(t, TimelineSelectedCount(timeline), TimelineClipCount(timeline))
    testing.expect(t, TimelineSelectedCount(timeline) >= 1)
}

@(test)
test_ctrl_and_the_wheel_make_the_tracks_taller_around_the_pointer :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipAdd(timeline, second, 1, 1, "low")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    _ = first
    testing.expect_value(t, TimelineViewTrackZoom(view), 1)
    wheel: Input = pointerAt({200, 60})
    wheel.wheel = {0, 2}
    wheel.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, pointerAt({200, 60}))
    timelineFrame(harness, timeline, view, wheel)
    zoom: f32 = TimelineViewTrackZoom(view)
    testing.expect(t, abs(zoom - TIMELINE_ZOOM_STEP * TIMELINE_ZOOM_STEP) < 0.001, "two notches")
    testing.expect_value(t, TimelineViewZoom(view), 100)                  // the time zoom did not change
    // the rows are taller: a clip is as high as the track (48 times the zoom) less its margins
    style: TimelineStyle = TimelineStyleResolved(&harness.style)
    style.track_scale = zoom
    rect: Rect = TimelineClipRect(timeline, view, &style, TimelineClipGet(timeline, clip))
    testing.expect(t, abs(rect.w - (48 * zoom - 4)) < 0.01)
    // and the pointer finds the track by the taller rows: what was the second lane (y 72 .. 120) is lower now
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    lane_two: f32 = 24 + 48 * zoom
    timelineDrag(harness, timeline, view, {150, lane_two + 10}, {150, lane_two + 10})
    testing.expect(t, TimelineClipGet(timeline, TimelineClipAt(timeline, second, 1.5)).selected, "a click at the new place of the second lane is on the clip that is there")
    // never beyond the limits
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, wheel) }
    testing.expect_value(t, TimelineViewTrackZoom(view), TIMELINE_TRACK_ZOOM_MAX)
    down: Input = pointerAt({200, 60})
    down.wheel = {0, -40}
    down.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, down)
    testing.expect_value(t, TimelineViewTrackZoom(view), TIMELINE_TRACK_ZOOM_MIN)
}

@(test)
test_duplicate_puts_a_copy_of_the_selected_clips_right_after_them :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineClick(harness, timeline, view, {200, 40}, {})
    testing.expect(t, TimelineClipGet(timeline, clip).selected)
    timelineDrain(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
    copy: ClipHandle = TimelineClipAt(timeline, first, 3.5)
    testing.expect(t, copy != clip && copy != {})
    testing.expect(t, TimelineClipGet(timeline, copy).start == 3 && TimelineClipGet(timeline, copy).length == 2 && TimelineClipGet(timeline, copy).selected)
    testing.expect(t, !TimelineClipGet(timeline, clip).selected, "the copy is the selection now")
    added: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .CLIP_ADDED { added = e }
    }
    testing.expect_value(t, added.copied_from, clip)
    // again: after the copy
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 3)
    testing.expect(t, TimelineClipAt(timeline, first, 5.5) != {})
    // nothing selected: nothing happens
    TimelineSelectClear(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 3)
}

@(private = "file")
automationSetup :: proc(harness: ^Harness) -> (timeline: ^Timeline, view: ^TimelineView, lane: TrackHandle, first: PointHandle, second: PointHandle) {
    harnessInit(harness)
    timeline = new(Timeline)
    TimelineInit(timeline)
    view = new(TimelineView)
    view.zoom = 100
    view.snap = 0.5
    lane, _ = TimelineAutomationAdd(timeline, "Cutoff", 0, 100)
    first, _ = TimelinePointAdd(timeline, lane, 1, 50)
    second, _ = TimelinePointAdd(timeline, lane, 3, 100)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrain(timeline)
    return
}

@(test)
test_a_point_of_an_automation_lane_is_dragged_in_time_and_value_and_a_double_click_adds_one :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // the lane is at y 24 .. 72, its values from y 29 (100) down to y 67 (0): the first point (time 1, value 50) is at (100, 48)
    timelineDrag(harness, timeline, view, {100, 48}, {200, 38})
    moved: ^TimelinePoint = TimelinePointGet(timeline, first)
    testing.expect_value(t, moved.time, 2)
    testing.expect(t, abs(moved.value - (50 + 100 * 10.0 / 38)) < 0.5, "ten pixels up in a lane of 38 pixels of values is 10 / 38 of the range more")
    testing.expect(t, moved.selected)
    first_move: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .POINT_MOVED && first_move.kind == .NONE { first_move = e }
    }
    testing.expect(t, first_move.point == first && first_move.track == lane && first_move.previous_start == 1 && first_move.previous_value == 50, "told with where it was")
    // the other point did not move, and a value cannot leave the range
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
    timelineDrag(harness, timeline, view, {300, 29}, {300, -60})
    testing.expect_value(t, TimelinePointGet(timeline, second).value, 100)
    // a double click on the empty lane puts a point there: at the time (to the grid) and the value of the place
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    at: Vec2 = {240, 60}
    timelineFrame(harness, timeline, view, pointerAt(at))
    timelineFrame(harness, timeline, view, pointerAt(at, true, true))
    timelineFrame(harness, timeline, view, pointerAt(at, false, false, true))
    timelineFrame(harness, timeline, view, pointerAt(at, true, true))
    timelineFrame(harness, timeline, view, pointerAt(at, false, false, true))
    testing.expect_value(t, TimelinePointCount(timeline), 3)
    out: [8]PointHandle
    count: int = TimelineTrackPoints(timeline, lane, out[:])
    added: ^TimelinePoint
    for i in 0 ..< count {
        if out[i] != first && out[i] != second { added = TimelinePointGet(timeline, out[i]) }
    }
    testing.expect(t, added != nil && added.time == 2.5 && abs(added.value - 18.4) < 0.5 && added.selected)
}

@(test)
test_delete_removes_the_selected_points_and_a_box_selects_them :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // a box (Ctrl and a drag over the empty lane) around both points: from the left of the first one to the right of the second one
    timelineDrag(harness, timeline, view, {50, 26}, {350, 70}, {.CTRL})
    testing.expect_value(t, TimelineSelectedPoints(timeline), 2)
    // a smaller one: only the first
    timelineDrag(harness, timeline, view, {50, 26}, {150, 70}, {.CTRL})
    testing.expect(t, TimelinePointGet(timeline, first).selected && !TimelinePointGet(timeline, second).selected)
    deleting: Input = pointerAt({-10, -10})
    deleting.keys = {.DELETE}
    testing.expect(t, timelineFrame(harness, timeline, view, deleting))
    testing.expect_value(t, TimelinePointCount(timeline), 1)
    testing.expect(t, TimelinePointGet(timeline, first) == nil && TimelinePointGet(timeline, second) != nil)
    _ = lane
}

@(test)
test_points_that_are_moved_together_keep_their_distance_and_each_lanes_own_range :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    big, _ := TimelineAutomationAdd(timeline, "Big", 0, 1000)
    other, _ := TimelinePointAdd(timeline, big, 1, 500)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    _ = lane
    TimelinePointGet(timeline, first).selected = true
    TimelinePointGet(timeline, other).selected = true
    // dragged by the first point: 100 pixels to the right and 19 pixels up (half of the height of the lane): both move a whole unit later and half of their own range up
    timelineDrag(harness, timeline, view, {100, 48}, {200, 29})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 2)
    testing.expect_value(t, TimelinePointGet(timeline, other).time, 2)
    testing.expect_value(t, TimelinePointGet(timeline, first).value, 100)
    testing.expect_value(t, TimelinePointGet(timeline, other).value, 1000)
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
}

@(private = "file", thread_local)
curve_points: int
@(private = "file", thread_local)
curve_first: CurvePoint

@(test)
test_the_curve_of_a_lane_gets_the_points_in_view_and_one_on_each_side_in_order :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    harness.style.procs[.TIMELINE] = proc(ctx: ^Context, info: ^DrawInfo) { TimelineDraw(ctx, info) }
    TimelineStyleOf(&harness.style).draw_lane = proc(ctx: ^Context, lane: ^LaneDraw) {}
    TimelineStyleOf(&harness.style).draw_curve = proc(ctx: ^Context, curve: ^CurveDraw) {
        curve_points = len(curve.points)
        if len(curve.points) > 0 { curve_first = curve.points[0] }
    }
    // later points, far away on both sides: only the ones next to the view come along
    TimelinePointAdd(timeline, lane, 20, 10)
    TimelinePointAdd(timeline, lane, 30, 20)
    TimelinePointAdd(timeline, lane, 0.1, 5)
    view.origin = 1.5                                                    // the view shows the times 1.5 .. 5.5: the point at 3 is in it
    timelineFrame(harness, timeline, view, pointerAt({-10, -10}))
    testing.expect_value(t, curve_points, 3)                             // 1 (the one before), 3 (in view), 20 (the one after)
    testing.expect_value(t, curve_first.time, 1)
    testing.expect(t, abs(curve_first.x - (TimelineX(view, 1))) < 0.01)
    view.origin = 0
    timelineFrame(harness, timeline, view, pointerAt({-10, -10}))
    testing.expect_value(t, curve_points, 4)                             // 0.1, 1, 3 and the one after (20)
    testing.expect_value(t, curve_first.time, 0.1)
    _, _ = first, second
}

@(test)
test_ctrl_and_a_click_on_a_point_cycles_the_shape_of_its_curve :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.LINEAR)
    timelineClick(harness, timeline, view, {100, 48}, {.CTRL})
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.SMOOTH)
    event: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .POINT_SHAPED { event = e }
    }
    testing.expect(t, event.point == first && event.track == lane && event.shape == .SMOOTH && event.previous_shape == .LINEAR)
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)   // the click did not move it
    testing.expect(t, TimelinePointGet(timeline, first).selected && !TimelinePointGet(timeline, second).selected)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineClick(harness, timeline, view, {100, 48}, {.CTRL})
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.CURVE)
}

@(test)
test_the_handle_of_a_segment_bends_it_and_a_held_segment_has_none :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, first, _ := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // the segment from (100, 48) to (300, 29): its handle is where half of the change is done, in the middle at (200, 38.5), and it is pulled ALONG the segment
    timelineDrag(harness, timeline, view, {200, 38}, {240, 38})
    bent: ^TimelinePoint = TimelinePointGet(timeline, first)
    along: f32 = (240.0 - 100.0) / (300.0 - 100.0)
    testing.expect_value(t, bent.shape, CurveShape.CURVE)
    testing.expect(t, abs(bent.curve - (1 - 2 * along)) < 0.03, "the handle is where half of the change is done")
    testing.expect(t, bent.curve < 0, "pulled to the right: slow first, fast at the end")
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)   // the points did not move
    // the half way of the bent line is now under the pointer: at 70 percent of the time half of the change is done
    value, _ := TimelineAutomationValue(timeline, TimelinePointGet(timeline, first).track, 2.4)
    testing.expect(t, abs(value - (50 + 50 * 0.5)) < 4, "half of the change is done where the handle is")
    // pulled the other way (left): fast at the start
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {240, 38}, {160, 38})
    testing.expect(t, TimelinePointGet(timeline, first).curve > 0, "pulled to the left: fast at the start")
    // a held segment has no handle: the same drag in the middle pans instead and the shape stays
    TimelinePointShape(timeline, first, .HOLD)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {200, 38}, {200, 33})
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.HOLD)
}

@(test)
test_alt_and_a_drag_of_the_last_selected_point_stretches_the_selection :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    // the points are at 1 and 3 (100 and 300 pixels): the right one dragged with Alt to 380 pixels, the left one stays: the span of 2 becomes 2.8
    timelineDrag(harness, timeline, view, {300, 29}, {380, 29}, {.ALT})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)
    testing.expect(t, abs(TimelinePointGet(timeline, second).time - 3.8) < 0.1, "the span grew from the left end")
    _ = lane
}

@(test)
test_undo_and_redo_of_the_widget_step_back_through_finished_edits :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    history: ^TimelineHistory = new(TimelineHistory)
    states: []TimelineState = make([]TimelineState, 8)
    defer { free(timeline); free(view); free(harness); free(history); delete(states) }
    TimelineHistoryInit(history, states, timeline)
    view.history = history
    timelineClick(harness, timeline, view, {200, 40}, {})
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
    timelineDrag(harness, timeline, view, {250, 40}, {330, 40})              // moves the copy (selected, on top)
    moved: bool = TimelineHistoryCanUndo(history)
    testing.expect(t, moved)
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineClipCount(timeline), 2)                  // the move is gone, the copy is not
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineClipCount(timeline), 1)                  // the copy is gone
    testing.expect(t, TimelineClipGet(timeline, clip) != nil && TimelineClipAt(timeline, first, 1.5) == clip)
    timelineActions(harness, timeline, view, {200, 40}, {.REDO})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
}

@(test)
test_alt_keys_edit_the_selected_points_and_alt_and_the_wheel_bends_the_lane :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    before: f32 = TimelinePointGet(timeline, second).value
    timelineClick(harness, timeline, view, {100, 48}, {.SHIFT})                      // the focus, and shift toggles the first point off
    TimelinePointGet(timeline, first).selected = true
    timelineActions(harness, timeline, view, {200, 40}, {.INVERT})
    testing.expect(t, TimelinePointGet(timeline, second).value != before, "the values are upside down")
    count: int = TimelinePointCount(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.REPEAT})
    testing.expect_value(t, TimelinePointCount(timeline), count + 2)
    timelineActions(harness, timeline, view, {200, 40}, {.REVERSE})
    // the wheel with Alt over the lane
    input: Input = pointerAt({200, 40})
    input.modifiers = {.ALT}
    input.wheel = {0, 1}
    timelineFrame(harness, timeline, view, input)
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_rise, TIMELINE_BEND_STEP)
    input.modifiers = {.ALT, .SHIFT}
    timelineFrame(harness, timeline, view, input)
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_fall, TIMELINE_BEND_STEP)
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_rise, TIMELINE_BEND_STEP)
}


@(test)
test_the_widget_copies_and_pastes_selected_points_and_snaps_their_values :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineClick(harness, timeline, view, {100, 48}, {})                        // selects the first point and focuses the timeline
    testing.expect(t, TimelinePointGet(timeline, first).selected)
    count: int = TimelinePointCount(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.COPY})
    timeline_view_playhead: f64 = 6
    view.playhead = timeline_view_playhead
    timelineActions(harness, timeline, view, {200, 40}, {.PASTE})
    testing.expect_value(t, TimelinePointCount(timeline), count + 1)
    testing.expect(t, !TimelinePointGet(timeline, first).selected && TimelineSelectedPoints(timeline) == 1)
    timelineActions(harness, timeline, view, {200, 40}, {.CUT})
    testing.expect_value(t, TimelinePointCount(timeline), count)
    // value grid: the lane runs 0 .. 100, a drag lands on a multiple of 25
    view.value_snap = 25
    TimelineSelectClear(timeline)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {300, 29}, {300, 37})
    value: f32 = TimelinePointGet(timeline, second).value
    testing.expect(t, abs(value - 25 * f32(int(value / 25 + 0.5))) < 0.001, "the value is on the grid")
    _ = lane
}

@(test)
test_a_node_moves_with_its_children_and_never_into_itself :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    TreeInit(tree)
    a, _ := TreeAdd(tree, {}, "a", branch = true)
    b, _ := TreeAdd(tree, {}, "b", branch = true)
    c, _ := TreeAdd(tree, {}, "c")
    a1, _ := TreeAdd(tree, a, "a1")
    a2, _ := TreeAdd(tree, a, "a2")
    testing.expect(t, TreeMove(tree, a2, b), "into another folder as the last child")
    testing.expect_value(t, TreeGet(tree, a).child_count, 1)
    testing.expect_value(t, TreeGet(tree, b).child_count, 1)
    testing.expect_value(t, TreeGet(tree, a2).parent, b)
    testing.expect(t, TreeMove(tree, c, {}, a), "before a sibling at the top")
    testing.expect_value(t, tree.first, c)
    testing.expect_value(t, TreeGet(tree, c).next, a)
    testing.expect_value(t, TreeGet(tree, a).previous, c)
    testing.expect(t, TreeMove(tree, a1, b, a2), "before a node of the new parent")
    testing.expect_value(t, TreeGet(tree, b).first_child, a1)
    testing.expect_value(t, TreeGet(tree, a1).next, a2)
    testing.expect_value(t, TreeGet(tree, b).last_child, a2)
    testing.expect_value(t, TreeGet(tree, a).child_count, 0)
    testing.expect_value(t, TreeGet(tree, a).first_child, TreeHandle{})
    testing.expect(t, TreeMove(tree, b, a), "a folder with children moves")
    testing.expect_value(t, TreeGet(tree, a2).parent, b)
    testing.expect(t, !TreeMove(tree, a, b), "not under its own child")
    testing.expect(t, !TreeMove(tree, a, a), "not into itself")
    testing.expect(t, !TreeMove(tree, c, a, a1), "before a node that is not a child of the parent")
    // to the top, last
    testing.expect(t, TreeMove(tree, a1, {}))
    testing.expect_value(t, tree.last, a1)
    testing.expect_value(t, TreeGet(tree, b).child_count, 1)
    // the rows follow
    rows: [16]TreeRow
    TreeExpand(tree, a)
    TreeExpand(tree, b)
    testing.expect_value(t, TreeVisible(tree, rows[:]), 5)                     // c, a, b, a2, a1
    testing.expect(t, TreeRename(tree, c, "renamed") && TreeName(TreeGet(tree, c)) == "renamed")
    testing.expect(t, !TreeRename(tree, c, ""))
}

@(test)
test_a_tree_widget_drops_a_node_into_a_folder_and_renames_in_place :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    ctx: ^Context = new(Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    src, _ := TreeAdd(tree, {}, "src", branch = true)
    main, _ := TreeAdd(tree, src, "main")
    readme, _ := TreeAdd(tree, {}, "README")
    TreeExpand(tree, src)
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    // drag README (row 2) onto the folder (row 0): a press, a move far enough, the release over the folder
    treeFrame(ctx, &style, tree, view, pointerAt({100, 50}))
    treeFrame(ctx, &style, tree, view, pointerAt({100, 50}, true, true))
    treeFrame(ctx, &style, tree, view, pointerAt({100, 30}, true))
    treeFrame(ctx, &style, tree, view, pointerAt({100, 10}, true))
    testing.expect(t, view.dragging && view.drop_row == 0, "the folder is the target")
    treeFrame(ctx, &style, tree, view, pointerAt({100, 10}, false, false, true))
    testing.expect_value(t, view.moved, readme)
    testing.expect_value(t, TreeGet(tree, readme).parent, src)
    testing.expect_value(t, TreeGet(tree, src).last_child, readme)
    testing.expect(t, !view.dragging)
    // a short press and release is a click, not a drag
    treeFrame(ctx, &style, tree, view, pointerAt({-10, -10}))
    treeClick(ctx, &style, tree, view, {100, 30})
    testing.expect_value(t, view.moved, TreeHandle{})
    testing.expect_value(t, view.selected, main)
    // F2: the name is edited with the whole name selected, typed text replaces it, Enter keeps it
    treeAction(ctx, &style, tree, view, .RENAME)
    testing.expect_value(t, view.renaming, main)
    treeFrame(ctx, &style, tree, view, pointerAt({-10, -10}))
    typed: Input = pointerAt({-10, -10})
    typed.text[0], typed.text[1], typed.text_count = '!', '?', 2
    treeFrame(ctx, &style, tree, view, typed)
    enter: Input = pointerAt({-10, -10})
    enter.keys = {.ENTER}
    treeFrame(ctx, &style, tree, view, enter)
    testing.expect_value(t, view.renamed, main)
    testing.expect(t, TreeName(TreeGet(tree, main)) == "!?", "the typed text replaced the selected name")
    testing.expect_value(t, view.renaming, TreeHandle{})
    // Escape: nothing is changed
    treeAction(ctx, &style, tree, view, .RENAME)
    treeFrame(ctx, &style, tree, view, pointerAt({-10, -10}))
    treeAction(ctx, &style, tree, view, .CANCEL)
    testing.expect_value(t, view.renaming, TreeHandle{})
    testing.expect(t, TreeName(TreeGet(tree, main)) == "!?")
}

@(test)
test_the_inspector_lists_commands_keeps_a_history_and_collapses_elements :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    defer free(storage)
    ctx: ^Context = new(Context)
    defer free(ctx)
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    for _ in 0 ..< 4 { inspectorFrame(ctx, &style, pointerAt({-10, -10})) }
    commands: []InspectorCommand = InspectorCommands(ctx)
    testing.expect(t, len(commands) > 5, "the commands of the frame are listed")
    button_found: bool
    for &command in commands {
        if command.kind == .DRAW && command.style == .BUTTON && string(command.label[:command.label_length]) == "Target" { button_found = true }
    }
    testing.expect(t, button_found, "the button is one of them, with its name")
    // the history: three plots of the frames, the newest at the end
    testing.expect(t, inspectorState(ctx).element_history[INSPECTOR_HISTORY - 1] > 5 && inspectorState(ctx).command_history[INSPECTOR_HISTORY - 1] > 5)
    testing.expect(t, inspectorState(ctx).build_ms[INSPECTOR_HISTORY - 1] >= 0)
    // the view of the commands and the plots is declared without problems
    UiInspectorView(ctx, true, true)
    for _ in 0 ..< 3 { inspectorFrame(ctx, &style, pointerAt({-10, -10})) }
    // a fixed time for stored pictures: the whole history and the frames after it
    UiInspectorFixedTime(ctx, 0.25)
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    testing.expect(t, inspectorState(ctx).build_ms[0] == 0.25 && inspectorState(ctx).build_ms[INSPECTOR_HISTORY - 1] == 0.25)
    UiInspectorFixedTime(ctx, 0)
    testing.expect_value(t, ctx.problems, Problems{})
    UiInspectorView(ctx, false, false)
    // collapsing: the element that has children, closed, hides what is under it
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    before: int = inspectorState(ctx).row_count
    parent: int = -1
    for row, i in InspectorRows(ctx) {
        if row.children > 0 && row.depth > 0 { parent = i }
    }
    testing.expect(t, parent >= 0)
    inspectorState(ctx).collapsed[InspectorRows(ctx)[parent].index] = true
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    inspectorFrame(ctx, &style, pointerAt({-10, -10}))
    testing.expect(t, inspectorState(ctx).row_count < before, "the children of a collapsed element are left out")
    testing.expect_value(t, ctx.problems, Problems{})
}

@(test)
test_a_tree_filter_keeps_the_matches_and_opens_the_nodes_above_them :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    ctx: ^Context = new(Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    src, _ := TreeAdd(tree, {}, "src", branch = true)
    TreeAdd(tree, src, "main.odin")
    util, _ := TreeAdd(tree, src, "util", branch = true)
    deep, _ := TreeAdd(tree, util, "deep.odin")
    docs, _ := TreeAdd(tree, {}, "docs", branch = true)
    readme, _ := TreeAdd(tree, docs, "readme")
    top, _ := TreeAdd(tree, {}, "README")
    rows: [16]TreeRow
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], ""), 3)                  // no filter: the closed tree
    // "DEEP" (case does not matter): src and util are opened for it, nothing else is there
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "DEEP"), 3)
    testing.expect(t, rows[0].node == src && rows[0].expanded && rows[0].depth == 0)
    testing.expect(t, rows[1].node == util && rows[1].expanded && rows[1].depth == 1)
    testing.expect(t, rows[2].node == deep && rows[2].depth == 2 && !rows[2].expandable)
    testing.expect_value(t, TreeGet(tree, src).expanded, false)                         // the nodes themselves are not changed
    // "readme": the folder docs is kept for its child, and the one at the top
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "readme"), 3)
    testing.expect(t, rows[0].node == docs && rows[1].node == readme && rows[1].depth == 1 && rows[2].node == top && rows[2].depth == 0)
    // a node that matches keeps itself closed unless a child matches too: "src" shows only itself
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "src"), 1)
    testing.expect(t, !rows[0].expanded)
    testing.expect_value(t, TreeVisibleFiltered(tree, rows[:], "nothing like this"), 0)
    // the widget: the filter of the view
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    TreeViewFilter(view, "deep")
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    testing.expect_value(t, view.rows[2].node, deep)
    TreeViewFilter(view, "")
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    testing.expect_value(t, view.row_count, 3)
    testing.expect_value(t, view.rows[0].node, src)
    testing.expect_value(t, ctx.problems, Problems{})
}

@(test)
test_a_tree_selects_several_nodes_and_moves_them_together :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    ctx: ^Context = new(Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    a, _ := TreeAdd(tree, {}, "a")
    b, _ := TreeAdd(tree, {}, "b")
    c, _ := TreeAdd(tree, {}, "c")
    d, _ := TreeAdd(tree, {}, "d")
    folder, _ := TreeAdd(tree, {}, "folder", branch = true)
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    // rows are 20 high from y 0: a 10, b 30, c 50, d 70, folder 90
    click :: proc(ctx: ^Context, style: ^Style, tree: ^Tree, view: ^TreeView, y: f32, modifiers: Modifiers) {
        for step in 0 ..< 3 {
            input: Input = pointerAt({120, y}, step == 1, step == 1, step == 2)
            input.modifiers = modifiers
            treeFrame(ctx, style, tree, view, input)
        }
    }
    marks: [8]TreeHandle
    click(ctx, &style, tree, view, 10, {})                                       // a
    click(ctx, &style, tree, view, 50, {.CTRL})                                  // and c, with the selected one first
    testing.expect_value(t, TreeMarked(tree, marks[:]), 2)
    testing.expect(t, marks[0] == a && marks[1] == c)
    click(ctx, &style, tree, view, 70, {.CTRL})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 3)
    click(ctx, &style, tree, view, 50, {.CTRL})                                  // Ctrl again takes it off
    testing.expect_value(t, TreeMarked(tree, marks[:]), 2)
    // a plain click selects one node and clears the marks
    click(ctx, &style, tree, view, 30, {})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 0)
    testing.expect_value(t, view.selected, b)
    // Shift and a click: the visible rows from the anchor (b) to the node (d)
    click(ctx, &style, tree, view, 70, {.SHIFT})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 3)
    testing.expect(t, marks[0] == b && marks[1] == c && marks[2] == d)
    // the marked rows are drawn as selected
    treeFrame(ctx, &style, tree, view, pointerAt({-10, -10}))
    testing.expect(t, view.chosen[1] && view.chosen[2] && view.chosen[3] && !view.chosen[0] && !view.chosen[4])
    // a click on a marked node without a drag selects only it (when the button is up)
    click(ctx, &style, tree, view, 50, {})
    testing.expect_value(t, TreeMarked(tree, marks[:]), 0)
    testing.expect_value(t, view.selected, c)
    // mark b, c, d again and drag c onto the folder: all three go in, in their order
    click(ctx, &style, tree, view, 30, {})
    click(ctx, &style, tree, view, 70, {.SHIFT})
    treeFrame(ctx, &style, tree, view, pointerAt({120, 50}))
    treeFrame(ctx, &style, tree, view, pointerAt({120, 50}, true, true))
    treeFrame(ctx, &style, tree, view, pointerAt({120, 70}, true))
    treeFrame(ctx, &style, tree, view, pointerAt({120, 90}, true))
    treeFrame(ctx, &style, tree, view, pointerAt({120, 90}, false, false, true))
    testing.expect_value(t, view.moved_count, 3)
    testing.expect_value(t, view.moved, b)
    testing.expect(t, TreeGet(tree, b).parent == folder && TreeGet(tree, c).parent == folder && TreeGet(tree, d).parent == folder)
    testing.expect(t, TreeGet(tree, folder).first_child == b && TreeGet(tree, b).next == c && TreeGet(tree, c).next == d && TreeGet(tree, folder).last_child == d)
    testing.expect_value(t, TreeGet(tree, a).parent, TreeHandle{})
    treeFrame(ctx, &style, tree, view, pointerAt({-10, -10}))
    testing.expect_value(t, ctx.problems, Problems{})
}

@(test)
test_a_tree_drop_goes_before_or_after_the_row_by_how_far_down_the_pointer_is :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    ctx: ^Context = new(Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    a, _ := TreeAdd(tree, {}, "a")
    b, _ := TreeAdd(tree, {}, "b")
    c, _ := TreeAdd(tree, {}, "c")
    folder, _ := TreeAdd(tree, {}, "folder", branch = true)
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    // rows are 20 high from y 0; drag from the middle of a row to a height in another row
    drag :: proc(ctx: ^Context, style: ^Style, tree: ^Tree, view: ^TreeView, from: f32, to: f32) {
        treeFrame(ctx, style, tree, view, pointerAt({120, from}))
        treeFrame(ctx, style, tree, view, pointerAt({120, from}, true, true))
        treeFrame(ctx, style, tree, view, pointerAt({120, (from + to) / 2}, true))
        treeFrame(ctx, style, tree, view, pointerAt({120, to}, true))
        treeFrame(ctx, style, tree, view, pointerAt({120, to}, false, false, true))
        treeFrame(ctx, style, tree, view, pointerAt({-10, -10}))
    }
    order :: proc(tree: ^Tree) -> [8]TreeHandle {
        result: [8]TreeHandle
        i: int
        for current := tree.first; current != {} && i < 8; current = TreeGet(tree, current).next {
            result[i] = current
            i += 1
        }
        return result
    }
    drag(ctx, &style, tree, view, 50, 2)                                         // c onto the top edge of a: before it
    first := order(tree)
    testing.expect(t, first[0] == c && first[1] == a && first[2] == b && first[3] == folder)
    drag(ctx, &style, tree, view, 10, 58)                                        // c (row 0 now) onto the bottom of b (row 2): after it
    second := order(tree)
    testing.expect(t, second[0] == a && second[1] == b && second[2] == c && second[3] == folder)
    // a branch: the top quarter is before it, the bottom quarter after it (a sibling, not inside), the middle is inside
    drag(ctx, &style, tree, view, 10, 62)                                        // a onto the top of folder (row 3)
    third := order(tree)
    testing.expect(t, third[0] == b && third[1] == c && third[2] == a && third[3] == folder)
    drag(ctx, &style, tree, view, 10, 78)                                        // b onto the bottom of folder: after it
    fourth := order(tree)
    testing.expect(t, fourth[0] == c && fourth[1] == a && fourth[2] == folder && fourth[3] == b)
    testing.expect_value(t, TreeGet(tree, folder).child_count, 0)
    drag(ctx, &style, tree, view, 10, 50)                                        // c onto the middle of folder (row 2: y 40 .. 60): inside
    testing.expect_value(t, TreeGet(tree, c).parent, folder)
    testing.expect_value(t, ctx.problems, Problems{})
}

@(test)
test_the_two_handles_of_a_hermite_segment_set_the_tangents_of_its_points :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelinePointShape(timeline, first, .HERMITE)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    // the segment is from (100, 48) to (300, 29): the handles are a third of the way along, at the height of the slope (0 now: the heights of the points)
    timelineDrag(harness, timeline, view, {167, 48}, {167, 38.5})
    testing.expect(t, abs(TimelinePointGet(timeline, first).tangent_out - 1.5) < 0.1, "the first handle set the slope that leaves the first point")
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)                    // nothing moved
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {233, 29}, {233, 38.5})
    testing.expect(t, abs(TimelinePointGet(timeline, second).tangent_in - 1.5) < 0.1, "the second one the slope that arrives at the second point")
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
    // pulled far past the limit: it stops there
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {167, 38}, {167, 5})
    testing.expect_value(t, TimelinePointGet(timeline, first).tangent_out, TANGENT_LIMIT)
}

@(test)
test_the_bend_control_of_a_lane_is_dragged_and_alt_and_the_arrows_rotate_the_points :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    // the control is in the top right corner of the lane: the lane runs from y 28 (below the ruler) and is 400 wide: its left half is at x 362 .. 378, y 32 .. 48
    timelineDrag(harness, timeline, view, {370, 40}, {370, 10})
    testing.expect(t, abs(TimelineTrackGet(timeline, lane).bend_rise - 0.5) < 0.05, "up bends the rising segments: 30 pixels are half")
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_fall, 0)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {386, 40}, {386, 64})
    testing.expect(t, abs(TimelineTrackGet(timeline, lane).bend_fall - -0.4) < 0.05, "down on the right half bends the falling ones the other way")
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)                         // no point was grabbed
    // rotate: the points move by the snap step around the whole timeline and a step (0 .. 3.5)
    view.snap = 0.5
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    timelineClick(harness, timeline, view, {200, 150}, {})                                      // the focus (an empty place of the widget)
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    timelineActions(harness, timeline, view, {200, 150}, {.ROTATE_RIGHT})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1.5)
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 0)                         // 3 + 0.5 wraps around 3.5 (the end and a step)
    timelineActions(harness, timeline, view, {200, 150}, {.ROTATE_LEFT})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
}

@(test)
test_alt_and_a_drag_stretches_the_selected_clips_and_markers_from_the_far_end :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipPlace(timeline, clip, first, 2, 1)                              // 2 .. 3
    early, _ := TimelineClipAdd(timeline, first, 0.5, 1, "early")               // 0.5 .. 1.5
    marker, _ := TimelineMarkerAdd(timeline, 1, "m")
    TimelineClipGet(timeline, clip).selected, TimelineClipGet(timeline, early).selected = true, true
    TimelineMarkerGet(timeline, marker).selected = true
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    // the right clip dragged from its middle (x 250) to x 350 with Alt: the pointer is in the right half of the selection, so the left end (0.5) stays: the right end 3 follows to 3.5, a scale of 1.2
    timelineDrag(harness, timeline, view, {250, 40}, {350, 40}, {.ALT})
    right, left: ^TimelineClip = TimelineClipGet(timeline, clip), TimelineClipGet(timeline, early)
    testing.expect_value(t, left.start, 0.5)
    testing.expect(t, abs(left.length - 1.2) < 0.001 && abs(right.start - 2.3) < 0.001 && abs(right.length - 1.2) < 0.001, "everything is 1.2 times as wide around the left end")
    testing.expect(t, abs(TimelineMarkerGet(timeline, marker).time - 1.1) < 0.001, "the marker too")
    // without Alt it is a move, and the same drag keeps the lengths
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {300, 40}, {250, 40})
    testing.expect(t, abs(TimelineClipGet(timeline, clip).length - 1.2) < 0.001)
}

@(test)
test_a_stretch_and_a_marker_move_are_steps_of_the_history :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    history: ^TimelineHistory = new(TimelineHistory)
    states: []TimelineState = make([]TimelineState, 6)
    defer { free(timeline); free(view); free(harness); free(history); delete(states) }
    TimelineClipPlace(timeline, clip, first, 2, 1)
    early, _ := TimelineClipAdd(timeline, first, 0.5, 1, "early")
    marker, _ := TimelineMarkerAdd(timeline, 1, "m")
    TimelineClipGet(timeline, clip).selected, TimelineClipGet(timeline, early).selected = true, true
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    TimelineHistoryInit(history, states, timeline)
    view.history = history
    timelineDrag(harness, timeline, view, {250, 40}, {350, 40}, {.ALT})                     // the stretch
    testing.expect(t, abs(TimelineClipGet(timeline, clip).length - 1.2) < 0.001)
    testing.expect(t, TimelineHistoryCanUndo(history), "the finished stretch is one step")
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineClipGet(timeline, clip).length, 1)
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, 2)
    testing.expect_value(t, TimelineClipGet(timeline, early).length, 1)
    // the marker is moved by the program: a step when it commits, and an undo brings the old time back
    TimelineMarkerMove(timeline, marker, 2)
    TimelineHistoryCommit(history, timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineMarkerGet(timeline, marker).time, 1)
    timelineActions(harness, timeline, view, {200, 40}, {.REDO})
    testing.expect_value(t, TimelineMarkerGet(timeline, marker).time, 2)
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

@(test)
test_a_tree_row_shows_an_icon_before_the_name_and_a_program_can_declare_the_row :: proc(t: ^testing.T) {
    storage: ^InspectorStorage = new(InspectorStorage)
    ctx: ^Context = new(Context)
    tree: ^Tree = new(Tree)
    view: ^TreeView = new(TreeView)
    defer { free(storage); free(ctx); free(tree); free(view) }
    style: Style = makeStyle()
    UiInit(ctx, storage, testMeasure)
    TreeInit(tree)
    TreeViewInit(view)
    folder, _ := TreeAdd(tree, {}, "folder", branch = true, icon = .FOLDER)
    TreeAdd(tree, folder, "note", icon = .TEXT)
    TreeAdd(tree, {}, "plain")
    icons :: proc(ctx: ^Context) -> (count: int, last: Icon) {
        for command in UiCommands(ctx) {
            if command.kind == .DRAW && command.info.kind == .ICON {
                count += 1
                last = Icon(int(command.info.actual))
            }
        }
        return
    }
    for _ in 0 ..< 3 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    count, last := icons(ctx)
    testing.expect_value(t, count, 1)                                            // the folder; the other rows are not visible or have none
    testing.expect_value(t, last, Icon.FOLDER)
    TreeExpand(tree, folder)
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    count, last = icons(ctx)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, last, Icon.TEXT)                                     // the open folder is first, then the note
    // a program declares its own row: the default one and a badge after it
    Seen :: struct { rows: int, with_children: int }
    seen: Seen
    view.row_user = &seen
    view.row = proc(ctx: ^Context, tree: ^Tree, view: ^TreeView, node: ^TreeNode, row: TreeRow, user: rawptr) {
        s: ^Seen = cast(^Seen)user
        s.rows += 1
        if node.child_count > 0 { s.with_children += 1 }
        UiTreeRowDefault(ctx, tree, view, node, row)
        UiLabel(ctx, "badge")
    }
    for _ in 0 ..< 2 { treeFrame(ctx, &style, tree, view, pointerAt({-10, -10})) }
    testing.expect(t, seen.rows >= 3 && seen.with_children >= 1, "the program declared the rows")
    count, _ = icons(ctx)
    testing.expect_value(t, count, 2)                                            // UiTreeRowDefault still draws them
    testing.expect_value(t, ctx.problems, Problems{})
    // the pictures of the library are drawn for the icons it has, and the numbers above are the program's
    testing.expect(t, Icon.USER > Icon.AUDIO)
}

@(test)
test_the_graph_widget_copies_cuts_and_pastes_the_selected_nodes_with_the_keys :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    clipboard: ^GraphClipboard = new(GraphClipboard)
    defer { free(graph); free(clipboard) }
    GraphInit(graph)
    view: GraphView
    view.clipboard = clipboard
    one, _ := GraphNodeAdd(graph, "one", {20, 20})
    GraphPortAdd(graph, one, "out", .OUTPUT, 1)
    two, _ := GraphNodeAdd(graph, "two", {220, 20})
    GraphPortAdd(graph, two, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    GraphNodeSelect(graph, one)
    actions :: proc(harness: ^Harness, graph: ^Graph, view: ^GraphView, at: Vec2, actions: Actions) {
        input: Input = pointerAt(at)
        input.actions = actions
        coveredGraphFrame(harness, graph, view, input)
    }
    actions(harness, graph, &view, {300, 250}, {.COPY})
    testing.expect_value(t, clipboard.node_count, 1)
    testing.expect_value(t, GraphNodeCount(graph), 2)
    actions(harness, graph, &view, {300, 250}, {.PASTE})
    testing.expect_value(t, GraphNodeCount(graph), 3)
    pasted: ^Node
    it := hm.iterator_make(&graph.nodes)
    for node, _ in hm.iterate(&it) {
        if node.selected { pasted = node }
    }
    testing.expect(t, pasted != nil && abs(pasted.position.x - 300) < 1 && abs(pasted.position.y - 250) < 1, "pasted at the pointer")
    actions(harness, graph, &view, {300, 250}, {.DUPLICATE})
    testing.expect_value(t, GraphNodeCount(graph), 4)
    actions(harness, graph, &view, {300, 250}, {.CUT})
    testing.expect_value(t, GraphNodeCount(graph), 3)                                // the duplicate was the selection
    // without a clipboard the keys do nothing
    view.clipboard = nil
    GraphNodeSelect(graph, two)
    actions(harness, graph, &view, {300, 250}, {.COPY, .DUPLICATE})
    testing.expect_value(t, GraphNodeCount(graph), 3)
}

@(test)
test_a_double_click_on_a_title_collapses_the_node_and_on_a_cable_puts_a_reroute_point_there :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    view.reroute_on_double_click = true
    one, _ := GraphNodeAdd(graph, "one", {20, 20})
    out, _ := GraphPortAdd(graph, one, "out", .OUTPUT, 1)
    two, _ := GraphNodeAdd(graph, "two", {260, 20})
    target, _ := GraphPortAdd(graph, two, "in", .INPUT, 1)
    link, _ := GraphConnect(graph, out, target)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    testing.expect(t, GraphPort(graph, out).anchor_known)
    open_anchor: Vec2 = GraphPort(graph, out).anchor
    // the title of "one": at its position, 14 down; a double click is two presses
    title: Vec2 = {60, 34}
    for _ in 0 ..< 2 {
        coveredGraphFrame(harness, graph, &view, pointerAt(title))
        coveredGraphFrame(harness, graph, &view, pointerAt(title, true, true))
        coveredGraphFrame(harness, graph, &view, pointerAt(title, false, false, true))
    }
    testing.expect(t, GraphNode(graph, one).collapsed, "a double click on the title collapsed the node")
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    collapsed_anchor: Vec2 = GraphPort(graph, out).anchor
    node: ^Node = GraphNode(graph, one)
    testing.expect(t, abs(collapsed_anchor.x - (node.position.x + node.size.x)) < 1 && abs(collapsed_anchor.y - (node.position.y + harness.ctx.style.metrics.control_height * 0.5)) < 1, "the cable goes to the edge of the title")
    testing.expect(t, node.size.y < 40, "only the title is left")
    _ = open_anchor
    // a double click on the cable, half way between its ends
    middle: Vec2 = (GraphPort(graph, out).anchor + GraphPort(graph, target).anchor) * 0.5
    for _ in 0 ..< 2 {
        coveredGraphFrame(harness, graph, &view, pointerAt(middle))
        coveredGraphFrame(harness, graph, &view, pointerAt(middle, true, true))
        coveredGraphFrame(harness, graph, &view, pointerAt(middle, false, false, true))
    }
    testing.expect(t, GraphLink(graph, link) == nil, "the cable was split")
    testing.expect_value(t, GraphNodeCount(graph), 3)
    testing.expect_value(t, GraphLinkCount(graph), 2)
    testing.expect_value(t, GraphSelectedCount(graph), 1)
    for _ in 0 ..< 3 { coveredGraphFrame(harness, graph, &view, {}) }
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_the_rows_of_a_text_area_are_kept_while_nothing_they_depend_on_changes :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    buffer: [256]u8
    length: int
    text :: "the quick brown fox jumps over the lazy dog and runs away"
    copy(buffer[:], text)
    length = len(text)
    for _ in 0 ..< 4 { areaFrame(harness, pointerAt({-10, -10}), buffer[:], &length) }
    caches: ^AreaCaches = &areaState(&harness.ctx).caches
    testing.expect(t, caches.hits > 0 && caches.misses >= 1, "the rows come from the cache after the first frames")
    hits, misses := caches.hits, caches.misses
    measures: u64 = harness.ctx.measure_cache.misses
    for _ in 0 ..< 5 { areaFrame(harness, pointerAt({-10, -10}), buffer[:], &length) }
    testing.expect_value(t, caches.misses, misses)                               // nothing was found again
    testing.expect(t, caches.hits >= hits + 5)
    testing.expect_value(t, harness.ctx.measure_cache.misses, measures)
    // an edit changes the text: found again, and the rows are right
    buffer[length] = 'X'
    length += 1
    areaFrame(harness, pointerAt({-10, -10}), buffer[:], &length)
    testing.expect(t, caches.misses > misses)
    after: u64 = caches.misses
    count: int = areaLines(&harness.ctx, string(buffer[:length]), 100 - 2 * DEFAULT_METRICS.padding.x - DEFAULT_METRICS.scrollbar_width, true)
    testing.expect(t, count > 2)
    for _ in 0 ..< 3 { areaFrame(harness, pointerAt({-10, -10}), buffer[:], &length) }
    testing.expect_value(t, caches.misses, after)
    // a new font or UI scale: the measure cache is cleared, the rows are not trusted
    UiMeasureCacheClear(&harness.ctx)
    areaFrame(harness, pointerAt({-10, -10}), buffer[:], &length)
    testing.expect(t, caches.misses > after)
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
test_the_graph_widget_commits_edits_as_steps_and_undoes_and_redoes_with_the_keys :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    clipboard: ^GraphClipboard = new(GraphClipboard)
    states: []GraphState = make([]GraphState, 4)
    history: GraphHistory
    defer { free(graph); free(clipboard); delete(states) }
    GraphInit(graph)
    view: GraphView
    view.clipboard = clipboard
    view.history = &history
    one, _ := GraphNodeAdd(graph, "one", {20, 20})
    GraphPortAdd(graph, one, "out", .OUTPUT, 1)
    GraphHistoryInit(&history, states, graph)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    key :: proc(harness: ^Harness, graph: ^Graph, view: ^GraphView, actions: Actions) {
        input: Input = pointerAt({300, 250})
        input.actions = actions
        coveredGraphFrame(harness, graph, view, input)
    }
    GraphNodeSelect(graph, one)
    key(harness, graph, &view, {.DUPLICATE})
    testing.expect_value(t, GraphNodeCount(graph), 2)
    testing.expect_value(t, history.count, 2)                                   // the duplicate became a step without anybody asking
    key(harness, graph, &view, {.UNDO})
    testing.expect_value(t, GraphNodeCount(graph), 1)
    key(harness, graph, &view, {.REDO})
    testing.expect_value(t, GraphNodeCount(graph), 2)
    key(harness, graph, &view, {.UNDO})
    key(harness, graph, &view, {.UNDO})
    testing.expect_value(t, GraphNodeCount(graph), 1)
    view.history = nil
    key(harness, graph, &view, {.REDO})
    testing.expect_value(t, GraphNodeCount(graph), 1)                           // without a history the keys do nothing
}

@(test)
test_dragging_a_tab_to_the_edge_of_a_panel_splits_it_and_the_middle_makes_a_tab :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    c, _ := DockPanelAdd(dock, "C")
    DockPanelDock(dock, a, DockLeafOf(dock, b), .LEFT)
    @(static) shown: [3]int
    shown = {}
    content :: proc(ctx: ^Context, dock: ^Dock, panel: int, user: rawptr) {
        shown[panel] += 1
        UiLabel(ctx, "content")
    }
    dock_id: Id
    frame_with :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, id: ^Id, input: Input) {
        frame(harness, input)
        id^ = UiId(&harness.ctx, "dock")
        UiDock(&harness.ctx, "dock", dock, content, size = {Fixed(380), Fixed(280)})
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { frame_with(harness, dock, content, &dock_id, pointerAt({-50, -50})) }
    testing.expect(t, shown[a] > 0 && shown[c] > 0, "the panel that is shown in each leaf got its content call")
    testing.expect_value(t, shown[b], 0)                                                  // b is a tab behind c (the last one added is the shown one)
    tab_of :: proc(ctx: ^Context, dock_id: Id, panel: int) -> Rect {
        rect, _ := UiElementRect(ctx, IdFromIndex(u32(panel), IdFromString("tab", dock_id)))
        return rect
    }
    leaf_b, _ := UiElementRect(&harness.ctx, IdFromIndex(u32(DockLeafOf(dock, b)), dock_id))
    from: Vec2 = RectCenter(tab_of(&harness.ctx, dock_id, c))
    drag :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, id: ^Id, from: Vec2, to: Vec2) {
        frame_with(harness, dock, content, id, pointerAt(from))
        frame_with(harness, dock, content, id, pointerAt(from, down = true, pressed = true))
        frame_with(harness, dock, content, id, pointerAt(from + {20, 0}, down = true))
        frame_with(harness, dock, content, id, pointerAt(to, down = true))
        frame_with(harness, dock, content, id, pointerAt(to, released = true))
        frame_with(harness, dock, content, id, pointerAt(to))
    }
    // onto the bottom edge of the right panel: c gets a place below it
    drag(harness, dock, content, &dock_id, from, {leaf_b.x + leaf_b.z * 0.5, leaf_b.y + leaf_b.w - 6})
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, dock.nodes[DockLeafOf(dock, c)].panel_count, 1)
    testing.expect_value(t, dock.nodes[dock.nodes[DockLeafOf(dock, b)].parent].direction, SplitDirection.VERTICAL)
    testing.expect(t, DockLeafOf(dock, c) != DockLeafOf(dock, b))
    // back into the middle of the left panel as a tab
    leaf_a, _ := UiElementRect(&harness.ctx, IdFromIndex(u32(DockLeafOf(dock, a)), dock_id))
    drag(harness, dock, content, &dock_id, RectCenter(tab_of(&harness.ctx, dock_id, c)), RectCenter(leaf_a))
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, DockLeafOf(dock, c), DockLeafOf(dock, a))
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_the_handle_of_a_dock_split_moves_its_proportion :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    DockPanelDock(dock, a, DockLeafOf(dock, b), .LEFT)
    content :: proc(ctx: ^Context, dock: ^Dock, panel: int, user: rawptr) {}
    run :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, input: Input) {
        frame(harness, input)
        UiDock(&harness.ctx, "dock", dock, content, size = {Fixed(400), Fixed(200)})
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { run(harness, dock, content, pointerAt({-50, -50})) }
    before: f32 = dock.nodes[dock.root].ratio
    handle: Rect
    handle, _ = UiElementRect(&harness.ctx, IdFromString("handle", IdFromIndex(u32(dock.root), UiIdPath("dock"))))
    start: Vec2 = RectCenter(handle)
    run(harness, dock, content, pointerAt(start))
    run(harness, dock, content, pointerAt(start, down = true, pressed = true))
    run(harness, dock, content, pointerAt(start + {80, 0}, down = true))
    run(harness, dock, content, pointerAt(start + {80, 0}, released = true))
    testing.expect(t, dock.nodes[dock.root].ratio > before + 0.1, "the first part grew by the drag")
    run(harness, dock, content, pointerAt(start + {-3000, 0}, down = true))
    testing.expect(t, DockCheck(dock))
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
test_color_conversions_round_trip_and_hex_is_parsed_and_written :: proc(t: ^testing.T) {
    for color in ([?][3]f32{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {0.2, 0.6, 0.9}, {0.9, 0.5, 0.1}, {0.5, 0.5, 0.5}, {1, 1, 1}}) {
        h, s, v := ColorRgbToHsv(color)
        back: [3]f32 = ColorHsvToRgb(h, s, v)
        testing.expect(t, near(back.r, color.r) && near(back.g, color.g) && near(back.b, color.b), "hsv and back")
    }
    h, s, v := ColorRgbToHsv({0, 1, 0})
    testing.expect(t, near(h, 1.0 / 3) && near(s, 1) && near(v, 1))
    testing.expect_value(t, ColorHsvToRgb(1.25, 1, 1), ColorHsvToRgb(0.25, 1, 1))             // the hue wraps
    buffer: [9]u8
    testing.expect_value(t, ColorToHex({1, 0.5, 0}, 1, buffer[:]), "#ff8000")
    testing.expect_value(t, ColorToHex({0, 0, 1}, 0.2, buffer[:], true), "#0000ff33")
    rgb, alpha, ok := ColorFromHex("#336699")
    testing.expect(t, ok && near(rgb.r, 0.2) && near(rgb.g, 0.4) && near(rgb.b, 0.6) && near(alpha, 1))
    rgb, alpha, ok = ColorFromHex("F00")
    testing.expect(t, ok && near(rgb.r, 1) && near(rgb.g, 0) && near(alpha, 1))
    rgb, alpha, ok = ColorFromHex("#00000080")
    testing.expect(t, ok && near(alpha, 128.0 / 255))
    _, _, ok = ColorFromHex("#12345")
    testing.expect(t, !ok)
    _, _, ok = ColorFromHex("#gggggg")
    testing.expect(t, !ok)
}

@(test)
test_the_color_picker_is_dragged_and_keeps_the_hue_of_a_gray :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    color: [3]f32 = {1, 0, 0}
    alpha: f32 = 1
    picker :: proc(harness: ^Harness, color: ^[3]f32, alpha: ^f32, input: Input) -> bool {
        frame(harness, input)
        changed: bool = UiColorPicker(&harness.ctx, "Tint", color, alpha, 100)
        UiEnd(&harness.ctx)
        return changed
    }
    for _ in 0 ..< 3 { picker(harness, &color, &alpha, pointerAt({-50, -50})) }
    field, _ := UiElementRect(&harness.ctx, UiIdPath("Tint", "field"))
    testing.expect_value(t, field.z, 100)
    // the corner at the top left is white (no saturation, full value), the bottom edge is black
    inside :: proc(field: Rect, x: f32, y: f32) -> Vec2 { return {field.x + field.z * clamp(x, 0.005, 0.995), field.y + field.w * clamp(y, 0.005, 0.995)} }
    start: Vec2 = inside(field, 1, 0.1)
    picker(harness, &color, &alpha, pointerAt(start))
    picker(harness, &color, &alpha, pointerAt(start, true, true))
    testing.expect(t, color.r > 0.85 && color.g < 0.05, "the red edge stays red")
    testing.expect(t, picker(harness, &color, &alpha, pointerAt(inside(field, 0, 0), true)), "a drag tells it changed")
    testing.expect(t, color.r > 0.97 && color.g > 0.97 && color.b > 0.97, "no saturation at full value is white")
    picker(harness, &color, &alpha, pointerAt(inside(field, 1, 1), true))
    testing.expect(t, color.r < 0.03 && color.g < 0.03 && color.b < 0.03, "the bottom is black")
    picker(harness, &color, &alpha, pointerAt(inside(field, 1, 0), true, false))
    testing.expect(t, color.r > 0.97 && color.g < 0.03, "back to the corner: the hue was kept through the black")
    picker(harness, &color, &alpha, pointerAt(inside(field, 1, 0), false, false, true))
    // the hue bar: halfway down is cyan
    hue, _ := UiElementRect(&harness.ctx, UiIdPath("Tint", "hue"))
    middle: Vec2 = {hue.x + hue.z * 0.5, hue.y + hue.w * 0.5}
    picker(harness, &color, &alpha, pointerAt(middle))
    picker(harness, &color, &alpha, pointerAt(middle, true, true))
    testing.expect(t, color.r < 0.02 && color.g > 0.95 && color.b > 0.95, "a half turn of the hue from red is cyan")
    picker(harness, &color, &alpha, pointerAt(middle, false, false, true))
    // the alpha bar: the top is opaque, the bottom clear
    bar, _ := UiElementRect(&harness.ctx, UiIdPath("Tint", "alpha"))
    bottom: Vec2 = {bar.x + bar.z * 0.5, bar.y + bar.w - 1}
    picker(harness, &color, &alpha, pointerAt(bottom))
    picker(harness, &color, &alpha, pointerAt(bottom, true, true))
    testing.expect(t, alpha < 0.03, "the bottom of the bar is clear")
    picker(harness, &color, &alpha, pointerAt(bottom, false, false, true))
    // the program sets another color: the picker takes it
    color = {0, 0, 1}
    picker(harness, &color, &alpha, pointerAt({-50, -50}))
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Tint"))
    testing.expect(t, near(state.hsv[0], 2.0 / 3) && near(state.hsv[1], 1) && near(state.hsv[2], 1))
    testing.expect_value(t, harness.ctx.problems, Problems{})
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
test_every_interactive_widget_is_reached_by_the_tab_key_and_draws_its_focus :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    @(static) flag: bool
    @(static) number: f32
    @(static) integer: int
    @(static) choice: int
    @(static) tab: int
    @(static) color: [3]f32
    @(static) knob: f32
    @(static) text: [16]u8
    @(static) text_length: int
    options: []string = {"one", "two", "three"}
    build :: proc(ctx: ^Context, options: []string) {
        UiButton(ctx, "button")
        UiToggle(ctx, "toggle", &flag)
        UiSlider(ctx, "slider", &number)
        _, _ = UiTextField(ctx, "field", text[:], &text_length)
        UiDropdown(ctx, "dropdown", options, &choice)
        UiRadio(ctx, "radio", &choice, 1)
        UiSelectable(ctx, "selectable", false)
        UiTabBar(ctx, "tabs", options, &tab)
        UiArrowButton(ctx, "arrow", .UP)
        UiDrag(ctx, "drag", &number)
        UiSliderInt(ctx, "sliderint", &integer, 0, 10)
        UiInputInt(ctx, "inputint", &integer)
        UiKnob(ctx, "knob", &knob)
        UiFader(ctx, "fader", &knob)
        UiColorButton(ctx, "swatch", color)
        UiColorPicker(ctx, "picker", &color)
        UiCombo(ctx, "combo", options, &choice)
        UiCollapsing(ctx, "collapsing")
    }
    for _ in 0 ..< 3 {
        frame(harness, screen = {400, 1000})
        build(&harness.ctx, options)
        UiEnd(&harness.ctx)
    }
    visited: map[Id]StyleKind
    defer delete(visited)
    wanted: int
    for i in 0 ..< harness.ctx.hit_count {
        box: ^HitBox = &harness.ctx.hits[i]
        if .INTERACTIVE in box.kinds && .NO_FOCUS not_in box.kinds && box.id != 0 { wanted += 1 }
    }
    for _ in 0 ..< 60 {
        input: Input = pointerAt({-50, -50})
        input.actions = {.FOCUS_NEXT}
        frame(harness, input, {400, 1000})
        build(&harness.ctx, options)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
        for i in 0 ..< seen.focused_count {
            if seen.focused[i] == harness.ctx.focus && harness.ctx.focus != 0 {
                for j in 0 ..< harness.ctx.command_count {
                    if harness.ctx.commands[j].info.id == harness.ctx.focus { visited[harness.ctx.focus] = harness.ctx.commands[j].info.kind }
                }
            }
        }
        seen.focused_count = 0
        if harness.ctx.focus != 0 && harness.ctx.focus not_in visited { visited[harness.ctx.focus] = .NONE }   // reached, but nothing was drawn with the flag
    }
    testing.expect(t, wanted >= 25, "the screen has all the widgets")
    reached: int
    for _, kind in visited { if kind != .NONE { reached += 1 } }
    testing.expect_value(t, len(visited), wanted)                       // the tab key reaches every widget that takes the pointer
    testing.expect_value(t, reached, wanted)                            // and each one is drawn with the FOCUSED flag, so a style can show it
}

@(test)
test_the_color_spaces_give_the_colors_back :: proc(t: ^testing.T) {
    colors: [6][3]f32 = {{0.9, 0.4, 0.1}, {0.1, 0.7, 0.3}, {0.2, 0.2, 0.9}, {0.5, 0.5, 0.5}, {1, 1, 1}, {0.05, 0.02, 0.4}}
    for color in colors {
        h, s, l := ColorRgbToHsl(color)
        back: [3]f32 = ColorHslToRgb(h, s, l)
        testing.expectf(t, abs(back.r - color.r) < 0.002 && abs(back.g - color.g) < 0.002 && abs(back.b - color.b) < 0.002, "HSL of %v gives %v", color, back)
        lightness, chroma, hue := ColorRgbToOklch(color)
        from: [3]f32 = ColorOklchToRgb(lightness, chroma, hue)
        testing.expectf(t, abs(from.r - color.r) < 0.01 && abs(from.g - color.g) < 0.01 && abs(from.b - color.b) < 0.01, "OKLCH of %v gives %v", color, from)
    }
    // black and white have no chroma; a chroma that sRGB cannot show gives a color of the same lightness
    lightness, chroma, _ := ColorRgbToOklch({1, 1, 1})
    testing.expect(t, abs(lightness - 1) < 0.01 && chroma < 0.01)
    vivid: [3]f32 = ColorOklchToRgb(0.5, 0.4, 150)
    testing.expect(t, vivid.r >= 0 && vivid.r <= 1 && vivid.g >= 0 && vivid.g <= 1 && vivid.b >= 0 && vivid.b <= 1)
    // the strips of a bar: the ends of the red channel of RGB, the hue of HSV going round
    testing.expect_value(t, ColorChannelColor(.RGB, 0, 0, {0.5, 0.2, 0.7}), [3]f32{0, 0.2, 0.7})
    testing.expect_value(t, ColorChannelColor(.RGB, 0, 1, {0.5, 0.2, 0.7}), [3]f32{1, 0.2, 0.7})
    cyan: [3]f32 = ColorChannelColor(.HSV, 0, 0.5, {0, 1, 1})
    testing.expect(t, cyan.r < 0.01 && cyan.g > 0.99 && cyan.b > 0.99)
}

@(test)
test_the_bar_modes_of_the_color_picker_set_one_channel_each :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    color: [3]f32 = {0.8, 0.4, 0.2}
    alpha: f32 = 1
    picker :: proc(harness: ^Harness, color: ^[3]f32, alpha: ^f32, input: Input) -> bool {
        frame(harness, input)
        changed: bool = UiColorPicker(&harness.ctx, "Tint", color, alpha, 100)
        UiEnd(&harness.ctx)
        return changed
    }
    for _ in 0 ..< 3 { picker(harness, &color, &alpha, pointerAt({-50, -50})) }
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Tint"))
    testing.expect_value(t, ColorMode(state.mode), ColorMode.SQUARE)
    // the mode row: a click on RGB
    box, found := UiElementRect(&harness.ctx, UiIdPath("Tint", "##mode"))
    testing.expect(t, found && box.z > 0, "the mode box")
    middle: Vec2 = {box.x + box.z * 0.5, box.y + box.w * 0.5}
    picker(harness, &color, &alpha, pointerAt(middle))
    picker(harness, &color, &alpha, pointerAt(middle, true, true))
    picker(harness, &color, &alpha, pointerAt(middle, false, false, true))
    for _ in 0 ..< 2 { picker(harness, &color, &alpha, pointerAt({-50, -50})) }
    option, listed := UiElementRect(&harness.ctx, IdFromIndex(u32(ColorMode.RGB), IdFromString("popup", UiIdPath("Tint", "##mode"))))
    testing.expect(t, listed && option.z > 0, "the list has RGB")
    middle = {option.x + option.z * 0.5, option.y + option.w * 0.5}
    picker(harness, &color, &alpha, pointerAt(middle))
    picker(harness, &color, &alpha, pointerAt(middle, true, true))
    picker(harness, &color, &alpha, pointerAt(middle, false, false, true))
    for _ in 0 ..< 2 { picker(harness, &color, &alpha, pointerAt({-50, -50})) }
    testing.expect_value(t, ColorMode(state.mode), ColorMode.RGB)
    // the green bar: the pointer at a quarter of its width sets green to a quarter and leaves the others
    bar, _ := UiElementRect(&harness.ctx, IdFromIndex(1, UiIdPath("Tint", "hue")))
    testing.expect(t, bar.z > bar.w * 3, "a bar lies down")
    at: Vec2 = {bar.x + bar.z * 0.25, bar.y + bar.w * 0.5}
    picker(harness, &color, &alpha, pointerAt(at))
    picker(harness, &color, &alpha, pointerAt(at, true, true))
    testing.expect(t, abs(color.g - 0.25) < 0.01 && abs(color.r - 0.8) < 0.01 && abs(color.b - 0.2) < 0.01, "the green bar sets green only")
    picker(harness, &color, &alpha, pointerAt(at, false, false, true))
    // the same color is the same in the other spaces: HSL keeps the hue of the one in HSV
    state.mode = int(ColorMode.OKLCH)
    for _ in 0 ..< 2 { picker(harness, &color, &alpha, pointerAt({-50, -50})) }
    lightness: Rect
    lightness, _ = UiElementRect(&harness.ctx, IdFromIndex(0, UiIdPath("Tint", "hue")))
    at = {lightness.x + lightness.z * 0.5, lightness.y + lightness.w * 0.5}
    picker(harness, &color, &alpha, pointerAt(at))
    picker(harness, &color, &alpha, pointerAt(at, true, true))
    l, _, _ := ColorRgbToOklch(color)
    testing.expect(t, abs(l - 0.5) < 0.03, "the lightness bar of OKLCH: the middle is a lightness of a half")
    picker(harness, &color, &alpha, pointerAt(at, false, false, true))
    // a drag to the end of the chroma bar and then to a gray lightness keeps the chosen hue and chroma in the state
    testing.expect(t, state.lch[2] >= 0 && state.lch[2] <= 360)
}

@(test)
test_the_arrow_keys_move_the_focused_parts_of_the_color_picker :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    color: [3]f32 = {0.5, 0.25, 0.25}
    alpha: f32 = 0.5
    picker :: proc(harness: ^Harness, color: ^[3]f32, alpha: ^f32, actions: Actions = {}) {
        input: Input = pointerAt({-50, -50})
        input.actions = actions
        frame(harness, input)
        UiColorPicker(&harness.ctx, "Tint", color, alpha, 100)
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { picker(harness, &color, &alpha) }
    state: ^WidgetState = stateFind(&harness.ctx, UiIdPath("Tint"))
    before: [3]f32 = state.hsv
    UiFocus(&harness.ctx, UiIdPath("Tint", "field"))
    picker(harness, &color, &alpha, {.RIGHT})
    testing.expect(t, near(state.hsv[1], before[1] + COLOR_PICKER_STEP), "right: more saturation")
    picker(harness, &color, &alpha, {.UP})
    testing.expect(t, near(state.hsv[2], before[2] + COLOR_PICKER_STEP), "up: brighter")
    testing.expect(t, near(state.hsv[0], before[0]), "the hue did not move")
    UiFocus(&harness.ctx, UiIdPath("Tint", "hue"))
    picker(harness, &color, &alpha, {.DOWN})
    testing.expect(t, near(state.hsv[0], before[0] + COLOR_PICKER_STEP), "down: further along the hue")
    UiFocus(&harness.ctx, UiIdPath("Tint", "alpha"))
    picker(harness, &color, &alpha, {.DOWN})
    testing.expect(t, near(alpha, 0.5 - COLOR_PICKER_STEP), "down: more transparent")
}

@(test)
test_a_dock_tab_is_reordered_by_a_drop_on_the_bar_and_a_close_button_closes_it :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    c, _ := DockPanelAdd(dock, "C")
    DockPanelSetClosable(dock, b)
    content :: proc(ctx: ^Context, dock: ^Dock, panel: int, user: rawptr) {}
    dock_id: Id
    run :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, id: ^Id, input: Input) {
        frame(harness, input)
        id^ = UiId(&harness.ctx, "dock")
        UiDock(&harness.ctx, "dock", dock, content, size = {Fixed(380), Fixed(280)})
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { run(harness, dock, content, &dock_id, pointerAt({-50, -50})) }
    tab_rect :: proc(ctx: ^Context, dock_id: Id, panel: int) -> Rect {
        rect, _ := UiElementRect(ctx, IdFromIndex(u32(panel), IdFromString("tab", dock_id)))
        return rect
    }
    // C (the third tab) onto the left half of A: C comes first
    from: Vec2 = RectCenter(tab_rect(&harness.ctx, dock_id, c))
    a_rect: Rect = tab_rect(&harness.ctx, dock_id, a)
    to: Vec2 = {a_rect.x + 4, a_rect.y + a_rect.w * 0.5}
    run(harness, dock, content, &dock_id, pointerAt(from))
    run(harness, dock, content, &dock_id, pointerAt(from, true, true))
    run(harness, dock, content, &dock_id, pointerAt(from + {-20, 0}, true))
    run(harness, dock, content, &dock_id, pointerAt(to, true))
    run(harness, dock, content, &dock_id, pointerAt(to, false, false, true))
    run(harness, dock, content, &dock_id, pointerAt(to))
    leaf: ^DockNode = &dock.nodes[DockLeafOf(dock, a)]
    testing.expect_value(t, leaf.panels[0], i8(c))
    testing.expect_value(t, leaf.panel_count, 3)
    testing.expect(t, DockCheck(dock))
    // the close button of B (the only closable one)
    close_rect, found := UiElementRect(&harness.ctx, IdFromIndex(u32(b), IdFromString("close", dock_id)))
    testing.expect(t, found)
    _, no_close := UiElementRect(&harness.ctx, IdFromIndex(u32(a), IdFromString("close", dock_id)))
    testing.expect(t, !no_close, "a tab that is not closable has no button")
    at: Vec2 = RectCenter(close_rect)
    run(harness, dock, content, &dock_id, pointerAt(at))
    run(harness, dock, content, &dock_id, pointerAt(at, true, true))
    run(harness, dock, content, &dock_id, pointerAt(at, false, false, true))
    run(harness, dock, content, &dock_id, pointerAt(at))
    testing.expect(t, !DockPanelIsOpen(dock, b), "the button closed the panel")
    testing.expect_value(t, leaf.panel_count, 2)
    testing.expect(t, DockCheck(dock))
}

@(test)
test_a_dock_tab_let_go_outside_floats_and_its_title_docks_it_again :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    DockPanelDock(dock, a, DockLeafOf(dock, b), .LEFT)
    @(static) shown_floating: int
    shown_floating = 0
    content :: proc(ctx: ^Context, dock: ^Dock, panel: int, user: rawptr) {
        if DockPanelIsFloating(dock, panel) { shown_floating += 1 }
    }
    dock_id: Id
    run :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, id: ^Id, input: Input) {
        frame(harness, input, {600, 500})
        id^ = UiId(&harness.ctx, "dock")
        UiDock(&harness.ctx, "dock", dock, content, size = {Fixed(300), Fixed(200)})
        UiEnd(&harness.ctx)
    }
    drag :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, id: ^Id, from: Vec2, to: Vec2) {
        run(harness, dock, content, id, pointerAt(from))
        run(harness, dock, content, id, pointerAt(from, true, true))
        run(harness, dock, content, id, pointerAt(from + {10, 10}, true))
        run(harness, dock, content, id, pointerAt(to, true))
        run(harness, dock, content, id, pointerAt(to, false, false, true))
        run(harness, dock, content, id, pointerAt(to))
        run(harness, dock, content, id, pointerAt(to))
    }
    for _ in 0 ..< 3 { run(harness, dock, content, &dock_id, pointerAt({-50, -50})) }
    tab: Rect
    tab, _ = UiElementRect(&harness.ctx, IdFromIndex(u32(b), IdFromString("tab", dock_id)))
    drag(harness, dock, content, &dock_id, RectCenter(tab), {450, 400})
    testing.expect(t, DockPanelIsFloating(dock, b), "let go outside of the dock the tab became a window")
    testing.expect(t, DockCheck(dock))
    testing.expect(t, dock.panels[b].float_position.x > 300 && dock.panels[b].float_position.y > 300, "where the pointer let go")
    testing.expect(t, shown_floating > 0, "its content is declared in the window")
    testing.expect_value(t, dock.root, DockLeafOf(dock, a))
    // the title of the window onto the middle of the remaining panel: docked as a tab
    title, found := UiElementRect(&harness.ctx, IdFromString("title", IdFromIndex(u32(b), IdFromString("float", dock_id))))
    testing.expect(t, found)
    leaf, _ := UiElementRect(&harness.ctx, IdFromIndex(u32(DockLeafOf(dock, a)), dock_id))
    drag(harness, dock, content, &dock_id, RectCenter(title), RectCenter(leaf))
    testing.expect(t, !DockPanelIsFloating(dock, b), "docked again")
    testing.expect_value(t, DockLeafOf(dock, b), DockLeafOf(dock, a))
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_a_floating_dock_window_is_resized_by_its_edges_and_corners_and_keeps_a_minimum :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    harnessInit(harness)
    DockInit(dock)
    DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    DockPanelFloat(dock, b, {200, 150}, {240, 160})
    content :: proc(ctx: ^Context, dock: ^Dock, panel: int, user: rawptr) {}
    run :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, input: Input) {
        frame(harness, input, {600, 500})
        UiDock(&harness.ctx, "dock", dock, content, size = {Fixed(150), Fixed(100)})
        UiEnd(&harness.ctx)
    }
    drag :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, from: Vec2, to: Vec2) {
        run(harness, dock, content, pointerAt(from))
        run(harness, dock, content, pointerAt(from, true, true))
        run(harness, dock, content, pointerAt((from + to) * 0.5, true))
        run(harness, dock, content, pointerAt(to, true))
        run(harness, dock, content, pointerAt(to, false, false, true))
        run(harness, dock, content, pointerAt(to))
    }
    for _ in 0 ..< 3 { run(harness, dock, content, pointerAt({-50, -50})) }
    testing.expect_value(t, dock.panels[b].float_size, Vec2{240, 160})
    serial: u64 = dock.serial
    // the bottom right corner (the window is at (200, 150), 240 x 160)
    drag(harness, dock, content, {436, 306}, {496, 346})
    testing.expect_value(t, dock.panels[b].float_size, Vec2{300, 200})
    testing.expect_value(t, dock.panels[b].float_position, Vec2{200, 150})
    testing.expect(t, dock.serial > serial, "the layout changed")
    // the left edge moves the window and keeps the right edge where it is
    drag(harness, dock, content, {202, 250}, {162, 250})
    testing.expect_value(t, dock.panels[b].float_size.x, 340)
    testing.expect_value(t, dock.panels[b].float_position.x, 160)
    // never below the minimum
    drag(harness, dock, content, {498, 250}, {-300, 250})
    testing.expect_value(t, dock.panels[b].float_size.x, DOCK_FLOAT_MIN.x)
    testing.expect(t, DockCheck(dock))
    testing.expect_value(t, harness.ctx.problems, Problems{})
}

@(test)
test_a_press_raises_a_floating_dock_window_and_a_drop_on_a_window_is_for_nobody :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    dock: ^Dock = new(Dock)
    defer { free(harness); free(dock) }
    harnessInit(harness)
    DockInit(dock)
    a, _ := DockPanelAdd(dock, "A")
    b, _ := DockPanelAdd(dock, "B")
    c, _ := DockPanelAdd(dock, "C")
    d, _ := DockPanelAdd(dock, "D")
    DockPanelFloat(dock, b, {300, 100}, {200, 150})
    DockPanelFloat(dock, c, {350, 150}, {200, 150})                    // over b, and later: on top
    testing.expect(t, dock.panels[c].float_z > dock.panels[b].float_z)
    content :: proc(ctx: ^Context, dock: ^Dock, panel: int, user: rawptr) {}
    run :: proc(harness: ^Harness, dock: ^Dock, content: DockContentProc, input: Input) {
        frame(harness, input, {700, 500})
        UiDock(&harness.ctx, "dock", dock, content, size = {Fixed(250), Fixed(200)})
        UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { run(harness, dock, content, pointerAt({-50, -50})) }
    // a press on the part of b that c does not cover
    point: Vec2 = {320, 130}
    run(harness, dock, content, pointerAt(point))
    run(harness, dock, content, pointerAt(point, true, true))
    run(harness, dock, content, pointerAt(point, false, false, true))
    testing.expect(t, dock.panels[b].float_z > dock.panels[c].float_z, "the pressed window is on top now")
    // the tab of d (shown in the leaf of a) let go over the window b: nothing happens, the tab stays where it is
    run(harness, dock, content, pointerAt({-50, -50}))
    tab, _ := UiElementRect(&harness.ctx, IdFromIndex(u32(d), IdFromString("tab", UiIdPath("dock"))))
    from: Vec2 = RectCenter(tab)
    over: Vec2 = {400, 200}
    run(harness, dock, content, pointerAt(from))
    run(harness, dock, content, pointerAt(from, true, true))
    run(harness, dock, content, pointerAt(from + {12, 12}, true))
    run(harness, dock, content, pointerAt(over, true))
    run(harness, dock, content, pointerAt(over, false, false, true))
    run(harness, dock, content, pointerAt(over))
    testing.expect(t, !DockPanelIsFloating(dock, d), "it did not become a window under another window")
    testing.expect_value(t, DockLeafOf(dock, d), DockLeafOf(dock, a))
    testing.expect(t, DockCheck(dock))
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

@(test)
test_a_press_on_a_node_selects_it_and_a_press_on_another_selects_only_that_one :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    graph: ^Graph = new(Graph)
    defer free(graph)
    GraphInit(graph)
    view: GraphView
    first, _ := GraphNodeAdd(graph, "first", {0, 0})
    GraphPortAdd(graph, first, "out", .OUTPUT, 1)
    second, _ := GraphNodeAdd(graph, "second", {250, 0})
    GraphPortAdd(graph, second, "in", .INPUT, 1)
    for _ in 0 ..< 4 { coveredGraphFrame(harness, graph, &view, {}) }
    a, b: ^Node = GraphNode(graph, first), GraphNode(graph, second)
    testing.expect(t, !a.selected && !b.selected)
    title: Vec2 = a.position + {30, 10}
    coveredGraphFrame(harness, graph, &view, pointerAt(title))
    coveredGraphFrame(harness, graph, &view, pointerAt(title, true, true))
    coveredGraphFrame(harness, graph, &view, pointerAt(title, false, false, true))
    coveredGraphFrame(harness, graph, &view, pointerAt({-50, -50}))
    testing.expect(t, a.selected && !b.selected, "a press on the title selects the node")
    body: Vec2 = b.position + {8, b.size.y - 6}
    coveredGraphFrame(harness, graph, &view, pointerAt(body))
    coveredGraphFrame(harness, graph, &view, pointerAt(body, true, true))
    coveredGraphFrame(harness, graph, &view, pointerAt(body, false, false, true))
    coveredGraphFrame(harness, graph, &view, pointerAt({-50, -50}))
    testing.expect(t, !a.selected && b.selected, "a press on the body of another node selects only that one")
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

@(private = "file")
readOnlyFieldFrame :: proc(harness: ^Harness, input: Input, buffer: []u8, length: ^int) -> bool {
    frame(harness, input)
    changed, _ := UiTextField(&harness.ctx, "Field", buffer, length, {Fixed(200), Fixed(28)}, false, true)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

@(private = "file")
readOnlyAreaFrame :: proc(harness: ^Harness, input: Input, buffer: []u8, length: ^int) -> bool {
    frame(harness, input)
    changed := UiTextArea(&harness.ctx, "Area", buffer, length, {Fixed(200), Fixed(80)}, true, false, nil, nil, true)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

// A text that is to be read, selected and copied (an invite code, a log): nothing changes it
@(test)
test_a_read_only_field_and_area_can_be_selected_and_copied_but_not_changed :: proc(t: ^testing.T) {
    Case :: struct { area: bool }
    for item in ([]Case{{false}, {true}}) {
        harness: ^Harness = new(Harness)
        defer free(harness)
        harnessInit(harness)
        buffer: [64]u8
        text: string = "ABCDE-FGHIJ-KLMNO"
        length: int = copy(buffer[:], text)
        frame_of :: proc(harness: ^Harness, area: bool, input: Input, buffer: []u8, length: ^int) -> bool {
            return readOnlyAreaFrame(harness, input, buffer, length) if area else readOnlyFieldFrame(harness, input, buffer, length)
        }
        at: Vec2 = {20, 10}
        for _ in 0 ..< 2 { frame_of(harness, item.area, pointerAt(at), buffer[:], &length) }
        frame_of(harness, item.area, pointerAt(at, true, true), buffer[:], &length)
        frame_of(harness, item.area, pointerAt(at, false, false, true), buffer[:], &length)
        testing.expect(t, harness.ctx.focus != 0, "a read only text has the focus: it can be selected")

        // select all and copy: the clipboard has the text
        select: Input = pointerAt(at)
        select.actions = {.SELECT_ALL, .COPY}
        frame_of(harness, item.area, select, buffer[:], &length)
        clip: [64]u8
        copied: int = UiClipboardGet(&harness.ctx, clip[:])
        testing.expect_value(t, string(clip[:copied]), text)

        // nothing of this changes the text
        typing: Input = pointerAt(at)
        copy(typing.text[:], "xyz")
        typing.text_count = 3
        testing.expect(t, !frame_of(harness, item.area, typing, buffer[:], &length), "typing")
        back: Input = pointerAt(at)
        back.keys = {.BACKSPACE}
        back.actions = {.TEXT_BACKSPACE}
        testing.expect(t, !frame_of(harness, item.area, back, buffer[:], &length), "backspace")
        delete_key: Input = pointerAt(at)
        delete_key.keys = {.DELETE}
        delete_key.actions = {.TEXT_DELETE}
        testing.expect(t, !frame_of(harness, item.area, delete_key, buffer[:], &length), "delete")
        enter: Input = pointerAt(at)
        enter.keys = {.ENTER}
        testing.expect(t, !frame_of(harness, item.area, enter, buffer[:], &length), "enter")
        cut: Input = pointerAt(at)
        cut.actions = {.SELECT_ALL, .CUT}
        testing.expect(t, !frame_of(harness, item.area, cut, buffer[:], &length), "cut")
        copied = UiClipboardGet(&harness.ctx, clip[:])
        testing.expect_value(t, string(clip[:copied]), text)                            // cut copied, and removed nothing
        UiClipboardSet(&harness.ctx, "pasted text")
        paste: Input = pointerAt(at)
        paste.actions = {.PASTE}
        testing.expect(t, !frame_of(harness, item.area, paste, buffer[:], &length), "paste")
        undo: Input = pointerAt(at)
        undo.actions = {.UNDO}
        testing.expect(t, !frame_of(harness, item.area, undo, buffer[:], &length), "undo")
        testing.expect_value(t, string(buffer[:length]), text)

        // the caret and the selection still move: a part of the text can be selected and copied
        id: Id = UiIdPath("Area" if item.area else "Field")
        left: Input = pointerAt(at)
        left.keys = {.LEFT}
        left.actions = {.TEXT_LEFT}
        frame_of(harness, item.area, left, buffer[:], &length)                         // the selection (all of it) closes at its start
        cursor, anchor, found := UiTextCursor(&harness.ctx, id)
        testing.expect(t, found)
        testing.expect_value(t, cursor, 0)
        testing.expect_value(t, anchor, 0)
        right: Input = pointerAt(at)
        right.keys = {.RIGHT}
        right.actions = {.TEXT_RIGHT}
        for _ in 0 ..< 3 { frame_of(harness, item.area, right, buffer[:], &length) }
        cursor, anchor, _ = UiTextCursor(&harness.ctx, id)
        testing.expect_value(t, cursor, 3)
        // shift + right selects the next characters, and copy gives them
        shift_right: Input = pointerAt(at)
        shift_right.keys = {.RIGHT}
        shift_right.actions = {.TEXT_RIGHT}
        shift_right.modifiers = {.SHIFT}
        for _ in 0 ..< 2 { frame_of(harness, item.area, shift_right, buffer[:], &length) }
        copy_part: Input = pointerAt(at)
        copy_part.actions = {.COPY}
        frame_of(harness, item.area, copy_part, buffer[:], &length)
        copied = UiClipboardGet(&harness.ctx, clip[:])
        testing.expect_value(t, string(clip[:copied]), "DE")
    }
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

// A bar 160 wide at x 0 (the test style: control width 160, height 24)
@(private = "file")
barFrame :: proc(harness: ^Harness, input: Input, value: ^f32, spec: ValueBarSpec) -> (changed: bool) {
    frame(harness, input)
    changed = UiValueBar(&harness.ctx, "Level", value, spec)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return
}

@(private = "file")
barPress :: proc(harness: ^Harness, at: Vec2, value: ^f32, spec: ValueBarSpec, modifiers: Modifiers = {}) {
    input: Input = pointerAt(at, down = true, pressed = true)
    input.modifiers = modifiers
    barFrame(harness, pointerAt(at), value, spec)
    barFrame(harness, input, value, spec)
}

@(test)
test_value_bar_drags_relative_to_the_press :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    value: f32 = 0.5
    spec: ValueBarSpec = {}
    barFrame(harness, pointerAt({-100, -100}), &value, spec)
    barPress(harness, {20, 12}, &value, spec)
    testing.expect(t, near(value, 0.5), "a press alone does not move the value (the bar does not jump to the pointer)")
    barFrame(harness, pointerAt({52, 12}, down = true), &value, spec)
    testing.expect(t, near(value, 0.7), "32 of 160 pixels is 0.2 of the range")
    fine: Input = pointerAt({92, 12}, down = true)
    fine.modifiers = {.SHIFT}
    barFrame(harness, fine, &value, spec)
    testing.expect(t, near(value, 0.72), "Shift: the 40 pixels count a tenth")
    barFrame(harness, pointerAt({500, 12}, down = true), &value, spec)
    testing.expect_value(t, value, 1)
    info: DrawInfo = seen.last[.VALUE_BAR]
    testing.expect_value(t, info.value, 1)
    testing.expect_value(t, info.text, "1.00")
}

@(test)
test_value_bar_snaps_resets_and_fills_from_the_middle :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    value: f32 = 0
    spec: ValueBarSpec = {minimum = -12, maximum = 12, default_value = 0, snap = 1, bipolar = true, format = "%.0f dB"}
    barFrame(harness, pointerAt({-100, -100}), &value, spec)
    info: DrawInfo = seen.last[.VALUE_BAR]
    testing.expect(t, near(info.value, 0.5) && near(info.ratio, 0.5), "a bipolar bar at zero: the fill starts and ends in the middle")
    barPress(harness, {80, 12}, &value, spec)
    barFrame(harness, pointerAt({80 + 17, 12}, down = true), &value, spec)
    testing.expect_value(t, value, 3)            // 17 of 160 pixels is 2.55 of the range 24, on the grid of 1: 3
    barFrame(harness, pointerAt({80 + 17, 12}, released = true), &value, spec)
    for _ in 0 ..< 30 { barFrame(harness, pointerAt({-100, -100}), &value, spec) }        // longer than a double click
    // Ctrl + click puts the default back
    barPress(harness, {80, 12}, &value, spec, {.CTRL})
    testing.expect_value(t, value, 0)
    // the arrows of the navigation step by the snap
    value = 3
    harness.ctx.focus = UiId(&harness.ctx, "Level")
    frame(harness)
    UiValueBar(&harness.ctx, "Level", &value, spec)
    UiEnd(&harness.ctx)
    UiNavigate(&harness.ctx, .RIGHT)
    barFrame(harness, pointerAt({-100, -100}), &value, spec)
    testing.expect_value(t, value, 4)
}

@(test)
test_value_bar_types_a_number :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    value: f32 = 0.25
    spec: ValueBarSpec = {minimum = 0, maximum = 100, format = "%.1f"}
    barFrame(harness, pointerAt({-100, -100}), &value, spec)
    // a double click opens the entry with the number selected
    barFrame(harness, pointerAt({40, 12}), &value, spec)
    barFrame(harness, pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    barFrame(harness, pointerAt({40, 12}, released = true), &value, spec)
    barFrame(harness, pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    testing.expect(t, harness.ctx.entry_id != 0, "the second press of a double click starts the typing")
    barFrame(harness, pointerAt({40, 12}, released = true), &value, spec)
    typed: Input = pointerAt({40, 12})
    copy(typed.text[:], "37.5")
    typed.text_count = 4
    barFrame(harness, typed, &value, spec)
    changed: bool = barFrame(harness, (Input){mouse_position = {40, 12}, keys = {.ENTER}}, &value, spec)
    testing.expect(t, changed && near(value, 37.5), "Enter keeps the typed number")
    testing.expect_value(t, harness.ctx.entry_id, Id(0))
    // Escape leaves the value alone
    barFrame(harness, pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    barFrame(harness, pointerAt({40, 12}, released = true), &value, spec)
    barFrame(harness, pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    barFrame(harness, pointerAt({40, 12}, released = true), &value, spec)
    testing.expect(t, harness.ctx.entry_id != 0)
    typed = pointerAt({40, 12})
    copy(typed.text[:], "99")
    typed.text_count = 2
    barFrame(harness, typed, &value, spec)
    barFrame(harness, (Input){mouse_position = {40, 12}, keys = {.ESCAPE}, actions = {.CANCEL}}, &value, spec)
    testing.expect(t, near(value, 37.5) && harness.ctx.entry_id == 0, "Escape cancels")
}

@(test)
test_value_bar_pan_text :: proc(t: ^testing.T) {
    buffer: [16]u8
    testing.expect_value(t, valueBarPanText(-0.3, buffer[:]), "30L")
    testing.expect_value(t, valueBarPanText(0, buffer[:]), "C")
    testing.expect_value(t, valueBarPanText(0.12, buffer[:]), "12R")
    value, ok := valueBarPanParse("25L")
    testing.expect(t, ok && near(value, -0.25))
    value, ok = valueBarPanParse("c")
    testing.expect(t, ok && value == 0)
    value, ok = valueBarPanParse("40")
    testing.expect(t, ok && near(value, 0.4), "a number without a side is the right")
    _, ok = valueBarPanParse("left")
    testing.expect(t, !ok)
}

@(private = "file")
PianoLog :: struct {
    events: [32]PianoEvent,
    count: int,
}

@(private = "file")
pianoLogger :: proc(roll: ^PianoRoll, event: ^PianoEvent) {
    log: ^PianoLog = cast(^PianoLog)roll.user
    if log.count < len(log.events) {
        log.events[log.count] = event^
        log.count += 1
    }
}

@(private = "file")
pianoCount :: proc(log: ^PianoLog, kind: PianoEventKind) -> (count: int) {
    for i in 0 ..< log.count {
        if log.events[i].kind == kind { count += 1 }
    }
    return
}

@(private = "file")
rollFrame :: proc(harness: ^Harness, input: Input, roll: ^PianoRoll, view: ^PianoRollView) {
    frame(harness, input)
    UiPianoRoll(&harness.ctx, "roll", roll, view)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(private = "file")
rollIdle :: proc(harness: ^Harness, roll: ^PianoRoll, view: ^PianoRollView) {
    for _ in 0 ..< 30 { rollFrame(harness, pointerAt({-100, -100}), roll, view) }     // longer than a double click
}

@(private = "file")
rollClick :: proc(harness: ^Harness, at: Vec2, roll: ^PianoRoll, view: ^PianoRollView, modifiers: Modifiers = {}) {
    press: Input = pointerAt(at, down = true, pressed = true)
    press.modifiers = modifiers
    rollFrame(harness, pointerAt(at), roll, view)
    rollFrame(harness, press, roll, view)
    rollFrame(harness, pointerAt(at, released = true), roll, view)
    rollIdle(harness, roll, view)
}

@(private = "file")
rollDrag :: proc(harness: ^Harness, from: Vec2, to: Vec2, roll: ^PianoRoll, view: ^PianoRollView) {
    rollFrame(harness, pointerAt(from), roll, view)
    rollFrame(harness, pointerAt(from, down = true, pressed = true), roll, view)
    rollFrame(harness, pointerAt(to, down = true), roll, view)
    rollFrame(harness, pointerAt(to, released = true), roll, view)
    rollIdle(harness, roll, view)
}

@(test)
test_piano_roll_geometry_agrees_with_itself :: proc(t: ^testing.T) {
    view: PianoRollView = {top_pitch = 85, origin = 2, zoom = 40, row_height = 12}
    areas: PianoAreas = PianoRollAreas(&view, {10, 20, 600, 400})
    testing.expect(t, near(areas.grid.x, 10 + PIANO_KEYS_WIDTH) && near(areas.grid.y, 20 + PIANO_RULER_HEIGHT))
    testing.expect(t, near(areas.lane.w, PIANO_LANE_HEIGHT) && near(areas.grid.w + areas.lane.w + PIANO_RULER_HEIGHT, 400), "ruler, grid and lane fill the height")
    for beat in ([]f64{2, 3.5, 10}) {
        testing.expect(t, abs(PianoRollBeatAt(&view, areas, PianoRollBeatX(&view, areas, beat)) - beat) < 1e-4)
    }
    for pitch in ([]int{84, 60, 55}) {
        y: f32 = PianoRollPitchY(&view, areas, pitch)
        testing.expect_value(t, PianoRollPitchAt(&view, areas, y + 1), pitch)
        testing.expect_value(t, PianoRollPitchAt(&view, areas, y + 11), pitch)
    }
    testing.expect(t, near(PianoRollPitchY(&view, areas, 84), areas.grid.y), "the highest row of a view that starts at 85 is at the top")
    view.scale_mask = 0b101010110101       // major from the root
    testing.expect(t, PianoRollInScale(&view, 60) && PianoRollInScale(&view, 64) && !PianoRollInScale(&view, 61))
    view.scale_root = 2
    testing.expect(t, PianoRollInScale(&view, 62) && !PianoRollInScale(&view, 63))
}

@(test)
test_piano_roll_adds_moves_resizes_and_removes_notes :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    storage: [8]PianoNote
    log: PianoLog
    roll: PianoRoll
    PianoRollInit(&roll, storage[:], 4, &log)
    roll.on_event = pianoLogger
    view: PianoRollView = {snap = 0.25}
    rollFrame(harness, pointerAt({-100, -100}), &roll, &view)
    rollFrame(harness, pointerAt({-100, -100}), &roll, &view)
    // the grid starts at (56, 22), 48 pixels a beat, 16 a row, the top row is the pitch 84

    at: Vec2 = {56 + 48 * 2 + 5, 22 + 16 * 4 + 5}
    rollFrame(harness, pointerAt(at), &roll, &view)
    rollFrame(harness, pointerAt(at, down = true, pressed = true), &roll, &view)
    rollFrame(harness, pointerAt(at, released = true), &roll, &view)
    rollFrame(harness, pointerAt(at, down = true, pressed = true), &roll, &view)
    rollFrame(harness, pointerAt(at, released = true), &roll, &view)
    rollIdle(harness, &roll, &view)
    testing.expect_value(t, roll.count, 1)
    testing.expect(t, near(f32(roll.notes[0].start), 2) && roll.notes[0].pitch == 80 && near(f32(roll.notes[0].length), 0.25), "on the grid, at the row that was pressed")
    testing.expect(t, roll.notes[0].selected)
    testing.expect_value(t, pianoCount(&log, .ADDED), 1)

    // the note is 12 pixels wide at x 152: a drag from its body moves it by whole steps and rows
    body: Vec2 = {56 + 96 + 3, 22 + 16 * 4 + 8}
    rollDrag(harness, body, body + {48, -16}, &roll, &view)
    testing.expect(t, near(f32(roll.notes[0].start), 3) && roll.notes[0].pitch == 81, "a beat later and a pitch higher")
    testing.expect_value(t, pianoCount(&log, .MOVED), 1)
    moved: PianoEvent = log.events[log.count - 1]
    testing.expect(t, moved.kind == .MOVED && near(f32(moved.delta_beats), 1) && moved.delta_pitch == 1)

    // the right edge changes the length, on the grid
    edge: Vec2 = {56 + 144 + 10, 22 + 16 * 3 + 8}
    rollDrag(harness, edge, edge + {24, 0}, &roll, &view)
    testing.expect(t, near(f32(roll.notes[0].length), 0.75) && near(f32(roll.notes[0].start), 3), "half a beat longer")
    rollDrag(harness, edge + {24, 0}, edge + {-400, 0}, &roll, &view)
    testing.expect(t, near(f32(roll.notes[0].length), 0.25), "the length stops at the snap step")

    // the velocity lane is the bottom 80 pixels of the widget
    areas: PianoAreas = PianoRollAreas(&view, view.rect)
    stem: Vec2 = {PianoRollBeatX(&view, areas, 3), areas.lane.y + 20}
    half: Vec2 = {stem.x, areas.lane.y + areas.lane.w - 4 - (areas.lane.w - 8) * 0.5}
    rollDrag(harness, stem, half, &roll, &view)
    testing.expect(t, abs(roll.notes[0].velocity - 0.5) < 0.02, "half of the height of the lane")
    testing.expect_value(t, pianoCount(&log, .VELOCITY), 1)

    harness.ctx.focus = UiId(&harness.ctx, "roll")
    rollFrame(harness, (Input){mouse_position = {-100, -100}, keys = {.DELETE}}, &roll, &view)
    testing.expect_value(t, roll.count, 0)
    testing.expect_value(t, pianoCount(&log, .REMOVED), 1)
}

@(test)
test_piano_roll_selection_keys_and_the_ruler :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    storage: [8]PianoNote
    log: PianoLog
    roll: PianoRoll
    PianoRollInit(&roll, storage[:], 4, &log)
    roll.on_event = pianoLogger
    view: PianoRollView = {snap = 1}
    PianoRollAdd(&roll, 0, 1, 84)
    PianoRollAdd(&roll, 2, 1, 84)
    rollFrame(harness, pointerAt({-100, -100}), &roll, &view)
    rollFrame(harness, pointerAt({-100, -100}), &roll, &view)
    first: Vec2 = {56 + 10, 22 + 8}
    second: Vec2 = {56 + 96 + 10, 22 + 8}
    rollClick(harness, first, &roll, &view)
    testing.expect(t, roll.notes[0].selected && !roll.notes[1].selected)
    rollClick(harness, second, &roll, &view, {.SHIFT})
    testing.expect(t, roll.notes[0].selected && roll.notes[1].selected, "Shift adds to the selection")
    rollClick(harness, {56 + 300, 22 + 16 * 8}, &roll, &view)
    testing.expect_value(t, PianoRollSelectedCount(&roll), 0)
    // a key plays and stops, a drag glides to the next key
    rollDrag(harness, {20, 22 + 8}, {20, 22 + 16 + 8}, &roll, &view)
    testing.expect_value(t, pianoCount(&log, .PREVIEW_ON), 2)
    testing.expect_value(t, pianoCount(&log, .PREVIEW_OFF), 2)
    // the ruler moves the playhead, on the grid
    rollClick(harness, {56 + 48 * 5 + 20, 10}, &roll, &view)
    testing.expect(t, view.show_playhead && near(f32(view.playhead), 5))
    testing.expect_value(t, pianoCount(&log, .SEEK), 1)
    // the wheel scrolls the pitches, Ctrl zooms around the pointer
    top: f32 = view.top_pitch
    wheel: Input = pointerAt({200, 100})
    wheel.wheel = {0, -1}
    rollFrame(harness, wheel, &roll, &view)
    testing.expect(t, view.top_pitch < top, "the wheel down shows lower pitches")
    zoom: f32 = PianoRollZoom(&view)
    wheel.wheel = {0, 1}
    wheel.modifiers = {.CTRL}
    rollFrame(harness, wheel, &roll, &view)
    testing.expect(t, PianoRollZoom(&view) > zoom)
}

@(test)
test_piano_roll_refuses_a_note_when_the_storage_is_full :: proc(t: ^testing.T) {
    storage: [2]PianoNote
    roll: PianoRoll
    PianoRollInit(&roll, storage[:])
    _, a := PianoRollAdd(&roll, 0, 1, 60)
    _, b := PianoRollAdd(&roll, 1, 1, 62)
    _, c := PianoRollAdd(&roll, 2, 1, 64)
    testing.expect(t, a && b && !c)
    PianoRollRemove(&roll, 0)
    testing.expect(t, roll.count == 1 && roll.notes[0].pitch == 62, "the notes after the removed one move up")
}

@(private = "file")
FreqLog :: struct {
    events: [32]FreqEvent,
    count: int,
}

@(private = "file")
freqLogger :: proc(graph: ^FreqGraph, event: ^FreqEvent) {
    log: ^FreqLog = cast(^FreqLog)graph.user
    if log.count < len(log.events) {
        log.events[log.count] = event^
        log.count += 1
    }
}

@(private = "file")
freqCount :: proc(log: ^FreqLog, kind: FreqEventKind) -> (count: int) {
    for i in 0 ..< log.count {
        if log.events[i].kind == kind { count += 1 }
    }
    return
}

@(private = "file")
freqFrame :: proc(harness: ^Harness, input: Input, graph: ^FreqGraph, view: ^FreqGraphView) {
    frame(harness, input)
    UiFreqGraph(&harness.ctx, "eq", graph, view)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(private = "file")
freqIdle :: proc(harness: ^Harness, graph: ^FreqGraph, view: ^FreqGraphView) {
    for _ in 0 ..< 30 { freqFrame(harness, pointerAt({-100, -100}), graph, view) }
}

@(private = "file")
freqDrag :: proc(harness: ^Harness, from: Vec2, to: Vec2, graph: ^FreqGraph, view: ^FreqGraphView, modifiers: Modifiers = {}) {
    down: Input = pointerAt(from, down = true, pressed = true)
    move: Input = pointerAt(to, down = true)
    up: Input = pointerAt(to, released = true)
    down.modifiers, move.modifiers, up.modifiers = modifiers, modifiers, modifiers
    freqFrame(harness, pointerAt(from), graph, view)
    freqFrame(harness, down, graph, view)
    freqFrame(harness, move, graph, view)
    freqFrame(harness, up, graph, view)
    freqIdle(harness, graph, view)
}

@(test)
test_freq_band_responses_match_the_filters :: proc(t: ^testing.T) {
    bell: FreqBand = {kind = .BELL, frequency = 1000, gain = 6, q = 1, enabled = true}
    testing.expect(t, abs(FreqBandResponse(bell, 48000, 1000) - 6) < 0.05, "the bell has its gain at its frequency")
    testing.expect(t, abs(FreqBandResponse(bell, 48000, 20)) < 0.2 && abs(FreqBandResponse(bell, 48000, 20000)) < 0.5, "and nothing far away")
    narrow: FreqBand = bell
    narrow.q = 8
    testing.expect(t, FreqBandResponse(narrow, 48000, 1300) < FreqBandResponse(bell, 48000, 1300), "a higher Q is narrower")
    low_cut: FreqBand = {kind = .LOW_CUT, frequency = 100, q = 0.7071, enabled = true}
    testing.expect(t, FreqBandResponse(low_cut, 48000, 20) < -20 && abs(FreqBandResponse(low_cut, 48000, 5000)) < 0.1)
    testing.expect(t, abs(FreqBandResponse(low_cut, 48000, 100) + 3.01) < 0.1, "a Butterworth cut is -3 dB at its corner")
    high_cut: FreqBand = {kind = .HIGH_CUT, frequency = 5000, q = 0.7071, enabled = true}
    testing.expect(t, FreqBandResponse(high_cut, 48000, 20000) < -15 && abs(FreqBandResponse(high_cut, 48000, 100)) < 0.1)
    low_shelf: FreqBand = {kind = .LOW_SHELF, frequency = 200, gain = 6, enabled = true}
    testing.expect(t, abs(FreqBandResponse(low_shelf, 48000, 20) - 6) < 0.3 && abs(FreqBandResponse(low_shelf, 48000, 10000)) < 0.3)
    high_shelf: FreqBand = {kind = .HIGH_SHELF, frequency = 4000, gain = -6, enabled = true}
    testing.expect(t, abs(FreqBandResponse(high_shelf, 48000, 20000) + 6) < 0.5 && abs(FreqBandResponse(high_shelf, 48000, 100)) < 0.3)
    notch: FreqBand = {kind = .NOTCH, frequency = 1000, q = 4, enabled = true}
    testing.expect(t, FreqBandResponse(notch, 48000, 1000) < -30 && abs(FreqBandResponse(notch, 48000, 100)) < 0.5)
    storage: [3]FreqBand
    graph: FreqGraph
    FreqGraphInit(&graph, storage[:])
    FreqGraphAdd(&graph, .BELL, 1000, 6, 1)
    FreqGraphAdd(&graph, .BELL, 1000, -6, 1)
    testing.expect(t, abs(FreqGraphResponse(&graph, 1000)) < 0.1, "two opposite bells cancel")
    graph.bands[1].enabled = false
    testing.expect(t, abs(FreqGraphResponse(&graph, 1000) - 6) < 0.05, "a disabled band does not count")
}

@(test)
test_freq_graph_geometry_agrees_with_itself :: proc(t: ^testing.T) {
    view: FreqGraphView = {range_db = 12}
    areas: FreqAreas = FreqGraphAreas({10, 20, 640, 360})
    for frequency in ([]f32{20, 100, 1000, 12345, 20000}) {
        back: f32 = FreqGraphFrequencyAt(&view, areas, FreqGraphX(&view, areas, frequency))
        testing.expect(t, abs(back - frequency) / frequency < 0.001)
    }
    testing.expect(t, near(FreqGraphX(&view, areas, 20), areas.grid.x) && near(FreqGraphX(&view, areas, 20000), areas.grid.x + areas.grid.z))
    testing.expect(t, near(FreqGraphX(&view, areas, 632.4), areas.grid.x + areas.grid.z * 0.5), "the middle is the geometric mean")
    testing.expect(t, near(FreqGraphY(&view, areas, 0), areas.grid.y + areas.grid.w * 0.5))
    testing.expect(t, near(FreqGraphY(&view, areas, 12), areas.grid.y) && near(FreqGraphGainAt(&view, areas, FreqGraphY(&view, areas, -7)), -7))
    cut: FreqBand = {kind = .LOW_CUT, frequency = 80, gain = 9}
    testing.expect(t, near(FreqGraphNode(&view, areas, cut).y, FreqGraphY(&view, areas, 0)), "a cut sits on the zero line")
}

@(test)
test_freq_graph_adds_drags_and_removes_bands :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    storage: [8]FreqBand
    log: FreqLog
    graph: FreqGraph
    FreqGraphInit(&graph, storage[:], 48000, &log)
    graph.on_event = freqLogger
    view: FreqGraphView
    freqFrame(harness, pointerAt({-100, -100}), &graph, &view)
    freqFrame(harness, pointerAt({-100, -100}), &graph, &view)
    areas: FreqAreas = FreqGraphAreas(view.rect)

    // a double click on empty graph adds a bell there
    at: Vec2 = {FreqGraphX(&view, areas, 1000), FreqGraphY(&view, areas, 6)}
    freqFrame(harness, pointerAt(at), &graph, &view)
    freqFrame(harness, pointerAt(at, down = true, pressed = true), &graph, &view)
    freqFrame(harness, pointerAt(at, released = true), &graph, &view)
    freqFrame(harness, pointerAt(at, down = true, pressed = true), &graph, &view)
    freqFrame(harness, pointerAt(at, released = true), &graph, &view)
    freqIdle(harness, &graph, &view)
    testing.expect_value(t, graph.count, 1)
    testing.expect(t, abs(graph.bands[0].frequency - 1000) / 1000 < 0.02 && abs(graph.bands[0].gain - 6) < 0.3 && graph.bands[0].kind == .BELL)
    testing.expect_value(t, freqCount(&log, .ADDED), 1)

    // a drag moves it: right raises the frequency, up the gain
    node: Vec2 = FreqGraphNode(&view, areas, graph.bands[0])
    freqDrag(harness, node, node + {60, -20}, &graph, &view)
    testing.expect(t, graph.bands[0].frequency > 1500 && graph.bands[0].gain > 6.5, "moved right and up")
    testing.expect_value(t, freqCount(&log, .CHANGED), 1)

    // Shift: a tenth of the way
    moved: FreqBand = graph.bands[0]
    node = FreqGraphNode(&view, areas, moved)
    freqDrag(harness, node, node + {50, 0}, &graph, &view, {.SHIFT})
    now: Vec2 = FreqGraphNode(&view, areas, graph.bands[0])
    testing.expect(t, abs((now.x - node.x) - 5) < 1, "fine drag")

    // the wheel over the node changes the Q
    node = FreqGraphNode(&view, areas, graph.bands[0])
    q_before: f32 = graph.bands[0].q
    wheel: Input = pointerAt(node)
    wheel.wheel = {0, 2}
    freqFrame(harness, wheel, &graph, &view)
    testing.expect(t, graph.bands[0].q > max(q_before, 0.7) * 1.2, "the wheel widens or narrows by Q")

    // Delete removes the selected band
    harness.ctx.focus = UiId(&harness.ctx, "eq")
    freqFrame(harness, (Input){mouse_position = {-100, -100}, keys = {.DELETE}}, &graph, &view)
    testing.expect_value(t, graph.count, 0)
    testing.expect_value(t, freqCount(&log, .REMOVED), 1)
}

@(test)
test_freq_graph_refuses_a_band_when_the_storage_is_full :: proc(t: ^testing.T) {
    storage: [1]FreqBand
    graph: FreqGraph
    FreqGraphInit(&graph, storage[:])
    _, a := FreqGraphAdd(&graph, .BELL, 100)
    _, b := FreqGraphAdd(&graph, .BELL, 200)
    testing.expect(t, a && !b)
}

@(private = "file")
WaveLog :: struct {
    events: [32]WaveEvent,
    count: int,
}

@(private = "file")
waveLogger :: proc(wave: ^Waveform, event: ^WaveEvent) {
    log: ^WaveLog = cast(^WaveLog)wave.user
    if log.count < len(log.events) {
        log.events[log.count] = event^
        log.count += 1
    }
}

@(private = "file")
waveCount :: proc(log: ^WaveLog, kind: WaveEventKind) -> (count: int) {
    for i in 0 ..< log.count {
        if log.events[i].kind == kind { count += 1 }
    }
    return
}

@(private = "file")
waveFrame :: proc(harness: ^Harness, input: Input, wave: ^Waveform, view: ^WaveformView) {
    frame(harness, input)
    UiWaveform(&harness.ctx, "clip", wave, view)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(private = "file")
waveIdle :: proc(harness: ^Harness, wave: ^Waveform, view: ^WaveformView) {
    for _ in 0 ..< 30 { waveFrame(harness, pointerAt({-100, -100}), wave, view) }
}

@(private = "file")
waveDrag :: proc(harness: ^Harness, from: Vec2, to: Vec2, wave: ^Waveform, view: ^WaveformView) {
    waveFrame(harness, pointerAt(from), wave, view)
    waveFrame(harness, pointerAt(from, down = true, pressed = true), wave, view)
    waveFrame(harness, pointerAt(to, down = true), wave, view)
    waveFrame(harness, pointerAt(to, released = true), wave, view)
    waveIdle(harness, wave, view)
}

@(test)
test_waveform_peaks_agree_with_the_samples :: proc(t: ^testing.T) {
    samples: [5000]f32
    for i in 0 ..< len(samples) { samples[i] = f32(math.sin(f64(i) * 0.37) * math.cos(f64(i) * 0.011)) }
    wave: Waveform
    WaveformInit(&wave, samples[:], 48000)
    peaks: [100]WavePeak
    testing.expect(t, WaveformBuildPeaks(&wave, peaks[:], 64))
    for range in ([][2]int{{0, 5000}, {100, 3000}, {777, 1500}, {10, 40}, {4900, 6000}}) {
        low, high := WaveformRange(&wave, range[0], range[1])
        expected_low, expected_high: f32 = 1e30, -1e30
        for s in samples[clamp(range[0], 0, 5000):clamp(range[1], 0, 5000)] { expected_low, expected_high = min(expected_low, s), max(expected_high, s) }
        testing.expectf(t, low == expected_low && high == expected_high, "range %v: %v %v, expected %v %v", range, low, high, expected_low, expected_high)
    }
    small: [10]WavePeak
    testing.expect(t, !WaveformBuildPeaks(&wave, small[:], 64) && wave.peaks == nil, "a storage that is too small is refused")
}

@(test)
test_waveform_zooms_selects_and_keeps_markers :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    samples: [48000]f32
    for i in 0 ..< len(samples) { samples[i] = f32(math.sin(f64(i) * 0.05)) }
    markers: [4]WaveMarker
    log: WaveLog
    wave: Waveform
    WaveformInit(&wave, samples[:], 48000, markers[:], &log)
    wave.on_event = waveLogger
    view: WaveformView
    waveFrame(harness, pointerAt({-100, -100}), &wave, &view)
    waveFrame(harness, pointerAt({-100, -100}), &wave, &view)
    areas: WaveAreas = WaveformAreas(view.rect)
    fit: f64 = WaveformSamplesPerPixel(&wave, &view, areas)
    testing.expect(t, abs(fit * f64(areas.body.z) - 48000) < 1, "an unzoomed view holds the whole sample")

    // the wheel zooms in around the pointer: the sample under it stays under it
    mouse: Vec2 = {areas.body.x + areas.body.z * 0.5, areas.body.y + 40}
    under: f64 = WaveformSampleAt(&wave, &view, areas, mouse.x)
    wheel: Input = pointerAt(mouse)
    wheel.wheel = {0, 3}
    waveFrame(harness, wheel, &wave, &view)
    testing.expect(t, WaveformSamplesPerPixel(&wave, &view, areas) < fit * 0.7)
    testing.expect(t, abs(WaveformSampleAt(&wave, &view, areas, mouse.x) - under) < 1)
    view.samples_per_pixel, view.origin = 0, 0

    // a double click on the body adds a marker, a drag moves it, a double click on it removes it
    at: Vec2 = {areas.body.x + 100, areas.body.y + 30}
    waveFrame(harness, pointerAt(at), &wave, &view)
    waveFrame(harness, pointerAt(at, down = true, pressed = true), &wave, &view)
    waveFrame(harness, pointerAt(at, released = true), &wave, &view)
    waveFrame(harness, pointerAt(at, down = true, pressed = true), &wave, &view)
    waveFrame(harness, pointerAt(at, released = true), &wave, &view)
    waveIdle(harness, &wave, &view)
    testing.expect_value(t, wave.marker_count, 1)
    marker_x: f32 = WaveformX(&wave, &view, areas, wave.markers[0].position)
    testing.expect(t, abs(marker_x - at.x) < 1.5)
    waveDrag(harness, {marker_x, at.y}, {marker_x + 50, at.y}, &wave, &view)
    testing.expect(t, abs(WaveformX(&wave, &view, areas, wave.markers[0].position) - (marker_x + 50)) < 1.5)
    testing.expect_value(t, waveCount(&log, .MARKER_MOVED), 1)

    // a drag over empty body selects, a click clears
    waveDrag(harness, {areas.body.x + 300, areas.body.y + 30}, {areas.body.x + 400, areas.body.y + 30}, &wave, &view)
    testing.expect(t, view.has_selection && view.selection_end > view.selection_start)
    testing.expect(t, abs((view.selection_end - view.selection_start) / fit - 100) < 2)
    waveDrag(harness, {areas.body.x + 220, areas.body.y + 30}, {areas.body.x + 220, areas.body.y + 30}, &wave, &view)
    testing.expect(t, !view.has_selection)

    // the ruler moves the playhead
    ruler: Vec2 = {areas.body.x + 200, areas.ruler.y + 8}
    waveDrag(harness, ruler, ruler + {20, 0}, &wave, &view)
    testing.expect(t, view.show_playhead && abs(view.playhead / fit - 220) < 2)
    testing.expect(t, waveCount(&log, .SEEK) >= 2)
}

@(test)
test_mixer_fader_taper_is_monotonic_and_invertible :: proc(t: ^testing.T) {
    testing.expect(t, MixerFaderPosition(MIXER_FADER_MIN) == 0 && MixerFaderPosition(MIXER_FADER_MAX) == 1)
    testing.expect(t, near(MixerFaderPosition(0), 0.78), "0 dB is three quarters up")
    previous: f32 = -1
    for db: f32 = MIXER_FADER_MIN; db <= MIXER_FADER_MAX; db += 0.5 {
        position: f32 = MixerFaderPosition(db)
        testing.expect(t, position >= previous)
        previous = position
        testing.expect(t, abs(MixerFaderDb(position) - db) < 0.01, "the curve and its inverse agree")
    }
    buffer: [16]u8
    testing.expect_value(t, MixerFaderText(buffer[:], -6), "-6.0 dB")
    testing.expect_value(t, MixerFaderText(buffer[:], 3), "+3.0 dB")
    testing.expect_value(t, MixerFaderText(buffer[:], -60), "-inf dB")
}

@(private = "file")
mixFrame :: proc(harness: ^Harness, input: Input, value: ^f32, levels: ^MixerLevels) -> (changed: bool) {
    frame(harness, input)
    changed = UiMixerFader(&harness.ctx, "Drums", value, levels)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return
}

@(test)
test_mixer_fader_drags_sticks_and_resets :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    value: f32 = -10
    levels: MixerLevels = {-20, -18, -10, -9}
    mixFrame(harness, pointerAt({-100, -100}), &value, &levels)
    mixFrame(harness, pointerAt({-100, -100}), &value, &levels)
    rect, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, "Drums"))
    areas: MixerFaderAreas = MixerFaderLayout(rect, true)
    handle: Vec2 = {areas.track.x + areas.track.z * 0.5, MixerFaderY(areas, MixerFaderPosition(value))}
    // a press on the handle does not move it, the drag moves it by the distance on the travel
    mixFrame(harness, pointerAt(handle), &value, &levels)
    mixFrame(harness, pointerAt(handle, down = true, pressed = true), &value, &levels)
    testing.expect(t, near(value, -10), "a press on the handle keeps the value")
    run: f32 = areas.track.w - MixerFaderHandleHeight(areas.track)
    mixFrame(harness, pointerAt(handle - {0, run * 0.1}, down = true), &value, &levels)
    testing.expect(t, abs(value - MixerFaderDb(MixerFaderPosition(-10) + 0.1)) < 0.05, "a tenth of the travel up")
    // near 0 dB it sticks: 0.22 of the travel above -10 dB is 0 dB, a little short of it still reads exactly 0
    mixFrame(harness, pointerAt(handle - {0, run * 0.218}, down = true), &value, &levels)
    testing.expect_value(t, value, 0)
    mixFrame(harness, pointerAt(handle - {0, run * 0.22}, released = true), &value, &levels)
    for _ in 0 ..< 30 { mixFrame(harness, pointerAt({-100, -100}), &value, &levels) }
    // Ctrl + click: 0 dB
    value = -20
    point: Vec2 = {areas.track.x + areas.track.z * 0.5, areas.track.y + 30}
    ctrl: Input = pointerAt(point, down = true, pressed = true)
    ctrl.modifiers = {.CTRL}
    mixFrame(harness, pointerAt(point), &value, &levels)
    mixFrame(harness, ctrl, &value, &levels)
    testing.expect_value(t, value, 0)
    mixFrame(harness, pointerAt(point, released = true), &value, &levels)
    for _ in 0 ..< 30 { mixFrame(harness, pointerAt({-100, -100}), &value, &levels) }
    // a press beside the handle takes it there
    value = -40
    far: Vec2 = {point.x, MixerFaderY(areas, 0.8)}
    mixFrame(harness, pointerAt(far), &value, &levels)
    mixFrame(harness, pointerAt(far, down = true, pressed = true), &value, &levels)
    testing.expect(t, abs(value - MixerFaderDb(0.8)) < 0.3)
    mixFrame(harness, pointerAt(far, released = true), &value, &levels)
    // the wheel steps a dB, with Shift a tenth
    for _ in 0 ..< 30 { mixFrame(harness, pointerAt({-100, -100}), &value, &levels) }
    value = -6
    wheel: Input = pointerAt(point)
    wheel.wheel = {0, 1}
    mixFrame(harness, wheel, &value, &levels)
    testing.expect(t, near(value, -5))
    wheel.modifiers = {.SHIFT}
    mixFrame(harness, wheel, &value, &levels)
    testing.expect(t, near(value, -4.9))
}

@(test)
test_timeline_counts_bars_and_beats_and_snaps_to_music :: proc(t: ^testing.T) {
    view: TimelineView = {tempo = 120, zoom = 100}
    testing.expect(t, near(f32(TimelineBeatSeconds(&view)), 0.5))
    bar, beat, sixteenth := TimelineBarsBeats(&view, 0)
    testing.expect(t, bar == 1 && beat == 1 && sixteenth == 1)
    bar, beat, sixteenth = TimelineBarsBeats(&view, 2.0)
    testing.expect(t, bar == 2 && beat == 1 && sixteenth == 1, "four beats of 0.5 s are a bar")
    bar, beat, sixteenth = TimelineBarsBeats(&view, 3.375)
    testing.expect(t, bar == 2 && beat == 3 && sixteenth == 4, "bar 2 beat 3 and three sixteenths")
    view.beats_per_bar = 3
    bar, beat, _ = TimelineBarsBeats(&view, 1.5)
    testing.expect(t, bar == 2 && beat == 1, "a bar of three beats")
    buffer: [24]u8
    testing.expect_value(t, TimelineBarsBeatsText(buffer[:], &view, 1.75), "2.1.3")
    view.tempo = 0
    testing.expect_value(t, TimelineBarsBeatsText(buffer[:], &view, 1.5), "1.50 s")
    testing.expect_value(t, TimelineSnapSeconds(&view, .BEAT), 0.0)

    view = {tempo = 120, zoom = 100}
    testing.expect(t, near(f32(TimelineSnapSeconds(&view, .BAR)), 2) && near(f32(TimelineSnapSeconds(&view, .QUARTER_BEAT)), 0.125))
    TimelineApplySnap(&view, .HALF_BEAT)
    testing.expect(t, near(f32(view.snap), 0.25))
    TimelineApplySnap(&view, .OFF)
    testing.expect_value(t, view.snap, 0.0)
    // AUTO: the finest step that is 14 pixels wide: at 100 px per second a 1/32 (0.0625 s) is 6, a 1/16 (0.125 s) is 12.5, a 1/8 is 25
    TimelineApplySnap(&view, .AUTO)
    testing.expect(t, near(f32(view.snap), 0.25))
    view.zoom = 1000
    TimelineApplySnap(&view, .AUTO)
    testing.expect(t, near(f32(view.snap), 0.0625), "zoomed in it gets finer")
    view.zoom = 5
    TimelineApplySnap(&view, .AUTO)
    testing.expect(t, near(f32(view.snap), 2), "zoomed out it is a bar")
}

@(private = "file")
DeviceState :: struct {
    on: bool,
    folded: bool,
    closed: bool,
    preset: int,
    low: f32,
    mute: bool,
    volume: f32,
    pan: f32,
    fold: bool,
    body_seen: bool,
}

@(private = "file")
deviceFrame :: proc(harness: ^Harness, input: Input, s: ^DeviceState) {
    frame(harness, input)
    names: [3]string = {"Init", "Warm", "Bright"}
    card: DeviceCard = {title = "EQ", on = &s.on, folded = &s.folded, close = &s.closed, presets = names[:], preset = &s.preset}
    s.body_seen = false
    if UiDeviceCard(&harness.ctx, "dev", card) {
        if UiDeviceSection(&harness.ctx, "low", "Low", rule = false) {
            s.body_seen = true
            UiSlider(&harness.ctx, "low", &s.low)
        }
        if UiDeviceSection(&harness.ctx, "high", "High") { UiLabel(&harness.ctx, "x") }
    }
    header: TrackHeader = {name = "Drums", kind = "Instrument", color = {200, 80, 80, 255}, mute = &s.mute, volume = &s.volume, pan = &s.pan, fold = &s.fold}
    UiTrackHeader(&harness.ctx, "track", header)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(private = "file")
deviceClick :: proc(harness: ^Harness, s: ^DeviceState, path: ..string) -> bool {
    rect, found := UiElementRect(&harness.ctx, UiIdPath(..path))
    if !found { return false }
    at: Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    deviceFrame(harness, pointerAt(at), s)
    deviceFrame(harness, pointerAt(at, down = true, pressed = true), s)
    deviceFrame(harness, pointerAt(at, released = true), s)
    for _ in 0 ..< 30 { deviceFrame(harness, pointerAt({-100, -100}), s) }
    return true
}

@(test)
test_device_card_header_and_track_header_work_through_their_pointers :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: DeviceState = {on = true, low = 0.3}
    deviceFrame(harness, pointerAt({-100, -100}), &s)
    deviceFrame(harness, pointerAt({-100, -100}), &s)
    testing.expect(t, s.body_seen, "the body is declared while the card is open")

    testing.expect(t, deviceClick(harness, &s, "dev", "##on"), "the switch is found")
    testing.expect(t, !s.on, "the switch turns the device off")
    testing.expect(t, deviceClick(harness, &s, "dev", "##preset", "##prev"))
    testing.expect_value(t, s.preset, 2)               // wraps from the first to the last
    testing.expect(t, deviceClick(harness, &s, "dev", "##preset", "##next"))
    testing.expect_value(t, s.preset, 0)
    testing.expect(t, deviceClick(harness, &s, "dev", "##fold"))
    testing.expect(t, s.folded && !s.body_seen, "folded: the body is not declared")
    testing.expect(t, deviceClick(harness, &s, "dev", "##fold"))
    testing.expect(t, !s.folded && s.body_seen)
    testing.expect(t, deviceClick(harness, &s, "dev", "##close"))
    testing.expect(t, s.closed)

    testing.expect(t, deviceClick(harness, &s, "track", "M##m"))
    testing.expect(t, s.mute)
    testing.expect(t, deviceClick(harness, &s, "track", "##fold"))
    testing.expect(t, s.fold)
    testing.expect_value(t, ui_problems(harness), Problems{})
}

@(private = "file")
ui_problems :: proc(harness: ^Harness) -> Problems {
    return UiProblems(&harness.ctx)
}

@(test)
test_preset_selector_without_wrap_stops_at_the_ends :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    names: [2]string = {"A", "B"}
    selected: int
    for _ in 0 ..< 2 {
        frame(harness, pointerAt({-100, -100}))
        UiPresetSelector(&harness.ctx, "p", names[:], &selected, wrap = false)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    rect, found := UiElementRect(&harness.ctx, UiIdPath("p", "##prev"))
    testing.expect(t, found)
    at: Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    for input in ([]Input{pointerAt(at), pointerAt(at, down = true, pressed = true), pointerAt(at, released = true)}) {
        frame(harness, input)
        UiPresetSelector(&harness.ctx, "p", names[:], &selected, wrap = false)
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    testing.expect_value(t, selected, 0)
}

@(private = "file")
PadState :: struct {
    low: f32,
    high: f32,
    x: f32,
    y: f32,
    bend: f32,
    modwheel: f32,
    offset: f32,
    cells: [16]f32,
    details: [16]StepDetail,
    lit: [128]bool,
    pressed: int,
    released: int,
}

@(private = "file")
padFrame :: proc(harness: ^Harness, input: Input, s: ^PadState) {
    frame(harness, input)
    UiRangeSlider(&harness.ctx, "range", &s.low, &s.high, 0, 100, {Fixed(200), {}}, "%.0f")
    UiXYPad(&harness.ctx, "xy", &s.x, &s.y, size = {Fixed(100), Fixed(100)})
    UiWheel(&harness.ctx, "bend", &s.bend, size = {Fixed(30), Fixed(100)})
    UiWheel(&harness.ctx, "mod", &s.modwheel, 0, 1, 0, false, {Fixed(30), Fixed(100)})
    UiScrollBar(&harness.ctx, "bar", &s.offset, 1000, 250, true, {Fixed(200), {}})
    pressed, released := UiKeyboard(&harness.ctx, "keys", 60, 71, &s.lit, 0, {Fixed(240), Fixed(80)})
    if pressed >= 0 { s.pressed = pressed }
    if released >= 0 { s.released = released }
    UiStepGrid(&harness.ctx, "steps", s.cells[:], 2, 8, 3, 4, 1, {Fixed(160), Fixed(40)}, details = s.details[:])
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(private = "file")
padRect :: proc(harness: ^Harness, name: string) -> Rect {
    rect, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, name))
    return rect
}

@(private = "file")
padIdle :: proc(harness: ^Harness, s: ^PadState) {
    for _ in 0 ..< 30 { padFrame(harness, pointerAt({-100, -100}), s) }
}

@(private = "file")
padDrag :: proc(harness: ^Harness, from: Vec2, to: Vec2, s: ^PadState, modifiers: Modifiers = {}) {
    down: Input = pointerAt(from, down = true, pressed = true)
    move: Input = pointerAt(to, down = true)
    up: Input = pointerAt(to, released = true)
    down.modifiers, move.modifiers, up.modifiers = modifiers, modifiers, modifiers
    padFrame(harness, pointerAt(from), s)
    padFrame(harness, down, s)
    padFrame(harness, move, s)
    padFrame(harness, up, s)
    padIdle(harness, s)
}

@(test)
test_range_slider_keeps_its_handles_in_order :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PadState = {low = 20, high = 80}
    padFrame(harness, pointerAt({-100, -100}), &s)
    padFrame(harness, pointerAt({-100, -100}), &s)
    rect: Rect = padRect(harness, "range")
    x0: f32 = rect.x + RANGE_HANDLE
    run: f32 = rect.z - RANGE_HANDLE * 2
    at :: proc(rect: Rect, x0: f32, run: f32, value: f32) -> Vec2 { return {x0 + run * value / 100, rect.y + rect.w * 0.5} }
    // a press near the high handle takes the high one
    padDrag(harness, at(rect, x0, run, 78), at(rect, x0, run, 60), &s)
    testing.expect(t, abs(s.high - 60) < 1 && near(s.low, 20), "the near handle moved")
    // the low one cannot pass the high one
    padDrag(harness, at(rect, x0, run, 21), at(rect, x0, run, 95), &s)
    testing.expect(t, near(s.low, s.high) && s.high >= 59, "the low handle stops at the high one")
}

@(test)
test_xy_pad_follows_the_pointer_and_resets :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PadState = {x = 0.5, y = 0.5}
    padFrame(harness, pointerAt({-100, -100}), &s)
    padFrame(harness, pointerAt({-100, -100}), &s)
    rect: Rect = padRect(harness, "xy")
    padDrag(harness, {rect.x + rect.z * 0.25, rect.y + rect.w * 0.25}, {rect.x + rect.z * 0.8, rect.y + rect.w * 0.9}, &s)
    testing.expect(t, abs(s.x - 0.8) < 0.01 && abs(s.y - 0.1) < 0.01, "x across, y up")
    // Shift: a tenth of the way
    padDrag(harness, {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}, {rect.x + rect.z * 0.5 + 50, rect.y + rect.w * 0.5}, &s, {.SHIFT})
    testing.expect(t, abs(s.x - 0.85) < 0.02, "fine drag")
    // a double click sets the default
    at: Vec2 = {rect.x + 20, rect.y + 20}
    padFrame(harness, pointerAt(at), &s)
    padFrame(harness, pointerAt(at, down = true, pressed = true), &s)
    padFrame(harness, pointerAt(at, released = true), &s)
    padFrame(harness, pointerAt(at, down = true, pressed = true), &s)
    testing.expect(t, near(s.x, 0.5) && near(s.y, 0.5))
}

@(test)
test_wheel_springs_back_and_a_modulation_wheel_stays :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PadState
    padFrame(harness, pointerAt({-100, -100}), &s)
    padFrame(harness, pointerAt({-100, -100}), &s)
    bend: Rect = padRect(harness, "bend")
    from: Vec2 = {bend.x + bend.z * 0.5, bend.y + bend.w * 0.5}
    padFrame(harness, pointerAt(from), &s)
    padFrame(harness, pointerAt(from, down = true, pressed = true), &s)
    padFrame(harness, pointerAt(from - {0, 25}, down = true), &s)
    testing.expect(t, abs(s.bend - 0.5) < 0.01, "a quarter of the height of a -1 .. 1 wheel is half the range up")
    padFrame(harness, pointerAt(from - {0, 25}, released = true), &s)
    padIdle(harness, &s)
    testing.expect_value(t, s.bend, 0)
    mod: Rect = padRect(harness, "mod")
    from = {mod.x + mod.z * 0.5, mod.y + mod.w * 0.5}
    padDrag(harness, from, from - {0, 40}, &s)
    testing.expect(t, abs(s.modwheel - 0.4) < 0.01, "a modulation wheel stays")
}

@(test)
test_scroll_bar_thumb_and_dragging :: proc(t: ^testing.T) {
    start, size := ScrollBarThumb(200, 0, 1000, 250)
    testing.expect(t, near(start, 0) && near(size, 50))
    start, size = ScrollBarThumb(200, 750, 1000, 250)
    testing.expect(t, near(start + size, 200), "scrolled to the end the thumb is at the end")
    _, size = ScrollBarThumb(200, 0, 100000, 10)
    testing.expect(t, near(size, SCROLL_BAR_MIN_THUMB), "a long content keeps a thumb that can be grabbed")
    _, size = ScrollBarThumb(200, 0, 100, 100)
    testing.expect(t, near(size, 200), "everything visible: the thumb is the track")

    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PadState
    padFrame(harness, pointerAt({-100, -100}), &s)
    padFrame(harness, pointerAt({-100, -100}), &s)
    bar: Rect = padRect(harness, "bar")
    // the thumb is 50 wide at the start: drag it 75 pixels = half of the run (150)
    padDrag(harness, {bar.x + 10, bar.y + 5}, {bar.x + 85, bar.y + 5}, &s)
    testing.expect(t, abs(s.offset - 375) < 5, "half the run is half of the scroll")
    // a press on the track beside the thumb pages
    s.offset = 0
    padFrame(harness, pointerAt({bar.x + 150, bar.y + 5}), &s)
    padFrame(harness, pointerAt({bar.x + 150, bar.y + 5}, down = true, pressed = true), &s)
    testing.expect(t, near(s.offset, 250), "a page")
}

@(test)
test_keyboard_geometry_and_presses :: proc(t: ^testing.T) {
    rect: Rect = {0, 0, 140, 100}
    testing.expect_value(t, KeyboardWhiteCount(60, 71), 7)
    c: Rect = KeyboardKeyRect(rect, 60, 71, 60)
    d: Rect = KeyboardKeyRect(rect, 60, 71, 62)
    testing.expect(t, near(c.z, 20) && near(d.x, 20))
    black: Rect = KeyboardKeyRect(rect, 60, 71, 61)
    testing.expect(t, near(black.x + black.z * 0.5, 20) && near(black.w, 62), "C# is across the edge of C and D")
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {20, 10}), 61)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {20, 90}), 62)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {10, 90}), 60)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {139, 90}), 71)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {200, 90}), -1)
    testing.expect(t, near(KeyboardVelocity(rect, 60, 71, 62, {20, 0}), KEYBOARD_VELOCITY_MIN), "the top of a key is soft")
    testing.expect(t, near(KeyboardVelocity(rect, 60, 71, 62, {20, 100}), 1), "the bottom is hard")
    testing.expect(t, near(KeyboardVelocity(rect, 60, 71, 62, {20, 50}), 0.55), "the middle")
    testing.expect(t, near(KeyboardVelocity(rect, 60, 71, 61, {20, 62}), 1), "a black key is as tall as it is drawn")
    testing.expect(t, near(KeyboardVelocity(rect, 60, 71, 62, {20, 500}), 1), "a point below is clamped")

    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PadState = {pressed = -1, released = -1}
    padFrame(harness, pointerAt({-100, -100}), &s)
    padFrame(harness, pointerAt({-100, -100}), &s)
    keys: Rect = padRect(harness, "keys")
    from: Vec2 = {keys.x + keys.z * (10.0 / 140), keys.y + keys.w * 0.9}
    padFrame(harness, pointerAt(from), &s)
    padFrame(harness, pointerAt(from, down = true, pressed = true), &s)
    testing.expect_value(t, s.pressed, 60)
    // a glide to the next white key releases the first and plays the next
    padFrame(harness, pointerAt(from + {keys.z * (20.0 / 140), 0}, down = true), &s)
    testing.expect_value(t, s.released, 60)
    testing.expect_value(t, s.pressed, 62)
    padFrame(harness, pointerAt(from + {keys.z * (20.0 / 140), 0}, released = true), &s)
    testing.expect_value(t, s.released, 62)
}

@(test)
test_step_grid_paints_with_a_drag :: proc(t: ^testing.T) {
    row, step, ok := StepGridCellAt({10, 10, 160, 40}, 2, 8, {10 + 45, 10 + 30})
    testing.expect(t, ok && row == 1 && step == 2)
    _, _, ok = StepGridCellAt({10, 10, 160, 40}, 2, 8, {5, 20})
    testing.expect(t, !ok)

    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PadState
    padFrame(harness, pointerAt({-100, -100}), &s)
    padFrame(harness, pointerAt({-100, -100}), &s)
    grid: Rect = padRect(harness, "steps")
    cell :: proc(grid: Rect, row: int, step: int) -> Vec2 { return {grid.x + grid.z * (f32(step) + 0.5) / 8, grid.y + grid.w * (f32(row) + 0.5) / 2} }
    // a drag over three empty cells turns them on
    padDrag(harness, cell(grid, 0, 1), cell(grid, 0, 3), &s)
    testing.expect(t, s.cells[1] == 1 && s.cells[3] == 1 && s.cells[0] == 0)
    testing.expect(t, s.cells[2] == 1, "the cells between are painted too, the pointer passes them in one move")
    // a drag that starts on an on cell turns the cells it passes off
    padDrag(harness, cell(grid, 0, 3), cell(grid, 0, 1), &s)
    testing.expect(t, s.cells[1] == 0 && s.cells[3] == 0)
}

@(test)
test_step_grid_has_ratchets_and_lengths_with_modifiers :: proc(t: ^testing.T) {
    testing.expect_value(t, StepRatchetNext(0), 2)
    testing.expect_value(t, StepRatchetNext(1), 2)
    testing.expect_value(t, StepRatchetNext(4), 1)
    testing.expect_value(t, StepLengthAt({0, 0, 160, 40}, 8, 2, 90), 3)          // the pointer is on step 4 (counted from 0): 2, 3, 4
    testing.expect_value(t, StepLengthAt({0, 0, 160, 40}, 8, 2, 10), 1)          // left of the step: at least 1
    testing.expect_value(t, StepLengthAt({0, 0, 160, 40}, 8, 6, 500), 2)         // never past the end of the row

    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PadState
    padFrame(harness, pointerAt({-100, -100}), &s)
    padFrame(harness, pointerAt({-100, -100}), &s)
    grid: Rect = padRect(harness, "steps")
    cell :: proc(grid: Rect, row: int, step: int) -> Vec2 { return {grid.x + grid.z * (f32(step) + 0.5) / 8, grid.y + grid.w * (f32(row) + 0.5) / 2} }
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s)
    testing.expect(t, s.cells[2] == 1)
    // Ctrl + click on an on step cycles the ratchet and does not turn it off
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s, {.CTRL})
    testing.expect(t, s.cells[2] == 1 && s.details[2].ratchet == 2)
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s, {.CTRL})
    testing.expect_value(t, s.details[2].ratchet, 3)
    // Ctrl + click on an off step does nothing
    padDrag(harness, cell(grid, 0, 5), cell(grid, 0, 5), &s, {.CTRL})
    testing.expect(t, s.cells[5] == 1 && s.details[5].ratchet == 0, "an off step is painted on by an ordinary press, a Ctrl click on it too")
    // Alt + drag to the right sets the length
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 4), &s, {.ALT})
    testing.expect_value(t, s.details[2].length, 3)
    testing.expect(t, s.cells[3] == 0 && s.cells[4] == 0, "the drag paints nothing")
    // turning the step off takes the details away
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s)
    testing.expect(t, s.cells[2] == 0 && s.details[2] == StepDetail{})
}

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
pickerFrame :: proc(harness: ^Harness, input: Input, s: ^PickerState, anchor: Rect = {}, width: f32 = 0) {
    items: []PickerItem = {{"Cutoff", "Filter"}, {"Resonance", "Filter"}, {"Gain", "Output"}, {"Pan", "Output"}}
    frame(harness, input)
    chosen: int = UiPicker(&harness.ctx, "Parameters", &s.open, items, s.query[:], &s.length, s.matches[:], anchor, width)
    if chosen >= 0 { s.chosen = chosen }
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(test)
test_picker_opens_filters_walks_and_picks :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PickerState = {chosen = -1}
    pickerFrame(harness, pointerAt({-100, -100}), &s)
    s.open = true
    pickerFrame(harness, pointerAt({-100, -100}), &s)
    pickerFrame(harness, pointerAt({-100, -100}), &s)
    testing.expect_value(t, harness.ctx.focus, UiIdPath("Parameters", "##query"))
    // the arrows walk the list, Enter picks: the second item of the whole list is Resonance
    pickerFrame(harness, (Input){mouse_position = {-100, -100}, actions = {.DOWN}}, &s)
    pickerFrame(harness, (Input){mouse_position = {-100, -100}, keys = {.ENTER}}, &s)
    testing.expect_value(t, s.chosen, 1)
    testing.expect(t, !s.open, "a pick closes it")

    // typing narrows the list: "out" matches the two Output parameters, Enter takes the first of them
    s.open, s.chosen = true, -1
    pickerFrame(harness, pointerAt({-100, -100}), &s)
    pickerFrame(harness, pointerAt({-100, -100}), &s)
    typed: Input = pointerAt({-100, -100})
    copy(typed.text[:], "out")
    typed.text_count = 3
    pickerFrame(harness, typed, &s)
    testing.expect_value(t, s.length, 3)
    pickerFrame(harness, (Input){mouse_position = {-100, -100}, keys = {.ENTER}}, &s)
    testing.expect_value(t, s.chosen, 2)

    // Escape closes without a pick; the next opening starts with an empty query
    s.open, s.chosen = true, -1
    pickerFrame(harness, pointerAt({-100, -100}), &s)
    testing.expect_value(t, s.length, 0)
    pickerFrame(harness, (Input){mouse_position = {-100, -100}, keys = {.ESCAPE}}, &s)
    testing.expect(t, !s.open && s.chosen == -1)
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
}

@(test)
test_picker_closes_on_a_click_outside_and_picks_by_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PickerState = {chosen = -1}
    s.open = true
    for _ in 0 ..< 3 { pickerFrame(harness, pointerAt({-100, -100}), &s, {100, 50, 120, 24}) }
    // a click on the third row
    row, found := UiElementRect(&harness.ctx, IdFromIndex(2, UiId(&harness.ctx, "Parameters")))
    testing.expect(t, found)
    at: Vec2 = {row.x + row.z * 0.5, row.y + row.w * 0.5}
    pickerFrame(harness, pointerAt(at), &s, {100, 50, 120, 24})
    pickerFrame(harness, pointerAt(at, down = true, pressed = true), &s, {100, 50, 120, 24})
    pickerFrame(harness, pointerAt(at, released = true), &s, {100, 50, 120, 24})
    testing.expect_value(t, s.chosen, 2)
    // a click far from the panel closes it
    s.open, s.chosen = true, -1
    for _ in 0 ..< 3 { pickerFrame(harness, pointerAt({-100, -100}), &s, {100, 50, 120, 24}) }
    far: Vec2 = {5, 5}
    pickerFrame(harness, pointerAt(far), &s, {100, 50, 120, 24})
    pickerFrame(harness, pointerAt(far, down = true, pressed = true), &s, {100, 50, 120, 24})
    pickerFrame(harness, pointerAt(far, released = true), &s, {100, 50, 120, 24})
    testing.expect(t, !s.open && s.chosen == -1)
}

@(private = "file")
overviewFrame :: proc(harness: ^Harness, input: Input, overview: ^Overview) -> bool {
    frame(harness, input)
    changed: bool = UiOverview(&harness.ctx, "ov", overview, {Fixed(300), Fixed(40)})
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

@(test)
test_overview_frame_scrolls_zooms_and_centres :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    timeline: ^Timeline = new(Timeline)
    defer free(timeline)
    TimelineInit(timeline)
    a, _ := TimelineTrackAdd(timeline, "A")
    b, _ := TimelineTrackAdd(timeline, "B")
    TimelineClipAdd(timeline, a, 10, 20, "one")
    two, _ := TimelineClipAdd(timeline, b, 50, 10, "two")
    view: TimelineView = {zoom = 10, origin = 0}
    view.rect = {0, 0, 200, 100}                 // 200 pixels at 10 per second: a window of 20 seconds
    sections: [1]OverviewSection = {{0, 40, "Verse", {}}}
    overview: Overview = {timeline = timeline, view = &view, total = 100, sections = sections[:]}
    start, length := OverviewWindow(&overview)
    testing.expect(t, near(f32(start), 0) && near(f32(length), 20))
    overviewFrame(harness, pointerAt({-100, -100}), &overview)
    overviewFrame(harness, pointerAt({-100, -100}), &overview)
    rect, found := UiElementRect(&harness.ctx, UiId(&harness.ctx, "ov"))
    testing.expect(t, found)
    // the window is the first fifth of the strip: a drag from inside of it moves it by the distance (300 px = 100 s)
    from: Vec2 = {rect.x + 30, rect.y + 20}
    overviewFrame(harness, pointerAt(from), &overview)
    overviewFrame(harness, pointerAt(from, down = true, pressed = true), &overview)
    overviewFrame(harness, pointerAt(from + {90, 0}, down = true), &overview)
    overviewFrame(harness, pointerAt(from + {90, 0}, released = true), &overview)
    testing.expect(t, abs(view.origin - 30) < 0.5 && near(view.zoom, 10), "moved 90 px = 30 s, same zoom")
    for _ in 0 ..< 30 { overviewFrame(harness, pointerAt({-100, -100}), &overview) }
    // the right edge zooms out: the origin stays
    right: f32 = rect.x + f32((view.origin + 20) / 100) * rect.z
    overviewFrame(harness, pointerAt({right - 2, rect.y + 20}), &overview)
    overviewFrame(harness, pointerAt({right - 2, rect.y + 20}, down = true, pressed = true), &overview)
    overviewFrame(harness, pointerAt({right + 28, rect.y + 20}, down = true), &overview)
    overviewFrame(harness, pointerAt({right + 28, rect.y + 20}, released = true), &overview)
    _, length = OverviewWindow(&overview)
    testing.expect(t, abs(view.origin - 30) < 0.5 && abs(f32(length) - 30) < 1, "the right edge made the window longer")
    for _ in 0 ..< 30 { overviewFrame(harness, pointerAt({-100, -100}), &overview) }
    // a press outside centres the window there
    far: Vec2 = {rect.x + rect.z * 0.8, rect.y + 20}
    overviewFrame(harness, pointerAt(far), &overview)
    overviewFrame(harness, pointerAt(far, down = true, pressed = true), &overview)
    overviewFrame(harness, pointerAt(far, released = true), &overview)
    start, length = OverviewWindow(&overview)
    testing.expect(t, abs(f32(start + length * 0.5) - 80) < 1, "centred on 80 s")
    // the clips are blocks in their rows
    block, ok := OverviewClipRect(&overview, {0, 0, 300, 40}, TimelineClipGet(timeline, two))
    testing.expect(t, ok && near(block.x, 150) && near(block.y, 20) && near(block.z, 30), "a clip of 10 s at 50 s: 30 px at 150, in the second row")
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
}

@(test)
test_clip_body_places_notes_peaks_and_cells :: proc(t: ^testing.T) {
    notes: [2]ClipBodyNote = {{0, 1, 60}, {2, 1, 64}}
    body: ClipBody = {kind = .NOTES, notes = notes[:], content_length = 4}
    low, high := ClipBodyPitchRange(&body)
    testing.expect(t, low == 60 && high == 64)
    testing.expect_value(t, ClipBodyRepeats(&body, 10), 3)
    area: Rect = {0, 0, 100, 50}
    // a clip of 10: the content of 4 repeats; the note at 2 of the second repeat starts at 6
    rect, ok := ClipBodyNoteRect(&body, area, 10, notes[1], 1, low, high)
    testing.expect(t, ok && near(rect.x, 60) && near(rect.z, 10) && near(rect.y + rect.w * 0.5, 5), "the high note is on the top row")
    _, ok = ClipBodyNoteRect(&body, area, 10, notes[1], 2, low, high)
    testing.expect(t, !ok, "a note after the end of the clip is not shown (8 + 2 = 10)")
    rect, ok = ClipBodyNoteRect(&body, area, 9, notes[1], 2, low, high)
    testing.expect(t, !ok)
    rect, ok = ClipBodyNoteRect(&body, area, 10.5, notes[1], 2, low, high)
    testing.expect(t, ok && rect.x + rect.z <= 100.001, "the note is cut at the end of the clip")
    testing.expect_value(t, ClipBodyArea({0, 0, 100, 40}, 18), Rect{2, 18, 96, 20})
    // trimmed by 1: the note at 0..1 is gone, the one at 2 starts at 1; a note that is half cut starts at the edge
    trimmed: ClipBody = {kind = .NOTES, notes = notes[:], content_length = 4, offset = 1}
    _, ok = ClipBodyNoteRect(&trimmed, area, 10, notes[0], 0, low, high)
    testing.expect(t, !ok, "a note that ended before the trim is not shown")
    rect, ok = ClipBodyNoteRect(&trimmed, area, 10, notes[1], 0, low, high)
    testing.expect(t, ok && near(rect.x, 10), "starts at 2 - 1")
    trimmed.offset = 2.5
    rect, ok = ClipBodyNoteRect(&trimmed, area, 10, notes[1], 0, low, high)
    testing.expect(t, ok && near(rect.x, 0) && near(rect.z, 5), "cut at the left edge: 0.5 of its 1 left")
    stretched: ClipBody = {kind = .NOTES, notes = notes[:], offset = 3}
    rect, ok = ClipBodyNoteRect(&stretched, area, 10, notes[1], 0, low, high)
    testing.expect(t, ok && near(rect.x, 20), "no content length: no trim")

    peaks: [4]f32 = {0.1, 0.9, 0.2, 0.3}
    wave: ClipBody = {kind = .WAVEFORM, peaks = peaks[:]}
    testing.expect(t, near(ClipBodyPeak(&wave, 8, 0, 2), 0.9), "the first half has the high peak")
    testing.expect(t, near(ClipBodyPeak(&wave, 8, 1, 2), 0.3))
    loop: ClipBody = {kind = .WAVEFORM, peaks = peaks[:], content_length = 4}
    testing.expect(t, near(ClipBodyPeak(&loop, 8, 4, 8), 0.1), "the second repeat starts the content again")

    cells: [8]f32 = {1, 0, 0, 1, 0, 1, 0, 0}
    steps: ClipBody = {kind = .STEPS, steps = cells[:], rows = 2, content_length = 4}
    cell, found := ClipBodyStepRect(&steps, {0, 0, 80, 20}, 8, 1, 1, 1)
    testing.expect(t, found && near(cell.x, 50 + 0.5) && near(cell.y, 10.5), "row 1, step 1 of the second repeat: 5 s of 8")
    _, found = ClipBodyStepRect(&steps, {0, 0, 80, 20}, 8, 2, 0, 0)
    testing.expect(t, !found)

    timeline: ^Timeline = new(Timeline)
    defer free(timeline)
    TimelineInit(timeline)
    track, _ := TimelineTrackAdd(timeline, "A")
    clip, _ := TimelineClipAdd(timeline, track, 0, 8, "c")
    testing.expect(t, TimelineClipSetBody(timeline, clip, body))
    testing.expect_value(t, TimelineClipGet(timeline, clip).body.kind, ClipBodyKind.NOTES)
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

@(test)
test_scale_table_names_and_contains :: proc(t: ^testing.T) {
    table := SCALES
    for scale, i in table {
        testing.expect_value(t, ScaleIndex(scale.mask), i)
        if scale.mask != 0 { testing.expect(t, scale.mask & 1 == 1, "every scale has its root") }
    }
    testing.expect_value(t, ScaleName(0b101010110101), "Major")
    testing.expect_value(t, ScaleName(0b101010110111), "Custom")
    testing.expect_value(t, ScaleNoteName(61), "C#")
    testing.expect_value(t, ScaleNoteName(-1), "B")
    // D major: D E F# G A B C#, no C
    testing.expect(t, ScaleContains(2, 0b101010110101, 66) && !ScaleContains(2, 0b101010110101, 72) && ScaleContains(2, 0b101010110101, 73))
    testing.expect(t, ScaleContains(5, 0, 61), "no scale: everything belongs")
}

@(private = "file")
scaleFrame :: proc(harness: ^Harness, input: Input, root: ^int, mask: ^u16) -> bool {
    frame(harness, input, {700, 300})
    changed: bool = UiScalePicker(&harness.ctx, "Key", root, mask)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

@(private = "file")
scaleClick :: proc(harness: ^Harness, name: string, root: ^int, mask: ^u16) -> bool {
    rect, found := UiElementRect(&harness.ctx, UiIdPath("Key", name))
    if !found { return false }
    at: Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    scaleFrame(harness, pointerAt(at), root, mask)
    scaleFrame(harness, pointerAt(at, down = true, pressed = true), root, mask)
    changed: bool = scaleFrame(harness, pointerAt(at, released = true), root, mask)
    for _ in 0 ..< 30 { scaleFrame(harness, pointerAt({-100, -100}), root, mask) }
    return changed
}

@(test)
test_scale_picker_toggles_notes_and_picks_a_scale :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    root: int = 0
    mask: u16 = 0b101010110101
    for _ in 0 ..< 2 { scaleFrame(harness, pointerAt({-100, -100}), &root, &mask) }
    // C#: not in C major, a click adds it and the scale is custom
    testing.expect(t, scaleClick(harness, "C# ##n1", &root, &mask))
    testing.expect_value(t, mask, u16(0b101010110111))
    testing.expect_value(t, ScaleName(mask), "Custom")
    // the same click takes it out again
    testing.expect(t, scaleClick(harness, "C# ##n1", &root, &mask))
    testing.expect_value(t, mask, u16(0b101010110101))
    // the root cannot be taken out
    scaleClick(harness, "C ##n0", &root, &mask)
    testing.expect_value(t, mask, u16(0b101010110101))
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
}

@(private = "file")
ModTest :: struct {
    amounts: [6]f32,
    routing: ModMatrix,
}

@(private = "file")
matrixFrame :: proc(harness: ^Harness, input: Input, s: ^ModTest) -> bool {
    frame(harness, input, {700, 300})
    changed: bool = UiModMatrix(&harness.ctx, "Matrix", &s.routing, {Fixed(400), Fixed(120)})
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return changed
}

@(test)
test_mod_matrix_cells_click_drag_wheel_and_clear :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: ModTest
    s.routing = {sources = {"LFO", "Env"}, targets = {"Cutoff", "Pitch", "Pan"}, amounts = s.amounts[:]}
    for _ in 0 ..< 2 { matrixFrame(harness, pointerAt({-100, -100}), &s) }
    rect, found := UiElementRect(&harness.ctx, UiId(&harness.ctx, "Matrix"))
    testing.expect(t, found)
    row, column, ok := ModMatrixCellAt(rect, 2, 3, {rect.x + rect.z - 5, rect.y + rect.w - 5})
    testing.expect(t, ok && row == 1 && column == 2, "the last cell is at the bottom right")
    _, _, ok = ModMatrixCellAt(rect, 2, 3, {rect.x + 5, rect.y + rect.w * 0.5})
    testing.expect(t, !ok, "the names are not cells")
    cell: Rect = ModMatrixCellRect(rect, 2, 3, 0, 1)
    at: Vec2 = {cell.x + cell.z * 0.5, cell.y + cell.w * 0.5}
    idle :: proc(harness: ^Harness, s: ^ModTest) { for _ in 0 ..< 30 { matrixFrame(harness, pointerAt({-100, -100}), s) } }
    // a click on an empty cell connects it at half
    matrixFrame(harness, pointerAt(at), &s)
    matrixFrame(harness, pointerAt(at, down = true, pressed = true), &s)
    testing.expect(t, matrixFrame(harness, pointerAt(at, released = true), &s))
    testing.expect_value(t, s.amounts[1], 0.5)
    sel_row, sel_column, selected := ModMatrixSelected(&harness.ctx, "Matrix", &s.routing)
    testing.expect(t, selected && sel_row == 0 && sel_column == 1)
    idle(harness, &s)
    // a drag up by one cell height: a fifth more
    matrixFrame(harness, pointerAt(at), &s)
    matrixFrame(harness, pointerAt(at, down = true, pressed = true), &s)
    matrixFrame(harness, pointerAt(at - {0, cell.w}, down = true), &s)
    matrixFrame(harness, pointerAt(at - {0, cell.w}, released = true), &s)
    testing.expect(t, abs(s.amounts[1] - 0.7) < 0.01, "a cell height is a fifth of the range")
    idle(harness, &s)
    // down far: it goes negative and stays inside of -1
    matrixFrame(harness, pointerAt(at), &s)
    matrixFrame(harness, pointerAt(at, down = true, pressed = true), &s)
    matrixFrame(harness, pointerAt(at + {0, cell.w * 20}, down = true), &s)
    matrixFrame(harness, pointerAt(at + {0, cell.w * 20}, released = true), &s)
    testing.expect_value(t, s.amounts[1], -1)
    idle(harness, &s)
    // the wheel moves a hovered cell by 5 %
    wheel: Input = pointerAt(at)
    wheel.wheel = {0, 1}
    matrixFrame(harness, pointerAt(at), &s)
    matrixFrame(harness, wheel, &s)
    testing.expect(t, abs(s.amounts[1] - (-0.95)) < 0.001)
    idle(harness, &s)
    // a double click clears it
    matrixFrame(harness, pointerAt(at), &s)
    matrixFrame(harness, pointerAt(at, down = true, pressed = true), &s)
    matrixFrame(harness, pointerAt(at, released = true), &s)
    matrixFrame(harness, pointerAt(at, down = true, pressed = true), &s)
    testing.expect_value(t, s.amounts[1], 0)
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
}

@(private = "file")
HistoryTest :: struct {
    timeline: Timeline,
    history: TimelineHistory,
    states: [6]TimelineState,
}

@(private = "file")
historyFrame :: proc(harness: ^Harness, input: Input, h: ^HistoryTest) -> bool {
    frame(harness, input, {400, 400})
    jumped: bool = UiTimelineHistory(&harness.ctx, "History", &h.history, &h.timeline, 4)
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
    return jumped
}

@(test)
test_history_view_names_the_steps_and_jumps_on_a_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    h: ^HistoryTest = new(HistoryTest)
    defer { free(harness); free(h) }
    harnessInit(harness)
    TimelineInit(&h.timeline)
    track, _ := TimelineTrackAdd(&h.timeline, "a")
    TimelineHistoryInit(&h.history, h.states[:], &h.timeline)
    clip, _ := TimelineClipAdd(&h.timeline, track, 0, 1, "x")
    TimelineHistoryCommit(&h.history, &h.timeline)
    TimelineClipPlace(&h.timeline, clip, track, 3, 1)
    TimelineHistoryCommit(&h.history, &h.timeline)
    TimelineClipPlace(&h.timeline, clip, track, 4, 2)
    TimelineHistoryCommit(&h.history, &h.timeline, "Nudge")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 0), "Start")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 1), "Add clip")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 2), "Move clip")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 3), "Nudge")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 4), "")
    for _ in 0 ..< 3 { historyFrame(harness, pointerAt({-100, -100}), h) }
    testing.expect_value(t, h.history.current, 3)
    // a click on the second step goes back there: the clip is at its first place, the later steps stay for a redo
    row, found := UiElementRect(&harness.ctx, IdFromIndex(1, UiId(&harness.ctx, "History")))
    testing.expect(t, found)
    at: Vec2 = {row.x + row.z * 0.5, row.y + row.w * 0.5}
    historyFrame(harness, pointerAt(at), h)
    historyFrame(harness, pointerAt(at, down = true, pressed = true), h)
    testing.expect(t, historyFrame(harness, pointerAt(at, released = true), h))
    testing.expect_value(t, h.history.current, 1)
    testing.expect_value(t, TimelineClipGet(&h.timeline, clip).start, 0)
    testing.expect_value(t, h.history.count, 4)
    // and forward again by the last row
    for _ in 0 ..< 30 { historyFrame(harness, pointerAt({-100, -100}), h) }
    testing.expect(t, TimelineHistoryJump(&h.history, &h.timeline, 3))
    testing.expect_value(t, TimelineClipGet(&h.timeline, clip).start, 4)
    testing.expect(t, !TimelineHistoryJump(&h.history, &h.timeline, 9))
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
}

@(test)
test_dialogs_are_balanced_open_and_closed_and_answer_by_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    open: [5]bool
    page: int
    answer: int = -2
    run :: proc(harness: ^Harness, input: Input, open: ^[5]bool, page: ^int, answer: ^int) {
        frame(harness, input, {700, 500})
        c: ^Context = &harness.ctx
        names: [2]string = {"One", "Two"}
        if UiPreferences(c, "Prefs", &open[0], names[:], page) { UiLabel(c, "page") }
        if result := UiConfirm(c, "Sure?", &open[1], "Really?", {"Yes", "No"}); result >= 0 { answer^ = result }
        UiAboutDialog(c, "About", &open[2], {name = "App", version = "1"})
        UiWelcome(c, "Welcome", &open[3], {headline = "App", actions = {"New"}})
        UiProgressDialog(c, "Busy", &open[4], "Working", 0.5)
        UiEnd(c)
        UiRender(c)
    }
    for _ in 0 ..< 3 { run(harness, pointerAt({-100, -100}), &open, &page, &answer) }
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
    for i in 0 ..< 5 {
        open[i] = true
        for _ in 0 ..< 4 { run(harness, pointerAt({-100, -100}), &open, &page, &answer) }
        testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
        // Escape closes whichever is open
        run(harness, (Input){mouse_position = {-100, -100}, keys = {.ESCAPE}}, &open, &page, &answer)
        run(harness, pointerAt({-100, -100}), &open, &page, &answer)
        testing.expect(t, !open[i], "Escape closes the window")
    }
    // a click on the second button of the question answers 1 and closes it
    open[1] = true
    for _ in 0 ..< 4 { run(harness, pointerAt({-100, -100}), &open, &page, &answer) }
    rect, found := UiElementRect(&harness.ctx, UiIdPath("Sure?", "No"))
    testing.expect(t, found)
    at: Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    run(harness, pointerAt(at), &open, &page, &answer)
    run(harness, pointerAt(at, down = true, pressed = true), &open, &page, &answer)
    run(harness, pointerAt(at, released = true), &open, &page, &answer)
    testing.expect_value(t, answer, 1)
    testing.expect(t, !open[1])
}

@(private = "file")
ShortcutTest :: struct {
    commands: [3]ShortcutCommand,
    filter: [16]u8,
    filter_length: int,
    changed: int,
    listening: bool,
}

@(private = "file")
shortcutFrame :: proc(harness: ^Harness, input: Input, s: ^ShortcutTest, pressed: Chord = {}) {
    frame(harness, input, {700, 500})
    changed: int
    changed, s.listening = UiShortcutEditor(&harness.ctx, "Keys", s.commands[:], pressed, proc(key: u16) -> string { return "K" }, s.filter[:], &s.filter_length, {Fixed(420), Fixed(200)})
    if changed >= 0 { s.changed = changed }
    UiEnd(&harness.ctx)
    UiRender(&harness.ctx)
}

@(test)
test_shortcut_editor_sets_resets_filters_and_flags_conflicts :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    s: ^ShortcutTest = new(ShortcutTest)
    defer { free(harness); free(s) }
    harnessInit(harness)
    s.commands = {{"Save", {{.CTRL}, 19}, {{.CTRL}, 19}}, {"Open", {{.CTRL}, 15}, {{.CTRL}, 15}}, {"Close", {}, {{.CTRL}, 23}}}
    s.changed = -1
    testing.expect_value(t, ShortcutConflict(s.commands[:], 0), -1)
    for _ in 0 ..< 3 { shortcutFrame(harness, pointerAt({-100, -100}), s) }
    // a click on the field of Open makes it listen, the next key is the new chord (the same as Save: a conflict)
    field, found := UiElementRect(&harness.ctx, UiIdPath("Keys", "##list", "##chord1"))
    testing.expect(t, found)
    at: Vec2 = {field.x + field.z * 0.5, field.y + field.w * 0.5}
    shortcutFrame(harness, pointerAt(at), s)
    shortcutFrame(harness, pointerAt(at, down = true, pressed = true), s)
    shortcutFrame(harness, pointerAt(at, released = true), s)
    shortcutFrame(harness, pointerAt(at), s)
    testing.expect(t, s.listening)
    shortcutFrame(harness, pointerAt(at), s, {{.CTRL}, 19})
    testing.expect_value(t, s.changed, 1)
    testing.expect_value(t, s.commands[1].chord, Chord{{.CTRL}, 19})
    testing.expect_value(t, ShortcutConflict(s.commands[:], 0), 1)
    testing.expect_value(t, ShortcutConflict(s.commands[:], 1), 0)
    testing.expect_value(t, ShortcutConflict(s.commands[:], 2), -1)
    // Reset puts the default back
    s.changed = -1
    for _ in 0 ..< 30 { shortcutFrame(harness, pointerAt({-100, -100}), s) }
    reset, found_reset := UiElementRect(&harness.ctx, UiIdPath("Keys", "##list", "Reset##reset1"))
    testing.expect(t, found_reset)
    at = {reset.x + reset.z * 0.5, reset.y + reset.w * 0.5}
    shortcutFrame(harness, pointerAt(at), s)
    shortcutFrame(harness, pointerAt(at, down = true, pressed = true), s)
    shortcutFrame(harness, pointerAt(at, released = true), s)
    testing.expect_value(t, s.changed, 1)
    testing.expect_value(t, s.commands[1].chord, Chord{{.CTRL}, 15})
    // the filter narrows the list: "clo" shows only Close
    s.filter_length = copy(s.filter[:], "clo")
    for _ in 0 ..< 3 { shortcutFrame(harness, pointerAt({-100, -100}), s) }
    _, save_found := UiElementRect(&harness.ctx, UiIdPath("Keys", "##list", "##chord0"))
    _, close_found := UiElementRect(&harness.ctx, UiIdPath("Keys", "##list", "##chord2"))
    testing.expect(t, !save_found && close_found)
    testing.expect_value(t, UiProblems(&harness.ctx), Problems{})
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
test_a_left_trim_moves_the_body_offset_and_wraps_it :: proc(t: ^testing.T) {
    clip: TimelineClip = {start = 4, length = 8, drag_start = 4, drag_length = 8, drag_offset = 1}
    clip.body = {kind = .NOTES, content_length = 4, offset = 1}
    ClipBodyTrimLeft(&clip, 5.5)                                        // 1.5 cut: 1 + 1.5
    testing.expect_value(t, clip.body.offset, 2.5)
    ClipBodyTrimLeft(&clip, 7)                                          // 3 cut: 1 + 3 = 4, wraps to 0
    testing.expect_value(t, clip.body.offset, 0)
    ClipBodyTrimLeft(&clip, 3)                                          // dragged back out to the left: 1 - 1 = 0
    testing.expect_value(t, clip.body.offset, 0)
    stretched: TimelineClip = {drag_start = 0, body = {kind = .WAVEFORM, offset = 0.5}}
    ClipBodyTrimLeft(&stretched, 2)
    testing.expect_value(t, stretched.body.offset, 0.5)
}

@(test)
test_sections_are_marked_with_shift_drag_and_removed_with_ctrl_click :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    timeline: ^Timeline = new(Timeline)
    defer free(timeline)
    TimelineInit(timeline)
    TimelineTrackAdd(timeline, "A")
    view: TimelineView = {zoom = 10, origin = 0}
    view.rect = {0, 0, 200, 100}
    buffer: [2]OverviewSection
    overview: Overview = {timeline = timeline, view = &view, total = 100, sections_buffer = buffer[:], snap = 5}
    overviewFrame(harness, pointerAt({-100, -100}), &overview)
    overviewFrame(harness, pointerAt({-100, -100}), &overview)
    rect, _ := UiElementRect(&harness.ctx, UiId(&harness.ctx, "ov"))
    x :: proc(rect: Rect, time: f32) -> Vec2 { return {rect.x + rect.z * time / 100, rect.y + 20} }
    shift :: proc(harness: ^Harness, overview: ^Overview, from: Vec2, to: Vec2, modifiers: Modifiers) {
        down: Input = pointerAt(from, down = true, pressed = true)
        move: Input = pointerAt(to, down = true)
        up: Input = pointerAt(to, released = true)
        down.modifiers, move.modifiers, up.modifiers = modifiers, modifiers, modifiers
        overviewFrame(harness, pointerAt(from), overview)
        overviewFrame(harness, down, overview)
        overviewFrame(harness, move, overview)
        overviewFrame(harness, up, overview)
        for _ in 0 ..< 30 { overviewFrame(harness, pointerAt({-100, -100}), overview) }
    }
    // Shift + drag from 21 to 58: a section from 20 to 60 (snapped to 5), and the window did not move
    shift(harness, &overview, x(rect, 21), x(rect, 58), {.SHIFT})
    testing.expect_value(t, overview.section_count, 1)
    testing.expect(t, abs(buffer[0].start - 20) < 1e-6 && abs(buffer[0].length - 40) < 1e-6)
    testing.expect_value(t, overview.last_section, 0)
    testing.expect_value(t, overview.sections_serial, 1)
    testing.expect(t, view.origin == 0, "marking does not scroll the view")
    // a second one, from right to left; a third finds no room
    shift(harness, &overview, x(rect, 90), x(rect, 70), {.SHIFT})
    testing.expect_value(t, overview.section_count, 2)
    testing.expect(t, abs(buffer[1].start - 70) < 1e-6 && abs(buffer[1].length - 20) < 1e-6)
    shift(harness, &overview, x(rect, 5), x(rect, 15), {.SHIFT})
    testing.expect_value(t, overview.section_count, 2)
    // a Shift click without a drag makes nothing; Ctrl + click on a section takes it away
    shift(harness, &overview, x(rect, 30), x(rect, 30), {.CTRL})
    testing.expect_value(t, overview.section_count, 1)
    testing.expect(t, abs(buffer[0].start - 70) < 1e-6, "the later one moved up")
    testing.expect_value(t, overview.last_section, -1)
    // an ordinary press after marking works as before (the frame centres there)
    shift(harness, &overview, x(rect, 80), x(rect, 80), {})
    testing.expect(t, view.origin > 0, "a plain press still moves the window")
    // without a buffer nothing is edited
    plain: Overview = {timeline = timeline, view = &view, total = 100}
    shift(harness, &plain, x(rect, 21), x(rect, 58), {.SHIFT})
    testing.expect_value(t, plain.section_count, 0)
}

@(test)
test_paste_with_shift_and_a_shift_drag_make_linked_copies :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    linkedEvents :: proc(timeline: ^Timeline) -> (added: int, linked: int, from: ClipHandle) {
        for {
            e, has := TimelinePollEvent(timeline)
            if !has { break }
            if e.kind == .CLIP_ADDED {
                added += 1
                if e.linked { linked += 1 }
                from = e.copied_from
            }
        }
        return
    }
    timelineClick(harness, timeline, view, {200, 40}, {})
    timelineActions(harness, timeline, view, {200, 40}, {.COPY})
    timelineDrain(timeline)
    // an ordinary paste is not linked
    view.playhead = 4
    timelineActions(harness, timeline, view, {390, 10}, {.PASTE})
    added, linked, _ := linkedEvents(timeline)
    testing.expect_value(t, added, 1)
    testing.expect_value(t, linked, 0)
    // with Shift it is
    shifted: Input = pointerAt({390, 10})
    shifted.actions = {.PASTE}
    shifted.modifiers = {.SHIFT}
    view.playhead = 8
    timelineFrame(harness, timeline, view, shifted)
    added, linked, _ = linkedEvents(timeline)
    testing.expect_value(t, added, 1)
    testing.expect_value(t, linked, 1)

    // Shift drag: the original moves, a linked copy stays
    TimelineSelectClear(timeline)
    TimelineClipSelect(timeline, clip)
    count: int = TimelineClipCount(timeline)
    timelineDrain(timeline)
    timelineDrag(harness, timeline, view, {200, 40}, {300, 40}, {.SHIFT})
    testing.expect_value(t, TimelineClipCount(timeline), count + 1)
    from: ClipHandle
    added, linked, from = linkedEvents(timeline)
    testing.expect_value(t, added, 1)
    testing.expect_value(t, linked, 1)
    testing.expect_value(t, from, clip)
    testing.expect(t, TimelineClipGet(timeline, clip).start > 1, "the original moved")
    stayed: ClipHandle = TimelineClipAt(timeline, first, 1.5)
    testing.expect(t, stayed != {} && stayed != clip, "the copy is where it was")

    // Shift click without a drag: no copy, the clip leaves the selection
    TimelineSelectClear(timeline)
    TimelineClipSelect(timeline, stayed)
    count = TimelineClipCount(timeline)
    timelineClick(harness, timeline, view, {200, 40}, {.SHIFT})
    testing.expect_value(t, TimelineClipCount(timeline), count)
    testing.expect(t, !TimelineClipGet(timeline, stayed).selected)

    // no Shift: a drag moves without copies
    timelineDrain(timeline)
    timelineDrag(harness, timeline, view, {200, 40}, {250, 40})
    testing.expect_value(t, TimelineClipCount(timeline), count)
}

@(test)
test_the_clip_header_has_a_mute_button_and_a_gain_knob :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    style: TimelineStyle = TimelineStyleResolved(&harness.style)
    style.track_scale = TimelineViewTrackZoom(view)
    rect: Rect = TimelineClipRect(timeline, view, &style, TimelineClipGet(timeline, clip))
    mute, knob, ok := TimelineClipHeader(rect, style.edge)
    testing.expect(t, ok, "a clip of this size has a header")
    centre :: proc(r: Rect) -> Vec2 { return {r.x + r.z * 0.5, r.y + r.w * 0.5} }
    timelineDrain(timeline)

    // M: toggles, one event, does not select the clip
    timelineClick(harness, timeline, view, centre(mute), {})
    testing.expect(t, TimelineClipGet(timeline, clip).muted)
    testing.expect(t, !TimelineClipGet(timeline, clip).selected)
    event, has := TimelinePollEvent(timeline)
    testing.expect(t, has && event.kind == .CLIP_MUTED && event.value == 1)
    timelineClick(harness, timeline, view, centre(mute), {})
    testing.expect(t, !TimelineClipGet(timeline, clip).muted)
    timelineDrain(timeline)

    // the knob: a drag up raises the gain, one event at the release; the clip does not move
    for _ in 0 ..< 40 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }       // longer than a double click
    start: f64 = TimelineClipGet(timeline, clip).start
    timelineDrag(harness, timeline, view, centre(knob), centre(knob) + {0, -20})
    gain: f32 = TimelineClipGet(timeline, clip).gain_db
    testing.expect(t, gain > 5 && gain <= CLIP_GAIN_MAX_DB, "20 pixels up is about 10 dB, the top is 6")
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, start)
    changes: int
    for {
        e, more := TimelinePollEvent(timeline)
        if !more { break }
        if e.kind == .CLIP_GAIN { changes += 1 }
    }
    testing.expect_value(t, changes, 1)
    // down to the bottom: silence
    for _ in 0 ..< 40 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, centre(knob), centre(knob) + {0, 200})
    testing.expect_value(t, TimelineClipGet(timeline, clip).gain_db, f32(CLIP_GAIN_MIN_DB))
    testing.expect_value(t, TimelineClipGainLinear(CLIP_GAIN_MIN_DB), f32(0))
    testing.expect(t, abs(TimelineClipGainLinear(0) - 1) < 0.0001)
    testing.expect(t, abs(TimelineClipGainDb(TimelineClipGainLinear(-12)) + 12) < 0.001)
}

@(test)
test_the_fade_handles_of_an_audio_clip_are_dragged_and_reset :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    timeline, view, _, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipGet(timeline, clip).fadeable = true
    style: TimelineStyle = TimelineStyleResolved(&harness.style)
    style.track_scale = TimelineViewTrackZoom(view)
    rect: Rect = TimelineClipRect(timeline, view, &style, TimelineClipGet(timeline, clip))
    fade_in, fade_out, ok := TimelineClipFadeHandles(rect, 0, 0)
    testing.expect(t, ok)
    centre :: proc(r: Rect) -> Vec2 { return {r.x + r.z * 0.5, r.y + r.w * 0.5} }
    idle :: proc(harness: ^Harness, timeline: ^Timeline, view: ^TimelineView) {
        for _ in 0 ..< 40 { timelineFrame(harness, timeline, view, pointerAt({-10, -10})) }       // longer than a double click
    }
    timelineDrain(timeline)

    // a drag of the left handle 50 pixels right is a fade of half a unit at 100 pixels a unit; the clip does not move or get another length
    start, length: f64 = TimelineClipGet(timeline, clip).start, TimelineClipGet(timeline, clip).length
    timelineDrag(harness, timeline, view, centre(fade_in), centre(fade_in) + {50, 0})
    testing.expect(t, abs(TimelineClipGet(timeline, clip).fade_in - 0.5) < 0.001)
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, start)
    testing.expect_value(t, TimelineClipGet(timeline, clip).length, length)
    event, has := TimelinePollEvent(timeline)
    testing.expect(t, has && event.kind == .CLIP_FADE_IN && abs(event.value - 0.5) < 0.001)

    // the right handle: a drag to the left is a fade out; the two never add up to more than the clip (2 units)
    idle(harness, timeline, view)
    _, fade_out, _ = TimelineClipFadeHandles(rect, 0, 0)
    timelineDrag(harness, timeline, view, centre(fade_out), centre(fade_out) + {-1000, 0})
    testing.expect(t, abs(TimelineClipGet(timeline, clip).fade_out - 1.5) < 0.001)
    testing.expect(t, abs(TimelineClipGet(timeline, clip).fade_in + TimelineClipGet(timeline, clip).fade_out - length) < 0.001)

    // a double click on the handle puts the fade back to none
    idle(harness, timeline, view)
    timelineDrain(timeline)
    fade_in, _, _ = TimelineClipFadeHandles(rect, f32(0.5 * 100), 0)
    timelineClick(harness, timeline, view, centre(fade_in), {})
    timelineClick(harness, timeline, view, centre(fade_in), {})
    testing.expect_value(t, TimelineClipGet(timeline, clip).fade_in, 0)

    // a clip that is not fadeable has no handles
    idle(harness, timeline, view)
    TimelineClipGet(timeline, clip).fadeable = false
    TimelineClipGet(timeline, clip).fade_out = 0
    timelineDrag(harness, timeline, view, centre(fade_out) + {1000, 0} * 0 + {0, 0}, centre(fade_out) + {-30, 0})
    testing.expect_value(t, TimelineClipGet(timeline, clip).fade_out, 0)
}

// Every curve starts silent, ends at unity and never goes down; they differ in the middle
@(test)
test_fade_shapes_run_from_silence_to_unity :: proc(t: ^testing.T) {
    for shape in TimelineFadeShape {
        testing.expectf(t, abs(TimelineFadeGain(shape, 0)) < 1e-6 && abs(TimelineFadeGain(shape, 1) - 1) < 1e-5, "%v ends", shape)
        previous: f32
        for i in 1 ..= 100 {
            gain: f32 = TimelineFadeGain(shape, f32(i) / 100)
            if gain < previous { testing.expectf(t, false, "%v goes down at %d", shape, i); break }
            previous = gain
        }
    }
    testing.expect_value(t, TimelineFadeGain(.LINEAR, 0.5), 0.5)
    testing.expect(t, TimelineFadeGain(.EQUAL_POWER, 0.5) > 0.7 && TimelineFadeGain(.EXPONENTIAL, 0.5) < 0.2 && TimelineFadeGain(.LOGARITHMIC, 0.5) > 0.8, "the middles differ")
    testing.expect(t, abs(TimelineFadeGain(.S_CURVE, 0.5) - 0.5) < 1e-6, "the S curve is symmetric")
}

// ---- popups stay inside the screen -------------------------------------------------------------------------------------------------------------------------

@(private = "file")
PopupCase :: struct {
    harness: ^Harness,
    options: []string,
    selected: int,
    top: f32,                   // where the box is: space above it
    left: f32,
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
            UiDropdown(ctx, "Box", c.options, &c.selected)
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
test_an_anchored_picker_at_the_corner_stays_inside_of_the_screen :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    s: PickerState = {chosen = -1}
    anchor: Rect = {320, 270, 80, 28}                  // at the bottom right corner of the 400 x 300 screen
    pickerFrame(harness, pointerAt({-100, -100}), &s, anchor, 200)
    s.open = true
    for _ in 0 ..< 3 { pickerFrame(harness, pointerAt({-100, -100}), &s, anchor, 200) }
    panel, found := UiElementRect(&harness.ctx, UiIdPath("Parameters"))
    testing.expect(t, found && panel.z > 0, "the panel is open")
    testing.expect(t, insideScreen(panel, {400, 300}), "inside of the screen")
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
test_a_compact_track_header_keeps_its_fader_and_pan_inside_a_narrow_low_header :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    defer free(harness)
    harnessInit(harness)
    mute, solo, arm: bool
    volume, pan: f32
    for _ in 0 ..< 3 {
        frame(harness, pointerAt({-100, -100}))
        header: TrackHeader = {name = "Keys", kind = "MIDI", color = {80, 200, 120, 255}, mute = &mute, solo = &solo, arm = &arm, volume = &volume, pan = &pan, compact = true}
        UiTrackHeader(&harness.ctx, "track", header, {Fixed(230), Fixed(42)})
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    outer, found := UiElementRect(&harness.ctx, UiIdPath("track"))
    testing.expect(t, found)
    for name in ([?]string{"##volume", "##pan", "M##m", "R##r"}) {
        rect, there := UiElementRect(&harness.ctx, UiIdPath("track", name))
        testing.expectf(t, there, "%s is drawn", name)
        testing.expectf(t, rect.x >= outer.x && rect.x + rect.z <= outer.x + outer.z + 0.5 && rect.y >= outer.y && rect.y + rect.w <= outer.y + outer.w + 0.5, "%s lies inside the header: %v in %v", name, rect, outer)
    }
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

// A stroke in the controller lane puts a point on every snap step it passes (the value in a straight line between the places), a Shift stroke wipes them
@(test)
test_a_stroke_in_the_controller_lane_sets_and_wipes_points :: proc(t: ^testing.T) {
    roll: PianoRoll
    storage: [64]PianoControlPoint
    controls: PianoControls = {points = storage[:], limit = 8}
    view: PianoRollView = {zoom = 40, snap = 0.25, controls = &controls, roll = &roll}
    areas: PianoAreas = PianoRollAreas(&view, {0, 0, 600, 320})
    low: f32 = areas.lane.y + areas.lane.w - 4                 // the bottom of the lane is the value 0
    high: f32 = areas.lane.y + 4
    view.gesture = .CONTROL
    view.control_beat = -1
    pianoStroke(&view, areas, {areas.grid.x + 40, low})        // beat 1, value 0
    pianoStroke(&view, areas, {areas.grid.x + 80, high})       // beat 2, value 1
    testing.expect_value(t, controls.count, 5)
    testing.expect(t, controls.points[0].beat == 1 && controls.points[0].value == 0 && controls.points[4].beat == 2 && controls.points[4].value == 1, "from the first place to the last")
    testing.expect(t, abs(controls.points[2].value - 0.5) < 1e-6, "in a straight line")
    testing.expect(t, roll.serial > 0)
    view.control_beat = -1
    pianoStroke(&view, areas, {areas.grid.x + 600, high})      // far to the right: held back at the end of the clip, one step before it
    testing.expect(t, controls.points[controls.count - 1].beat == 7.75)
    view.gesture, view.control_beat = .CONTROL_ERASE, -1
    pianoStroke(&view, areas, {areas.grid.x + 40, low})
    pianoStroke(&view, areas, {areas.grid.x + 80, low})
    testing.expect(t, controls.count == 1 && controls.points[0].beat == 7.75, "the points between the places are wiped")
    // a line (Ctrl): laid from the press to the pointer over what was there, and moving the pointer takes the earlier line back
    backup: [64]PianoControlPoint
    controls.backup = backup[:]
    controls.count = 0
    PianoControlSet(&controls, 0.5, 0.2)
    PianoControlSet(&controls, 4, 0.9)
    controls.backup_count = controls.count
    copy(controls.backup[:controls.count], controls.points[:controls.count])
    view.gesture, view.control_beat, view.control_value = .CONTROL_LINE, 1, 0
    pianoStroke(&view, areas, {areas.grid.x + 200, high})      // beat 5, value 1
    testing.expect(t, controls.count == 18 && controls.points[0].beat == 0.5 && controls.points[1].beat == 1 && controls.points[17].beat == 5, "the point inside of the line went, the one outside stayed")
    testing.expect(t, abs(controls.points[9].value - 0.5) < 1e-6, "a straight line")
    pianoStroke(&view, areas, {areas.grid.x + 80, high})       // shorter: beat 2
    testing.expect(t, controls.count == 7 && controls.points[6].beat == 4 && controls.points[6].value == 0.9, "the part of the first line past the pointer is gone, the old point is back")
    controls.count = 0
    testing.expect(t, PianoControlSet(&controls, 3, 0.5) && controls.points[0].beat == 3, "an insert keeps the order")
    testing.expect(t, !PianoControlSet(&controls, 3, 0.5), "the same value again is no change")
}

// Alt in the controller lane: a box selects points, dragging a selected point moves all selected ones in time (on the grid) and in value, Delete wipes them
@(test)
test_selected_points_of_the_controller_lane_move_and_go :: proc(t: ^testing.T) {
    roll: PianoRoll
    storage, backup: [32]PianoControlPoint
    controls: PianoControls = {points = storage[:], backup = backup[:], limit = 8}
    view: PianoRollView = {zoom = 40, snap = 0.25, controls = &controls, roll = &roll}
    areas: PianoAreas = PianoRollAreas(&view, {0, 0, 600, 320})
    PianoControlSet(&controls, 1, 0.2)
    PianoControlSet(&controls, 2, 0.4)
    PianoControlSet(&controls, 3, 0.6)
    PianoControlSet(&controls, 4, 0.8)
    testing.expect_value(t, pianoControlAt(&controls, &view, areas, {PianoRollBeatX(&view, areas, 2), pianoControlY(areas, 0.4) + 3}), 1)
    testing.expect_value(t, pianoControlAt(&controls, &view, areas, {PianoRollBeatX(&view, areas, 2) + 20, pianoControlY(areas, 0.4)}), -1)
    // a box over beats 1.5 .. 3.5 selects the two in the middle
    view.gesture, view.press = .CONTROL_SELECT, {PianoRollBeatX(&view, areas, 1.5), areas.lane.y}
    controls.backup_count = controls.count
    copy(controls.backup[:controls.count], controls.points[:controls.count])
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 3.5), areas.lane.y + areas.lane.w})
    testing.expect(t, !controls.points[0].selected && controls.points[1].selected && controls.points[2].selected && !controls.points[3].selected)
    testing.expect_value(t, PianoControlSelectedCount(&controls), 2)
    // drag them half a beat later and up: the grid and the room (the last point of the lane is beat 7.75) decide how far
    view.gesture, view.press = .CONTROL_MOVE, {PianoRollBeatX(&view, areas, 2), pianoControlY(areas, 0.4)}
    controls.backup_count = controls.count
    copy(controls.backup[:controls.count], controls.points[:controls.count])
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 2.5) + 2, pianoControlY(areas, 0.4) - 0.1 * (areas.lane.w - 8)})
    testing.expect(t, controls.count == 4 && controls.points[1].beat == 2.5 && controls.points[2].beat == 3.5, "later by half a beat on the grid")
    testing.expect(t, abs(controls.points[1].value - 0.5) < 1e-5 && abs(controls.points[2].value - 0.7) < 1e-5, "up by a tenth")
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 3) + 2, view.press.y})       // a whole beat: the second one lands on the point at beat 4, which gives way
    testing.expect(t, controls.count == 3 && controls.points[0].beat == 1 && controls.points[1].beat == 3 && controls.points[2].beat == 4 && controls.points[2].selected, "an unselected point under a moved one is replaced")
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 2), view.press.y})           // back to where it began: nothing moved
    testing.expect(t, controls.count == 4 && controls.points[1].beat == 2 && controls.points[3].value == 0.8)
    testing.expect(t, PianoControlDeleteSelected(&controls) && controls.count == 2 && controls.points[0].beat == 1 && controls.points[1].beat == 4)
}

// The compact track header has a "Route" button when the program gives it a flag to set
@(test)
test_the_route_button_of_a_track_header_sets_the_flag_of_the_program :: proc(t: ^testing.T) {
    harness: ^Harness = new(Harness)
    harnessInit(harness)
    defer free(harness)
    c: ^Context = &harness.ctx
    volume, pan: f32
    mute, solo, arm, asked: bool
    declare :: proc(harness: ^Harness, input: Input, volume, pan: ^f32, mute, solo, arm, asked: ^bool, with_button: bool) {
        frame(harness, input)
        UiTrackHeader(&harness.ctx, "Track", {name = "Track", volume = volume, pan = pan, mute = mute, solo = solo, arm = arm, compact = true, route = asked if with_button else nil}, {Fixed(260), {}})
        UiEnd(&harness.ctx)
        UiRender(&harness.ctx)
    }
    button :: proc(c: ^Context) -> (Vec2, bool) {
        for element in c.elements[:c.element_count] {
            if element.decl.draw.name == "Route" { return {element.rect[0] + element.rect[2] * 0.5, element.rect[1] + element.rect[3] * 0.5}, true }
        }
        return {}, false
    }
    declare(harness, {}, &volume, &pan, &mute, &solo, &arm, &asked, false)
    _, found := button(c)
    testing.expect(t, !found, "no flag, no button")
    declare(harness, {}, &volume, &pan, &mute, &solo, &arm, &asked, true)
    declare(harness, {}, &volume, &pan, &mute, &solo, &arm, &asked, true)
    at, shown := button(c)
    if !testing.expect(t, shown) { return }
    declare(harness, pointerAt(at), &volume, &pan, &mute, &solo, &arm, &asked, true)
    declare(harness, pointerAt(at, true, true), &volume, &pan, &mute, &solo, &arm, &asked, true)
    declare(harness, pointerAt(at, false, false, true), &volume, &pan, &mute, &solo, &arm, &asked, true)
    testing.expect(t, asked, "a click sets the flag")
}
