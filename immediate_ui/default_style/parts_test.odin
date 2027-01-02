#+build !js
package ui_default

// A widget that is made of parts looks like the one its style proc drew as a whole: both are drawn into a painter that writes down every call.

import "core:testing"
import ui ".."
import icons "../../icon_font"

@(private = "file")
Drawn :: struct {
    what: enum u8 { FILL, TEXT, ICON },
    rect: ui.Rect,
    radius: f32,
    color: ui.Color,
    face: Face,
}

@(private = "file")
Tape :: struct {
    calls: [512]Drawn,
    count: int,
}

@(private = "file")
tapeAdd :: proc(painter: ^Painter, drawn: Drawn) {
    tape: ^Tape = cast(^Tape)painter.user
    // what nobody sees does not count: nothing, or a wash that has just begun
    if drawn.color.a <= 2 || (drawn.what == .FILL && (drawn.rect.z <= 0 || drawn.rect.w <= 0)) { return }
    tape.calls[tape.count] = drawn
    tape.count += 1
}

@(private = "file")
tapePainter :: proc(tape: ^Tape, theme: Theme) -> Painter {
    return {
        user = tape,
        theme = theme,
        fill_rect = proc(painter: ^Painter, rect: ui.Rect, color: ui.Color) { tapeAdd(painter, {what = .FILL, rect = rect, color = color}) },
        fill_rounded = proc(painter: ^Painter, rect: ui.Rect, radius: f32, color: ui.Color) { tapeAdd(painter, {what = .FILL, rect = rect, radius = radius, color = color}) },
        draw_text = proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) { if text != "" { tapeAdd(painter, {what = .TEXT, rect = {position.x, position.y, size, 0}, color = color, face = painter.face}) } },
        // every face is as wide: the whole button gave itself the width of its label in the regular face and drew it in the strong one, the parts measure what they draw
        measure_text = proc(painter: ^Painter, text: string, size: f32) -> ui.Vec2 { return {f32(len(text)) * size * 0.5, size} },
        draw_icon = proc(painter: ^Painter, icon: icons.Icon, rect: ui.Rect, color: ui.Color) { tapeAdd(painter, {what = .ICON, rect = rect, color = color}) },
    }
}

@(private = "file")
Scene :: struct {
    storage: ui.Storage(128, 256, 64, 1024),
    ctx: ui.Context,
    painter: Painter,
    tape: Tape,
}

// Plays `declare` with a style of parts and with one that draws whole widgets, in both themes, with the pointer and a press over one widget after the other (not when `still`): the painter
// has to be told the same
@(private = "file")
sameLook :: proc(t: ^testing.T, declare: proc(ctx: ^ui.Context), still: bool = false, location := #caller_location) {
    looks: [2]ui.Style = {StyleMake(), StyleMake()}
    looks[1].parts.kinds = {}
    for theme in ([]Theme{THEME_DARK, THEME_LIGHT}) {
        scenes: [2]^Scene = {new(Scene), new(Scene)}
        defer { free(scenes[0]); free(scenes[1]) }
        for scene in scenes {
            scene.painter = tapePainter(&scene.tape, theme)
            ui.UiInit(&scene.ctx, &scene.storage, Measure, &scene.painter)
        }
        point: ui.Vec2 = {-1, -1}
        for step in 0 ..< 60 {
            for scene, look in scenes {
                ctx: ^ui.Context = &scene.ctx
                scene.tape.count = 0
                ui.UiBegin(ctx, {mouse_position = point, mouse_down = step % 4 == 2, mouse_pressed = step % 4 == 2, mouse_released = step % 4 == 3}, 1.0 / 30, {800, 600}, &looks[look])
                declare(ctx)
                ui.UiEnd(ctx)
                if !testing.expect_value(t, ctx.problems, ui.Problems{}, loc = location) { return }
                ui.UiRender(ctx)
            }
            parts, whole: ^Tape = &scenes[0].tape, &scenes[1].tape
            for i in 0 ..< min(parts.count, whole.count) {
                a, b: Drawn = whole.calls[i], parts.calls[i]
                same: bool = a.what == b.what && a.color == b.color && a.face == b.face && abs(a.radius - b.radius) < 0.01
                for axis in 0 ..< 4 { same &&= abs(a.rect[axis] - b.rect[axis]) < 0.01 }
                if !testing.expectf(t, same, "step %d, call %d: %v became %v", step, i, a, b, loc = location) { return }
            }
            if !testing.expect_value(t, parts.count, whole.count, loc = location) { return }
            // the next widget that takes the pointer
            if !still && step % 4 == 3 && scenes[0].ctx.hit_count > 0 {
                hit: ui.HitBox = scenes[0].ctx.hits[(step / 4) % scenes[0].ctx.hit_count]
                point = {hit.rect.x + 5, hit.rect.y + 5}
            }
        }
    }
}

