#+build !js
package ui_figma

import "core:os"
import "core:strings"
import "core:testing"
import pcap "../../process_capture"

FIXTURES :: #directory + "fixtures/"

@(private = "file")
generated :: proc(t: ^testing.T, options: Options) -> (source: string, warnings: []string, ok: bool) {
    bytes, read_error := os.read_entire_file(FIXTURES + "login.json", context.temp_allocator)
    testing.expect(t, read_error == nil, "the fixture is there")
    document, parsed := Parse(bytes, context.temp_allocator)
    testing.expect(t, parsed, "the fixture parses")
    if !parsed { return "", nil, false }
    source, warnings = Generate(document, options, context.temp_allocator)
    return source, warnings, true
}

@(test)
test_the_fixture_generates_the_committed_source_and_it_compiles :: proc(t: ^testing.T) {
    source, warnings, ok := generated(t, {package_name = "login", ui_import = "../../../..", source_label = "login.json"})
    if !ok { return }
    golden, golden_error := os.read_entire_file(FIXTURES + "generated/login/login.odin", context.temp_allocator)
    testing.expect(t, golden_error == nil)
    normalized, _ := strings.replace_all(string(golden), "\r\n", "\n", context.temp_allocator)
    testing.expect(t, source == normalized, "the generated source is the committed one (run: odin run immediate_ui/figma/tool -- --in immediate_ui/figma/fixtures/login.json --package login --ui ../../../.. --out immediate_ui/figma/fixtures/generated/login/login.odin)")
    testing.expect_value(t, len(warnings), 2)
    check, _, check_errors, check_error := pcap.Exec({command = {"odin", "check", FIXTURES + "generated/login", "-no-entry-point", "-strict-style", "-vet"}}, context.temp_allocator)
    testing.expect(t, check_error == nil && check.exit_code == 0, string(check_errors))
}

@(test)
test_the_layout_and_the_widgets_follow_the_design :: proc(t: ^testing.T) {
    source, _, ok := generated(t, {package_name = "login", ui_import = "../ui"})
    if !ok { return }
    testing.expect(t, strings.contains(source, `padding = {16, 16, 20, 20}, gap = 12`), "padding and gap")
    testing.expect(t, strings.contains(source, `align = {x = .CENTER, y = .TOP}`), "counter axis center of a column is x")
    testing.expect(t, strings.contains(source, `direction = .LEFT_TO_RIGHT`), "a horizontal frame")
    testing.expect(t, strings.contains(source, `width = ui.Grow(), height = ui.Fixed(32)`), "fill and fixed sizing")
    testing.expect(t, strings.contains(source, `s.button_primary_clicked = ui.UiButton(c, "Sign in##1:11"`), "a button takes the text inside it")
    testing.expect(t, strings.contains(source, `ui.UiSlider(c, "Volume Slider##1:6", &s.volume_slider_value`), "the kind at the end of a name")
    testing.expect(t, strings.contains(source, `"Sign in to \"Odin\""`), "quotes in text are escaped")
    testing.expect(t, !strings.contains(source, "not shown"), "a hidden layer is left out")
    testing.expect(t, strings.contains(source, `import ui "../ui"`))
    testing.expect(t, strings.count(source, "ui.UiLabelColored") == 0, "the theme's text color unless asked")
}

@(test)
test_text_colors_and_the_frame_filter :: proc(t: ^testing.T) {
    colored, _, ok := generated(t, {text_colors = true})
    if !ok { return }
    testing.expect(t, strings.contains(colored, `ui.UiLabelColored(c, "Sign in to \"Odin\"", ui.Color{255, 255, 255, 255}`), "a solid text fill with the colors asked")
    _, missing, _ := generated(t, {frames = {"No Such Frame"}})
    testing.expect(t, len(missing) == 1 && strings.contains(missing[0], "no frame found"))
}

