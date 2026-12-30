#+build !js

package ui_terminal

import "core:testing"
import ui "../.."

@(private = "file")
measure :: proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 {
    return {f32(len(text)) * font_size * 0.5, font_size}
}

@(test)
test_escape_sequences_set_the_style_of_the_runs :: proc(t: ^testing.T) {
    Expected :: struct { run: string, state: AnsiState, line_end: bool }
    check :: proc(t: ^testing.T, text: string, expected: []Expected, palette: ^[16]ui.Color = nil) -> AnsiState {
        cursor: int
        state: AnsiState
        for want, i in expected {
            run, line_end, ok := AnsiNext(text, &cursor, &state, palette)
            testing.expectf(t, ok, "%q: run %d is there", text, i)
            testing.expectf(t, run == want.run && state == want.state && line_end == want.line_end, "%q: run %d is %q %v %v", text, i, run, state, line_end)
        }
        _, _, more := AnsiNext(text, &cursor, &state, palette)
        testing.expectf(t, !more, "%q: the end", text)
        testing.expect_value(t, cursor, len(text))
        return state
    }
    dark: [16]ui.Color = ANSI_COLORS_DARK
    green, red, bright_blue: ui.Color = dark[2], dark[1], dark[12]
    check(t, "", {})
    check(t, "plain", {{"plain", {}, false}})
    check(t, "\x1b[32mok\x1b[0m done", {{"ok", {color = green}, false}, {" done", {}, false}})
    check(t, "\x1b[1;31merror\x1b[22m: \x1b[39mtext", {{"error", {color = red, bold = true}, false}, {": ", {color = red}, false}, {"text", {}, false}})
    check(t, "\x1b[2mdim\x1b[3m both\x1b[23;22m none", {{"dim", {dim = true}, false}, {" both", {dim = true, italic = true}, false}, {" none", {}, false}})
    check(t, "\x1b[94mbright\x1b[m", {{"bright", {color = bright_blue}, false}})
    // the 256 colors and a color by its parts, for the text and for its ground
    check(t, "\x1b[38;5;2ma\x1b[38;5;196mb\x1b[38;5;244mc", {{"a", {color = green}, false}, {"b", {color = {255, 0, 0, 255}}, false}, {"c", {color = {128, 128, 128, 255}}, false}})
    check(t, "\x1b[38;2;10;20;30mx\x1b[48;5;1my\x1b[48;2;1;2;3;1mz", {{"x", {color = {10, 20, 30, 255}}, false}, {"y", {color = {10, 20, 30, 255}, background = red}, false}, {"z", {color = {10, 20, 30, 255}, background = {1, 2, 3, 255}, bold = true}, false}})
    check(t, "\x1b[41;4mhot\x1b[49mplain\x1b[24;102mbright\x1b[0m", {{"hot", {background = red, underline = true}, false}, {"plain", {underline = true}, false}, {"bright", {background = dark[10]}, false}})
    check(t, "[9mgone[29mback[8mhid[28mshown", {{"gone", {strike = true}, false}, {"back", {}, false}, {"hid", {hidden = true}, false}, {"shown", {}, false}})
    // lines: a new line ends a run and is not a part of it, the style goes on; a carriage return before it is dropped
    last: AnsiState = check(t, "one\x1b[31m\ntwo\r\nthree", {{"one", {}, false}, {"", {color = red}, true}, {"two", {color = red}, true}, {"three", {color = red}, false}})
    testing.expect_value(t, last, AnsiState{color = red})
    // other sequences are skipped: clearing a line, moving the cursor, a private mode, an escape that is no sequence
    check(t, "a\x1b[2Kb\x1b[10;5Hc\x1b[?25ld\x1b7e", {{"a", {}, false}, {"b", {}, false}, {"c", {}, false}, {"d", {}, false}, {"e", {}, false}})
    // numbers that mean nothing here change nothing; too many numbers do no harm
    check(t, "\x1b[5;6;999mx", {{"x", {}, false}})
    check(t, "\x1b[1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;31mx", {{"x", {bold = true}, false}})
    // a sequence that is not whole (the output still arrives): what is before it is shown, nothing of it
    check(t, "shown\x1b[3", {{"shown", {}, false}})
    check(t, "shown\x1b", {{"shown", {}, false}})
    check(t, "\x1b[38;5", {})
    // the palette of a light ground
    light: [16]ui.Color = ANSI_COLORS_LIGHT
    check(t, "\x1b[32mok", {{"ok", {color = light[2]}, false}}, &light)
    testing.expect_value(t, AnsiColor256(7, &dark), dark[7])
    testing.expect_value(t, AnsiColor256(16, &dark), ui.Color{0, 0, 0, 255})
    testing.expect_value(t, AnsiColor256(231, &dark), ui.Color{255, 255, 255, 255})
    testing.expect_value(t, AnsiColor256(232, &dark), ui.Color{8, 8, 8, 255})
    testing.expect_value(t, AnsiColor256(255, &dark), ui.Color{238, 238, 238, 255})
}

