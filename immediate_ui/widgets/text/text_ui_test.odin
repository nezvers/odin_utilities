#+build !js

package ui_text

import "core:testing"
import th "../../harness"
import ui "../.."

@(private = "file")
areaFrame :: proc(harness: ^th.Harness, input: ui.Input, buffer: []u8, length: ^int) -> bool {
    th.frame(harness, input)
    ui.UiButton(&harness.ctx, "Above")
    changed := UiTextArea(&harness.ctx, "Notes", buffer, length, {ui.Fixed(100), ui.Fixed(60)})
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return changed
}

@(private = "file")
areaType :: proc(harness: ^th.Harness, text: string, buffer: []u8, length: ^int) {
    input: ui.Input = th.pointerAt({50, 60})
    copy(input.text[:], text)
    input.text_count = u8(len(text))
    areaFrame(harness, input, buffer, length)
}

@(private = "file")
areaKey :: proc(harness: ^th.Harness, buffer: []u8, length: ^int, keys: ui.Keys = {}, actions: ui.Actions = {}, modifiers: ui.Modifiers = {}) {
    input: ui.Input = th.pointerAt({50, 60})
    input.keys, input.actions, input.modifiers = keys, actions, modifiers
    areaFrame(harness, input, buffer, length)
}

@(test)
test_the_rows_of_a_text_break_at_words_new_lines_and_too_long_words :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    th.frame(harness)
    ctx: ^ui.Context = &harness.ctx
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
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    buffer: [128]u8
    length: int
    for _ in 0 ..< 2 { areaFrame(harness, th.pointerAt({50, 60}), buffer[:], &length) }
    areaFrame(harness, th.pointerAt({50, 60}, true, true), buffer[:], &length)
    areaFrame(harness, th.pointerAt({50, 60}, false, false, true), buffer[:], &length)
    areaType(harness, "one", buffer[:], &length)
    areaKey(harness, buffer[:], &length, keys = {.ENTER})
    areaType(harness, "two", buffer[:], &length)
    testing.expect_value(t, string(buffer[:length]), "one\ntwo")
    state: ^ui.WidgetState = ui.stateFind(&harness.ctx, ui.UiIdPath("Notes"))
    testing.expect_value(t, state.cursor, 7)
    // up: the same column on the row above, and the focus stays in the area (the button above it does not take it)
    areaKey(harness, buffer[:], &length, actions = {.UP})
    testing.expect_value(t, state.cursor, 3)
    testing.expect_value(t, harness.ctx.focus, ui.UiIdPath("Notes"))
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
    count: int = ui.UiClipboardGet(&harness.ctx, clipboard[:])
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
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    buffer: [256]u8
    length: int
    for _ in 0 ..< 2 { areaFrame(harness, th.pointerAt({50, 60}), buffer[:], &length) }
    areaFrame(harness, th.pointerAt({50, 60}, true, true), buffer[:], &length)
    areaFrame(harness, th.pointerAt({50, 60}, false, false, true), buffer[:], &length)
    // ten rows in a box of 60 pixels: the view follows the cursor down
    for i in 0 ..< 10 {
        areaType(harness, "row", buffer[:], &length)
        _ = i
        areaKey(harness, buffer[:], &length, keys = {.ENTER})
    }
    state: ^ui.WidgetState = ui.stateFind(&harness.ctx, ui.UiIdPath("Notes"))
    testing.expect(t, state.scroll.y < -50, "the view went down with the cursor")
    areaKey(harness, buffer[:], &length, keys = {.HOME}, actions = {.TEXT_START}, modifiers = {.CTRL})
    testing.expect_value(t, state.scroll.y, 0)                           // and back up when the cursor does
    // a scrollbar is declared while the text is longer than the box
    areaKey(harness, buffer[:], &length)
    testing.expect(t, th.seen.kinds[.SCROLLBAR] > 0)
    // the text is cut into rows by the width: the words of a long line wrap
    length = 0
    areaType(harness, "alpha beta gamma delta ", buffer[:], &length)
    areaType(harness, "epsilon zeta", buffer[:], &length)
    areaKey(harness, buffer[:], &length)
    areaFrame(harness, th.pointerAt({50, 60}), buffer[:], &length)
    testing.expect(t, areaLines(&harness.ctx, string(buffer[:length]), 100 - 2 * ui.DEFAULT_METRICS.padding.x - ui.DEFAULT_METRICS.scrollbar_width, true) > 2)
}

