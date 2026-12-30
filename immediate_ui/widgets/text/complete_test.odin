#+build !js

package ui_text

import "core:testing"
import ui "../.."

@(private = "file")
measure :: proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 {
    return {f32(len(text)) * font_size * 0.5, font_size}
}

@(test)
test_the_word_to_complete_starts_at_a_trigger :: proc(t: ^testing.T) {
    query, start, found := CompleteQuery("see @ma", 7, '@')
    testing.expect(t, found && query == "ma" && start == 5)
    query, start, found = CompleteQuery("@", 1, '@')
    testing.expect(t, found && query == "" && start == 1)
    query, _, found = CompleteQuery("see @main.odin now", 9, '@')
    testing.expect(t, found && query == "main", "up to the caret, not to the end of the word")
    _, _, found = CompleteQuery("see @main now", 13, '@')
    testing.expect(t, !found, "a space ends the word")
    _, _, found = CompleteQuery("mail name@host", 14, '@')
    testing.expect(t, !found, "a trigger inside of a word is a letter")
    _, _, found = CompleteQuery("line\n@x", 7, '@')
    testing.expect(t, found)
    _, _, found = CompleteQuery("", 0, '@')
    testing.expect(t, !found)
    _, _, found = CompleteQuery("plain", 5, '@')
    testing.expect(t, !found)
    query, _, found = CompleteQuery("a #tag", 6, '#')
    testing.expect(t, found && query == "tag")
    testing.expect(t, ui.completeContains("Main.odin", "main") && ui.completeContains("immediate_ui/README.md", "read") && ui.completeContains("x", "") && !ui.completeContains("ab", "abc") && !ui.completeContains("layout", "x"))
}

