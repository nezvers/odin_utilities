#+build !js

package ui

import "core:testing"

@(private = "file")
measure :: proc(ctx: ^Context, text: string, font_size: f32) -> Vec2 {
    return {f32(len(text)) * font_size * 0.5, font_size}
}

@(private = "file")
Extra :: struct {
    storage: Storage(128, 256, 64, 2048),
    ctx: Context,
    style: Style,
    // what the widgets of `declare` work on and gave back
    on: bool,
    chips: [2]bool,
    tag_clicked: bool,
    tag_removed: bool,
    segment: int,
    segment_changed: int,
    crumb: int,
    saved: int,
    row_clicks: int,
}

@(private = "file")
extraInit :: proc(extra: ^Extra) {
    extra.style = {metrics = DEFAULT_METRICS}
    UiInit(&extra.ctx, &extra.storage, measure)
    extra.crumb = -1
}

// One frame with every widget of the file in a column at the top left of the screen
@(private = "file")
declare :: proc(extra: ^Extra, input: Input) {
    ctx: ^Context = &extra.ctx
    UiBegin(ctx, input, 1.0 / 60, {600, 600}, &extra.style)
    if UiWindow(ctx, "window", {0, 0}, {Fixed(500), {}}) {
        if UiButton(ctx, "Save", icon = .CHECK) { extra.saved += 1 }
        UiButton(ctx, "Plain")
        UiButton(ctx, "##only", icon = .CLOSE)
        UiSwitch(ctx, "Notify", &extra.on)
        if UiChip(ctx, "Wayland", extra.chips[0]) { extra.chips[0] = !extra.chips[0] }
        if UiChip(ctx, "Folder", extra.chips[1], .FOLDER) { extra.chips[1] = !extra.chips[1] }
        clicked, removed := UiTag(ctx, "odin")
        extra.tag_clicked = extra.tag_clicked || clicked
        extra.tag_removed = extra.tag_removed || removed
        labels: [3]string = {"Compact", "Comfortable", "Spacious"}
        if UiSegmented(ctx, "density", labels[:], &extra.segment) { extra.segment_changed += 1 }
        parts: [3]string = {"root", "folder", "here"}
        if clicked_part := UiBreadcrumbs(ctx, "path", parts[:]); clicked_part >= 0 { extra.crumb = clicked_part }
        UiBadge(ctx, "Failed", .DANGER)
        UiAvatar(ctx, "AL", {10, 20, 30, 255})
        UiSpinner(ctx)
        UiTitle(ctx, "A title")
        UiLabelDim(ctx, "a hint")
        UiLabel(ctx, "plain text")
        if UiCard(ctx, "Card") { UiLabel(ctx, "in the card") }
        // a row of the program that takes clicks
        row: Id = UiId(ctx, "row")
        if UiInteract(ctx, row).clicked { extra.row_clicks += 1 }
        ElementOpen(ctx, {id = row, layout = {size = {Grow(), Fixed(20)}}, hit = {.INTERACTIVE}, draw = {kind = .SELECTABLE}})
        ElementClose(ctx)
    }
    UiEnd(ctx)
}

@(private = "file")
idle :: proc(extra: ^Extra, frames: int = 1) {
    for _ in 0 ..< frames { declare(extra, {mouse_position = {-100, -100}}) }
}

// A click of the pointer at a point: over it, down, up
@(private = "file")
clickAt :: proc(extra: ^Extra, point: Vec2) {
    declare(extra, {mouse_position = point})
    declare(extra, {mouse_position = point, mouse_down = true, mouse_pressed = true})
    declare(extra, {mouse_position = point, mouse_released = true})
    declare(extra, {mouse_position = {-100, -100}})
}

@(private = "file")
rectOf :: proc(t: ^testing.T, extra: ^Extra, id: Id) -> Rect {
    rect, found := UiElementRect(&extra.ctx, id)
    testing.expect(t, found && rect.z > 0, "the element was laid out")
    return rect
}

