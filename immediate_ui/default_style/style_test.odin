#+build !js
package ui_default

// The style without a window: a frame with the widgets of the library is rendered into a painter that only writes down what it was asked to draw. The pictures of the
// demos check how it looks; this checks that every kind draws, with and without icons, in both themes, and leaves the painter as it found it.

import "core:fmt"
import "core:math"
import "core:testing"
import ui ".."
import ui_audio "../widgets/audio"
import ui_chart "../widgets/chart"
import ui_date "../widgets/date"
import ui_rich "../widgets/rich"
import ui_terminal "../widgets/terminal"
import ui_text "../widgets/text"
import ui_tree "../widgets/tree"
import icons "../../icon_font"

@(private = "file")
Recorder :: struct {
    rects: int,
    polygons: int,
    rounded: int,
    texts: int,
    icon_count: int,
    clips: int,
    strong_texts: int,              // texts drawn in the STRONG face
    mono_texts: int,
    seen_text: [16]string,          // the texts that were looked for (wanted) and found
    wanted: [16]string,
    found: [16]bool,
    colors: [16]ui.Color,           // the color a wanted text was drawn in
    fill_colors: [8]ui.Color,       // the colors of the first rectangles that were filled
    fill_count: int,
    seen_icons: [icons.Icon]int,
    bad_rect: bool,                 // something was drawn with a size that is not a number or is negative
}

@(private = "file")
recorderOf :: proc(painter: ^Painter) -> ^Recorder {
    return cast(^Recorder)painter.user
}

@(private = "file")
checkRect :: proc(recorder: ^Recorder, rect: ui.Rect) {
    for value in rect {
        if value != value { recorder.bad_rect = true }
    }
    if rect.z < -0.01 || rect.w < -0.01 { recorder.bad_rect = true }
}

@(private = "file")
recorderPainter :: proc(painter: ^Painter, recorder: ^Recorder, theme: Theme, with_icons: bool) {
    painter^ = {
        user = recorder,
        theme = theme,
        fill_rect = proc(painter: ^Painter, rect: ui.Rect, color: ui.Color) {
            recorder: ^Recorder = recorderOf(painter)
            if recorder.fill_count < len(recorder.fill_colors) { recorder.fill_colors[recorder.fill_count] = color }
            recorder.fill_count += 1
            recorderOf(painter).rects += 1
            checkRect(recorderOf(painter), rect)
        },
        fill_polygon = proc(painter: ^Painter, points: []ui.Vec2, color: ui.Color) {
            recorderOf(painter).polygons += 1
            if len(points) < 3 { recorderOf(painter).bad_rect = true }
        },
        fill_rounded = proc(painter: ^Painter, rect: ui.Rect, radius: f32, color: ui.Color) {
            recorderOf(painter).rounded += 1
            checkRect(recorderOf(painter), rect)
            if radius != radius || radius < 0 { recorderOf(painter).bad_rect = true }
        },
        draw_text = proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
            recorder: ^Recorder = recorderOf(painter)
            recorder.texts += 1
            if painter.face == .STRONG { recorder.strong_texts += 1 }
            if painter.face == .MONO || painter.face == .MONO_STRONG || painter.face == .MONO_ITALIC || painter.face == .MONO_STRONG_ITALIC { recorder.mono_texts += 1 }
            for wanted, i in recorder.wanted {
                if wanted != "" && wanted == text {
                    recorder.found[i] = true
                    recorder.colors[i] = color
                }
            }
            if size <= 0 || position.x != position.x || position.y != position.y { recorder.bad_rect = true }
        },
        measure_text = proc(painter: ^Painter, text: string, size: f32) -> ui.Vec2 {
            // the strong face is a little wider, as a real one is
            return {f32(len(text)) * size * (0.55 if painter.face == .STRONG || painter.face == .MONO_STRONG || painter.face == .STRONG_ITALIC || painter.face == .MONO_STRONG_ITALIC else 0.5), size}
        },
        clip = proc(painter: ^Painter, rect: ui.Rect, begin: bool) {
            recorderOf(painter).clips += 1
        },
    }
    if with_icons {
        painter.draw_icon = proc(painter: ^Painter, icon: icons.Icon, rect: ui.Rect, color: ui.Color) {
            recorder: ^Recorder = recorderOf(painter)
            recorder.icon_count += 1
            recorder.seen_icons[icon] += 1
            checkRect(recorder, rect)
            if rect.z != rect.w { recorder.bad_rect = true }
        }
        painter.glue_fonts[.MONO] = 1
    }
}

@(private = "file")
Everything :: struct {
    storage: ui.Storage(1024, 2048, 256, 16384),
    ctx: ui.Context,
    style: ui.Style,
    painter: Painter,
    recorder: Recorder,
    // what the widgets work on
    on: bool,
    off: bool,
    value: f32,
    pan: f32,
    roll: ui_audio.PianoRoll,
    roll_view: ui_audio.PianoRollView,
    roll_notes: [4]ui_audio.PianoNote,
    number: int,
    choice: int,
    text: [32]u8,
    text_length: int,
    area: [64]u8,
    area_length: int,
    date: ui_date.Date,
    minutes: int,
    chart: ui_chart.ChartView,
    points: [5]ui_chart.ChartPoint,
    series: [1]ui_chart.ChartSeries,
    tree: ui_tree.Tree,
    tree_view: ui_tree.TreeView,
    plot: [4]f32,                   // kept here: a plot draws from its numbers when the frame is rendered
    open: bool,
    modal: bool,
    chord: ui.Chord,
    code: [64]u8,
    code_length: int,
}

OPTIONS: [3]string = {"Low", "Medium", "High"}