@(test)
test_a_completion_list_writes_the_item_in :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        text: [64]u8,
        length: int,
        area: ui.Id,
        inserted: int,
        item: int,
    }
    FILES: [5]string = {"main.odin", "layout.odin", "README.md", "markdown.odin", "render.odin"}
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    frame :: proc(test: ^Test, input: ui.Input) {
        files: [5]string = {"main.odin", "layout.odin", "README.md", "markdown.odin", "render.odin"}
        ui.UiBegin(&test.ctx, input, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(500), {}}) {
            // something above the area: the list is placed by where the area is
            ui.ElementOpen(&test.ctx, {layout = {size = {ui.Fixed(10), ui.Fixed(200)}}})
            ui.ElementClose(&test.ctx)
            test.area = ui.UiId(&test.ctx, "Message")
            inserted, item := UiComplete(&test.ctx, "Message", test.text[:], &test.length, files[:])
            if inserted {
                test.inserted += 1
                test.item = item
            }
            UiTextArea(&test.ctx, "Message", test.text[:], &test.length, {ui.Fixed(400), ui.Fixed(100)})
        }
        ui.UiEnd(&test.ctx)
    }
    away: ui.Input = {mouse_position = {-100, -100}}
    type :: proc(test: ^Test, text: string) {
        input: ui.Input = {mouse_position = {-100, -100}}
        input.text_count = u8(copy(input.text[:], text))
        frame(test, input)
        frame(test, {mouse_position = {-100, -100}})
    }
    rows :: proc(test: ^Test) -> (count: int, selected: string, first: ui.Rect) {
        for command in ui.UiCommands(&test.ctx) {
            if command.kind != .DRAW || command.info.kind != .DROPDOWN_ITEM { continue }
            if count == 0 { first = command.info.rect }
            count += 1
            if .SELECTED in command.info.flags { selected = command.info.name }
        }
        return
    }
    frame(test, away)
    ui.UiFocus(&test.ctx, test.area)
    frame(test, away)
    type(test, "see ")
    count, _, _ := rows(test)
    testing.expect_value(t, count, 0)
    // the trigger: every item is offered, the first is chosen, the list is under the caret
    type(test, "@")
    selected: string
    first: ui.Rect
    count, selected, first = rows(test)
    testing.expect_value(t, count, 5)
    testing.expect_value(t, selected, "main.odin")
    area, _ := ui.UiElementRect(&test.ctx, test.area)
    testing.expect(t, area.y >= 200)
    testing.expect(t, first.y > area.y + ui.DEFAULT_METRICS.font_size && first.y < area.y + 60 && first.x > area.x + ui.DEFAULT_METRICS.font_size * 2 && first.x < area.x + 100, "under the caret, after the typed text")
    // typing narrows the list: the items that have the letters in them
    type(test, "ma")
    count, selected, _ = rows(test)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, selected, "main.odin")
    // the arrows choose and go round, the caret of the area stays in its row
    frame(test, {mouse_position = {-100, -100}, actions = {.DOWN}})
    frame(test, away)
    _, selected, _ = rows(test)
    testing.expect_value(t, selected, "markdown.odin")
    frame(test, {mouse_position = {-100, -100}, actions = {.DOWN}})
    frame(test, away)
    _, selected, _ = rows(test)
    testing.expect_value(t, selected, "main.odin")
    frame(test, {mouse_position = {-100, -100}, actions = {.UP}})
    // Enter writes the item in, with a space, and breaks no line
    frame(test, {mouse_position = {-100, -100}, keys = {.ENTER}})
    testing.expect_value(t, string(test.text[:test.length]), "see @markdown.odin ")
    testing.expect_value(t, test.inserted, 1)
    testing.expect_value(t, FILES[test.item], "markdown.odin")
    frame(test, away)
    count, _, _ = rows(test)
    testing.expect_value(t, count, 0)
    testing.expect_value(t, ui.UiFocused(&test.ctx), test.area)

    // Escape closes the list for this word and keeps the focus in the area; a new word opens it again
    type(test, "@re")
    count, _, _ = rows(test)
    testing.expect_value(t, count, 2)                           // README.md, render.odin
    frame(test, {mouse_position = {-100, -100}, keys = {.ESCAPE}, actions = {.CANCEL}})
    frame(test, away)
    count, _, _ = rows(test)
    testing.expect_value(t, count, 0)
    testing.expect_value(t, ui.UiFocused(&test.ctx), test.area)
    type(test, "n")
    count, _, _ = rows(test)
    testing.expect_value(t, count, 0)
    type(test, " @lay")
    count, selected, first = rows(test)
    testing.expect_value(t, count, 1)
    // a click on a row writes it in and the focus stays in the area
    point: ui.Vec2 = {first.x + first.z * 0.5, first.y + first.w * 0.5}
    frame(test, {mouse_position = point})
    frame(test, {mouse_position = point, mouse_down = true, mouse_pressed = true})
    frame(test, {mouse_position = point, mouse_released = true})
    frame(test, away)
    testing.expect_value(t, string(test.text[:test.length]), "see @markdown.odin @ren @layout.odin ")
    testing.expect_value(t, test.inserted, 2)
    testing.expect_value(t, ui.UiFocused(&test.ctx), test.area)
    // nothing matches: no list, Enter is a new line of the area
    type(test, "@zzz")
    count, _, _ = rows(test)
    testing.expect_value(t, count, 0)
    before: int = test.length
    frame(test, {mouse_position = {-100, -100}, keys = {.ENTER}})
    testing.expect_value(t, test.length, before + 1)
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_a_completion_list_of_a_text_field_and_its_undo :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        text: [64]u8,
        length: int,
        field: ui.Id,
        other: ui.Id,
        submits: int,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    frame :: proc(test: ^Test, input: ui.Input) {
        names: [3]string = {"Ada", "Alan", "Grace"}
        ui.UiBegin(&test.ctx, input, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(500), {}}) {
            test.other = ui.UiId(&test.ctx, "Above")
            ui.UiButton(&test.ctx, "Above")
            test.field = ui.UiId(&test.ctx, "To")
            UiComplete(&test.ctx, "To", test.text[:], &test.length, names[:])
            _, submitted := ui.UiTextField(&test.ctx, "To", test.text[:], &test.length, {ui.Fixed(300), {}})
            if submitted { test.submits += 1 }
            ui.UiButton(&test.ctx, "Below")
        }
        ui.UiEnd(&test.ctx)
    }
    away: ui.Input = {mouse_position = {-100, -100}}
    type :: proc(test: ^Test, text: string) {
        input: ui.Input = {mouse_position = {-100, -100}}
        input.text_count = u8(copy(input.text[:], text))
        frame(test, input)
        frame(test, {mouse_position = {-100, -100}})
    }
    selected :: proc(test: ^Test) -> (name: string, count: int, first: ui.Rect) {
        for command in ui.UiCommands(&test.ctx) {
            if command.kind != .DRAW || command.info.kind != .DROPDOWN_ITEM { continue }
            if count == 0 { first = command.info.rect }
            count += 1
            if .SELECTED in command.info.flags { name = command.info.name }
        }
        return
    }
    frame(test, away)
    ui.UiFocus(&test.ctx, test.field)
    frame(test, away)
    type(test, "hi ")
    type(test, "@a")
    name, count, first := selected(test)
    testing.expect_value(t, count, 3)                           // Ada, Alan, Grace: all have the letter
    testing.expect_value(t, name, "Ada")
    field, _ := ui.UiElementRect(&test.ctx, test.field)
    testing.expect(t, first.y >= field.y + field.w - 1 && first.x > field.x + ui.DEFAULT_METRICS.font_size, "under the field, at the caret")
    // down chooses in the list: the focus does not go to the button below
    frame(test, {mouse_position = {-100, -100}, actions = {.DOWN}})
    frame(test, away)
    name, _, _ = selected(test)
    testing.expect_value(t, name, "Alan")
    testing.expect_value(t, ui.UiFocused(&test.ctx), test.field)
    // Enter writes the name in and does not submit the field
    frame(test, {mouse_position = {-100, -100}, keys = {.ENTER}, actions = {.ACCEPT}})
    testing.expect_value(t, string(test.text[:test.length]), "hi @Alan ")
    testing.expect_value(t, test.submits, 0)
    frame(test, away)
    // undo gives the typed word back, redo the name
    frame(test, {mouse_position = {-100, -100}, actions = {.UNDO}})
    testing.expect_value(t, string(test.text[:test.length]), "hi @a")
    frame(test, {mouse_position = {-100, -100}, actions = {.REDO}})
    testing.expect_value(t, string(test.text[:test.length]), "hi @Alan ")
    frame(test, away)
    // the list is closed: Enter submits, and up moves the focus again
    _, count, _ = selected(test)
    testing.expect_value(t, count, 0)
    frame(test, {mouse_position = {-100, -100}, keys = {.ENTER}})
    testing.expect_value(t, test.submits, 1)
    frame(test, away)
    frame(test, {mouse_position = {-100, -100}, actions = {.UP}})
    frame(test, away)
    testing.expect_value(t, ui.UiFocused(&test.ctx), test.other)
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_the_completion_list_stands_above_the_caret_where_it_does_not_fit_below :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        text: [64]u8,
        length: int,
        area: ui.Id,
        top: f32,                   // where the window is
        screen: ui.Vec2,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    frame :: proc(test: ^Test, input: ui.Input) {
        files: [5]string = {"main.odin", "layout.odin", "README.md", "markdown.odin", "render.odin"}
        ui.UiBegin(&test.ctx, input, 1.0 / 60, test.screen, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, test.top}, {ui.Fixed(500), {}}) {
            test.area = ui.UiId(&test.ctx, "Message")
            UiComplete(&test.ctx, "Message", test.text[:], &test.length, files[:])
            UiTextArea(&test.ctx, "Message", test.text[:], &test.length, {ui.Fixed(400), ui.Fixed(60)})
        }
        ui.UiEnd(&test.ctx)
    }
    rows :: proc(test: ^Test) -> (count: int, top: f32, bottom: f32) {
        top = 1e9
        for command in ui.UiCommands(&test.ctx) {
            if command.kind != .DRAW || command.info.kind != .DROPDOWN_ITEM { continue }
            count += 1
            top = min(top, command.info.rect.y)
            bottom = max(bottom, command.info.rect.y + command.info.rect.w)
        }
        return
    }
    open :: proc(test: ^Test) {
        away: ui.Input = {mouse_position = {-100, -100}}
        for _ in 0 ..< 3 { frame(test, away) }
        ui.UiFocus(&test.ctx, test.area)
        frame(test, away)
        input: ui.Input = away
        input.text_count = u8(copy(input.text[:], "@"))
        frame(test, input)
        frame(test, away)
        frame(test, away)
    }
    // plenty of room below: the list is below the row of the caret, as before
    test.screen, test.top = {800, 600}, 100
    open(test)
    area, _ := ui.UiElementRect(&test.ctx, test.area)
    count, top, bottom := rows(test)
    testing.expect_value(t, count, 5)
    testing.expect(t, top >= area.y + ui.DEFAULT_METRICS.font_size, "below the caret")
    // the window is low on the screen: the list would end below it, so it stands above the row of the caret and inside of the screen
    test.length = 0
    ui.UiTextSelectionClear(&test.ctx)
    test.screen, test.top = {800, 600}, 540
    open(test)
    area, _ = ui.UiElementRect(&test.ctx, test.area)
    count, top, bottom = rows(test)
    testing.expect_value(t, count, 5)
    testing.expect(t, bottom <= area.y + ui.DEFAULT_METRICS.padding.y + 1 && top >= 0, "above the row of the caret, inside of the screen")
    testing.expect(t, bottom - top >= f32(count) * ui.DEFAULT_METRICS.control_height - 1, "the rows are all there")
    // no room above either (a tall list in a short screen): it stays below, where there is more of it to see
    test.length = 0
    test.screen, test.top = {800, 120}, 40
    open(test)
    area, _ = ui.UiElementRect(&test.ctx, test.area)
    count, top, bottom = rows(test)
    testing.expect(t, count >= 1, "the rows that are on the screen are drawn")
    testing.expect(t, top >= area.y + ui.DEFAULT_METRICS.font_size, "below the caret when there is no room above")
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_the_items_of_a_completion_list_are_ranked_and_tell_the_style_what_matched :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        text: [64]u8,
        length: int,
        area: ui.Id,
        items: []string,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    frame :: proc(test: ^Test, input: ui.Input) {
        ui.UiBegin(&test.ctx, input, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(500), {}}) {
            test.area = ui.UiId(&test.ctx, "Message")
            UiComplete(&test.ctx, "Message", test.text[:], &test.length, test.items)
            UiTextArea(&test.ctx, "Message", test.text[:], &test.length, {ui.Fixed(400), ui.Fixed(100)})
        }
        ui.UiEnd(&test.ctx)
    }
    away: ui.Input = {mouse_position = {-100, -100}}
    type :: proc(test: ^Test, text: string) {
        input: ui.Input = {mouse_position = {-100, -100}}
        input.text_count = u8(copy(input.text[:], text))
        frame(test, input)
        frame(test, {mouse_position = {-100, -100}})
    }
    Row :: struct { name: string, from: int, to: int }
    rows :: proc(test: ^Test) -> (result: [COMPLETE_ROWS]Row, count: int) {
        for command in ui.UiCommands(&test.ctx) {
            if command.kind != .DRAW || command.info.kind != .DROPDOWN_ITEM || count == COMPLETE_ROWS { continue }
            result[count] = {command.info.name, command.info.cursor, command.info.anchor}
            count += 1
        }
        return
    }
    // a prefix first, the start of a part next (after an underscore, a dot), then the rest: each in the order of the items
    test.items = {"format.odin", "main.odin", "go_main", "mark.md", "Domain", "a.Main"}
    for _ in 0 ..< 3 { frame(test, away) }
    ui.UiFocus(&test.ctx, test.area)
    frame(test, away)
    type(test, "@")
    list, count := rows(test)
    testing.expect_value(t, count, 6)
    testing.expect(t, list[0].name == "format.odin" && list[0].from == 0 && list[0].to == 0, "no word: all of them in order, nothing marked")
    type(test, "ma")
    list, count = rows(test)
    testing.expect_value(t, count, 6)
    expected: [6]Row = {{"main.odin", 0, 2}, {"mark.md", 0, 2}, {"go_main", 3, 5}, {"a.Main", 2, 4}, {"format.odin", 3, 5}, {"Domain", 2, 4}}
    for want, i in expected {
        testing.expectf(t, list[i] == want, "row %d is %v, not %v", i, list[i], want)
    }
    // the first of the items is not the first of the list when an item that starts with the word comes later: more than the rows there are
    many: [12]string = {"xma0", "xma1", "xma2", "xma3", "xma4", "xma5", "xma6", "xma7", "xma8", "xma9", "ma_late", "Ma_last"}
    test.items = many[:]
    test.length = 0
    ui.UiTextSelectionClear(&test.ctx)
    type(test, "@ma")
    list, count = rows(test)
    testing.expect_value(t, count, COMPLETE_ROWS)
    testing.expect(t, list[0].name == "ma_late" && list[1].name == "Ma_last" && list[2].name == "xma0", "the prefix matches come first, also from the end of the items")
    testing.expect(t, list[0].from == 0 && list[0].to == 2 && list[2].from == 1 && list[2].to == 3)
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_a_long_completion_list_scrolls_with_the_arrow_keys_and_the_wheel :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 512, 64, 4096),
        ctx: ui.Context,
        style: ui.Style,
        text: [64]u8,
        length: int,
        area: ui.Id,
        names: [30]string,
        labels: [30][8]u8,
        item: int,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    for i in 0 ..< len(test.names) {
        digits: int = copy(test.labels[i][:], "item")
        test.labels[i][digits] = u8('a' + i / 10)
        test.labels[i][digits + 1] = u8('0' + i % 10)
        test.names[i] = string(test.labels[i][:digits + 2])
    }
    frame :: proc(test: ^Test, input: ui.Input) {
        ui.UiBegin(&test.ctx, input, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(500), {}}) {
            test.area = ui.UiId(&test.ctx, "Message")
            inserted, item := UiComplete(&test.ctx, "Message", test.text[:], &test.length, test.names[:])
            if inserted { test.item = item }
            UiTextArea(&test.ctx, "Message", test.text[:], &test.length, {ui.Fixed(400), ui.Fixed(100)})
        }
        ui.UiEnd(&test.ctx)
    }
    away: ui.Input = {mouse_position = {-100, -100}}
    rows :: proc(test: ^Test) -> (count: int, first: string, selected: string) {
        for command in ui.UiCommands(&test.ctx) {
            if command.kind != .DRAW || command.info.kind != .DROPDOWN_ITEM { continue }
            if count == 0 { first = command.info.name }
            count += 1
            if .SELECTED in command.info.flags { selected = command.info.name }
        }
        return
    }
    frame(test, away)
    ui.UiFocus(&test.ctx, test.area)
    frame(test, away)
    input: ui.Input = away
    input.text_count = u8(copy(input.text[:], "@"))
    frame(test, input)
    frame(test, away)
    count, first, selected := rows(test)
    testing.expect_value(t, count, COMPLETE_ROWS)
    testing.expect(t, first == test.names[0] && selected == test.names[0])
    // down past the last row in view: the list scrolls and keeps the choice in sight
    for _ in 0 ..< 10 {
        frame(test, {mouse_position = {-100, -100}, actions = {.DOWN}})
        frame(test, away)
    }
    count, first, selected = rows(test)
    testing.expect_value(t, count, COMPLETE_ROWS)
    testing.expect(t, selected == test.names[10], "the tenth is chosen")
    testing.expect(t, first == test.names[3], "and the view moved: it holds the rows 3 to 10")
    // up again to the top of the view and past it
    for _ in 0 ..< 9 {
        frame(test, {mouse_position = {-100, -100}, actions = {.UP}})
        frame(test, away)
    }
    count, first, selected = rows(test)
    testing.expect(t, selected == test.names[1] && first == test.names[1])
    // up from the first goes round to the last
    for _ in 0 ..< 2 {
        frame(test, {mouse_position = {-100, -100}, actions = {.UP}})
        frame(test, away)
    }
    _, first, selected = rows(test)
    testing.expect(t, selected == test.names[29] && first == test.names[22], "round to the end of the list")
    // Enter writes the chosen item, even when it was not in view at the start
    frame(test, {mouse_position = {-100, -100}, keys = {.ENTER}})
    testing.expect_value(t, string(test.text[:test.length]), "@itemc9 ")
    testing.expect_value(t, test.item, 29)
}