@(test)
test_the_rows_of_a_text_area_are_kept_while_nothing_they_depend_on_changes :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    buffer: [256]u8
    length: int
    text :: "the quick brown fox jumps over the lazy dog and runs away"
    copy(buffer[:], text)
    length = len(text)
    for _ in 0 ..< 4 { areaFrame(harness, th.pointerAt({-10, -10}), buffer[:], &length) }
    caches: ^AreaCaches = &areaState(&harness.ctx).caches
    testing.expect(t, caches.hits > 0 && caches.misses >= 1, "the rows come from the cache after the first frames")
    hits, misses := caches.hits, caches.misses
    measures: u64 = harness.ctx.measure_cache.misses
    for _ in 0 ..< 5 { areaFrame(harness, th.pointerAt({-10, -10}), buffer[:], &length) }
    testing.expect_value(t, caches.misses, misses)                               // nothing was found again
    testing.expect(t, caches.hits >= hits + 5)
    testing.expect_value(t, harness.ctx.measure_cache.misses, measures)
    // an edit changes the text: found again, and the rows are right
    buffer[length] = 'X'
    length += 1
    areaFrame(harness, th.pointerAt({-10, -10}), buffer[:], &length)
    testing.expect(t, caches.misses > misses)
    after: u64 = caches.misses
    count: int = areaLines(&harness.ctx, string(buffer[:length]), 100 - 2 * ui.DEFAULT_METRICS.padding.x - ui.DEFAULT_METRICS.scrollbar_width, true)
    testing.expect(t, count > 2)
    for _ in 0 ..< 3 { areaFrame(harness, th.pointerAt({-10, -10}), buffer[:], &length) }
    testing.expect_value(t, caches.misses, after)
    // a new font or UI scale: the measure cache is cleared, the rows are not trusted
    ui.UiMeasureCacheClear(&harness.ctx)
    areaFrame(harness, th.pointerAt({-10, -10}), buffer[:], &length)
    testing.expect(t, caches.misses > after)
    testing.expect_value(t, harness.ctx.problems, ui.Problems{})
}

@(private = "file")
readOnlyFieldFrame :: proc(harness: ^th.Harness, input: ui.Input, buffer: []u8, length: ^int) -> bool {
    th.frame(harness, input)
    changed, _ := ui.UiTextField(&harness.ctx, "Field", buffer, length, {ui.Fixed(200), ui.Fixed(28)}, false, true)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return changed
}

@(private = "file")
readOnlyAreaFrame :: proc(harness: ^th.Harness, input: ui.Input, buffer: []u8, length: ^int) -> bool {
    th.frame(harness, input)
    changed := UiTextArea(&harness.ctx, "Area", buffer, length, {ui.Fixed(200), ui.Fixed(80)}, true, false, nil, nil, true)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return changed
}