// The font of the tape is as wide for every byte: a letter of two bytes is one letter and twice as wide
@(test)
test_a_spaced_text_is_drawn_letter_by_letter :: proc(t: ^testing.T) {
    scene: ^Scene = new(Scene)
    defer free(scene)
    scene.painter = tapePainter(&scene.tape, THEME_DARK)
    ui.UiInit(&scene.ctx, &scene.storage, Measure, &scene.painter)
    style: ui.Style = StyleMake()
    @(static, rodata) spaced := ui.TextStyle{size = 10, letter_spacing = 3}
    @(static, rodata) together := ui.TextStyle{zero = {.LETTER_SPACING}}
    ui.UiBegin(&scene.ctx, {}, 0.1, {200, 100}, &style)
    ui.UiText(&scene.ctx, "a", "a\u00e9b", &spaced)
    ui.UiText(&scene.ctx, "b", "abc", &together, &spaced)
    ui.UiEnd(&scene.ctx)
    ui.UiRender(&scene.ctx)
    testing.expect_value(t, scene.tape.count, 4)
    for x, i in ([]f32{0, 8, 21, 0}) { testing.expect_value(t, scene.tape.calls[i].rect.x, x) }
}

@(test)
test_a_button_of_parts_looks_like_the_whole_one :: proc(t: ^testing.T) {
    sameLook(t, proc(ctx: ^ui.Context) {
        for tag in ([]string{"plain", "primary", "secondary", "outline", "ghost", "danger"}) {
            if ui.UiRow(ctx) {
                ui.UiPushTag(ctx, tag)
                ui.UiButton(ctx, tag)
                ui.UiButton(ctx, ui.UiFormat(ctx, "Icon##%s", tag), icon = .FOLDER)
                ui.UiButton(ctx, ui.UiFormat(ctx, "##only%s", tag), icon = .FILE)
                ui.UiButton(ctx, ui.UiFormat(ctx, "Wide##%s", tag), {ui.Fixed(140), ui.Fixed(40)})
                ui.UiButton(ctx, ui.UiFormat(ctx, "Too long for it##%s", tag), {width = ui.Fixed(60)})
                ui.UiButton(ctx, ui.UiFormat(ctx, "Off##%s", tag), disabled = true)
                ui.UiPopTag(ctx)
            }
            ui.UiSpacer(ctx, {ui.Fixed(1), ui.Fixed(4)})
        }
    })
}

@(test)
test_a_check_box_and_a_radio_button_of_parts_look_like_the_whole_ones :: proc(t: ^testing.T) {
    sameLook(t, proc(ctx: ^ui.Context) {
        for on, i in ([]bool{false, true}) {
            value: bool = on
            chosen: int = i
            ui.UiToggle(ctx, "Snap##on" if on else "Snap", &value)
            value = on
            ui.UiToggle(ctx, "Off##on" if on else "Off", &value, disabled = true)
            value = on
            ui.UiToggle(ctx, "Wide##on" if on else "Wide", &value, {width = ui.Fixed(200)})
            ui.UiRadio(ctx, "Left##on" if on else "Left", &chosen, 1)
        }
    })
}