@(private = "file")
centerOf :: proc(t: ^testing.T, extra: ^Extra, id: Id) -> Vec2 {
    rect: Rect = rectOf(t, extra, id)
    return {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
}

// The draw info of the element with an id in the commands of the last frame
@(private = "file")
infoOf :: proc(extra: ^Extra, id: Id) -> (info: DrawInfo, found: bool) {
    for command in UiCommands(&extra.ctx) {
        if command.kind == .DRAW && command.info.id == id { return command.info, true }
    }
    return
}

// The draw info of the first text line that says `text`
@(private = "file")
textInfo :: proc(extra: ^Extra, text: string) -> (info: DrawInfo, found: bool) {
    for command in UiCommands(&extra.ctx) {
        if command.kind == .DRAW && command.info.kind == .LABEL && command.info.text == text { return command.info, true }
    }
    return
}

@(test)
test_a_button_carries_its_icon_and_makes_room_for_it :: proc(t: ^testing.T) {
    extra: ^Extra = new(Extra)
    defer free(extra)
    extraInit(extra)
    idle(extra, 2)
    metrics: Metrics = DEFAULT_METRICS
    save: Rect = rectOf(t, extra, UiIdPath("window", "Save"))
    // the name and the padding, and the picture with its gap before the name
    testing.expect_value(t, save.z, 4 * metrics.font_size * 0.5 + metrics.padding.x * 2 + metrics.font_size + 6)
    plain: Rect = rectOf(t, extra, UiIdPath("window", "Plain"))
    testing.expect_value(t, plain.z, 5 * metrics.font_size * 0.5 + metrics.padding.x * 2)
    // an icon and no name that is shown: a square
    only: Rect = rectOf(t, extra, UiIdPath("window", "##only"))
    testing.expect_value(t, only.z, metrics.control_height)
    testing.expect_value(t, only.w, metrics.control_height)
    info, found := infoOf(extra, UiIdPath("window", "Save"))
    testing.expect(t, found)
    testing.expect_value(t, info.icon, Icon.CHECK)
    testing.expect_value(t, info.name, "Save")
    info, _ = infoOf(extra, UiIdPath("window", "Plain"))
    testing.expect_value(t, info.icon, Icon.NONE)
    info, _ = infoOf(extra, UiIdPath("window", "##only"))
    testing.expect_value(t, info.icon, Icon.CLOSE)
    testing.expect_value(t, info.name, "")
    clickAt(extra, centerOf(t, extra, UiIdPath("window", "Save")))
    testing.expect_value(t, extra.saved, 1)
    testing.expect_value(t, UiProblems(&extra.ctx), Problems{})
}

@(test)
test_a_switch_flips_and_its_knob_slides :: proc(t: ^testing.T) {
    extra: ^Extra = new(Extra)
    defer free(extra)
    extraInit(extra)
    idle(extra, 2)
    id: Id = UiIdPath("window", "Notify")
    info, found := infoOf(extra, id)
    testing.expect(t, found && info.kind == .SWITCH)
    testing.expect(t, .ON not_in info.flags)
    testing.expect_value(t, info.value, 0)
    testing.expect(t, info.ratio > 20, "the style is told how wide the track is")
    clickAt(extra, centerOf(t, extra, id))
    testing.expect(t, extra.on)
    info, _ = infoOf(extra, id)
    testing.expect(t, .ON in info.flags)
    testing.expect(t, info.value > 0 && info.value < 1, "the knob is on its way a frame after the click")
    idle(extra, 120)
    info, _ = infoOf(extra, id)
    testing.expect(t, info.value > 0.99, "and arrives")
    clickAt(extra, centerOf(t, extra, id))
    testing.expect(t, !extra.on)
}

@(test)
test_chips_are_chosen_and_a_tag_is_removed_by_its_cross :: proc(t: ^testing.T) {
    extra: ^Extra = new(Extra)
    defer free(extra)
    extraInit(extra)
    idle(extra, 2)
    wayland: Id = UiIdPath("window", "Wayland")
    folder: Id = UiIdPath("window", "Folder")
    before: Rect = rectOf(t, extra, wayland)
    info, _ := infoOf(extra, wayland)
    testing.expect(t, info.kind == .CHIP && .SELECTED not_in info.flags)
    clickAt(extra, centerOf(t, extra, wayland))
    testing.expect(t, extra.chips[0] && !extra.chips[1])
    info, _ = infoOf(extra, wayland)
    testing.expect(t, .SELECTED in info.flags)
    // a chosen chip without an icon gets room for its check mark; one with an icon always has the room
    after: Rect = rectOf(t, extra, wayland)
    testing.expect(t, after.z > before.z)
    info, _ = infoOf(extra, folder)
    testing.expect_value(t, info.icon, Icon.FOLDER)

    // the tag: a click on its name is a click, a click on the cross at its right end takes it away
    tag: Id = UiIdPath("window", "odin")
    rect: Rect = rectOf(t, extra, tag)
    info, _ = infoOf(extra, tag)
    testing.expect(t, info.kind == .CHIP && info.actual == 1 && info.ratio > 0, "a tag is a chip with a cross")
    clickAt(extra, {rect.x + 12, rect.y + rect.w * 0.5})
    testing.expect(t, extra.tag_clicked && !extra.tag_removed)
    extra.tag_clicked = false
    clickAt(extra, {rect.x + rect.z - 8, rect.y + rect.w * 0.5})
    testing.expect(t, extra.tag_removed && !extra.tag_clicked)
}

@(test)
test_a_segment_is_chosen_and_breadcrumbs_tell_which_part_was_clicked :: proc(t: ^testing.T) {
    extra: ^Extra = new(Extra)
    defer free(extra)
    extraInit(extra)
    idle(extra, 2)
    track: Id = UiIdPath("window", "density")
    info, found := infoOf(extra, track)
    testing.expect(t, found && info.kind == .SEGMENTED)
    info, _ = infoOf(extra, IdFromIndex(0, track))
    testing.expect(t, info.kind == .SEGMENT && .SELECTED in info.flags && info.name == "Compact")
    clickAt(extra, centerOf(t, extra, IdFromIndex(2, track)))
    testing.expect_value(t, extra.segment, 2)
    testing.expect_value(t, extra.segment_changed, 1)
    clickAt(extra, centerOf(t, extra, IdFromIndex(2, track)))
    testing.expect_value(t, extra.segment_changed, 1)                           // the chosen one again: nothing changed
    info, _ = infoOf(extra, IdFromIndex(2, track))
    testing.expect(t, .SELECTED in info.flags)
    info, _ = infoOf(extra, IdFromIndex(0, track))
    testing.expect(t, .SELECTED not_in info.flags)

    // the last part is where the user is: it is marked and takes no click; the ones before it do
    path: Id = UiIdPath("window", "path")
    info, _ = infoOf(extra, IdFromIndex(2, path))
    testing.expect(t, info.kind == .BREADCRUMB && .SELECTED in info.flags && info.name == "here")
    clickAt(extra, centerOf(t, extra, IdFromIndex(2, path)))
    testing.expect_value(t, extra.crumb, -1)
    clickAt(extra, centerOf(t, extra, IdFromIndex(1, path)))
    testing.expect_value(t, extra.crumb, 1)
    clickAt(extra, centerOf(t, extra, IdFromIndex(0, path)))
    testing.expect_value(t, extra.crumb, 0)
    // an arrow between the parts
    arrows: int
    for command in UiCommands(&extra.ctx) {
        if command.kind == .DRAW && command.info.kind == .ICON && Icon(int(command.info.actual)) == .CHEVRON_RIGHT { arrows += 1 }
    }
    testing.expect_value(t, arrows, 2)
}

@(test)
test_badges_avatars_titles_and_cards_reach_the_style :: proc(t: ^testing.T) {
    extra: ^Extra = new(Extra)
    defer free(extra)
    extraInit(extra)
    idle(extra, 2)
    badge, avatar, spinner: DrawInfo
    panels: int
    for command in UiCommands(&extra.ctx) {
        if command.kind != .DRAW { continue }
        #partial switch command.info.kind {
        case .BADGE:
            badge = command.info
        case .AVATAR:
            avatar = command.info
        case .SPINNER:
            spinner = command.info
        case .PANEL:
            if command.info.name == "Card" { panels += 1 }
        }
    }
    testing.expect_value(t, badge.name, "Failed")
    testing.expect_value(t, Tone(int(badge.actual)), Tone.DANGER)
    testing.expect(t, badge.font_size < DEFAULT_METRICS.font_size, "a badge is small text")
    testing.expect_value(t, avatar.name, "AL")
    testing.expect_value(t, avatar.color, Color{10, 20, 30, 255})
    testing.expect(t, avatar.rect.z == avatar.rect.w && avatar.rect.z > DEFAULT_METRICS.control_height, "a disc")
    testing.expect(t, spinner.rect.z > 0)
    testing.expect_value(t, panels, 1)

    // texts carry the tags that were pushed when they were declared: a style draws a title strong and a hint dim
    title, title_found := textInfo(extra, "A title")
    hint, hint_found := textInfo(extra, "a hint")
    plain, plain_found := textInfo(extra, "plain text")
    card_title, card_title_found := textInfo(extra, "Card")
    testing.expect(t, title_found && hint_found && plain_found && card_title_found)
    testing.expect(t, DrawInfoHasTag(&title, "title") && !DrawInfoHasTag(&title, "dim"))
    testing.expect(t, title.font_size > DEFAULT_METRICS.font_size)
    testing.expect(t, DrawInfoHasTag(&hint, "dim") && !DrawInfoHasTag(&hint, "title"))
    testing.expect(t, !DrawInfoHasTag(&plain, "title") && !DrawInfoHasTag(&plain, "dim"))
    testing.expect(t, DrawInfoHasTag(&card_title, "title"), "the title of a card is a title")

    // an element of the program takes clicks through UiInteract
    clickAt(extra, centerOf(t, extra, UiIdPath("window", "row")))
    testing.expect_value(t, extra.row_clicks, 1)
    testing.expect_value(t, UiProblems(&extra.ctx), Problems{})
}