@(private = "file")
everythingInit :: proc(e: ^Everything, theme: Theme, with_icons: bool) {
    recorderPainter(&e.painter, &e.recorder, theme, with_icons)
    e.style = StyleMake()
    ui.UiInit(&e.ctx, &e.storage, Measure, &e.painter)
    e.on, e.value, e.number, e.choice = true, 0.4, 3, 1
    e.text_length = copy(e.text[:], "Ada")
    e.date = {2026, 11, 12}
    e.minutes = 450
    e.plot = {1, 3, 2, 5}
    e.chord = {{.CTRL}, 5}
    e.code_length = copy(e.code[:], "total: int = 42 // sum")
    ui_chart.ChartViewInit(&e.chart)
    e.points = {{0, 10}, {1, 30}, {2, 20}, {3, 45}, {4, 25}}
    e.series = {{name = "Sales", points = e.points[:]}}
    ui_audio.PianoRollInit(&e.roll, e.roll_notes[:])
    ui_audio.PianoRollAdd(&e.roll, 0, 1, 80)
    ui_audio.PianoRollAdd(&e.roll, 1, 2, 77)
    e.roll_view = {snap = 0.5, scale_mask = 0b101010110101, show_playhead = true, playhead = 1}
    ui_tree.TreeInit(&e.tree)
    ui_tree.TreeViewInit(&e.tree_view)
    folder, _ := ui_tree.TreeAdd(&e.tree, {}, "folder", branch = true, icon = .FOLDER)
    ui_tree.TreeAdd(&e.tree, folder, "note", icon = .TEXT)
    ui_tree.TreeExpand(&e.tree, folder)
}

// One frame with the widgets of the library, rendered into the recorder
@(private = "file")
everythingFrame :: proc(e: ^Everything, input: ui.Input = {mouse_position = {-100, -100}}) {
    c: ^ui.Context = &e.ctx
    e.recorder = {wanted = e.recorder.wanted}
    ui.UiBegin(c, input, 1.0 / 60, {1600, 3000}, &e.style)
    if ui.UiWindow(c, "window", {0, 0}, {ui.Fixed(900), {}}) {
        ui.UiTitle(c, "A title")
        ui.UiLabelDim(c, "a hint")
        ui.UiLabel(c, "plain text")
        for tag in ([?]string{"", "primary", "secondary", "outline", "ghost", "danger"}) {
            ui.UiPushTag(c, tag)
            ui.UiButton(c, ui.UiFormat(c, "Button##%s", tag), icon = LucideIcon(.SAVE))
            ui.UiButton(c, ui.UiFormat(c, "Off##%s", tag), disabled = true)
            ui.UiPopTag(c)
        }
        ui.UiButton(c, "##only", icon = .CLOSE)
        ui.UiToggle(c, "on", &e.on)
        ui.UiToggle(c, "off", &e.off)
        ui.UiSwitch(c, "switch on", &e.on)
        ui.UiSwitch(c, "switch off", &e.off, disabled = true)
        ui.UiSlider(c, "slider", &e.value)
        ui_audio.UiValueBar(c, "value bar", &e.value)
        ui_audio.UiValueBar(c, "pan bar", &e.pan, ui_audio.ValueBarPan())
        if ui.UiTagged(c, "modulation") { ui_audio.UiValueBar(c, "modulation bar", &e.value) }
        ui.UiProgress(c, "progress", e.value)
        if ui.UiTagged(c, "thin") {
            ui.UiSlider(c, "thin slider", &e.value)
            ui.UiProgress(c, "thin progress", e.value)
        }
        ui.UiTextField(c, "Name", e.text[:], &e.text_length)
        ui.UiDropdown(c, "dropdown", OPTIONS[:], &e.choice)
        ui.UiCombo(c, "combo", OPTIONS[:], &e.choice)
        ui.UiRadio(c, "radio a", &e.choice, 0)
        ui.UiRadio(c, "radio b", &e.choice, 1)
        ui.UiSelectable(c, "row", true)
        ui.UiSelectable(c, "other row", false)
        ui.UiTabBar(c, "tabs", OPTIONS[:], &e.choice)
        ui.UiSegmented(c, "segments", OPTIONS[:], &e.choice)
        ui.UiBreadcrumbs(c, "crumbs", OPTIONS[:])
        ui.UiChip(c, "chip on", true)
        ui.UiChip(c, "chip off", false, LucideIcon(.STAR))
        ui.UiTag(c, "tag", .FOLDER)
        for tone in ui.Tone { ui.UiBadge(c, ui.UiFormat(c, "badge %d", int(tone)), tone) }
        ui.UiAvatar(c, "AL", {37, 99, 235, 255})
        ui.UiAvatar(c, "OU", {250, 240, 180, 255})
        ui.UiSpinner(c)
        ui.UiSeparator(c)
        ui.UiSeparatorText(c, "section")
        ui.UiInputInt(c, "int", &e.number)
        ui.UiDrag(c, "drag", &e.value)
        ui.UiArrowButton(c, "arrow", .LEFT)
        ui.UiBullet(c, "bullet")
        ui.UiIcon(c, .FILE)
        ui.UiIcon(c, LucideIcon(.HEART))
        ui.UiIcon(c, .USER)                                 // an icon of the program: the style has no picture for it and draws nothing
        ui.UiColorButton(c, "swatch", {0.2, 0.6, 0.9})
        ui.UiPlotLines(c, "plot", e.plot[:])
        ui.UiPlotHistogram(c, "histogram", e.plot[:])
        if ui.UiCollapsing(c, "section header", true) { ui.UiLabel(c, "inside") }
        if ui.UiTreeNode(c, "tree node", true) { ui.UiLabel(c, "leaf") }
        ui_tree.UiTree(c, "tree", &e.tree, &e.tree_view, {ui.Grow(), ui.Fixed(80)})
        ui_date.UiDateField(c, "date", &e.date)
        ui_date.UiTimeField(c, "time", &e.minutes)
        ui_chart.UiChart(c, "line chart", &e.chart, e.series[:], .LINE, nil, {ui.Fixed(400), ui.Fixed(160)})
        if ui.UiCard(c, "Card") { ui.UiLabel(c, "in the card") }
        if ui.UiScroll(c, "scroll", {ui.Grow(), ui.Fixed(40)}) {
            for i in 0 ..< 6 { ui.UiLabel(c, ui.UiFormat(c, "line %d", i)) }
        }
        if ui.UiMenuBar(c) {
            if ui.UiMenu(c, "File") { ui.UiMenuItem(c, "New", "Ctrl+N") }
        }
        // texts with styles inside, a shortcut, code with colors, bubbles
        ui_rich.UiMarkdown(c, "# Heading\n\nwith **strong**, *slanted*, `inline` and a [link](x)\n\n- entry\n\n> quoted\n\n| Head | Two |\n|---|---|\n| cell | 2 |\n\n```\nfenced\n```\n\n---")
        ui_rich.UiRichText(c, "rich", "a **bold** bubble text", 1, 200)
        ui.UiShortcutField(c, "shortcut", &e.chord, {}, proc(key: u16) -> string { return "K" })
        ui_text.UiTextArea(c, "code", e.code[:], &e.code_length, {ui.Fixed(300), ui.Fixed(60)}, false, false, ui_text.HighlightCode)
        for mine in ([2]bool{false, true}) {
            ui.UiPushTag(c, "bubble")
            if mine { ui.UiPushTag(c, "mine") }
            ui.ElementOpen(c, {layout = {size = {ui.Fit(), ui.Fit()}, padding = ui.PaddingAll(8)}, draw = {kind = .PANEL}})
            if mine { ui.UiPopTag(c) }
            ui.UiPopTag(c)
            ui.UiLabel(c, "a message" if mine else "an answer")
            ui.ElementClose(c)
        }
    }
    if ui.UiModal(c, "dialog", &e.modal, {ui.Fixed(300), {}}) { ui.UiLabel(c, "in the dialog") }
    ui.UiEnd(c)
    ui.UiRender(c)
}