@(test)
test_output_is_shown_in_its_colors :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        end: AnsiState,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    OUTPUT :: "\x1b[1;32m   Compiling\x1b[0m ui v0.1\n\x1b[33mwarning\x1b[0m: unused \x1b[3mvalue\x1b[0m \x1b[4;41mmarked\x1b[0m\n\n\x1b[31mfailed"
    for _ in 0 ..< 2 {
        ui.UiBegin(&test.ctx, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(600), {}}) { test.end = UiAnsiText(&test.ctx, OUTPUT) }
        ui.UiEnd(&test.ctx)
    }
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
    find :: proc(ctx: ^ui.Context, text: string) -> (info: ui.DrawInfo, found: bool) {
        for command in ui.UiCommands(ctx) {
            if command.kind == .DRAW && command.info.kind == .LABEL && command.info.text == text { return command.info, true }
        }
        return
    }
    dark: [16]ui.Color = ANSI_COLORS_DARK
    compiling, compiling_found := find(&test.ctx, "   Compiling")
    name, name_found := find(&test.ctx, " ui v0.1")
    warning, warning_found := find(&test.ctx, "warning")
    value, value_found := find(&test.ctx, "value")
    failed, failed_found := find(&test.ctx, "failed")
    testing.expect(t, compiling_found && name_found && warning_found && value_found && failed_found, "the runs are texts")
    testing.expect(t, compiling.color == dark[2] && ui.DrawInfoHasTag(&compiling, "strong") && ui.DrawInfoHasTag(&compiling, "mono"))
    testing.expect(t, name.color.a == 0 && !ui.DrawInfoHasTag(&name, "strong") && ui.DrawInfoHasTag(&name, "mono"))
    testing.expect(t, warning.color == dark[3] && ui.DrawInfoHasTag(&value, "italic") && failed.color == dark[1])
    // a ground is a rectangle behind its run, in its color; underlined text has the tag
    marked, marked_found := find(&test.ctx, "marked")
    testing.expect(t, marked_found && ui.DrawInfoHasTag(&marked, "underline"))
    grounds: int
    for command in ui.UiCommands(&test.ctx) {
        if command.kind != .DRAW || command.info.kind != .FILL { continue }
        grounds += 1
        testing.expect_value(t, command.info.color, dark[1])
        testing.expect(t, command.info.rect.x == marked.rect.x && command.info.rect.z == marked.rect.z && command.info.rect.y <= marked.rect.y)
    }
    testing.expect_value(t, grounds, 1)
    // a run after another on its line; a line under the other, an empty line takes its room
    testing.expect(t, name.rect.y == compiling.rect.y && name.rect.x >= compiling.rect.x + compiling.rect.z - 0.5)
    testing.expect(t, warning.rect.y > compiling.rect.y)
    testing.expect(t, failed.rect.y - warning.rect.y >= ui.DEFAULT_METRICS.font_size * 1.9, "the empty line is a line")
    testing.expect_value(t, test.end, AnsiState{color = dark[1]})
}