@(test)
test_the_completion_list_is_pushed_in_from_the_right_edge :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        text: [64]u8,
        length: int,
        area: ui.Id,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    screen: ui.Vec2 = {220, 600}
    frame :: proc(test: ^Test, input: ui.Input, screen: ui.Vec2) {
        files: [5]string = {"main.odin", "layout.odin", "README.md", "markdown.odin", "render.odin"}
        ui.UiBegin(&test.ctx, input, 1.0 / 60, screen, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(200), {}}) {
            test.area = ui.UiId(&test.ctx, "Message")
            UiComplete(&test.ctx, "Message", test.text[:], &test.length, files[:])
            UiTextArea(&test.ctx, "Message", test.text[:], &test.length, {ui.Fixed(190), ui.Fixed(60)})
        }
        ui.UiEnd(&test.ctx)
    }
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away, screen) }
    ui.UiFocus(&test.ctx, test.area)
    frame(test, away, screen)
    typed: ui.Input = away
    typed.text_count = u8(copy(typed.text[:], "see you at @"))      // the caret is near the right end of the area
    frame(test, typed, screen)
    frame(test, away, screen)
    frame(test, away, screen)
    count: int
    left: f32 = 1e9
    right: f32
    for command in ui.UiCommands(&test.ctx) {
        if command.kind != .DRAW || command.info.kind != .DROPDOWN_ITEM { continue }
        count += 1
        left = min(left, command.info.rect.x)
        right = max(right, command.info.rect.x + command.info.rect.z)
    }
    testing.expect_value(t, count, 5)
    testing.expect(t, left >= 0 && right <= screen.x + 0.01, "the rows are inside of the width of the screen")
}