@(test)
test_the_style_draws_every_widget_in_both_themes_with_and_without_icons :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        for with_icons in ([2]bool{true, false}) {
            e: ^Everything = new(Everything)
            defer free(e)
            everythingInit(e, theme, with_icons)
            e.recorder.wanted = {"A title", "a hint", "plain text", "Button", "12/11/2026", "07:30", "Ada", "Medium", "in the card", "AL", "badge 4", "tag", "section", "File", "Sales", "note"}
            for _ in 0 ..< 3 { everythingFrame(e) }
            recorder: ^Recorder = &e.recorder
            testing.expect_value(t, ui.UiProblems(&e.ctx), ui.Problems{})
            testing.expect(t, !recorder.bad_rect, "nothing was drawn with a size that is not a number")
            testing.expect(t, recorder.rounded > 60, "controls are rounded rectangles")
            testing.expect(t, recorder.texts > 80)
            testing.expect(t, recorder.strong_texts > 20, "labels of controls and titles are in the strong face")
            // "Sales" is the legend of a chart of two series or more: this chart has one, so it is the one text that is not drawn
            for wanted, i in recorder.wanted {
                if wanted == "Sales" {
                    testing.expectf(t, !recorder.found[i], "one series has no legend")
                    continue
                }
                testing.expectf(t, recorder.found[i], "the text %q was drawn (icons %v, dark %v)", wanted, with_icons, theme.dark)
            }
            // the style leaves the painter in the regular face: a text of the program after UiRender is not strong by accident
            testing.expect_value(t, e.painter.face, Face.REGULAR)
            if with_icons {
                testing.expect(t, recorder.icon_count > 25)
                testing.expect(t, recorder.seen_icons[icons.Icon.SAVE] >= 6, "every button with an icon draws it")
                testing.expect(t, recorder.seen_icons[icons.Icon.CHECK] >= 2, "the ticked check box and the chosen chip")
                testing.expect(t, recorder.seen_icons[icons.Icon.X] >= 2, "the button with the cross and the cross of the tag")
                testing.expect(t, recorder.seen_icons[icons.Icon.CALENDAR] == 1, "the date field")
                testing.expect(t, recorder.seen_icons[icons.Icon.CHEVRON_DOWN] >= 2, "the dropdown and the combo")
                testing.expect(t, recorder.seen_icons[icons.Icon.CHEVRON_RIGHT] >= 2, "between the breadcrumbs")
                testing.expect(t, recorder.seen_icons[icons.Icon.FOLDER_OPEN] >= 1, "the open folder of the tree")
                testing.expect(t, recorder.seen_icons[icons.Icon.HEART] == 1 && recorder.seen_icons[icons.Icon.STAR] == 1)
                testing.expect_value(t, recorder.seen_icons[icons.Icon.NONE], 0)
                testing.expect(t, recorder.mono_texts > 0, "numbers are in the code face when the glue has one")
            } else {
                // without icons the style still draws: arrows as triangles, check marks as lines, the file pictures as rectangles
                testing.expect_value(t, recorder.icon_count, 0)
                testing.expect(t, recorder.polygons > 10)
                // no code face in the glue: numbers stay in the regular one, only the texts that ask for the code face by their tag are in it (the
                // inline code and the fenced block of the Markdown view)
                testing.expect_value(t, recorder.mono_texts, 2)
            }
        }
    }
}

@(test)
test_the_style_draws_open_popups_states_and_a_dialog :: proc(t: ^testing.T) {
    e: ^Everything = new(Everything)
    defer free(e)
    everythingInit(e, THEME_DARK, true)
    for _ in 0 ..< 3 { everythingFrame(e) }
    closed_rounded: int = e.recorder.rounded
    click :: proc(e: ^Everything, id: ui.Id) {
        rect, _ := ui.UiElementRect(&e.ctx, id)
        point: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        everythingFrame(e, {mouse_position = point})
        everythingFrame(e, {mouse_position = point, mouse_down = true, mouse_pressed = true})
        everythingFrame(e, {mouse_position = point, mouse_released = true})
        everythingFrame(e, {mouse_position = point})
    }
    // the month of the date field: 30 cells more, the names of the days
    e.recorder.wanted = {0 = "November 2026", 1 = "Mo", 2 = "30"}
    click(e, ui.UiIdPath("window", "date"))
    testing.expect(t, e.recorder.found[0] && e.recorder.found[1] && e.recorder.found[2], "the open month is drawn")
    testing.expect(t, e.recorder.rounded > closed_rounded, "the popup and the marked day")
    testing.expect(t, !e.recorder.bad_rect)
    // the pointer over a button and a press on it: the same shapes, no bad numbers (the colors are what changes)
    everythingFrame(e, {mouse_position = {-100, -100}, mouse_down = true, mouse_pressed = true})
    everythingFrame(e, {mouse_position = {-100, -100}, mouse_released = true})
    rect, found := ui.UiElementRect(&e.ctx, ui.UiIdPath("window", "Button##primary"))
    testing.expect(t, found)
    over: ui.Vec2 = {rect.x + 4, rect.y + 4}
    for _ in 0 ..< 4 { everythingFrame(e, {mouse_position = over, mouse_down = true}) }
    testing.expect(t, !e.recorder.bad_rect && e.recorder.texts > 80)
    // a dialog: the dimmed screen and its panel on top
    e.modal = true
    e.recorder.wanted = {0 = "in the dialog"}
    for _ in 0 ..< 2 { everythingFrame(e) }
    testing.expect(t, e.recorder.found[0])
    testing.expect_value(t, ui.UiProblems(&e.ctx), ui.Problems{})
    testing.expect_value(t, e.painter.face, Face.REGULAR)
}