@(test)
test_a_slider_of_parts_looks_like_the_whole_one :: proc(t: ^testing.T) {
    // still: the knob gets a wash of the accent under the pointer, as every other control does; the whole slider tinted it only while it was pressed
    sameLook(t, proc(ctx: ^ui.Context) {
        for part, i in ([]f32{0, 0.03, 0.4, 0.97, 1}) {
            value: f32 = part
            ui.UiSlider(ctx, ui.UiFormat(ctx, "Attack##%d", i), &value)
            value = part
            ui.UiSlider(ctx, ui.UiFormat(ctx, "Low##%d", i), &value, size = {ui.Fixed(120), ui.Fixed(20)}, format = "")
            value = part
            ui.UiSlider(ctx, ui.UiFormat(ctx, "Off##%d", i), &value, disabled = true)
        }
    }, still = true)
}

@(test)
test_a_progress_bar_of_parts_looks_like_the_whole_one :: proc(t: ^testing.T) {
    sameLook(t, proc(ctx: ^ui.Context) {
        for part, i in ([]f32{0, 0.03, 0.4, 0.6, 1}) {
            ui.UiProgress(ctx, ui.UiFormat(ctx, "Loading##%d", i), part)
            ui.UiProgress(ctx, ui.UiFormat(ctx, "Low##%d", i), part, size = {ui.Grow(), ui.Fixed(12)})
            ui.UiPushTag(ctx, "thin")
            ui.UiProgress(ctx, ui.UiFormat(ctx, "Line##%d", i), part)
            ui.UiPopTag(ctx)
        }
    })
}

// The number has its place, the name ends in "..." before it, and the slider is as wide with every number
@(test)
test_the_long_name_of_a_slider_ends_before_its_number :: proc(t: ^testing.T) {
    scene: ^Scene = new(Scene)
    defer free(scene)
    style: ui.Style = StyleMake()
    scene.painter = tapePainter(&scene.tape, THEME_DARK)
    ctx: ^ui.Context = &scene.ctx
    ui.UiInit(ctx, &scene.storage, Measure, &scene.painter)
    Case :: struct { name: string, size: ui.Size, cut: bool }
    LONG :: "A name that is much too long for it"
    for it in ([]Case{{"Gain", {}, false}, {LONG, {}, true}, {LONG, {width = ui.Fixed(150)}, true}, {"Gain", {width = ui.Fixed(150)}, false}}) {
        width: f32
        for number in ([]f32{0, 50, 10000}) {
            value: f32 = number
            slider, end: ui.Id
            ui.UiBegin(ctx, {mouse_position = {-1, -1}}, 1.0 / 30, {800, 600}, &style)
            if ui.UiRow(ctx) { ui.UiSlider(ctx, it.name, &value, 0, 10000, it.size) }
            ui.UiEnd(ctx)
            for &element in ctx.elements[:ctx.element_count] {
                if element.decl.draw.kind == .SLIDER { slider = element.id }
                if element.decl.draw.kind == .PART_BOX && element.decl.draw.name == "end" { end = element.id }
            }
            box, box_found := ui.UiElementRect(ctx, slider)
            place, place_found := ui.UiElementRect(ctx, end)
            if !testing.expect(t, box_found && place_found) { return }
            testing.expectf(t, abs(place.x + place.z - (box.x + box.z - 10)) < 0.01, "%s: the number ends at the right end", it.name)
            if number == 0 { width = box.z } else { testing.expect_value(t, box.z, width) }
            for &element in ctx.elements[:ctx.element_count] {
                if !element.is_text || element.text.text != it.name { continue }
                testing.expectf(t, element.rect.x + element.size.x <= place.x - 8 + 0.01, "%s at %v: the name ends before the number", it.name, number)
                testing.expect_value(t, ctx.lines[element.text.line_start].ellipsis, it.cut)
            }
            ui.UiRender(ctx)
        }
    }
}