@(test)
test_reverse_video_swaps_the_ground_and_the_text :: proc(t: ^testing.T) {
    dark: [16]ui.Color = ANSI_COLORS_DARK
    cursor: int
    state: AnsiState
    // SGR 7 and 27, and the reset
    run, _, ok := AnsiNext("\x1b[7mone\x1b[27mtwo\x1b[7mthree\x1b[0mfour", &cursor, &state)
    testing.expect(t, ok && run == "one" && state.reverse)
    run, _, _ = AnsiNext("\x1b[7mone\x1b[27mtwo\x1b[7mthree\x1b[0mfour", &cursor, &state)
    testing.expect(t, run == "two" && !state.reverse)
    run, _, _ = AnsiNext("\x1b[7mone\x1b[27mtwo\x1b[7mthree\x1b[0mfour", &cursor, &state)
    testing.expect(t, run == "three" && state.reverse)
    run, _, _ = AnsiNext("\x1b[7mone\x1b[27mtwo\x1b[7mthree\x1b[0mfour", &cursor, &state)
    testing.expect(t, run == "four" && !state.reverse)
    // the colors of a style: swapped when reversed
    ground, ink, grounded := AnsiColorsOf({color = dark[2], background = dark[1]})
    testing.expect(t, grounded && ground == dark[1] && ink == dark[2])
    ground, ink, grounded = AnsiColorsOf({color = dark[2], background = dark[1], reverse = true})
    testing.expect(t, grounded && ground == dark[2] && ink == dark[1])
    ground, ink, grounded = AnsiColorsOf({reverse = true})
    testing.expect(t, grounded && ground.a == 0 && ink.a == 0, "a reversed style with no colors has a ground, from the theme")
    _, _, grounded = AnsiColorsOf({color = dark[2]})
    testing.expect(t, !grounded)

    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    for _ in 0 ..< 2 {
        ui.UiBegin(&test.ctx, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(600), {}}) {
            UiAnsiText(&test.ctx, "\x1b[7mplain\x1b[0m \x1b[32;7mgreen\x1b[0m \x1b[32;41;7mboth\x1b[0m \x1b[41mred\x1b[0m")
        }
        ui.UiEnd(&test.ctx)
    }
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
    // the text and the ground of each run: what the program says, swapped, and the tag where a color is not set
    texts: [4]ui.DrawInfo
    fills: [4]ui.DrawInfo
    for command in ui.UiCommands(&test.ctx) {
        info: ui.DrawInfo = command.info
        if command.kind != .DRAW { continue }
        if info.kind == .LABEL {
            switch info.text {
            case "plain": texts[0] = info
            case "green": texts[1] = info
            case "both": texts[2] = info
            case "red": texts[3] = info
            }
        }
        if info.kind == .FILL {
            // a ground is the element around a text: it is of the text that is inside of it, by its place
            for text in texts {
                _ = text
            }
        }
    }
    testing.expect(t, texts[0].color.a == 0 && ui.DrawInfoHasTag(&texts[0], "reverse"), "plain reversed: the theme's colors")
    testing.expect(t, texts[1].color.a == 0 && ui.DrawInfoHasTag(&texts[1], "reverse"), "green reversed: the text has no color of its own")
    testing.expect(t, texts[2].color == dark[1] && ui.DrawInfoHasTag(&texts[2], "reverse"), "both: the text is in the ground that was set")
    testing.expect(t, texts[3].color.a == 0 && !ui.DrawInfoHasTag(&texts[3], "reverse"))
    grounds: [dynamic]ui.Color = make([dynamic]ui.Color, context.temp_allocator)
    for command in ui.UiCommands(&test.ctx) {
        if command.kind == .DRAW && command.info.kind == .FILL { append(&grounds, command.info.color) }
    }
    testing.expect_value(t, len(grounds), 4)
    testing.expect(t, grounds[0].a == 0, "plain: the ground is the text color of the theme")
    testing.expect_value(t, grounds[1], dark[2])
    testing.expect_value(t, grounds[2], dark[2])
    testing.expect_value(t, grounds[3], dark[1])
    _ = fills
}