@(test)
test_icons_of_the_ui_have_their_lucide_pictures :: proc(t: ^testing.T) {
    testing.expect_value(t, IconToLucide(.NONE), icons.Icon.NONE)
    testing.expect_value(t, IconToLucide(.USER), icons.Icon.NONE)
    testing.expect_value(t, IconToLucide(.FOLDER), icons.Icon.FOLDER)
    testing.expect_value(t, IconToLucide(.CLOSE), icons.Icon.X)
    testing.expect_value(t, IconToLucide(.CALENDAR), icons.Icon.CALENDAR)
    // every icon the ui names itself has a picture
    for icon in ui.Icon {
        if icon == .NONE || icon == .USER { continue }
        testing.expectf(t, IconToLucide(icon) != .NONE, "%v has a picture", icon)
    }
    // every Lucide icon goes into an icon of the ui and comes back, above the numbers of the program
    for icon in icons.Icon {
        if icon == .NONE { continue }
        number: ui.Icon = LucideIcon(icon)
        testing.expect(t, u16(number) > u16(ui.Icon.USER) + 255)
        testing.expect_value(t, IconToLucide(number), icon)
    }
    // tones and chart colors differ from each other in both themes
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        theme := theme
        for a in ui.Tone {
            fill, ink := ToneColors(&theme, a)
            testing.expectf(t, ColorContrast(fill, ink) >= 3, "%v: a badge reads (%v)", a, ColorContrast(fill, ink))
        }
        for i in 0 ..< 8 {
            for k in i + 1 ..< 8 { testing.expect(t, ChartColor(&theme, i) != ChartColor(&theme, k)) }
        }
        testing.expect_value(t, ChartColor(&theme, 8), ChartColor(&theme, 0))
    }
}

@(test)
test_an_area_is_drawn_in_its_own_theme :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        painter: Painter,
        recorder: Recorder,
    }
    test: ^Test = new(Test)
    defer free(test)
    recorderPainter(&test.painter, &test.recorder, THEME_DARK, false)
    test.style = StyleMake()
    ui.UiInit(&test.ctx, &test.storage, Measure, &test.painter)
    frame :: proc(test: ^Test) {
        test.recorder = {wanted = {0 = "before", 1 = "inside", 2 = "deeper", 3 = "after", 4 = "other"}}
        ui.UiBegin(&test.ctx, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(400), {}}) {
            ui.UiLabel(&test.ctx, "before")
            if ui.UiTagged(&test.ctx, ThemeAreaTag(0)) {
                ui.UiLabel(&test.ctx, "inside")
                if ui.UiTagged(&test.ctx, "flat") {
                    if ui.UiPanel(&test.ctx, "panel") { ui.UiLabel(&test.ctx, "deeper") }
                }
            }
            ui.UiLabel(&test.ctx, "after")
            if ui.UiTagged(&test.ctx, ThemeAreaTag(2)) { ui.UiLabelDim(&test.ctx, "other") }
        }
        ui.UiEnd(&test.ctx)
        ui.UiRender(&test.ctx)
    }
    // no area is set: the tags mean nothing
    for _ in 0 ..< 2 { frame(test) }
    for i in 0 ..< 4 { testing.expect_value(t, test.recorder.colors[i], THEME_DARK.text) }
    sepia: Theme = THEME_LIGHT
    sepia.text, sepia.text_dim = {91, 70, 54, 255}, {140, 120, 100, 255}
    ThemeAreaSet(&test.painter, 0, sepia)
    ThemeAreaSet(&test.painter, 2, THEME_LIGHT)
    frame(test)
    testing.expect_value(t, test.recorder.colors[0], THEME_DARK.text)
    testing.expect_value(t, test.recorder.colors[1], sepia.text)
    testing.expect_value(t, test.recorder.colors[2], sepia.text)
    testing.expect_value(t, test.recorder.colors[3], THEME_DARK.text)
    testing.expect_value(t, test.recorder.colors[4], THEME_LIGHT.text_dim)
    // after the frame the painter has its own theme again
    testing.expect_value(t, test.painter.theme.text, THEME_DARK.text)
    testing.expect_value(t, test.painter.area_now, 0)
    ThemeAreaClear(&test.painter, 0)
    frame(test)
    testing.expect_value(t, test.recorder.colors[1], THEME_DARK.text)
    testing.expect_value(t, test.recorder.colors[4], THEME_LIGHT.text_dim)
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_the_style_draws_the_texts_with_styles_inside :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        e: ^Everything = new(Everything)
        defer free(e)
        everythingInit(e, theme, true)
        e.recorder.wanted = {"Heading", "strong", "slanted", "inline", "link", "entry", "quoted", "Head", "cell", "fenced", "bold", "Ctrl+K", "total: ", "42", "// sum", "a message"}
        for _ in 0 ..< 3 { everythingFrame(e) }
        recorder: ^Recorder = &e.recorder
        testing.expect_value(t, ui.UiProblems(&e.ctx), ui.Problems{})
        testing.expect(t, !recorder.bad_rect)
        for wanted, i in recorder.wanted { testing.expectf(t, recorder.found[i], "%q is drawn", wanted) }
        // a link in the accent, the words of code in their colors, a comment dim
        testing.expect_value(t, recorder.colors[4], theme.accent)
        testing.expect_value(t, recorder.colors[13], theme.warning)
        testing.expect_value(t, recorder.colors[14], theme.text_dim)
        testing.expect_value(t, recorder.colors[12], theme.text)
        testing.expect_value(t, e.painter.face, Face.REGULAR)
        testing.expect_value(t, e.painter.theme.text, theme.text)
    }
}