// The whole name comes in a tooltip when the pointer stays on a slider that had to cut it
@(test)
test_the_whole_name_of_a_slider_is_shown_when_the_pointer_stays :: proc(t: ^testing.T) {
    LONG :: "A name that is much too long for it"
    Case :: struct { name: string, disabled, down, own: bool, frames: int, shown: string }
    for it in ([]Case{
        {LONG, false, false, false, 3, ""}, {LONG, false, false, false, 8, LONG}, {LONG, true, false, false, 8, LONG}, {LONG, false, true, false, 8, ""},
        {"Gain", false, false, false, 8, ""}, {LONG, false, false, true, 8, "Own"},
    }) {
        scene: ^Scene = new(Scene)
        defer free(scene)
        style: ui.Style = StyleMake()
        scene.painter = tapePainter(&scene.tape, THEME_DARK)
        ctx: ^ui.Context = &scene.ctx
        ui.UiInit(ctx, &scene.storage, Measure, &scene.painter)
        value: f32
        for step in 0 ..< it.frames {
            ui.UiBegin(ctx, {mouse_position = {60, 10}, mouse_down = it.down && step > 1, mouse_pressed = it.down && step == 2}, 0.1, {800, 600}, &style)
            ui.UiSlider(ctx, it.name, &value, size = {width = ui.Fixed(150)}, disabled = it.disabled)
            if it.own { ui.UiTooltip(ctx, "Own") }
            ui.UiEnd(ctx)
            ui.UiRender(ctx)
        }
        tips: int
        text: string
        for &element, i in ctx.elements[:ctx.element_count] {
            if element.decl.draw.name != "tooltip" { continue }
            tips += 1
            text = ctx.elements[i + 1].text.text
        }
        testing.expect_value(t, text, it.shown)
        testing.expect_value(t, tips, 0 if it.shown == "" else 1)
        testing.expect_value(t, ctx.problems, ui.Problems{})
    }
}

// The thin slider has its handle where the pointer is, in the middle of its line
@(test)
test_the_handle_of_a_thin_slider_is_where_the_pointer_is :: proc(t: ^testing.T) {
    style: ui.Style = StyleMake()
    scene: ^Scene = new(Scene)
    defer free(scene)
    scene.painter = tapePainter(&scene.tape, THEME_DARK)
    ctx: ^ui.Context = &scene.ctx
    ui.UiInit(ctx, &scene.storage, Measure, &scene.painter)
    value: f32
    id: ui.Id
    for step in 0 ..< 4 {
        scene.tape.count = 0
        ui.UiBegin(ctx, {mouse_position = {60, 10}, mouse_down = step == 2, mouse_pressed = step == 2}, 1.0 / 30, {800, 600}, &style)
        ui.UiPushTag(ctx, "thin")
        ui.UiSlider(ctx, "Pan", &value, size = {ui.Fixed(160), {}})
        ui.UiPopTag(ctx)
        id = ui.UiIdPath("Pan", "room", "grip", "knob")
        ui.UiEnd(ctx)
        ui.UiRender(ctx)
    }
    row, found := ui.UiElementRect(ctx, ui.UiIdPath("Pan"))
    testing.expect(t, found && value > 0.2)
    knob, knob_found := ui.UiElementRect(ctx, id)
    testing.expect(t, knob_found)
    testing.expectf(t, abs(knob.x + knob.z * 0.5 - 60) < 0.01, "the handle %v is not at the pointer", knob)
    testing.expectf(t, abs(knob.y + knob.w * 0.5 - (row.y + row.w * 0.5)) < 0.01, "the handle %v is not on the line of %v", knob, row)
}

@(test)
test_rows_and_lists_of_parts_look_like_the_whole_ones :: proc(t: ^testing.T) {
    sameLook(t, proc(ctx: ^ui.Context) {
        @(static) chosen: [3]int = {1, 0, 2}
        options: []string = {"Alpha", "Beta", "A longer option"}
        ui.UiSelectable(ctx, "Row", false)
        ui.UiSelectable(ctx, "Chosen", true)
        ui.UiSelectable(ctx, "Off", false, disabled = true)
        // what is chosen stays: both styles are played with the same numbers
        for &index, i in chosen {
            value: int = index
            switch i {
            case 0: ui.UiDropdown(ctx, "Dropdown", options, &value)
            case 1: ui.UiCombo(ctx, "Combo", options, &value)
            case 2: ui.UiDropList(ctx, "List", options, &value)
            }
        }
        value: int = 1
        ui.UiDropdown(ctx, "Off list", options, &value, {width = ui.Fixed(200)}, disabled = true)
    })
}