// A text that is to be read, selected and copied (an invite code, a log): nothing changes it
@(test)
test_a_read_only_field_and_area_can_be_selected_and_copied_but_not_changed :: proc(t: ^testing.T) {
    Case :: struct { area: bool }
    for item in ([]Case{{false}, {true}}) {
        harness: ^th.Harness = new(th.Harness)
        defer free(harness)
        th.harnessInit(harness)
        buffer: [64]u8
        text: string = "ABCDE-FGHIJ-KLMNO"
        length: int = copy(buffer[:], text)
        frame_of :: proc(harness: ^th.Harness, area: bool, input: ui.Input, buffer: []u8, length: ^int) -> bool {
            return readOnlyAreaFrame(harness, input, buffer, length) if area else readOnlyFieldFrame(harness, input, buffer, length)
        }
        at: ui.Vec2 = {20, 10}
        for _ in 0 ..< 2 { frame_of(harness, item.area, th.pointerAt(at), buffer[:], &length) }
        frame_of(harness, item.area, th.pointerAt(at, true, true), buffer[:], &length)
        frame_of(harness, item.area, th.pointerAt(at, false, false, true), buffer[:], &length)
        testing.expect(t, harness.ctx.focus != 0, "a read only text has the focus: it can be selected")

        // select all and copy: the clipboard has the text
        select: ui.Input = th.pointerAt(at)
        select.actions = {.SELECT_ALL, .COPY}
        frame_of(harness, item.area, select, buffer[:], &length)
        clip: [64]u8
        copied: int = ui.UiClipboardGet(&harness.ctx, clip[:])
        testing.expect_value(t, string(clip[:copied]), text)

        // nothing of this changes the text
        typing: ui.Input = th.pointerAt(at)
        copy(typing.text[:], "xyz")
        typing.text_count = 3
        testing.expect(t, !frame_of(harness, item.area, typing, buffer[:], &length), "typing")
        back: ui.Input = th.pointerAt(at)
        back.keys = {.BACKSPACE}
        back.actions = {.TEXT_BACKSPACE}
        testing.expect(t, !frame_of(harness, item.area, back, buffer[:], &length), "backspace")
        delete_key: ui.Input = th.pointerAt(at)
        delete_key.keys = {.DELETE}
        delete_key.actions = {.TEXT_DELETE}
        testing.expect(t, !frame_of(harness, item.area, delete_key, buffer[:], &length), "delete")
        enter: ui.Input = th.pointerAt(at)
        enter.keys = {.ENTER}
        testing.expect(t, !frame_of(harness, item.area, enter, buffer[:], &length), "enter")
        cut: ui.Input = th.pointerAt(at)
        cut.actions = {.SELECT_ALL, .CUT}
        testing.expect(t, !frame_of(harness, item.area, cut, buffer[:], &length), "cut")
        copied = ui.UiClipboardGet(&harness.ctx, clip[:])
        testing.expect_value(t, string(clip[:copied]), text)                            // cut copied, and removed nothing
        ui.UiClipboardSet(&harness.ctx, "pasted text")
        paste: ui.Input = th.pointerAt(at)
        paste.actions = {.PASTE}
        testing.expect(t, !frame_of(harness, item.area, paste, buffer[:], &length), "paste")
        undo: ui.Input = th.pointerAt(at)
        undo.actions = {.UNDO}
        testing.expect(t, !frame_of(harness, item.area, undo, buffer[:], &length), "undo")
        testing.expect_value(t, string(buffer[:length]), text)

        // the caret and the selection still move: a part of the text can be selected and copied
        id: ui.Id = ui.UiIdPath("Area" if item.area else "Field")
        left: ui.Input = th.pointerAt(at)
        left.keys = {.LEFT}
        left.actions = {.TEXT_LEFT}
        frame_of(harness, item.area, left, buffer[:], &length)                         // the selection (all of it) closes at its start
        cursor, anchor, found := ui.UiTextCursor(&harness.ctx, id)
        testing.expect(t, found)
        testing.expect_value(t, cursor, 0)
        testing.expect_value(t, anchor, 0)
        right: ui.Input = th.pointerAt(at)
        right.keys = {.RIGHT}
        right.actions = {.TEXT_RIGHT}
        for _ in 0 ..< 3 { frame_of(harness, item.area, right, buffer[:], &length) }
        cursor, anchor, _ = ui.UiTextCursor(&harness.ctx, id)
        testing.expect_value(t, cursor, 3)
        // shift + right selects the next characters, and copy gives them
        shift_right: ui.Input = th.pointerAt(at)
        shift_right.keys = {.RIGHT}
        shift_right.actions = {.TEXT_RIGHT}
        shift_right.modifiers = {.SHIFT}
        for _ in 0 ..< 2 { frame_of(harness, item.area, shift_right, buffer[:], &length) }
        copy_part: ui.Input = th.pointerAt(at)
        copy_part.actions = {.COPY}
        frame_of(harness, item.area, copy_part, buffer[:], &length)
        copied = ui.UiClipboardGet(&harness.ctx, clip[:])
        testing.expect_value(t, string(clip[:copied]), "DE")
    }
}

@(test)
test_the_handles_of_a_selection_in_a_text_area_move_its_ends_under_a_finger :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    buffer: [64]u8
    length: int = copy(buffer[:], "one two three")
    step :: proc(harness: ^th.Harness, input: ui.Input, buffer: []u8, length: ^int) {
        input: ui.Input = input
        input.touch = true
        areaFrame(harness, input, buffer, length)
    }
    for _ in 0 ..< 3 { step(harness, th.pointerAt({500, 500}), buffer[:], &length) }
    id: ui.Id = ui.UiIdPath("Notes")
    state: ^ui.WidgetState = ui.stateFind(&harness.ctx, id)
    harness.ctx.focus = id
    state.anchor, state.cursor = 0, 3
    for _ in 0 ..< 3 { step(harness, th.pointerAt({500, 500}), buffer[:], &length) }
    grips: ^ui.TouchGrips = &harness.ctx.grips
    testing.expect(t, grips.handle_shown[0] && grips.handle_shown[1], "both ends of the selection have a handle")
    grip: ui.Vec2 = grips.handle_at[1]
    step(harness, th.pointerAt(grip, true, true), buffer[:], &length)
    testing.expect_value(t, grips.grab, 2)
    for i in 1 ..= 10 { step(harness, th.pointerAt(grip + {f32(i) * 6, 0}, true), buffer[:], &length) }
    step(harness, th.pointerAt(grip + {60, 0}, false, false, true), buffer[:], &length)
    testing.expect_value(t, state.anchor, 0)
    testing.expect(t, state.cursor > 3, "the end followed the finger along the row")
}