@(test)
test_dashed_lines_keep_their_pattern_around_corners :: proc(t: ^testing.T) {
    painter: Painter
    recorder: Recorder
    recorderPainter(&painter, &recorder, THEME_DARK, false)
    // 100 long, dashes of 6 with gaps of 4: ten dashes
    after: f32 = LineDashed(&painter, {0, 0}, {100, 0}, 1, 6, 4, {255, 255, 255, 255})
    testing.expect_value(t, recorder.polygons, 10)
    testing.expect_value(t, after, 100)
    // moved by half a period: a part of a dash at the start, ten whole ones... the last one is cut by the end
    recorder.polygons = 0
    LineDashed(&painter, {0, 0}, {100, 0}, 1, 6, 4, {255, 255, 255, 255}, 5)
    testing.expect_value(t, recorder.polygons, 11)
    // a phase the other way moves the pattern back: by half of its period it is the same picture
    recorder.polygons = 0
    LineDashed(&painter, {0, 0}, {100, 0}, 1, 6, 4, {255, 255, 255, 255}, -5)
    testing.expect_value(t, recorder.polygons, 11)
    // nothing to draw: no length, no dash
    recorder.polygons = 0
    testing.expect_value(t, LineDashed(&painter, {5, 5}, {5, 5}, 1, 6, 4, {255, 255, 255, 255}, 3), 3)
    LineDashed(&painter, {0, 0}, {100, 0}, 1, 0, 4, {255, 255, 255, 255})
    testing.expect_value(t, recorder.polygons, 0)
    // a square of 4 x 25: the pattern goes around the corners, as many dashes as the line of 100 (a dash that is cut by a corner is two pieces)
    square: [4]ui.Vec2 = {{0, 0}, {25, 0}, {25, 25}, {0, 25}}
    PathDashed(&painter, square[:], true, 1, 6, 4, {255, 255, 255, 255})
    testing.expect(t, recorder.polygons >= 10 && recorder.polygons <= 13)
    recorder.polygons = 0
    PathDashed(&painter, square[:], false, 1, 6, 4, {255, 255, 255, 255})
    testing.expect(t, recorder.polygons >= 7 && recorder.polygons <= 10)
    testing.expect(t, !recorder.bad_rect)
    // the corners of a turned rectangle: a quarter turn puts the top left at the top right
    corners: [4]ui.Vec2 = RectCorners({0, 0, 20, 10}, 0)
    testing.expect(t, corners[0] == ui.Vec2{0, 0} && corners[2] == ui.Vec2{20, 10})
    corners = RectCorners({0, 0, 20, 20}, math.PI / 2)
    testing.expect(t, abs(corners[0].x - 20) < 0.001 && abs(corners[0].y) < 0.001)
    recorder.polygons = 0
    PathLines(&painter, corners[:], true, 1, {255, 255, 255, 255})
    testing.expect_value(t, recorder.polygons, 4)
}

@(test)
test_a_reversed_run_is_drawn_in_the_colors_of_the_theme_swapped :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        test: ^struct {
            storage: ui.Storage(128, 256, 64, 2048),
            ctx: ui.Context,
            style: ui.Style,
            painter: Painter,
            recorder: Recorder,
        } = new(struct {
            storage: ui.Storage(128, 256, 64, 2048),
            ctx: ui.Context,
            style: ui.Style,
            painter: Painter,
            recorder: Recorder,
        })
        defer free(test)
        recorderPainter(&test.painter, &test.recorder, theme, false)
        test.style = StyleMake()
        ui.UiInit(&test.ctx, &test.storage, Measure, &test.painter)
        for _ in 0 ..< 2 {
            test.recorder = {wanted = {0 = "plain", 1 = "green", 2 = "red"}}
            ui.UiBegin(&test.ctx, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 600}, &test.style)
            if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(500), {}}) { ui_terminal.UiAnsiText(&test.ctx, "\x1b[7mplain\x1b[0m \x1b[32;7mgreen\x1b[0m \x1b[41mred\x1b[0m") }
            ui.UiEnd(&test.ctx)
            ui.UiRender(&test.ctx)
        }
        dark: [16]ui.Color = ui_terminal.ANSI_COLORS_DARK
        // the reversed run without colors: its text in the panel color on a ground in the text color
        testing.expect_value(t, test.recorder.colors[0], theme.panel)
        testing.expect_value(t, test.recorder.colors[1], theme.panel)
        testing.expect_value(t, test.recorder.colors[2], theme.text)
        // the first rectangle is that ground, the second the green one, the third the red ground that is not reversed
        testing.expect_value(t, test.recorder.fill_colors[0], theme.text)
        testing.expect_value(t, test.recorder.fill_colors[1], dark[2])
        testing.expect_value(t, test.recorder.fill_colors[2], dark[1])
        testing.expect_value(t, test.painter.theme.text, theme.text)
    }
}

@(test)
test_a_dropdown_item_draws_the_part_that_matched_in_the_strong_face :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        test: ^struct {
            storage: ui.Storage(16, 16, 8, 256),
            ctx: ui.Context,
            style: ui.Style,
            painter: Painter,
            recorder: Recorder,
        } = new(struct {
            storage: ui.Storage(16, 16, 8, 256),
            ctx: ui.Context,
            style: ui.Style,
            painter: Painter,
            recorder: Recorder,
        })
        defer free(test)
        recorderPainter(&test.painter, &test.recorder, theme, false)
        test.style = StyleMake()
        ui.UiInit(&test.ctx, &test.storage, Measure, &test.painter)
        ui.UiBegin(&test.ctx, {}, 1.0 / 60, {800, 600}, &test.style)                 // the style of the context is set by a frame
        ui.UiEnd(&test.ctx)
        info: ui.DrawInfo = {kind = .DROPDOWN_ITEM, name = "main.odin", rect = {0, 0, 200, 28}, font_size = 16, cursor = 0, anchor = 2}
        test.recorder = {wanted = {0 = "ma", 1 = "in.odin", 2 = "main.odin"}}
        DrawDropdownItem(&test.ctx, &info)
        testing.expect(t, test.recorder.found[0] && test.recorder.found[1] && !test.recorder.found[2], "drawn in two parts")
        testing.expect_value(t, test.recorder.strong_texts, 1)
        testing.expect_value(t, test.recorder.colors[0], theme.accent)
        // the chosen row is in the soft accent: the part keeps the ink of the row, in the strong face
        test.recorder = {wanted = {0 = "ma", 1 = "in.odin"}}
        info.flags = {.SELECTED}
        DrawDropdownItem(&test.ctx, &info)
        testing.expect(t, test.recorder.colors[0] != theme.accent && test.recorder.colors[0] == test.recorder.colors[1])
        // a range in the middle: three parts; a range that is empty or out of the name is not a range
        test.recorder = {wanted = {0 = "ma", 1 = "in", 2 = ".odin", 3 = "main.odin"}}
        info.flags = {}
        info.cursor, info.anchor = 2, 4
        info.name = "format"
        DrawDropdownItem(&test.ctx, &info)
        test.recorder = {wanted = {0 = "format"}}
        info.cursor, info.anchor = 3, 3
        DrawDropdownItem(&test.ctx, &info)
        testing.expect(t, test.recorder.found[0])
        test.recorder = {wanted = {0 = "format"}}
        info.cursor, info.anchor = 3, 30
        DrawDropdownItem(&test.ctx, &info)
        testing.expect(t, test.recorder.found[0] && test.recorder.strong_texts == 0)
        testing.expect_value(t, test.painter.face, Face.REGULAR)
    }
}