// A list in a panel of a fixed width, with names that are longer than it: the rows, the scroll bar and what is under the list stay inside
@(test)
test_a_long_text_does_not_make_a_growing_widget_wider_than_its_place :: proc(t: ^testing.T) {
    sameLook(t, proc(ctx: ^ui.Context) {
        chosen: int
        on: bool
        if ui.UiPanel(ctx, "narrow", {size = {ui.Fixed(120), ui.Fixed(200)}, direction = .TOP_TO_BOTTOM}) {
            if ui.UiScroll(ctx, "list", {ui.Grow(), ui.Fixed(60)}) {
                for i in 0 ..< 4 { ui.UiSelectable(ctx, ui.UiFormat(ctx, "a name that is much longer than the list##%d", i), i == 1, {ui.Grow(), {}}) }
            }
            ui.UiButton(ctx, "a button with a very long text", {ui.Grow(), {}})
            ui.UiToggle(ctx, "a check box with a very long text", &on, {ui.Grow(), {}})
            ui.UiDropdown(ctx, "drop", {"an option with a very long text"}, &chosen, {ui.Grow(), {}})
            ui.UiButton(ctx, "short", {ui.Grow(), {}})
        }
    })
}

@(test)
test_sections_and_menus_of_parts_look_like_the_whole_ones :: proc(t: ^testing.T) {
    sameLook(t, proc(ctx: ^ui.Context) {
        snap: bool = true
        if ui.UiMenuBar(ctx) {
            if ui.UiMenu(ctx, "File") {
                ui.UiMenuItem(ctx, "Open", "Ctrl+O")
                ui.UiMenuItem(ctx, "Snap", checked = &snap)
                ui.UiMenuItem(ctx, "Off", "F2", enabled = false)
                ui.UiSeparator(ctx)
                if ui.UiMenu(ctx, "Recent") { ui.UiMenuItem(ctx, "One") }
            }
            if ui.UiMenu(ctx, "Off", enabled = false) {}
        }
        if ui.UiCollapsing(ctx, "Section", default_open = true) {
            if ui.UiTreeNode(ctx, "Node") { ui.UiLabel(ctx, "inside") }
        }
        if ui.UiPanel(ctx, "panel") { ui.UiSeparator(ctx) }
        ui.UiPushTag(ctx, "flat")
        if ui.UiPanel(ctx, "flat panel") {}
        ui.UiPopTag(ctx)
        ui.UiPushTag(ctx, "bubble")
        if ui.UiPanel(ctx, "message") {}
        ui.UiPopTag(ctx)
        position: ui.Vec2 = {400, 300}
        if ui.UiWindowTitled(ctx, "Window", &position, {ui.Fixed(200), ui.Fixed(100)}) {}
    })
}

@(test)
test_tabs_of_parts_look_like_the_whole_ones :: proc(t: ^testing.T) {
    sameLook(t, proc(ctx: ^ui.Context) {
        selected: int = 1
        ui.UiTabBar(ctx, "tabs", {"One", "Two", "Three"}, &selected)
    })
}

@(test)
test_a_text_field_with_a_shared_style_looks_like_before :: proc(t: ^testing.T) {
    // still: the outline of the field with the keyboard is a ring over its border, one shape more in the painter
    sameLook(t, proc(ctx: ^ui.Context) {
        @(static) text: [8]u8 = {'t', 'e', 'x', 't', 0, 0, 0, 0}
        length: int = 4
        ui.UiTextField(ctx, "Name", text[:], &length)
        length = 0
        ui.UiTextField(ctx, "Empty", text[:], &length)
        ui.UiTextField(ctx, "Off", text[:], &length, disabled = true)
    }, still = true)
}