@(test)
test_the_lines_of_a_frame_that_wraps_are_where_the_design_has_them :: proc(t: ^testing.T) {
    FILLS :: `"layoutSizingVertical": "FILL"`
    FIXED :: `"layoutSizingVertical": "FIXED"`
    for entry in ([]struct { frame: string, child: string, wanted: string }{
        {FIXED + `, "counterAxisSpacing": 4`, FIXED, "wrap = true, align_lines = .START, exact"},
        {FIXED + `, "counterAxisSpacing": 12, "counterAxisAlignItems": "CENTER"`, FIXED, "wrap = true, line_gap = 12, align_lines = .CENTER, exact"},
        {FIXED + `, "counterAxisSpacing": 4, "counterAxisAlignItems": "MAX"`, FIXED, "wrap = true, align_lines = .END, exact"},
        {FIXED + `, "counterAxisSpacing": 12, "counterAxisAlignContent": "SPACE_BETWEEN"`, FIXED, "wrap = true, line_gap = -1, align_lines = .BETWEEN, exact"},
        {FIXED, FIXED, "wrap = true, line_gap = -1, align_lines = .START, exact"},
        // children that fill their line stretch the lines, and a frame as high as they are has no room for them
        {FIXED + `, "counterAxisSpacing": 4, "counterAxisAlignContent": "AUTO"`, FILLS, "wrap = true, exact"},
        {`"layoutSizingVertical": "HUG", "counterAxisSpacing": 4, "counterAxisAlignItems": "MAX"`, FIXED, "wrap = true, exact"},
    }) {
        text: string = strings.concatenate({`{"document": {"id": "0:0", "type": "DOCUMENT", "children": [{"id": "0:1", "type": "CANVAS", "children": [{"id": "1:2", "name": "Bar", "type": "FRAME", "layoutMode": "HORIZONTAL",
            "layoutWrap": "WRAP", "itemSpacing": 4, "layoutSizingHorizontal": "FIXED", "absoluteBoundingBox": {"width": 200, "height": 90}, `, entry.frame, `, "children": [{"id": "1:3", "name": "Box", "type": "RECTANGLE",
            "layoutSizingHorizontal": "FIXED", `, entry.child, `, "absoluteBoundingBox": {"width": 120, "height": 20}}]}]}]}}`}, context.temp_allocator)
        document, parsed := Parse(transmute([]u8)text, context.temp_allocator)
        testing.expect(t, parsed)
        source, warnings := Generate(document, {}, context.temp_allocator)
        testing.expectf(t, strings.contains(source, entry.wanted), "%s: %s", entry.frame, source)
        testing.expect_value(t, len(warnings), 0)
    }
}

@(test)
test_a_nodes_answer_and_an_old_file_without_layout_sizing :: proc(t: ^testing.T) {
    text := `{"nodes": {"1:2": {"document": {"id": "1:2", "name": "Bar", "type": "FRAME", "layoutMode": "HORIZONTAL", "primaryAxisSizingMode": "AUTO", "counterAxisSizingMode": "FIXED",
        "primaryAxisAlignItems": "SPACE_BETWEEN", "layoutWrap": "WRAP", "itemSpacing": 4, "counterAxisSpacing": 6, "absoluteBoundingBox": {"width": 200, "height": 40},
        "children": [{"id": "1:3", "name": "Fill", "type": "RECTANGLE", "layoutGrow": 1, "layoutAlign": "STRETCH", "absoluteBoundingBox": {"width": 10, "height": 10}}]}}}}`
    document, parsed := Parse(transmute([]u8)text, context.temp_allocator)
    testing.expect(t, parsed)
    source, warnings := Generate(document, {}, context.temp_allocator)
    testing.expect(t, strings.contains(source, "direction = .LEFT_TO_RIGHT, spread = .BETWEEN, wrap = true, line_gap = 6, exact = true"), source)
    testing.expect(t, len(warnings) == 0, "lines with a room of their own")
    testing.expect(t, strings.contains(source, "Bar :: proc(c: ^ui.Context)"), "no state struct without widgets")
    testing.expect(t, strings.contains(source, `size = ui.Size{width = ui.Fit(), height = ui.Fixed(40)}`), "automatic length along the layout")
    testing.expect(t, strings.contains(source, `size = ui.Size{width = ui.Grow(), height = ui.Grow()}`), "layoutGrow and STRETCH of old files")
    _, not_a_file := Parse(transmute([]u8)string(`{"hello": 1}`), context.temp_allocator)
    testing.expect(t, !not_a_file)
}