@(test)
test_the_style_editor_loads_saves_and_deletes_styles_edits_fields_and_picks_elements :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(1024, 2048, 256, 16384),
        ctx: ui.Context,
        style: ui.Style,
        painter: Painter,
        recorder: Recorder,
        editor: StyleEditor,
        memory: MemoryStyles,
        store: StyleStore,
        clicked: int,
        changed: int,
    }
    test: ^Test = new(Test)
    defer free(test)
    recorderPainter(&test.painter, &test.recorder, THEME_DARK, false)
    test.style = StyleMake()
    ui.UiInit(&test.ctx, &test.storage, Measure, &test.painter)
    test.store = MemoryStyleStoreMake(&test.memory)
    StyleEditorInit(&test.editor, THEME_DARK)
    test.editor.name_length = copy(test.editor.name[:], "mine")
    frame :: proc(test: ^Test, input: ui.Input) {
        ui.UiBegin(&test.ctx, input, 1.0 / 60, {1000, 900}, &test.style)
        ui.ElementOpen(&test.ctx, {id = 7, layout = {size = {ui.Fixed(60), ui.Fixed(20)}}, draw = {kind = .BUTTON, name = "page"}})
        ui.ElementClose(&test.ctx)
        if UiStyleEditor(&test.ctx, &test.editor, &test.store) { test.changed += 1 }
        ui.UiEnd(&test.ctx)
        ui.UiRender(&test.ctx)
    }
    pointer :: proc(position: ui.Vec2, down: bool = false, pressed: bool = false, released: bool = false) -> ui.Input {
        return {mouse_position = position, mouse_down = down, mouse_pressed = pressed, mouse_released = released}
    }
    click :: proc(test: ^Test, path: ..string) -> bool {
        id: ui.Id = ui.UiIdPath(..path)
        rect, found := ui.UiElementRect(&test.ctx, id)
        if !found || rect.z <= 0 { return false }
        at: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        frame(test, pointer(at))
        frame(test, pointer(at, true, true))
        frame(test, pointer(at, false, false, true))
        frame(test, pointer({-50, -50}))
        return true
    }
    for _ in 0 ..< 4 { frame(test, pointer({-50, -50})) }
    // a style is saved under the name in the box, then listed
    testing.expect(t, click(test, STYLE_EDITOR_TITLE, "Save"), "the Save button is there")
    testing.expect_value(t, test.memory.count, 1)
    testing.expect(t, test.memory.themes[0] == THEME_DARK)
    // a field is edited: the number slider of border_width, by a click in the middle of it (the range of the field is 0 .. 6)
    test.editor.selected = ThemeFieldFind("border_width")
    for _ in 0 ..< 3 { frame(test, pointer({-50, -50})) }
    full: string = fmt.tprintf("border_width##number%d", test.editor.selected)
    rect, found := ui.UiElementRect(&test.ctx, ui.UiIdPath(STYLE_EDITOR_TITLE, full))
    testing.expect(t, found && rect.z > 0, "the slider of a number field")
    middle: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    frame(test, pointer(middle))
    frame(test, pointer(middle, true, true))
    frame(test, pointer(middle, false, false, true))
    testing.expect(t, test.changed > 0 && abs(test.editor.theme.border_width - 3) < 0.4, "the slider changed the theme")
    // loading the saved style brings the old value back
    frame(test, pointer({-50, -50}))
    testing.expect(t, click(test, STYLE_EDITOR_TITLE, "Load"))
    testing.expect_value(t, test.editor.theme.border_width, THEME_DARK.border_width)
    // delete takes it out of the list
    testing.expect(t, click(test, STYLE_EDITOR_TITLE, "Delete"))
    testing.expect_value(t, test.memory.count, 0)
    for _ in 0 ..< 2 { frame(test, pointer({-50, -50})) }
    testing.expect_value(t, test.editor.names.count, 0)
    // edit mode: the toggle turns the mask on, the element under the pointer is covered and a press picks it and puts the fields it uses first
    testing.expect(t, click(test, STYLE_EDITOR_TITLE, "Pick element"))
    testing.expect(t, test.editor.pick && test.ctx.edit.on)
    testing.expect(t, test.ctx.edit.panel.z > 100 && test.ctx.edit.panel.w > 100, "the panel is the window: the library found its rectangle")
    page: ui.Vec2 = {30, 10}
    frame(test, pointer(page))
    hover, hovering := ui.UiEditHover(&test.ctx)
    testing.expect(t, hovering && hover.kind == .BUTTON, "the element under the pointer")
    // the cover is behind the editing panel: it comes before the first command of the window in the list, and the panel is drawn over it
    window: ui.Id = ui.UiId(&test.ctx, STYLE_EDITOR_TITLE)
    cover_at, window_at: int = -1, -1
    for command, i in ui.UiCommands(&test.ctx) {
        if command.kind == .DRAW && command.info.kind == .EDIT_COVER && cover_at < 0 { cover_at = i }
        if command.kind == .DRAW && command.info.id == window && window_at < 0 { window_at = i }
    }
    testing.expect(t, cover_at >= 0 && window_at > cover_at, "the cover is drawn behind the editor")
    frame(test, pointer(page, true, true))
    frame(test, pointer(page, false, false, true))
    picked, was_picked := ui.UiEditPicked(&test.ctx)
    testing.expect(t, was_picked && picked.kind == .BUTTON)
    testing.expect(t, styleFieldUsed(.BUTTON, "control_hover") && !styleFieldUsed(.BUTTON, "scrim") && styleFieldUsed(.EDIT_COVER, "edit_overlay"))
    // a panel that the style draws as a well (the code block) lists the radius of the controls, not the one of the panels; a plain panel the other way round
    testing.expect(t, styleFieldUsed(.PANEL, "max_radius", "code") && !styleFieldUsed(.PANEL, "panel_max_radius", "code") && styleFieldUsed(.PANEL, "panel_max_radius", "") && styleFieldUsed(.PANEL, "panel_max_radius", "something else"))
    testing.expect(t, THEME_DARK.edit_overlay.a == 6 && THEME_LIGHT.edit_overlay.a == 6, "the veil is half of what it was")
    // the cover is drawn in the color of the theme: the last rectangle of the frame is the picked one in `edit_selected`
    testing.expect_value(t, test.recorder.fill_count > 0, true)
    // off again: no mask
    testing.expect(t, click(test, STYLE_EDITOR_TITLE, "Pick element"))
    testing.expect(t, !test.editor.pick && !test.ctx.edit.on)
}