// The tape has no polygons: a frame is four bars there
@(test)
test_the_sides_of_a_border_and_the_opacity_are_drawn :: proc(t: ^testing.T) {
    scene: ^Scene = new(Scene)
    defer free(scene)
    scene.painter = tapePainter(&scene.tape, THEME_DARK)
    ui.UiInit(&scene.ctx, &scene.storage, Measure, &scene.painter)
    style: ui.Style = StyleMake()
    WHITE :: ui.Color{255, 255, 255, 255}
    RED :: ui.Color{255, 0, 0, 255}
    @(static, rodata) sides := ui.BoxStyle{width = {kind = .FIXED, min = 100, max = 100}, height = {kind = .FIXED, min = 40, max = 40}, fill = {color = WHITE}, border = {color = RED}, border_widths = {left = 3, bottom = 2}, zero = {.RADIUS}}
    @(static, rodata) faded := ui.BoxStyle{opacity = 0.5}
    @(static, rodata) even := ui.BoxStyle{width = {kind = .FIXED, min = 100, max = 100}, height = {kind = .FIXED, min = 40, max = 40}, fill = {color = WHITE}, border = {color = RED}, border_width = 1, zero = {.RADIUS}}
    ui.UiBegin(&scene.ctx, {}, 0.1, {200, 200}, &style)
    if ui.UiContainer(&scene.ctx, "sides", &sides) {}
    if ui.UiContainer(&scene.ctx, "faded", &faded) {
        if ui.UiContainer(&scene.ctx, "even", &even) {}
    }
    ui.UiEnd(&scene.ctx)
    ui.UiRender(&scene.ctx)
    HALF_WHITE :: ui.Color{255, 255, 255, 128}
    HALF_RED :: ui.Color{255, 0, 0, 128}
    expected := []struct { rect: ui.Rect, color: ui.Color }{
        {{0, 0, 100, 40}, WHITE}, {{0, 38, 100, 2}, RED}, {{0, 0, 3, 38}, RED},
        // the fill is only inside of the border, which it would be seen through
        {{1, 41, 98, 38}, HALF_WHITE}, {{0, 40, 100, 1}, HALF_RED}, {{0, 79, 100, 1}, HALF_RED}, {{0, 41, 1, 38}, HALF_RED}, {{99, 41, 1, 38}, HALF_RED},
    }
    testing.expect_value(t, scene.tape.count, len(expected))
    for wanted, i in expected {
        testing.expect_value(t, scene.tape.calls[i].rect, wanted.rect)
        testing.expect_value(t, scene.tape.calls[i].color, wanted.color)
    }
    testing.expect(t, scene.painter.fade == 0 && scene.painter.fill_mesh == nil, "the painter is as it was")
    scene.tape.count = 0
    scene.painter.fill_rect(&scene.painter, {0, 0, 1, 1}, WHITE)
    testing.expect_value(t, scene.tape.calls[0].color, WHITE)
}