// A measure proc that knows two faces: a text inside of the tag "mono" is twice as wide
@(private = "file")
measureFaces :: proc(ctx: ^Context, text: string, font_size: f32) -> Vec2 {
    width: f32 = f32(len(text)) * font_size * 0.5
    return {width * 2 if UiMeasureHasTag(ctx, "mono") else width, font_size}
}

@(test)
test_a_drag_that_rests_over_a_widget_fires_once :: proc(t: ^testing.T) {
    Test :: struct {
        storage: Storage(64, 128, 32, 1024),
        ctx: Context,
        style: Style,
        source, folder, other: Id,
        fired: int,
        fired_other: int,
        payload: int,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = DEFAULT_METRICS}
    UiInit(&test.ctx, &test.storage, measureFaces)
    frame :: proc(test: ^Test, input: Input, delta_time: f32 = 0.1) {
        UiBegin(&test.ctx, input, delta_time, {800, 600}, &test.style)
        if UiWindow(&test.ctx, "window", {0, 0}, {Fixed(400), {}}) {
            test.source = UiId(&test.ctx, "file")
            UiButton(&test.ctx, "file", {Fixed(300), {}})
            UiDragSourceValue(&test.ctx, "file", &test.payload)
            test.folder = UiId(&test.ctx, "folder")
            UiButton(&test.ctx, "folder", {Fixed(300), {}})
            if UiDragRest(&test.ctx, "file", 0.5) { test.fired += 1 }
            test.other = UiId(&test.ctx, "other")
            UiButton(&test.ctx, "other", {Fixed(300), {}})
            if UiDragRest(&test.ctx, "picture", 0.5) { test.fired_other += 1 }
        }
        UiEnd(&test.ctx)
    }
    center :: proc(test: ^Test, id: Id) -> Vec2 {
        rect, _ := UiElementRect(&test.ctx, id)
        return {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    }
    for _ in 0 ..< 2 { frame(test, {mouse_position = {-100, -100}}) }
    from: Vec2 = center(test, test.source)
    over: Vec2 = center(test, test.folder)
    // the pointer rests over the folder without a drag: nothing
    for _ in 0 ..< 10 { frame(test, {mouse_position = over}) }
    testing.expect_value(t, test.fired, 0)
    // a drag from the file to the folder
    frame(test, {mouse_position = from})
    frame(test, {mouse_position = from, mouse_down = true, mouse_pressed = true})
    frame(test, {mouse_position = from + {20, 0}, mouse_down = true})
    _, dragging := UiDragging(&test.ctx)
    testing.expect(t, dragging)
    // it moves over the folder: no rest while it moves
    for i in 0 ..< 10 { frame(test, {mouse_position = over + {f32(i % 2) * 30, 0}, mouse_down = true}) }
    testing.expect_value(t, test.fired, 0)
    // it stands: after half a second it fires, once
    for _ in 0 ..< 4 { frame(test, {mouse_position = over, mouse_down = true}) }
    testing.expect_value(t, test.fired, 0)
    for _ in 0 ..< 4 { frame(test, {mouse_position = over, mouse_down = true}) }
    testing.expect_value(t, test.fired, 1)
    for _ in 0 ..< 20 { frame(test, {mouse_position = over + {1, 1}, mouse_down = true}) }
    testing.expect_value(t, test.fired, 1)
    // it moves and stands again: again
    frame(test, {mouse_position = over + {40, 0}, mouse_down = true})
    for _ in 0 ..< 10 { frame(test, {mouse_position = over + {40, 0}, mouse_down = true}) }
    testing.expect_value(t, test.fired, 2)
    // over a widget that waits for another kind: nothing
    for _ in 0 ..< 12 { frame(test, {mouse_position = center(test, test.other), mouse_down = true}) }
    testing.expect_value(t, test.fired_other, 0)
    testing.expect_value(t, test.fired, 2)
    frame(test, {mouse_position = {-100, -100}, mouse_released = true})
    frame(test, {mouse_position = {-100, -100}})
    _, dragging = UiDragging(&test.ctx)
    testing.expect(t, !dragging)
}

// In a narrow panel the path goes on in the next line instead of making the panel wider
@(test)
test_breadcrumbs_with_a_width_wrap :: proc(t: ^testing.T) {
    extra: ^Extra = new(Extra)
    defer free(extra)
    extraInit(extra)
    ctx: ^Context = &extra.ctx
    parts: [4]string = {"project", "a folder", "another folder", "the file"}
    for _ in 0 ..< 2 {
        UiBegin(ctx, {}, 1.0 / 60, {600, 600}, &extra.style)
        if UiColumn(ctx, {size = {Fixed(150), {}}}) {
            UiBreadcrumbs(ctx, "narrow", parts[:], Grow())
            UiBreadcrumbs(ctx, "free", parts[:])
        }
        UiEnd(ctx)
    }
    crumbs: [dynamic]Rect = make([dynamic]Rect, context.temp_allocator)
    for &element in ctx.elements[:ctx.element_count] { if element.decl.draw.kind == .BREADCRUMB { append(&crumbs, element.rect) } }
    if !testing.expect_value(t, len(crumbs), 8) { return }
    for crumb in crumbs[:4] { testing.expect(t, crumb.x + crumb.z <= 150) }
    testing.expect(t, crumbs[3].y > crumbs[0].y, "the last one is in another line")
    testing.expect(t, crumbs[7].x + crumbs[7].z > 150 && crumbs[7].y == crumbs[4].y, "without a width it is one line")
}