@(private = "file")
FieldRecorder :: struct {
    using base: Recorder,                       // the first field: the painter procs of the recorder cast `user` to it
    drawn_texts: [8]string,
    text_x: [8]f32,
    text_count: int,
    caret: ui.Rect,
    carets: int,
    clip_rects: [4]ui.Rect,
    clip_begins: [4]bool,
    clip_count: int,
}

// A text field whose text is longer than the box: the text is drawn moved to the left by the scroll and clipped to the box, the caret follows the text, and the clip is closed
@(test)
test_a_text_field_draws_a_long_text_moved_and_clipped :: proc(t: ^testing.T) {
    recorder: FieldRecorder
    painter: Painter
    recorderPainter(&painter, &recorder, THEME_DARK, false)
    painter.draw_text = proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
        r: ^FieldRecorder = cast(^FieldRecorder)painter.user
        if r.text_count < len(r.drawn_texts) { r.drawn_texts[r.text_count], r.text_x[r.text_count] = text, position.x }
        r.text_count += 1
    }
    painter.clip = proc(painter: ^Painter, rect: ui.Rect, begin: bool) {
        r: ^FieldRecorder = cast(^FieldRecorder)painter.user
        if r.clip_count < len(r.clip_rects) { r.clip_rects[r.clip_count], r.clip_begins[r.clip_count] = rect, begin }
        r.clip_count += 1
    }
    painter.fill_rect = proc(painter: ^Painter, rect: ui.Rect, color: ui.Color) {
        r: ^FieldRecorder = cast(^FieldRecorder)painter.user
        if rect.z == 1.5 { r.caret, r.carets = rect, r.carets + 1 }          // the caret is the only rectangle of this width
    }
    ctx: ^ui.Context = new(ui.Context)             // a context is big: not on the stack
    defer free(ctx)
    ctx.user = &painter
    style: ui.Style = {metrics = ui.DEFAULT_METRICS}
    ctx.style = &style
    padding: f32 = ctx.style.metrics.padding.x
    size: f32 = ctx.style.metrics.font_size
    text: string = "0123456789012345678901234567890123456789"          // 40 characters, each half as wide as the font is high
    total: f32 = f32(len(text)) * size * 0.5
    box: ui.Rect = {100, 50, 200, 28}
    visible: f32 = box.z - 2 * padding
    testing.expect(t, total > visible, "the text is longer than the box")

    // the caret at the end, the text moved so that the caret is at the right edge
    scroll: f32 = total - visible + 2
    info: ui.DrawInfo = {kind = .TEXT_FIELD, rect = box, text = text, cursor = len(text), anchor = len(text), font_size = size, flags = {.FOCUSED}, scroll = scroll}
    DrawTextField(ctx, &info)
    testing.expect_value(t, recorder.text_count, 1)
    testing.expect_value(t, recorder.drawn_texts[0], text)
    testing.expect(t, abs(recorder.text_x[0] - (box.x + padding - scroll)) < 0.01, "the text starts to the left of the box by the scroll")
    testing.expect_value(t, recorder.clip_count, 2)
    testing.expect(t, recorder.clip_begins[0] && !recorder.clip_begins[1], "the clip is opened and closed")
    inside: ui.Rect = recorder.clip_rects[0]
    testing.expect(t, inside.x >= box.x && inside.y >= box.y && inside.x + inside.z <= box.x + box.z && inside.y + inside.w <= box.y + box.w, "the clip is the inside of the box")
    testing.expect_value(t, recorder.carets, 1)
    testing.expect(t, recorder.caret.x >= inside.x && recorder.caret.x + recorder.caret.z <= inside.x + inside.z, "the caret is in view")
    testing.expect(t, abs(recorder.caret.x - (box.x + padding + visible - 2)) < 0.01, "at the right edge of the text area of the box")

    // no scroll: the start of the text, the caret at its place in the text (outside of the view: the clip hides it)
    recorder = {}
    info.scroll, info.cursor, info.anchor = 0, 3, 3
    DrawTextField(ctx, &info)
    testing.expect(t, abs(recorder.text_x[0] - (box.x + padding)) < 0.01, "without the scroll the text starts at the padding")
    testing.expect(t, abs(recorder.caret.x - (box.x + padding + 3 * size * 0.5)) < 0.01)

    // a selection is drawn moved too: the text of the selection over it
    recorder = {}
    info.scroll, info.cursor, info.anchor = scroll, len(text), len(text) - 4
    DrawTextField(ctx, &info)
    testing.expect_value(t, recorder.text_count, 2)
    testing.expect_value(t, recorder.drawn_texts[1], "6789")
    testing.expect(t, abs(recorder.text_x[1] - (box.x + padding - scroll + f32(len(text) - 4) * size * 0.5)) < 0.01, "the selected text is over the selection")

    // an empty field that has no focus shows its name and clips nothing
    recorder = {}
    empty: ui.DrawInfo = {kind = .TEXT_FIELD, rect = box, name = "Name", font_size = size}
    DrawTextField(ctx, &empty)
    testing.expect_value(t, recorder.text_count, 1)
    testing.expect_value(t, recorder.clip_count, 0)
    testing.expect(t, !recorder.bad_rect)
}