@(test)
test_a_side_of_a_border_has_its_own_color :: proc(t: ^testing.T) {
    scene: ^Scene = new(Scene)
    defer free(scene)
    scene.painter = tapePainter(&scene.tape, THEME_DARK)
    ui.UiInit(&scene.ctx, &scene.storage, Measure, &scene.painter)
    RED :: ui.Color{255, 0, 0, 255}
    BLUE :: ui.Color{0, 0, 255, 255}
    GREEN :: ui.Color{0, 255, 0, 255}
    drawn :: proc(scene: ^Scene, style: ^ui.BoxStyle, flags: ui.Flags = {}, base: ^ui.BoxStyle = nil) -> []Drawn {
        scene.tape.count = 0
        info: ui.DrawInfo = {kind = .PART_BOX, rect = {0, 0, 100, 40}, flags = flags}
        DrawBox(&scene.ctx, &info, {style, base})
        return scene.tape.calls[:scene.tape.count]
    }
    // only the side that has a color is there when the border has none
    line: ui.BoxStyle = {border_colors = {bottom = {color = BLUE}}, border_width = 2, zero = {.RADIUS}}
    calls: []Drawn = drawn(scene, &line)
    testing.expect(t, len(calls) == 1 && calls[0].rect == {0, 38, 100, 2} && calls[0].color == BLUE)
    // beside the ones of the border, a side at NONE keeps its place
    both: ui.BoxStyle = {border = {color = RED}, border_colors = {top = {color = BLUE}, left = {role = .NONE}}, border_width = 2, zero = {.RADIUS}, states = #partial {.ON = {border = {color = GREEN}}}}
    calls = drawn(scene, &both)
    testing.expect_value(t, len(calls), 3)
    for call in calls { testing.expect(t, call.color == (BLUE if call.rect == {0, 0, 100, 2} else RED) && call.rect.x != 0 || call.rect.z == 100) }
    // the color of a state is one for all sides, so is a border of the own style
    for call in drawn(scene, &both, {.ON}) { testing.expect_value(t, call.color, GREEN) }
    plain: ui.BoxStyle = {border = {color = GREEN}}
    calls = drawn(scene, &plain, base = &both)
    testing.expect_value(t, len(calls), 4)
    for call in calls { testing.expect_value(t, call.color, GREEN) }
}

// A box with nothing to paint is left at once: one that has a paint only for a state is not such a box
@(test)
test_a_box_with_a_paint_for_one_state_is_drawn_in_it :: proc(t: ^testing.T) {
    scene: ^Scene = new(Scene)
    defer free(scene)
    scene.painter = tapePainter(&scene.tape, THEME_DARK)
    ui.UiInit(&scene.ctx, &scene.storage, Measure, &scene.painter)
    WHITE :: ui.Color{255, 255, 255, 255}
    drawn :: proc(scene: ^Scene, part: ui.BoxPart, info: ui.DrawInfo) -> int {
        drawn: ui.DrawInfo = info
        drawn.kind, drawn.rect = .PART_BOX, {0, 0, 50, 20}
        scene.tape.count = 0
        DrawBox(&scene.ctx, &drawn, part)
        return scene.tape.count
    }
    empty: ui.BoxStyle = {gap = 4}
    testing.expect_value(t, drawn(scene, {&empty, nil}, {}), 0)
    hovers: ui.BoxStyle
    hovers.states[.HOVER].fill = {color = WHITE}
    rings: ui.BoxStyle
    rings.states[.FOCUS].border = {color = WHITE}
    chosen: ui.BoxStyle
    chosen.states[.ON].border = {color = WHITE}
    // as the style of the box and as the shared one under it
    for part in ([][3]ui.BoxPart{{{&hovers, nil}, {&rings, nil}, {&chosen, nil}}, {{&empty, &hovers}, {&empty, &rings}, {nil, &chosen}}}) {
        testing.expect_value(t, drawn(scene, part[0], {}), 0)
        testing.expect(t, drawn(scene, part[0], {hover = 1, flags = {.HOVERED}}) > 0)
        testing.expect(t, drawn(scene, part[1], {flags = {.FOCUSED}}) > 0)
        testing.expect(t, drawn(scene, part[2], {flags = {.ON}}) > 0)
    }
}

// A painter that blends a group gets the full colors, with the fill under the border as ever
@(test)
test_a_group_is_drawn_as_if_it_did_not_fade :: proc(t: ^testing.T) {
    scene: ^Scene = new(Scene)
    defer free(scene)
    scene.painter = tapePainter(&scene.tape, THEME_DARK)
    @(static) opacity: f32
    opacity = 0
    scene.painter.group_begin = proc(painter: ^Painter, rect: ui.Rect) -> bool { return true }
    scene.painter.group_end = proc(painter: ^Painter, group_opacity: f32) { opacity = group_opacity }
    ui.UiInit(&scene.ctx, &scene.storage, Measure, &scene.painter)
    style: ui.Style = StyleMake()
    WHITE :: ui.Color{255, 255, 255, 255}
    @(static, rodata) faded := ui.BoxStyle{opacity = 0.5, width = {kind = .FIXED, min = 100, max = 100}, height = {kind = .FIXED, min = 40, max = 40}, fill = {color = WHITE}, zero = {.RADIUS}}
    ui.UiBegin(&scene.ctx, {}, 0.1, {200, 200}, &style)
    if ui.UiContainer(&scene.ctx, "faded", &faded) {}
    ui.UiEnd(&scene.ctx)
    ui.UiRender(&scene.ctx)
    testing.expect(t, opacity == 0.5 && scene.tape.count == 1 && scene.painter.fade == 0)
    testing.expect_value(t, scene.tape.calls[0].color, WHITE)
}