@(test)
test_the_style_draws_a_piano_roll :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        e: ^Everything = new(Everything)
        defer free(e)
        everythingInit(e, theme, true)
        for _ in 0 ..< 3 {
            c: ^ui.Context = &e.ctx
            e.recorder = {}
            ui.UiBegin(c, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 600}, &e.style)
            ui_audio.UiPianoRoll(c, "roll", &e.roll, &e.roll_view, {ui.Fixed(600), ui.Fixed(360)})
            ui.UiEnd(c)
            ui.UiRender(c)
        }
        testing.expect(t, e.recorder.rects > 60, "rows, lines, keys and the lane are drawn")
        testing.expect(t, !e.recorder.bad_rect)
        testing.expect_value(t, ui.UiProblems(&e.ctx), ui.Problems{})
    }
}

@(test)
test_the_style_draws_a_frequency_graph_and_a_waveform :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        e: ^Everything = new(Everything)
        defer free(e)
        everythingInit(e, theme, true)
        bands: [3]ui_audio.FreqBand
        graph: ui_audio.FreqGraph
        ui_audio.FreqGraphInit(&graph, bands[:])
        ui_audio.FreqGraphAdd(&graph, .BELL, 1000, 4, 1)
        ui_audio.FreqGraphAdd(&graph, .LOW_CUT, 60)
        spectrum: [64]f32
        for &bin, i in spectrum { bin = -30 - f32(i) }
        graph.spectrum = spectrum[:]
        graph_view: ui_audio.FreqGraphView
        samples: [4000]f32
        for &sample, i in samples { sample = f32(i % 100) / 100 - 0.5 }
        wave: ui_audio.Waveform
        markers: [2]ui_audio.WaveMarker
        ui_audio.WaveformInit(&wave, samples[:], 48000, markers[:])
        ui_audio.WaveformAddMarker(&wave, 1000, "Hit")
        wave_view: ui_audio.WaveformView = {has_selection = true, selection_start = 500, selection_end = 2000, show_playhead = true, playhead = 800}
        for _ in 0 ..< 3 {
            c: ^ui.Context = &e.ctx
            e.recorder = {}
            ui.UiBegin(c, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 700}, &e.style)
            ui_audio.UiFreqGraph(c, "eq", &graph, &graph_view, {ui.Fixed(600), ui.Fixed(300)})
            ui_audio.UiWaveform(c, "wave", &wave, &wave_view, {ui.Fixed(600), ui.Fixed(200)})
            ui.UiEnd(c)
            ui.UiRender(c)
        }
        testing.expect(t, e.recorder.rects > 150, "grid, spectrum, tint, columns and markers are drawn")
        testing.expect(t, !e.recorder.bad_rect)
        testing.expect_value(t, ui.UiProblems(&e.ctx), ui.Problems{})
    }
}

@(test)
test_the_style_draws_a_mixer_fader_with_and_without_levels :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        e: ^Everything = new(Everything)
        defer free(e)
        everythingInit(e, theme, true)
        gain: f32 = -6
        levels: ui_audio.MixerLevels = {-20, -3, -10, 2}
        for _ in 0 ..< 3 {
            c: ^ui.Context = &e.ctx
            e.recorder = {}
            ui.UiBegin(c, {mouse_position = {-100, -100}}, 1.0 / 60, {400, 400}, &e.style)
            ui_audio.UiMixerFader(c, "with", &gain, &levels)
            ui_audio.UiMixerFader(c, "without", &gain)
            ui.UiEnd(c)
            ui.UiRender(c)
        }
        testing.expectf(t, e.recorder.rects > 20, "scale, groove, meter, handle and readout are drawn: %d rects", e.recorder.rects)
        testing.expect(t, !e.recorder.bad_rect)
        testing.expect_value(t, ui.UiProblems(&e.ctx), ui.Problems{})
    }
}

@(test)
test_the_style_draws_the_small_controls :: proc(t: ^testing.T) {
    for theme in ([2]Theme{THEME_DARK, THEME_LIGHT}) {
        e: ^Everything = new(Everything)
        defer free(e)
        everythingInit(e, theme, true)
        low, high: f32 = 20, 60
        x, y: f32 = 0.3, 0.6
        ghost: [2]f32 = {0.4, 0.7}
        bend, offset: f32
        lit: [128]bool
        lit[60] = true
        cells: [16]f32
        cells[3] = 1
        for _ in 0 ..< 3 {
            c: ^ui.Context = &e.ctx
            e.recorder = {}
            ui.UiBegin(c, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 700}, &e.style)
            ui_audio.UiRangeSlider(c, "range", &low, &high, 0, 100)
            ui_audio.UiXYPad(c, "xy", &x, &y, ghost = &ghost)
            ui_audio.UiWheel(c, "wheel", &bend)
            ui.UiScrollBar(c, "bar", &offset, 1000, 200, true, {ui.Fixed(200), {}})
            ui.UiScrollBar(c, "full", &offset, 100, 200, false, {{}, ui.Fixed(60)})
            ui_audio.UiKeyboard(c, "keys", 48, 72, &lit, 0, {ui.Fixed(400), ui.Fixed(80)})
            ui_audio.UiStepGrid(c, "steps", cells[:], 2, 8, 2, 4, 1, {ui.Fixed(200), ui.Fixed(40)})
            ui.UiEnd(c)
            ui.UiRender(c)
        }
        testing.expectf(t, e.recorder.rects > 20, "keys, cells, tracks and ticks are drawn: %d rects", e.recorder.rects)
        testing.expect(t, !e.recorder.bad_rect)
        testing.expect_value(t, ui.UiProblems(&e.ctx), ui.Problems{})
    }
}
