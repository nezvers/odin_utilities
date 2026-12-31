#+private file
package demo_common

// Eighteen examples of Baldr (https://github.com/BuLEEto/Baldr, by Lee Fry and the Baldr contributors, zlib License) made again with this library, one per tab:
// 01_hello (a counter), 04_controls (check boxes, a switch and sliders bound to a state), 03_scroll (a list of cards that scrolls) and 17_toasts (cards at the top right
// that a click takes away), 02_theme_lab (a page of widgets to judge a theme by; here the theme is made from an accent that is picked on the page) 05_overlays (a select,
// a menu that opens from a button, tooltips, a card that takes a click, a dialog) 21_charts (the same numbers as a line, an area, bars and a scatter) and 09_jobs (three downloads with their progress while the page stays live; the original runs each on
// a thread that posts messages, here a download is a number that grows with the time of the frame) and 19_markdown (a text in Markdown and how it reads, side by side;
// the original is an editor that shows the styles while one types, here the source is a plain text area and ui_rich.UiMarkdown shows it). The texts and the sample data are the ones of the originals. There a `view` builds a tree and an `update` answers messages; here the page is
// declared every frame and a widget hands back what happened: the counter is `if ui.UiButton(...) { count += 1 }`.

import "core:fmt"
import "core:math"
import "core:reflect"
import "core:strings"
import ui ".."
import ui_chart "../widgets/chart"
import ui_rich "../widgets/rich"
import ui_terminal "../widgets/terminal"
import ui_text "../widgets/text"
import ui_default "../default_style"
import ui_kit "../kit"
import kit "../../demo_kit"
import icons "../../icon_font"

@(private="package")
demo_examples: kit.Demo = {
    name = "baldr examples",
    init = init,
    finit = finit,
    draw = draw,
    script = script,
}

// The controls page of the examples on its own, first in the menu: a game's input rebinding (a key and a gamepad button for every action, pictures of the inputs, one input does one thing).
@(private="package")
demo_rebind: kit.Demo = {
    name = "rebind controls",
    init = init,
    finit = finit,
    draw = drawRebind,
    script = rebindScript,
}

State :: struct {
    app: UiDemo,
    example: int,
    // 01_hello
    count: int,
    // 04_controls
    remember: bool,
    notify: bool,
    two_factor: bool,
    dark: bool,
    size: f32,
    volume: f32,
    // 03_scroll
    picked: int,
    messages_id: ui.Id,             // for the script: the list and the Pick button of the second card, as they were declared
    pick_id: ui.Id,
    // 17_toasts
    toasts: [3]bool,
    // 02_theme_lab
    accent: ui.Color,
    mode: int,                      // 0 dark, 1 light
    hue: f32,
    nudges: int,
    search: [48]u8,
    search_length: int,
    lab_switch: bool,
    swatch_ids: [len(ACCENTS)]ui.Id,        // for the script
    // 05_overlays
    fruit: int,
    confirm: bool,
    deleted: int,
    last: string,
    duplicate_id: ui.Id,            // for the script: the entry of the menu and the cross of the card, as they were declared
    dismiss_id: ui.Id,
    note_id: ui.Id,
    // 21_charts
    chart: ui_chart.ChartView,
    chart_kind: ui_chart.ChartKind,
    sales: [12]ui_chart.ChartPoint,
    costs: [12]ui_chart.ChartPoint,
    cloud: [40]ui_chart.ChartPoint,
    chart_series: [2]ui_chart.ChartSeries,        // kept here: the chart draws from them after the frame was declared
    chart_picked: [64]u8,
    chart_picked_length: int,
    chart_id: ui.Id,
    // 09_jobs
    downloads: [3]Download,
    bumps: int,
    // 19_markdown
    note: [1024]u8,
    note_length: int,
    source_id: ui.Id,
    format_ids: [len(FORMATS)]ui.Id,
    arrived: int,               // the note is shown as it arrives (26_reply): how much of it is there, -1 when it is all shown
    opened: [64]u8,             // the address of the link that was clicked last
    opened_length: int,
    // 32_chat
    messages: [CHAT_MESSAGES]Message,
    message_count: int,
    draft: [MESSAGE_TEXT]u8,
    draft_length: int,
    draft_id: ui.Id,
    chat_list: ui.Id,
    chat_follow: int,           // frames the list is still moved to its end (a new message is laid out in the next frame)
    replies: int,
    // 33_reading
    paper: int,
    paper_theme: ui_default.Theme,
    page: int,
    // 34_mentions
    mention: [256]u8,
    mention_length: int,
    mention_id: ui.Id,
    mentions: int,
    mentioned: int,
    // 35_spring
    folder: int,                // the folder that is open
    file_parents: [len(SPRING_FILES)]int,
    spring_seconds: f32,
    spring_over: int,           // the folder a drag was over in the last frame (-1: none)
    spring_target: int,         // for the script: a row to find
    // 25_terminal
    term_lines: [TERM_LINES]TermLine,
    term_count: int,
    command: [48]u8,
    command_length: int,
    command_id: ui.Id,
    term_follow: int,
    term_mode: int,             // 0 the log, 1 the screen of cells, 2 a big log in a virtual list
    log_table: ui.Table,
    log_id: ui.Id,
    log_ring: [64][80]u8,       // the text of the rows that the selection asks for (it copies each at once)
    log_ring_at: int,
    screen_cells: [SCREEN_COLUMNS * SCREEN_ROWS]ui_terminal.AnsiCell,
    screen_alternate: [SCREEN_COLUMNS * SCREEN_ROWS]ui_terminal.AnsiCell,     // the other buffer of a full screen program
    pager_id: ui.Id,
    paged: int,
    screen_history: [SCREEN_COLUMNS * 100]ui_terminal.AnsiCell,       // the lines that scroll off the top: a hundred of them
    logged: int,
    lines_id: ui.Id,
    screen: ui_terminal.AnsiScreen,
    ticks: int,
    tick_id: ui.Id,
    // 28_lines
    turn: f32,                  // the angle of the transform box, degrees
    march: bool,
    // 37_custom
    ratings: [2]int,
    rating_ids: [2]ui.Id,
    // 07_code
    code: [1536]u8,
    code_length: int,
    code_id: ui.Id,
    // 20_shortcuts
    chords: [len(SHORTCUT_ACTIONS)]ui.Chord,
    chord_ids: [len(SHORTCUT_ACTIONS)]ui.Id,
    chord_changes: int,
    // 18_rebind: what each action of a game is bound to (two inputs each: a keyboard key and a gamepad button), how often it was done, and the pictures of the pad
    binds: [len(GAME_ACTIONS)][2]ui.Binding,
    bind_ids: [len(GAME_ACTIONS)][2]ui.Id,
    bind_done: [len(GAME_ACTIONS)]int,
    bind_last: int,
    bind_listening: bool,           // a field listened in the last frame: the actions of the game are off
    bind_changes: int,
    bind_pictures: bool,
    pad_texture: kit.Texture,
}

Download :: struct {
    name: string,
    size: f32,                      // bytes
    got: f32,
    running: bool,
    cancelled: bool,
    seconds: f32,                   // how long it has been running, or how long it took
}

// what a download gets per second: the 96 KB every 20 ms of the original
DOWNLOAD_RATE :: f32(96 * 1024 * 50)

state: State

EXAMPLES: [19]string = {"Rebind", "Hello", "Controls", "Scroll", "Toasts", "Theme", "Overlays", "Charts", "Jobs", "Markdown", "Chat", "Reading", "Keys", "Code", "Custom", "Mentions", "Spring", "Lines", "Terminal"}
NOTE :: "# Release notes\n\nThe **look** of the ui follows *Baldr*: its themes, its typeface, its icons.\n\n## What is new\n- a theme from one accent color\n- charts and a date field\n  - with a month to pick from\n1. write Markdown\n2. read it on the right\n\n> Quotes are dim, with a bar.\n\n| Block | Shown as |\n|---|---|\n| `# Title` | a title |\n| a table | **this** |\n\n```\nui.UiMarkdown(&ctx, source)\n```\n\n---\nSee [the README](immediate_ui/README.md)."
MONTHS: [12]string = {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
CHART_KINDS: [4]string = {"Line", "Area", "Bar", "Scatter"}
FRUIT: [5]string = {"Apple", "Banana", "Cherry", "Dragon fruit", "Elderberry"}
MODES: [2]string = {"Dark", "Light"}
// the tiles of the original (red, amber, green, blue, violet, pink) and a grey, which gives a theme without a hue
ACCENTS: [7]ui.Color = {{229, 72, 77, 255}, {242, 181, 68, 255}, {34, 197, 94, 255}, {59, 130, 246, 255}, {139, 92, 246, 255}, {236, 72, 153, 255}, {128, 128, 128, 255}}
TOASTS: [3]string = {"Build finished", "Ada: Lunch at one?", "Backup complete"}
MESSAGES :: 40

controlsReset :: proc() {
    state.remember, state.notify, state.two_factor = false, false, false
    state.dark, state.size, state.volume = true, 15, 0.4
}

finit :: proc(ctx: ^kit.Context) {
    ui_kit.GlyphTextures = {}
    kit.TextureUnload(ctx, state.pad_texture)
    state.pad_texture = kit.TEXTURE_NONE
}

init :: proc(ctx: ^kit.Context) {
    state = {}
    ui_demo_init(&state.app)
    controlsReset()
    state.toasts = {true, true, true}
    state.accent = ACCENTS[3]
    _, _, state.hue = ui_default.ColorToOklch(state.accent)
    state.lab_switch = true
    state.fruit = 2
    state.note_length = copy(state.note[:], NOTE)
    state.arrived = -1
    state.paper, state.page = 1, 0
    state.ratings = {3, 0}
    state.term_count, state.command_length, state.term_mode, state.ticks = 0, 0, 0, 0
    ui.TableInit(&state.log_table, {{name = "Line", width = 80, unsortable = true}, {name = "Level", width = 70, unsortable = true}, {name = "Message", width = 300, unsortable = true}})
    state.log_table.fill_last = true
    state.log_table.list.text = true                        // the rows are read: the pointer is for the selection of text
    state.screen = ui_terminal.AnsiScreenMake(state.screen_cells[:], SCREEN_COLUMNS, SCREEN_ROWS, state.screen_history[:], state.screen_alternate[:])
    state.logged = 0
    ui_terminal.AnsiScreenWrite(&state.screen, transmute([]u8)string(SCREEN_START))
    screen_progress()
    for line in TERM_SEED { term_add(line) }
    state.turn, state.march = 12, false
    state.folder, state.file_parents, state.spring_seconds, state.spring_over = 0, {0, 0, 1}, 0.75, -1
    state.mention_length, state.mentions, state.mentioned = 0, 0, -1
    state.code_length = copy(state.code[:], CODE_SAMPLE)
    state.chords = {{{.CTRL}, u16(kit.Key.S)}, {{.CTRL}, u16(kit.Key.O)}, {{.CTRL}, u16(kit.Key.F)}, {{.CTRL, .SHIFT}, u16(kit.Key.B)}, {}}
    state.chord_changes = 0
    rebindReset()
    state.bind_last, state.bind_done, state.bind_changes, state.bind_pictures = -1, {}, 0, false
    state.message_count = 0
    state.replies = 0
    for seed, i in CHAT_SEED { chat_add(seed, i % 2 == 1) }
    state.downloads = {{name = "odin-nightly.tar.gz", size = 24_000_000}, {name = "fonts.zip", size = 9_500_000}, {name = "changelog.md", size = 400_000}}
    ui_chart.ChartViewInit(&state.chart)
    // the numbers of the original
    for i in 0 ..< 12 {
        state.sales[i] = {f32(i), 40 + 30 * math.sin(f32(i) * 0.55) + f32(i) * 2.5}
        state.costs[i] = {f32(i), 28 + 12 * math.cos(f32(i) * 0.8) + f32(i) * 1.2}
    }
    for i in 0 ..< 40 {
        state.cloud[i] = {f32(i % 12), 20 + 55 * math.sin(f32(i) * 1.7) * math.cos(f32(i) * 0.3)}
    }
    ctx.background = kit.Color(state.app.painter.theme.background)
}

@(deferred_in = rowEnd)
row :: proc(c: ^ui.Context, gap: f32 = 12, align: ui.AlignX = .LEFT) -> bool {
    ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = gap, align = {x = align, y = .CENTER}}})
    return true
}

rowEnd :: proc(c: ^ui.Context, gap: f32 = 12, align: ui.AlignX = .LEFT) {
    ui.ElementClose(c)
}

// The window of an example: a panel of the size the original opens with, in the middle of what is left of the screen
@(deferred_in = stageEnd)
stage :: proc(c: ^ui.Context, name: string, size: ui.Vec2, layout: ui.Layout) -> bool {
    ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, align = {x = .CENTER, y = .CENTER}}})
    inner: ui.Layout = layout
    inner.size = {ui.Fixed(size.x), ui.Fixed(size.y)}
    ui.ElementOpen(c, {id = ui.UiId(c, name), layout = inner, hit = {.BLOCKER}, draw = {kind = .PANEL, name = name}})
    return true
}

stageEnd :: proc(c: ^ui.Context, name: string, size: ui.Vec2, layout: ui.Layout) {
    ui.ElementClose(c)
    ui.ElementClose(c)
}

// 00_rebind: the controls page of a game. Every action has two inputs, a key and a gamepad button, shown as the picture of the input (a keycap, a face button in the colors of
// a pad, a shoulder button ...). A click on a picture makes the field listen, the next key or button becomes the binding, Backspace takes it away. One input does one action:
// binding it to a second one takes it from the first. The switch hands the pad buttons pictures of the program's own (a texture) instead of the drawn shapes.
GAME_ACTIONS: [6]string = {"Move left", "Move right", "Jump", "Shoot", "Dash", "Pause"}

rebindReset :: proc() {
    key :: proc(code: kit.Key) -> ui.Binding { return {device = .KEYBOARD, code = u16(code)} }
    pad :: proc(code: kit.PadButton) -> ui.Binding { return {device = .GAMEPAD, code = u16(code)} }
    state.binds = {
        {key(.A), pad(.DPAD_LEFT)},
        {key(.D), pad(.DPAD_RIGHT)},
        {key(.SPACE), pad(.FACE_DOWN)},
        {key(.J), pad(.FACE_LEFT)},
        {key(.LEFT_SHIFT), pad(.RIGHT_TRIGGER)},
        {key(.ESCAPE), pad(.START)},
    }
}

// Four little pictures for the face buttons, made in memory: a diamond in the color of each, so that the switch has something to show that the shapes are not
padPictures :: proc(ctx: ^kit.Context) {
    if state.pad_texture != kit.TEXTURE_NONE { return }
    SIDE :: 32
    pixels: [SIDE * 4 * SIDE * 4]u8
    colors: [4][3]u8 = {{76, 160, 92}, {206, 70, 64}, {66, 120, 210}, {214, 170, 50}}
    for cell in 0 ..< 4 {
        for y in 0 ..< SIDE {
            for x in 0 ..< SIDE {
                distance: f32 = abs(f32(x) - 15.5) + abs(f32(y) - 15.5)
                if distance > 15 { continue }
                at: int = (y * SIDE * 4 + cell * SIDE + x) * 4
                shade: u8 = 255 if distance < 11 else 190
                pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3] = colors[cell][0], colors[cell][1], colors[cell][2], shade
            }
        }
    }
    state.pad_texture = kit.TextureFromPixels(ctx, SIDE * 4, SIDE, pixels[:])
}

rebindUsePictures :: proc(on: bool) {
    ui_kit.GlyphTextures = {}
    if !on { return }
    faces: [4]kit.PadButton = {.FACE_DOWN, .FACE_RIGHT, .FACE_LEFT, .FACE_UP}
    for button, i in faces {
        ui_kit.GlyphTextures[button] = {state.pad_texture, {f32(i * 32), 0, 32, 32}}
    }
}

rebind :: proc(c: ^ui.Context, ctx: ^kit.Context) {
    // the input of this frame: a mouse press is how a field is reached, so it is not an input to bind
    pressed: ui.Binding = ui_kit.BindingPressed(&ctx.input)
    if pressed.device == .MOUSE { pressed = {} }
    if !state.bind_listening {
        for action in 0 ..< len(GAME_ACTIONS) {
            for binding in state.binds[action] {
                if binding.device != .NONE && binding == pressed {
                    state.bind_done[action] += 1
                    state.bind_last = action
                }
            }
        }
    }
    padPictures(ctx)
    rebindUsePictures(state.bind_pictures)
    listening: bool
    if stage(c, "rebind", {560, 520}, {direction = .TOP_TO_BOTTOM, gap = 10, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "Controls", 1.6)
        ui.UiLabelDim(c, "Click an input and press a key or a button of the gamepad. Escape lets go, Backspace takes the input away.", .WORDS)
        for name, action in GAME_ACTIONS {
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 8, align = {y = .CENTER}}})
            ui.UiLabel(c, name)
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}}})
            ui.ElementClose(c)
            if state.bind_done[action] > 0 {
                ui.UiBadge(c, ui.UiFormat(c, "%d", state.bind_done[action]), .SUCCESS if state.bind_last == action else .NEUTRAL)
            }
            for slot in 0 ..< 2 {
                field: string = ui.UiFormat(c, "##bind %d %d", action, slot)
                state.bind_ids[action][slot] = ui.UiId(c, field)
                changed, here := ui.UiBindingField(c, field, &state.binds[action][slot], pressed, ui_kit.GlyphOf, nil, {ui.Fixed(124), {}})
                listening ||= here
                if changed {
                    state.bind_changes += 1
                    // one input does one thing: the others lose it
                    taken: ui.Binding = state.binds[action][slot]
                    for &others, k in state.binds {
                        for &other, j in others {
                            if (k != action || j != slot) && taken.device != .NONE && other == taken { other = {} }
                        }
                    }
                }
            }
            ui.ElementClose(c)
        }
        ui.UiSeparator(c)
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 12, align = {y = .CENTER}}})
        ui.UiSwitch(c, "Pictures for the face buttons", &state.bind_pictures)
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}}})
        ui.ElementClose(c)
        if ui.UiButton(c, "Defaults") {
            rebindReset()
            state.bind_changes += 1
        }
        ui.ElementClose(c)
        ui.UiLabelDim(c, "The numbers count how often an action was done: try the keys or the buttons of a pad.", .WORDS)
    }
    state.bind_listening = listening
}

// 01_hello: a heading, a count, and minus, Reset and plus
hello :: proc(c: ^ui.Context) {
    if stage(c, "hello", {480, 320}, {direction = .TOP_TO_BOTTOM, gap = 16, padding = ui.PaddingAll(32), align = {x = .CENTER, y = .CENTER}}) {
        ui.UiTitle(c, "Hello, Baldr", 1.9)
        ui.UiPushTag(c, "dim")
        ui.UiTitle(c, ui.UiFormat(c, "Count: %d", state.count), 1.4)
        ui.UiPopTag(c)
        ui.ElementOpen(c, {layout = {size = {ui.Fit(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 12}})
        if ui.UiTagged(c, "secondary") {
            if ui.UiButton(c, "##minus", icon = ui_default.LucideIcon(.MINUS)) { state.count -= 1 }
        }
        if ui.UiTagged(c, "outline") {
            if ui.UiButton(c, "Reset", disabled = state.count == 0) { state.count = 0 }
        }
        if ui.UiTagged(c, "primary") {
            if ui.UiButton(c, "##plus", icon = ui_default.LucideIcon(.PLUS)) { state.count += 1 }
        }
        ui.ElementClose(c)
    }
}

// 04_controls: every value is the state of the program, the widgets change it in place
controls :: proc(c: ^ui.Context) {
    if stage(c, "controls", {520, 480}, {direction = .TOP_TO_BOTTOM, gap = 16, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "Settings", 1.6)
        if ui.UiTagged(c, "flat") {
            if ui.UiCard(c, "Account") {
                ui.UiToggle(c, "Remember me on this device", &state.remember)
                ui.UiToggle(c, "Email me about new releases", &state.notify)
                ui.UiToggle(c, "Two-factor (managed by your organisation)", &state.two_factor, disabled = true)
            }
            if ui.UiCard(c, "Appearance") {
                ui.UiSwitch(c, "Dark theme", &state.dark)
                if row(c) {
                    ui.ElementOpen(c, {layout = {size = {ui.Fixed(72), ui.Fit()}}})
                    ui.UiLabelDim(c, "Text size")
                    ui.ElementClose(c)
                    if ui.UiTagged(c, "thin") {
                        if ui.UiSlider(c, "##size", &state.size, 12, 24, {ui.Grow(), {}}) { state.size = f32(int(state.size + 0.5)) }
                    }
                    ui.ElementOpen(c, {layout = {size = {ui.Fixed(52), ui.Fit()}, direction = .LEFT_TO_RIGHT, align = {x = .RIGHT}}})
                    ui.UiLabelf(c, "%.0f px", state.size)
                    ui.ElementClose(c)
                }
                if row(c) {
                    ui.ElementOpen(c, {layout = {size = {ui.Fixed(72), ui.Fit()}}})
                    ui.UiLabelDim(c, "Volume")
                    ui.ElementClose(c)
                    if ui.UiTagged(c, "thin") { ui.UiSlider(c, "##volume", &state.volume, 0, 1, {ui.Grow(), {}}) }
                    ui.ElementOpen(c, {layout = {size = {ui.Fixed(52), ui.Fit()}, direction = .LEFT_TO_RIGHT, align = {x = .RIGHT}}})
                    ui.UiLabelf(c, "%d%%", int(state.volume * 100 + 0.5))
                    ui.ElementClose(c)
                }
            }
        }
        if ui.UiTagged(c, "outline") {
            if ui.UiButton(c, "Reset") { controlsReset() }
        }
    }
}

// 03_scroll: forty cards in a region of a fixed height
scroll :: proc(c: ^ui.Context) {
    if stage(c, "scroll", {560, 480}, {direction = .TOP_TO_BOTTOM, gap = 16, padding = ui.PaddingAll(24)}) {
        if row(c) {
            ui.UiTitle(c, "Inbox", 1.6)
            ui.UiSpacer(c, {ui.Grow(), ui.Fixed(1)})
            ui.UiLabelDim(c, ui.UiFormat(c, "%d picked", state.picked))
            if ui.UiTagged(c, "outline") {
                if ui.UiButton(c, "Clear", disabled = state.picked == 0) { state.picked = 0 }
            }
        }
        state.messages_id = ui.UiId(c, "##messages")
        if ui.UiScroll(c, "##messages", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, gap = 8, padding = {0, 12, 0, 0}}) {
            theme: ^ui_default.Theme = &state.app.painter.theme
            for i in 0 ..< MESSAGES {
                ui.ElementOpen(c, {
                    id = ui.IdFromIndex(u32(i), ui.UiId(c, "message")),
                    layout = {size = {ui.Grow(), ui.Fit()}, direction = .TOP_TO_BOTTOM, gap = 4, padding = ui.PaddingAll(12)},
                    draw = {kind = .PANEL},
                })
                if row(c) {
                    // a dot: every third message is unread
                    ui.ElementOpen(c, {layout = {size = {ui.Fixed(10), ui.Fixed(10)}}, draw = {kind = .AVATAR, color = theme.accent if i % 3 == 0 else theme.border}})
                    ui.ElementClose(c)
                    ui.UiTitle(c, ui.UiFormat(c, "Message %d - build finished", i + 1), 1.1)
                    ui.UiSpacer(c, {ui.Grow(), ui.Fixed(1)})
                    if ui.UiTagged(c, "ghost") {
                        if i == 1 { state.pick_id = ui.UiId(c, "Pick##1") }
                        if ui.UiButton(c, ui.UiFormat(c, "Pick##%d", i)) { state.picked += 1 }
                    }
                }
                ui.UiLabelDim(c, "All 55 headless tests passed. The Wayland and Win32 backends both presented the counter.", .WORDS)
                ui.ElementClose(c)
            }
        }
    }
}

// 17_toasts: cards at the top right, each one gone with a click. The original closes its program with the last one; here a button brings them back.
toasts :: proc(c: ^ui.Context, screen: ui.Vec2) {
    if stage(c, "toasts", {420, 160}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(24), align = {x = .CENTER, y = .CENTER}}) {
        left: int
        for shown in state.toasts {
            if shown { left += 1 }
        }
        ui.UiLabelDim(c, ui.UiFormat(c, "%d toasts at the top right: a click takes one away", left))
        if ui.UiTagged(c, "outline") {
            if ui.UiButton(c, "Show them again", disabled = left == len(state.toasts)) { state.toasts = {true, true, true} }
        }
    }
    y: f32 = 64
    for title, i in TOASTS {
        if !state.toasts[i] { continue }
        id: ui.Id = ui.IdFromIndex(u32(i), ui.UiId(c, "toast"))
        if ui.UiInteract(c, id).clicked { state.toasts[i] = false }
        ui.UiPushTag(c, "popup")
        ui.ElementOpen(c, {
            id = id,
            layout = {size = {ui.Fixed(370), ui.Fixed(72)}, direction = .TOP_TO_BOTTOM, gap = 2, padding = ui.PaddingAll(12), align = {y = .CENTER}},
            floating = {attach_to = .ROOT, offset = {screen.x - 370 - 16, y}, z_index = 10},
            hit = {.INTERACTIVE, .BLOCKER},
            draw = {kind = .PANEL, name = title},
        })
        ui.UiPopTag(c)
        ui.UiTitle(c, title, 1)
        ui.UiLabelDim(c, "Click to dismiss")
        ui.ElementClose(c)
        y += 80
    }
}

downloadStart :: proc(download: ^Download) {
    if download.running { return }
    download.got, download.seconds, download.cancelled, download.running = 0, 0, false, true
}

downloadStatus :: proc(c: ^ui.Context, download: Download) -> string {
    megabytes: f32 = download.size / 1e6
    switch {
    case download.running:
        return ui.UiFormat(c, "%.1f of %.1f MB, %.1f MB/s", download.got / 1e6, megabytes, download.got / 1e6 / max(download.seconds, 0.001))
    case download.cancelled:
        return ui.UiFormat(c, "Cancelled at %.1f of %.1f MB", download.got / 1e6, megabytes)
    case download.got == download.size && download.size > 0:
        return ui.UiFormat(c, "Done in %.1f s", download.seconds)
    }
    return ui.UiFormat(c, "%.1f MB", megabytes)
}

// 09_jobs: three downloads. The work goes on while the page is drawn and used: a button counts clicks to show it.
jobs :: proc(c: ^ui.Context, delta_time: f32) {
    for &download in state.downloads {
        if !download.running { continue }
        download.seconds += delta_time
        download.got = min(download.got + DOWNLOAD_RATE * delta_time, download.size)
        if download.got >= download.size { download.running = false }
    }
    if stage(c, "jobs", {560, 460}, {direction = .TOP_TO_BOTTOM, gap = 14, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "Downloads", 1.6)
        ui.UiLabelDim(c, "Each transfer goes on while the page is drawn; the page never waits.", .WORDS)
        if ui.UiTagged(c, "flat") {
            for &download, i in state.downloads {
                ui.ElementOpen(c, {
                    id = ui.IdFromIndex(u32(i), ui.UiId(c, "download")),
                    layout = {size = {ui.Grow(), ui.Fit()}, direction = .TOP_TO_BOTTOM, gap = 8, padding = ui.PaddingAll(12)},
                    draw = {kind = .PANEL},
                })
                if row(c) {
                    ui.UiTitle(c, download.name, 1.05)
                    ui.UiSpacer(c, {ui.Grow(), ui.Fixed(1)})
                    ui.UiLabelDim(c, downloadStatus(c, download), scale = 0.9)
                    if download.running {
                        if ui.UiTagged(c, "outline") {
                            if ui.UiButton(c, ui.UiFormat(c, "Cancel##%d", i)) { download.running, download.cancelled = false, true }
                        }
                    } else if ui.UiTagged(c, "secondary") {
                        if ui.UiButton(c, ui.UiFormat(c, "%s##%d", "Download" if download.got == 0 else "Again", i)) { downloadStart(&download) }
                    }
                }
                if ui.UiTagged(c, "thin") { ui.UiProgress(c, ui.UiFormat(c, "##progress%d", i), download.got, 0, download.size, {ui.Grow(), {}}) }
                ui.ElementClose(c)
            }
        }
        if row(c) {
            if ui.UiTagged(c, "primary") {
                if ui.UiButton(c, "Download all") {
                    for &download in state.downloads { downloadStart(&download) }
                }
            }
            if ui.UiTagged(c, "outline") {
                if ui.UiButton(c, ui.UiFormat(c, "Clicked %d times: still responsive##bump", state.bumps)) { state.bumps += 1 }
            }
        }
    }
}

// What a button of the editor writes: marks around the selection, or (no `after`) a mark at the start of the line
Format :: struct {
    icon: icons.Icon,
    before: string,
    after: string,
}
FORMATS: [6]Format = {{.BOLD, "**", "**"}, {.ITALIC, "*", "*"}, {.CODE, "`", "`"}, {.LINK, "[", "](address)"}, {.HEADING_2, "## ", ""}, {.LIST, "- ", ""}}

// 19_markdown: the source on the left, how it reads on the right. Every change of the text is on the right in the same frame: the view reads the text again each time.
markdown :: proc(c: ^ui.Context) {
    // 26_reply: Stream shows the note as a reply arrives, some characters a frame (a fixed number: the page has no clock). The view reads what is there every
    // frame, so half a table or an open fence is shown as what it is so far.
    STREAM_STEP :: 12
    if state.arrived >= 0 {
        state.arrived += STREAM_STEP
        if state.arrived >= state.note_length { state.arrived = -1 }
    }
    if stage(c, "markdown", {960, 560}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(20)}) {
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 8, align = {y = .CENTER}}})
        ui.UiTitle(c, "Markdown", 1.25)
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}}})
        ui.ElementClose(c)
        if ui.UiTagged(c, "ghost") {
            if ui.UiButton(c, "Stream", {}, state.arrived >= 0, ui_default.LucideIcon(.PLAY)) { state.arrived = 0 }
        }
        ui.ElementClose(c)
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .LEFT_TO_RIGHT, gap = 16}})
        state.source_id = ui.UiId(c, "Markdown source##note")
        // the source in the code face: its lines are measured in that face too, so they wrap where they are drawn
        // 08_rich: the buttons of an editor. The document is the Markdown text: a button writes its marks around the selection or at the start of the line, the
        // same button takes them away again, and the view on the right shows the result.
        ui.ElementOpen(c, {layout = {size = {ui.Percent(0.45), ui.Grow()}, direction = .TOP_TO_BOTTOM, gap = 6}})
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 2}})
        if ui.UiTagged(c, "ghost") {
            for format, i in FORMATS {
                name: string = ui.UiFormat(c, "##format %d", i)
                state.format_ids[i] = ui.UiId(c, name)
                if !ui.UiButton(c, name, {}, false, ui_default.LucideIcon(format.icon)) { continue }
                if format.after != "" {
                    ui_text.UiTextWrap(c, state.source_id, state.note[:], &state.note_length, format.before, format.after)
                } else {
                    ui_text.UiTextLinePrefix(c, state.source_id, state.note[:], &state.note_length, format.before)
                }
            }
        }
        ui.ElementClose(c)
        if ui.UiTagged(c, "mono") { ui_text.UiTextArea(c, "Markdown source##note", state.note[:], &state.note_length, {ui.Grow(), ui.Grow()}) }
        ui.ElementClose(c)
        if ui.UiScroll(c, "##preview", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, padding = {0, 14, 0, 0}}) {
            // a clicked link gives its address: a program opens it, here it is shown (it is a part of the note, so it is copied before the note changes)
            // what is read can be selected and copied
            ui.UiPushTag(c, ui.TEXT_SELECTABLE)
            address, clicked := ui_rich.UiMarkdown(c, string(state.note[:state.arrived if state.arrived >= 0 else state.note_length]))
            ui.UiPopTag(c)
            if clicked { state.opened_length = copy(state.opened[:], address) }
            if state.opened_length > 0 { ui.UiLabelDim(c, ui.UiFormat(c, "Link clicked: %s", string(state.opened[:state.opened_length]))) }
        }
        ui.ElementClose(c)
    }
}

// 32_chat with the bubbles of 29_styled_text: messages as bubbles that are as wide as their text, with styles inside (the marks of Markdown), in a list that
// stays at its newest message. The messages are in fixed storage: when it is full the oldest one goes.
CHAT_MESSAGES :: 24
MESSAGE_TEXT :: 160
Message :: struct {
    mine: bool,
    text: [MESSAGE_TEXT]u8,
    length: int,
}
CHAT_SEED: [7]string = {
    "Did the **charts** land?",
    "Yes, with the *color blind safe* palette. Line, area, bar and scatter.",
    "And the date field?",
    "A popup with a month to pick from, `UiDateField`. The time field is a combo over the times of a day.",
    "Nice. What is left?",
    "The editor with syntax colors. A paragraph with **strong**, *italic*, `code` and [links](README.md) is done, and it wraps inside of a bubble like this one.",
    "Send me a picture when it is in.",
}
CHAT_PEOPLE: [4]string = {"Ada", "Alan", "Grace", "Linus"}
CHAT_REPLIES: [3]string = {"Noted.", "I will look at *that* tomorrow.", "**Done**, see [the list](immediate_ui/TODO.md)."}

chat_add :: proc(text: string, mine: bool) {
    if state.message_count == CHAT_MESSAGES {
        copy(state.messages[:CHAT_MESSAGES - 1], state.messages[1:])
        state.message_count -= 1
    }
    message: ^Message = &state.messages[state.message_count]
    message.mine = mine
    message.length = copy(message.text[:], text)
    state.message_count += 1
    state.chat_follow = 3
}

chat :: proc(c: ^ui.Context) {
    if stage(c, "chat", {640, 440}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(20)}) {
        ui.UiTitle(c, "Chat", 1.25)
        list: ui.Id = ui.UiId(c, "##messages")
        state.chat_list = list
        list_rect, _ := ui.UiElementRect(c, list)
        // a bubble takes up to three quarters of the list (a guess before the list was laid out once)
        widest: f32 = max(list_rect.z, 560) * 0.72
        if state.chat_follow > 0 {
            ui.UiScrollSet(c, list, 1e9)
            state.chat_follow -= 1
        }
        // 27_conversation: the messages are one text to the pointer. A drag from the middle of one message into another selects everything between, the copy
        // action takes it with a new line between the messages.
        ui.UiPushTag(c, ui.TEXT_SELECTABLE)
        defer ui.UiPopTag(c)
        if ui.UiScroll(c, "##messages", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, gap = 8, padding = {0, 14, 0, 0}}) {
            for &message, i in state.messages[:state.message_count] {
                ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, align = {x = .RIGHT if message.mine else .LEFT}}})
                ui.UiPushTag(c, "bubble")
                if message.mine { ui.UiPushTag(c, "mine") }
                ui.ElementOpen(c, {layout = {size = {ui.Fit(), ui.Fit()}, padding = {12, 12, 8, 8}}, draw = {kind = .PANEL}})
                if message.mine { ui.UiPopTag(c) }
                ui.UiPopTag(c)
                ui_rich.UiRichText(c, ui.UiFormat(c, "##message %d", i), string(message.text[:message.length]), 1, widest - 24)
                ui.ElementClose(c)
                ui.ElementClose(c)
            }
        }
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 8, align = {y = .CENTER}}})
        state.draft_id = ui.UiId(c, "Message##draft")
        // an @ offers the people of the chat (before the field: Enter picks from the open list and does not send)
        ui_text.UiComplete(c, "Message##draft", state.draft[:], &state.draft_length, CHAT_PEOPLE[:])
        _, submitted := ui.UiTextField(c, "Message##draft", state.draft[:], &state.draft_length, {ui.Grow(), {}})
        if ui.UiTagged(c, "primary") { submitted |= ui.UiButton(c, "Send", {}, state.draft_length == 0, ui_default.LucideIcon(.SEND)) }
        ui.ElementClose(c)
        if submitted && state.draft_length > 0 {
            chat_add(string(state.draft[:state.draft_length]), true)
            state.draft_length = 0
            // the other side answers at once: the page has no clock, so its script and its pictures are the same on every machine
            chat_add(CHAT_REPLIES[state.replies % len(CHAT_REPLIES)], false)
            state.replies += 1
        }
    }
}

// 33_reading: a page in colors of its own, its controls included. The window keeps its theme; the bar, the text and the buttons of the page are declared inside of
// a section with a theme of its own (ui_default.UiThemedAs), so a button of the page hovers in the colors of the page.
PAPERS: [4]string = {"Paper", "Sepia", "Dusk", "Night"}
PAGES: [2]string = {
    "# On margins\n\nA page is read by its **edges** as much as by its words. The eye comes back to the left side of a line some thousands of times in an hour, and every time it has to find the next line; a margin is what it finds it by.\n\n> Sixty to seventy letters in a line: fewer and the eye turns too often, more and it loses the line.\n\nThe color of the paper is a part of it. *Sepia* takes the glare from a white page, a dark page at night keeps the room dark.",
    "# On type\n\nA text face is made to be forgotten. Its letters are a little wider and more open than the ones of a title, because at a small size the eye needs the room *inside* of the letters.\n\n- the size: what is read at an arm's length\n- the line: one and a half times the size\n- the measure: see the page before\n\nCode keeps its own face, `like this`, so that a name is seen as a name.",
}

reading_theme :: proc(paper: int) -> ui_default.Theme {
    theme: ui_default.Theme
    switch paper {
    case 0:
        theme = ui_default.ThemeFromAccent({37, 99, 235, 255}, false)
        theme.panel = {252, 252, 250, 255}
    case 1:
        theme = ui_default.ThemeFromAccent({176, 108, 44, 255}, false)
        theme.panel, theme.text, theme.text_dim = {244, 236, 216, 255}, {91, 70, 54, 255}, {138, 116, 96, 255}
    case 2:
        theme = ui_default.ThemeFromAccent({129, 140, 248, 255}, true)
        theme.panel, theme.text, theme.text_dim = {38, 40, 58, 255}, {214, 216, 236, 255}, {150, 154, 186, 255}
    case:
        theme = ui_default.ThemeFromAccent({217, 119, 6, 255}, true)
        theme.panel, theme.text, theme.text_dim = {6, 6, 8, 255}, {168, 168, 168, 255}, {110, 110, 110, 255}
    }
    return theme
}

reading :: proc(c: ^ui.Context) {
    if stage(c, "reading", {620, 520}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(20)}) {
        ui.UiTitle(c, "Reading", 1.25)
        if ui_default.UiThemedAs(c, &state.paper_theme) {
            ui.UiPushTag(c, "flat")
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, gap = 14, padding = {28, 28, 18, 18}}, draw = {kind = .PANEL}})
            ui.UiPopTag(c)
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 8, align = {y = .CENTER}}})
            ui.UiSegmented(c, "##paper", PAPERS[:], &state.paper)
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}}})
            ui.ElementClose(c)
            ui.UiLabelDim(c, ui.UiFormat(c, "Page %d of %d", state.page + 1, len(PAGES)))
            if ui.UiTagged(c, "ghost") {
                if ui.UiButton(c, "Previous", {}, state.page == 0) { state.page -= 1 }
                if ui.UiButton(c, "Next", {}, state.page == len(PAGES) - 1) { state.page += 1 }
            }
            ui.ElementClose(c)
            if ui.UiScroll(c, "##page", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, padding = {0, 14, 0, 0}}) {
                if ui.UiTagged(c, ui.TEXT_SELECTABLE) { ui_rich.UiMarkdown(c, PAGES[state.page]) }
            }
            ui.ElementClose(c)
        }
    }
}

// 20_shortcuts: a shortcut is set by pressing it. A click on a row makes it listen; the next key with the modifiers that are held is written down. Escape lets
// go, Backspace takes the shortcut away. A shortcut that another action had is taken from that one: two actions never share one.
SHORTCUT_ACTIONS: [5]string = {"Save", "Open", "Find", "Toggle the sidebar", "Reload"}

shortcuts :: proc(c: ^ui.Context, input: ^kit.Input) {
    // the key that went down in this frame, in the numbers of the kit; a key that only is a modifier is no key of a shortcut
    pressed: ui.Chord = {modifiers = c.input.modifiers}
    for key in kit.Key {
        if key == .None || (key >= .LEFT_SHIFT && key <= .RIGHT_ALT) || key not_in input.keys_pressed { continue }
        pressed.key = u16(key)
        break
    }
    if stage(c, "shortcuts", {520, 400}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "Shortcuts", 1.6)
        ui.UiLabelDim(c, "Click a shortcut and press the keys. Escape lets go, Backspace takes it away.", .WORDS)
        for action, i in SHORTCUT_ACTIONS {
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 12, align = {y = .CENTER}}})
            ui.UiLabel(c, action)
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}}})
            ui.ElementClose(c)
            name: string = ui.UiFormat(c, "##shortcut %d", i)
            state.chord_ids[i] = ui.UiId(c, name)
            changed, _ := ui.UiShortcutField(c, name, &state.chords[i], pressed, proc(key: u16) -> string { return reflect.enum_string(kit.Key(key)) }, {ui.Fixed(170), {}})
            if changed {
                state.chord_changes += 1
                for &other, k in state.chords {
                    if k != i && other == state.chords[i] { other = {} }
                }
            }
            ui.ElementClose(c)
        }
    }
}

// 07_code: an editor for code. It is the text area of the library with a highlighter: the words of every row in view are cut into spans and drawn in the
// colors of what they are, while the text is edited as any text.
CODE_SAMPLE :: `package counter

import "core:fmt"

/* Counts the words of a text.
   The longest one is kept. */
Counter :: struct {
    words: int,
    longest: string,
}

count :: proc(counter: ^Counter, text: string) -> int {
    start: int = -1
    for character, i in text {
        if character == ' ' {
            start = -1
            continue
        }
        if start < 0 {
            start = i
            counter.words += 1
        }
    }
    fmt.println("words:", counter.words, 0x10, 2.5)
    return counter.words
}`

code :: proc(c: ^ui.Context) {
    if stage(c, "code", {720, 560}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(20)}) {
        ui.UiTitle(c, "Code", 1.25)
        ui.UiLabelDim(c, "A text area with a highlighter for Odin. Type: the colors follow.", .WORDS)
        state.code_id = ui.UiId(c, "Source##code")
        if ui.UiTagged(c, "mono") {
            ui_text.UiTextArea(c, "Source##code", state.code[:], &state.code_length, {ui.Grow(), ui.Grow()}, false, false, ui_text.HighlightCode, &ui_text.HIGHLIGHT_ODIN)
        }
    }
}

// 37_custom: a widget of one's own. The library has no star rating: this one is made of what a widget of the library is made of. `UiInteract` gives it the
// pointer and the focus, an element with the draw kind CUSTOM and a proc of the program draws it with the painter in the colors of the theme, the arrows change
// it while it has the focus (UiNavBlock keeps them from moving the focus).
RATING_STAR :: 30

rating :: proc(c: ^ui.Context, name: string, value: ^int, stars: int = 5) -> (changed: bool) {
    id: ui.Id = ui.UiId(c, name)
    interaction: ui.Interaction = ui.UiInteract(c, id)
    // the stars up to the pointer are a preview of what a click gives
    preview: int
    if interaction.hovered { preview = clamp(int((c.input.mouse_position.x - interaction.rect.x) / RATING_STAR) + 1, 1, stars) }
    before: int = value^
    if interaction.clicked && preview > 0 { value^ = 0 if value^ == preview else preview }       // the same star again takes the rating away
    focused: bool = ui.UiIsFocused(c, id)
    if focused {
        if .LEFT in c.input.actions { value^ = max(value^ - 1, 0) }
        if .RIGHT in c.input.actions { value^ = min(value^ + 1, stars) }
    }
    ui.ElementOpen(c, {
        id = id,
        layout = {size = {ui.Fixed(f32(RATING_STAR * stars)), ui.Fixed(RATING_STAR)}},
        hit = {.INTERACTIVE},
        cursor = .HAND,
        draw = {kind = .CUSTOM, custom = rating_draw, name = ui.IdSplitName(name), actual = f32(value^), maximum = f32(stars), cursor = preview, flags = {.FOCUSED} if focused else {}},
    })
    ui.ElementClose(c)
    ui.UiNavBlock(c, .LEFT)
    ui.UiNavBlock(c, .RIGHT)
    return value^ != before
}

// The draw proc of the rating: `actual` stars are full, the ones up to `cursor` (the preview) are faint, the rest is the color of a track
rating_draw :: proc(c: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^ui_default.Painter = ui_default.PainterOf(c)
    theme: ^ui_default.Theme = &painter.theme
    for star in 0 ..< int(info.maximum) {
        color: ui.Color = theme.track_strong
        if star < int(info.actual) {
            color = theme.warning
        } else if star < info.cursor {
            color = ui.ColorLerp(theme.track_strong, theme.warning, 0.45)
        }
        // a star is ten triangles around its middle: a painter fills polygons that have no dents
        center: ui.Vec2 = {info.rect.x + (f32(star) + 0.5) * RATING_STAR, info.rect.y + info.rect.w * 0.5}
        corner :: proc(center: ui.Vec2, index: int) -> ui.Vec2 {
            radius: f32 = RATING_STAR * (0.42 if index % 2 == 0 else 0.18)
            angle: f32 = f32(index) * math.PI / 5 - math.PI / 2
            return {center.x + math.cos(angle) * radius, center.y + math.sin(angle) * radius}
        }
        for index in 0 ..< 10 {
            triangle: [3]ui.Vec2 = {center, corner(center, index), corner(center, index + 1)}
            painter.fill_polygon(painter, triangle[:], color)
        }
    }
    ui_default.FocusRing(painter, info)
}

custom :: proc(c: ^ui.Context) {
    if stage(c, "custom", {460, 300}, {direction = .TOP_TO_BOTTOM, gap = 14, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "A widget of your own", 1.6)
        ui.UiLabelDim(c, "A star rating that the library does not have: click a star, or use the arrows while it has the focus.", .WORDS)
        for label, i in ([2]string{"The food", "The service"}) {
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 12, align = {y = .CENTER}}})
            ui.ElementOpen(c, {layout = {size = {ui.Fixed(110), ui.Fit()}}})
            ui.UiLabel(c, label)
            ui.ElementClose(c)
            name: string = ui.UiFormat(c, "%s##rating", label)
            state.rating_ids[i] = ui.UiId(c, name)
            rating(c, name, &state.ratings[i])
            ui.UiLabelDim(c, ui.UiFormat(c, "%d of 5", state.ratings[i]) if state.ratings[i] > 0 else "not rated")
            ui.ElementClose(c)
        }
    }
}

// 34_mentions: a text whose @ offers the files of a project. The list opens under the caret, the letters after the @ narrow it, the arrows choose, Enter or a
// click writes the name in.
PROJECT_FILES: [8]string = {"context.odin", "layout.odin", "markdown.odin", "render.odin", "richtext.odin", "style.odin", "widgets.odin", "README.md"}

mentions :: proc(c: ^ui.Context) {
    if stage(c, "mentions", {560, 380}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "Mentions", 1.6)
        ui.UiLabelDim(c, "Type @ and some letters of a file of the project.", .WORDS)
        state.mention_id = ui.UiId(c, "Message##mention")
        // before the area: the keys of the open list are its own
        inserted, item := ui_text.UiComplete(c, "Message##mention", state.mention[:], &state.mention_length, PROJECT_FILES[:])
        if inserted {
            state.mentions += 1
            state.mentioned = item
        }
        ui_text.UiTextArea(c, "Message##mention", state.mention[:], &state.mention_length, {ui.Grow(), ui.Fixed(140)})
        if state.mentioned >= 0 {
            ui.UiLabelDim(c, ui.UiFormat(c, "%d mentioned, the last one: %s", state.mentions, PROJECT_FILES[state.mentioned]))
        } else {
            ui.UiLabelDim(c, "Nothing is mentioned yet.")
        }
    }
}

// 35_spring: folders that spring open. A file that is dragged and held over a folder for a moment opens the folder under the drag, and the drag goes on
// inside of it; let go and the file lands in the folder that is open then (or in the folder it is let go over).
SPRING_FOLDERS: [5]string = {"Home", "Projects", "Archive", "2026", "Reports"}
SPRING_FOLDER_PARENTS: [5]int = {-1, 0, 0, 1, 3}
SPRING_FILES: [3]string = {"report.pdf", "notes.txt", "budget.xlsx"}

spring :: proc(c: ^ui.Context) {
    if stage(c, "spring", {480, 420}, {direction = .TOP_TO_BOTTOM, gap = 10, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "Spring-loaded folders", 1.6)
        ui.UiLabelDim(c, "Drag a file and hold it over a folder: the folder opens under it.", .WORDS)
        // the way to the open folder; Up takes a drop and springs like a folder
        parent: int = SPRING_FOLDER_PARENTS[state.folder]
        took: bool
        over: int = -1
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 8, align = {y = .CENTER}}})
        if ui.UiTagged(c, "secondary" if state.spring_over == parent && parent >= 0 else "ghost") {
            if ui.UiButton(c, "Up", {}, parent < 0, .CHEVRON_UP) { state.folder = parent }
        }
        if parent >= 0 {
            if ui.UiDropHover(c, "file") { over = parent }
            if ui.UiDragRest(c, "file", state.spring_seconds) { state.folder = parent }
            if payload, dropped := ui.UiDropTarget(c, "file"); dropped {
                state.file_parents[(cast(^int)raw_data(payload))^] = parent
                took = true
            }
        }
        ui.UiLabel(c, SPRING_FOLDERS[state.folder])
        ui.ElementClose(c)
        ui.UiSeparator(c)
        for name, i in SPRING_FOLDERS {
            if SPRING_FOLDER_PARENTS[i] != state.folder { continue }
            if ui.UiTagged(c, "secondary" if state.spring_over == i else "ghost") {
                if ui.UiButton(c, ui.UiFormat(c, "%s##folder", name), {ui.Grow(), {}}, false, .FOLDER) { state.folder = i }
            }
            if ui.UiDropHover(c, "file") { over = i }
            if ui.UiDragRest(c, "file", state.spring_seconds) { state.folder = i }
            if payload, dropped := ui.UiDropTarget(c, "file"); dropped {
                state.file_parents[(cast(^int)raw_data(payload))^] = i
                took = true
            }
        }
        for name, i in SPRING_FILES {
            if state.file_parents[i] != state.folder { continue }
            index: int = i
            if ui.UiTagged(c, "ghost") { ui.UiButton(c, ui.UiFormat(c, "%s##file", name), {ui.Grow(), {}}, false, .FILE) }
            ui.UiDragSourceValue(c, "file", &index)
        }
        state.spring_over = over
        // let go anywhere else: the file lands in the folder that is open
        if _, dragging := ui.UiDragging(c); dragging {
            dragged: int = (cast(^int)raw_data(ui.UiDragPayload(c)))^
            ui.UiDragPreview(c, SPRING_FILES[dragged])
            if c.input.mouse_released && !took { state.file_parents[dragged] = state.folder }
        }
    }
}

// 28_lines: lines over a picture, the overlays of an image editor, none of which is a box. A selection with a hole in it in dashes that can march, a crop frame
// with its thirds, a transform box that is turned with its layer. All of it is one CUSTOM element: its draw proc uses the lines of the default style.
lines_draw :: proc(c: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^ui_default.Painter = ui_default.PainterOf(c)
    theme: ^ui_default.Theme = &painter.theme
    area: ui.Rect = info.rect
    // the picture: a sheet with a layer on it
    painter.fill_rect(painter, area, theme.track)
    layer: ui.Rect = {area.x + area.z * 0.56, area.y + area.w * 0.2, area.z * 0.3, area.w * 0.42}
    corners: [4]ui.Vec2 = ui_default.RectCorners(layer, state.turn * math.PI / 180)
    painter.fill_polygon(painter, corners[:], theme.accent_soft)
    // the transform box of the layer: its frame, a handle at every corner and in the middle of every side, the handle that turns it above the top
    ui_default.PathLines(painter, corners[:], true, 1.5, theme.accent)
    handle :: proc(painter: ^ui_default.Painter, at: ui.Vec2, theme: ^ui_default.Theme) {
        painter.fill_rect(painter, {at.x - 4, at.y - 4, 8, 8}, theme.accent)
        painter.fill_rect(painter, {at.x - 2.5, at.y - 2.5, 5, 5}, theme.panel)
    }
    for corner, i in corners {
        handle(painter, corner, theme)
        handle(painter, (corner + corners[(i + 1) % 4]) * 0.5, theme)
    }
    top: ui.Vec2 = (corners[0] + corners[1]) * 0.5
    up: ui.Vec2 = top + (top - (corners[2] + corners[3]) * 0.5) * 0.22
    ui_default.Line(painter, top, up, 1.5, theme.accent)
    handle(painter, up, theme)
    // a selection with a hole: two paths of dashes, light over dark so that they show on any picture; with March they move by the time
    phase: f32 = f32(c.time) * 24 if state.march else 0
    outer: ui.Rect = {area.x + area.z * 0.08, area.y + area.w * 0.14, area.z * 0.38, area.w * 0.5}
    hole: ui.Rect = {outer.x + outer.z * 0.3, outer.y + outer.w * 0.3, outer.z * 0.4, outer.w * 0.4}
    for rect in ([2]ui.Rect{outer, hole}) {
        path: [4]ui.Vec2 = ui_default.RectCorners(rect, 0)
        ui_default.PathLines(painter, path[:], true, 1, {0, 0, 0, 200})
        ui_default.PathDashed(painter, path[:], true, 1, 5, 5, {255, 255, 255, 255}, phase)
    }
    // a crop frame: the frame, its thirds, a corner mark at every corner
    crop: ui.Rect = {area.x + area.z * 0.2, area.y + area.w * 0.58, area.z * 0.6, area.w * 0.34}
    frame: [4]ui.Vec2 = ui_default.RectCorners(crop, 0)
    ui_default.PathLines(painter, frame[:], true, 1, theme.text)
    for third in 1 ..< 3 {
        x: f32 = crop.x + crop.z * f32(third) / 3
        y: f32 = crop.y + crop.w * f32(third) / 3
        ui_default.LineDashed(painter, {x, crop.y}, {x, crop.y + crop.w}, 1, 3, 4, theme.text_dim)
        ui_default.LineDashed(painter, {crop.x, y}, {crop.x + crop.z, y}, 1, 3, 4, theme.text_dim)
    }
    for corner, i in frame {
        inward: ui.Vec2 = {1 if i == 0 || i == 3 else -1, 1 if i < 2 else -1}
        ui_default.Line(painter, corner, {corner.x + inward.x * 14, corner.y}, 3, theme.text)
        ui_default.Line(painter, corner, {corner.x, corner.y + inward.y * 14}, 3, theme.text)
    }
}

lines :: proc(c: ^ui.Context) {
    if stage(c, "lines", {640, 480}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(20)}) {
        ui.UiTitle(c, "Lines", 1.25)
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 16, align = {y = .CENTER}}})
        ui.UiSlider(c, "Turn", &state.turn, -45, 45, {ui.Fixed(260), {}}, "%.0f")
        ui.UiToggle(c, "March", &state.march)
        ui.ElementClose(c)
        ui.UiCustom(c, "##canvas", lines_draw, {ui.Grow(), ui.Grow()})
    }
}

// 25_terminal: what a program wrote, as a terminal shows it: the colors and the styles of its escape sequences. The lines are kept as they came (fixed storage,
// the oldest goes when it is full) and read into colored texts every frame; a prompt adds lines. It is a log, not a screen: nothing moves a cursor.
TERM_LINES :: 24
TermLine :: struct {
    text: [112]u8,
    length: int,
}
TERM_MODES: [3]string = {"Log", "Screen", "Big log"}

// A big log: 20 000 rows of three cells that are made from their number, in a table that declares only the rows in view. The selection runs over all of them: the
// cells of the rows that are out of view are copied from log_row_text (a tab between the cells, a new line between the rows).
LOG_LINES :: 20000
LOG_LEVELS: [4]string = {"INFO ", "DEBUG", "INFO ", "WARN "}

log_row_text :: proc(user: rawptr, row: int, cell: int) -> string {
    slot: ^[80]u8 = &state.log_ring[state.log_ring_at % len(state.log_ring)]
    state.log_ring_at += 1
    switch cell {
    case 0: return fmt.bprintf(slot[:], "%06d", row)
    case 1: return fmt.bprintf(slot[:], "%s", LOG_LEVELS[row % 4])
    }
    return fmt.bprintf(slot[:], "request %d served in %d ms", 1000 + row * 7 % 900, row * 13 % 97)
}

big_log :: proc(c: ^ui.Context) {
    // the table is told to the selection with its id and its row height: Shift and the arrows can take the end of the selection past the rows in view
    group: ui.Id = ui.UiSelectRows(c, "##biglog", LOG_LINES, log_row_text, nil, 3, ui.UiId(c, "##biglog table"), 20)
    ui.UiPushTag(c, "flat")
    ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(10)}, draw = {kind = .PANEL, name = "code"}})
    ui.UiPopTag(c)
    state.log_id = ui.UiId(c, "##biglog table")
    if ui.UiTagged(c, ui.TEXT_SELECTABLE) {
        if ui.UiTable(c, "##biglog table", &state.log_table, LOG_LINES, 20, {ui.Grow(), ui.Grow()}) {
            for row in state.log_table.list.first ..< state.log_table.list.last {
                if ui.UiTableRow(c, &state.log_table, row) {
                    if ui.UiSelectRow(c, group, row) {
                        ui.UiTableText(c, &state.log_table, 0, ui.UiFormat(c, "%06d", row))
                        ui.UiTableText(c, &state.log_table, 1, LOG_LEVELS[row % 4])
                        ui.UiTableText(c, &state.log_table, 2, ui.UiFormat(c, "request %d served in %d ms", 1000 + row * 7 % 900, row * 13 % 97))
                    }
                }
            }
        }
    }
    ui.ElementClose(c)
}
TERM_SEED: [9]string = {
    "\x1b[2m$\x1b[0m odin test immediate_ui -strict-style -vet",
    "\x1b[1;32m   Compiling\x1b[0m ui (247 tests)",
    "\x1b[33mwarning\x1b[0m: \x1b[3mtext_storage\x1b[0m may be kept after the procedure returns",
    "  \x1b[2m--> \x1b[4mimmediate_ui/shortcut.odin:76:5\x1b[0m",
    "\x1b[36m[INFO ]\x1b[0m starting test runner with \x1b[1m12\x1b[0m threads",
    "\x1b[32mok\x1b[0m   test_markdown_is_read_block_by_block \x1b[2m(0.4 ms)\x1b[0m",
    "\x1b[32mok\x1b[0m   test_a_link_of_a_rich_text_is_clicked \x1b[2m(0.9 ms)\x1b[0m",
    "\x1b[1;97;41m FAIL \x1b[0m test_a_completion_list_writes_the_item_in: expected \x1b[38;5;214m2\x1b[0m, got \x1b[38;5;214m1\x1b[0m",
    "Finished 247 tests in \x1b[1m51 ms\x1b[0m. \x1b[31m1 test failed.\x1b[0m",
}

term_add :: proc(text: string) {
    if state.term_count == TERM_LINES {
        copy(state.term_lines[:TERM_LINES - 1], state.term_lines[1:])
        state.term_count -= 1
    }
    line: ^TermLine = &state.term_lines[state.term_count]
    line.length = copy(line.text[:], text)
    state.term_count += 1
    state.term_follow = 3
}

// The screen of cells: a program that puts things where it wants them with the cursor (the header with a ground to the end of the line, columns by a move to a
// column, a progress line that is drawn again in place). Its text is written to the screen as the program would write it.
SCREEN_COLUMNS :: 56
SCREEN_ROWS :: 11
SCREEN_START :: "\x1b[2J\x1b[H\x1b[1;97;44m top - 3 tasks, load 0.42\x1b[K\x1b[0m\r\n" +
    "\x1b[2m  PID\x1b[12GNAME\x1b[32GCPU\x1b[42GMEM\x1b[0m\r\n" +
    "  101\x1b[12Gcompiler\x1b[32G\x1b[32m 38%\x1b[0m\x1b[42G210M\r\n" +
    "  102\x1b[12Gtest runner\x1b[32G\x1b[33m 12%\x1b[0m\x1b[42G 96M\r\n" +
    "  103\x1b[12Gshell\x1b[32G\x1b[2m  0%\x1b[0m\x1b[42G  8M\r\n" +
    "\x1b[3;12H\x1b[1mcompiler\x1b[0m"

// Six more lines at the bottom of the screen, as a program that logs writes them: the top of the screen scrolls into the history, the wheel over the screen
// scrolls back to it
screen_lines :: proc() {
    bytes: [256]u8
    count: int = copy(bytes[:], "\x1b[11;1H")
    for _ in 0 ..< 6 {
        state.logged += 1
        count += len(fmt.bprintf(bytes[count:], "\r\nlogged line %d", state.logged))
    }
    ui_terminal.AnsiScreenWrite(&state.screen, bytes[:count])
}

// A pager, as a full screen program starts and quits: it asks for the alternate screen, draws its page on it and, when it quits, gives the screen back as it was
PAGER_ON :: "\x1b[?1049h\x1b[2J\x1b[H\x1b[1;97;45m pager: lines.txt\x1b[K\x1b[0m\r\n\r\nthe screen of a full screen program\r\ndraws on its own page, and the\r\npage before it comes back\r\nwhen it quits\x1b[11;1H\x1b[7m(END)\x1b[0m\x1b[2;10r\x1b[10;1H"
PAGER_OFF :: "\x1b[?1049l"

// More text for the pager: its page is the scroll region (rows 2 to 10), so the lines go up inside of it and the header and the (END) of the pager stay where they are
pager_more :: proc() {
    bytes: [160]u8
    count: int = copy(bytes[:], "\x1b[10;1H")
    for _ in 0 ..< 3 {
        state.paged += 1
        count += len(fmt.bprintf(bytes[count:], "\r\npager line %d", state.paged))
    }
    ui_terminal.AnsiScreenWrite(&state.screen, bytes[:count])
}

// The progress line of the screen: put at the row of the bottom, the old one erased, `ticks` of 20 steps done
screen_progress :: proc() {
    line: [80]u8
    count: int
    put :: proc(line: ^[80]u8, count: ^int, text: string) {
        count^ += copy(line[count^:], text)
    }
    put(&line, &count, "\x1b[10;1H\x1b[2K building [")
    for step in 0 ..< 20 { put(&line, &count, "#" if step < state.ticks else ".") }
    put(&line, &count, "] ")
    percent: [4]u8 = {u8('0' + state.ticks * 5 / 100 % 10) if state.ticks * 5 >= 100 else ' ', u8('0' + state.ticks * 5 / 10 % 10) if state.ticks * 5 >= 10 else ' ', u8('0' + state.ticks * 5 % 10), '%'}
    put(&line, &count, string(percent[:]))
    put(&line, &count, "\x1b[11;1H")
    ui_terminal.AnsiScreenWrite(&state.screen, line[:count])
}

terminal :: proc(c: ^ui.Context) {
    if stage(c, "terminal", {700, 440}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(20)}) {
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 12, align = {y = .CENTER}}})
        ui.UiTitle(c, "Terminal", 1.25)
        ui.UiSegmented(c, "##term mode", TERM_MODES[:], &state.term_mode)
        if state.term_mode == 1 {
            state.tick_id = ui.UiId(c, "Tick##screen")
            if ui.UiTagged(c, "ghost") {
                if ui.UiButton(c, "Tick##screen") {
                    state.ticks = min(state.ticks + 1, 20)
                    screen_progress()
                }
                state.lines_id = ui.UiId(c, "Lines##screen")
                if ui.UiButton(c, "Lines##screen") { screen_lines() }
                state.pager_id = ui.UiId(c, "Pager##screen")
                pager_name: string = "Quit pager##screen" if ui_terminal.AnsiScreenAlternate(&state.screen) else "Pager##screen"
                if ui.UiButton(c, pager_name) {
                    ui_terminal.AnsiScreenWrite(&state.screen, transmute([]u8)string(PAGER_OFF if ui_terminal.AnsiScreenAlternate(&state.screen) else PAGER_ON))
                }
                if ui_terminal.AnsiScreenAlternate(&state.screen) && ui.UiButton(c, "More##screen") { pager_more() }
            }
        }
        ui.ElementClose(c)
        if state.term_mode == 2 {
            big_log(c)
            return
        }
        if state.term_mode == 1 {
            ui.UiPushTag(c, "flat")
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(10)}, draw = {kind = .PANEL, name = "code"}})
            ui.UiPopTag(c)
            ui_terminal.UiAnsiScreen(c, &state.screen, true)
            ui.ElementClose(c)
            return
        }
        screen: ui.Id = ui.UiId(c, "##screen")
        if state.term_follow > 0 {
            ui.UiScrollSet(c, screen, 1e9)
            state.term_follow -= 1
        }
        // the colors for the ground of the theme
        palette: ^[16]ui.Color = &ui_terminal.ANSI_COLORS_DARK if state.app.painter.theme.dark else &ui_terminal.ANSI_COLORS_LIGHT
        ui.UiPushTag(c, "flat")
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(10)}, draw = {kind = .PANEL, name = "code"}})
        ui.UiPopTag(c)
        if ui.UiTagged(c, ui.TEXT_SELECTABLE) {
            if ui.UiScroll(c, "##screen", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, gap = 3, padding = {0, 14, 0, 0}}) {
                // the style goes on from line to line: a color that a line leaves on is the color of the next
                style: ui_terminal.AnsiState
                for &line in state.term_lines[:state.term_count] { ui_terminal.UiAnsiLine(c, string(line.text[:line.length]), &style, palette) }
            }
        }
        ui.ElementClose(c)
        state.command_id = ui.UiId(c, "Command##term")
        if ui.UiTagged(c, "mono") {
            _, entered := ui.UiTextField(c, "Command##term", state.command[:], &state.command_length, {ui.Grow(), {}})
            if entered && state.command_length > 0 {
                command: string = string(state.command[:state.command_length])
                term_add(ui.UiFormat(c, "\x1b[2m$\x1b[0m %s", command))
                if command == "test" {
                    term_add("\x1b[1;32mok\x1b[0m   247 tests")
                } else {
                    term_add(ui.UiFormat(c, "\x1b[31merror\x1b[0m: no command \x1b[1m%s\x1b[0m", command))
                }
                state.command_length = 0
            }
        }
    }
}

// 21_charts: the same numbers as a line, an area, bars and a scatter. A click picks a point, the arrows walk the points when the chart has the focus; the value is read out.
charts :: proc(c: ^ui.Context) {
    if stage(c, "charts", {820, 520}, {direction = .TOP_TO_BOTTOM, gap = 12, padding = ui.PaddingAll(16)}) {
        ui.UiTitle(c, "Charts", 1.25)
        if row(c, 8) {
            for name, i in CHART_KINDS {
                ui.UiPushTag(c, "primary" if int(state.chart_kind) == i else "outline")
                if ui.UiButton(c, name) {
                    state.chart_kind = ui_chart.ChartKind(i)
                    state.chart.picked.series = ui_chart.CHART_NONE
                    state.chart_picked_length = 0
                }
                ui.UiPopTag(c)
            }
        }
        count: int = 2
        state.chart_series = {{name = "Sales", points = state.sales[:]}, {name = "Costs", points = state.costs[:]}}
        if state.chart_kind == .SCATTER {
            state.chart_series[0] = {name = "Orders", points = state.cloud[:]}
            count = 1
        }
        ui.UiPushTag(c, "flat")
        ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, padding = ui.PaddingAll(12)}, draw = {kind = .PANEL}})
        ui.UiPopTag(c)
        state.chart_id = ui.UiId(c, "Sales and costs by month")
        if hit, picked := ui_chart.UiChart(c, "Sales and costs by month", &state.chart, state.chart_series[:count], state.chart_kind, MONTHS[:], {ui.Grow(), ui.Fixed(300)}); picked {
            text: string = fmt.bprintf(state.chart_picked[:], "%s: %.1f at %s", state.chart_series[hit.series].name, hit.value.y, MONTHS[int(hit.value.x) % 12])
            state.chart_picked_length = len(text)
        }
        ui.ElementClose(c)
        ui.UiLabelDim(c, string(state.chart_picked[:state.chart_picked_length]) if state.chart_picked_length > 0 else "Click a point, or focus the chart and use the arrow keys.")
    }
}

// 05_overlays: what lies over the page. The select, the tooltips and the menu keep their own state; the dialog is open while the program says so.
overlays :: proc(c: ^ui.Context) {
    if stage(c, "overlays", {640, 560}, {direction = .TOP_TO_BOTTOM, gap = 14, padding = ui.PaddingAll(24)}) {
        ui.UiTitle(c, "Overlays", 1.6)
        if ui.UiTagged(c, "flat") {
            if ui.UiCard(c, "Select") {
                if row(c) {
                    ui.UiLabelDim(c, "Favourite fruit")
                    ui.UiDropdown(c, "##fruit", FRUIT[:], &state.fruit, {ui.Fixed(220), {}})
                }
                ui.UiLabelDim(c, ui.UiFormat(c, "You picked %s.", FRUIT[state.fruit]), scale = 0.9)
            }
            if ui.UiCard(c, "Popover menu") {
                if row(c) {
                    ui.UiPushTag(c, "outline")
                    if ui.UiMenu(c, "Actions...") {
                        if ui.UiMenuItem(c, "Rename", "F2") { state.last = "Rename" }
                        state.duplicate_id = ui.UiId(c, "Duplicate")
                        if ui.UiMenuItem(c, "Duplicate", "Ctrl+D") { state.last = "Duplicate" }
                        ui.UiSeparator(c)
                        if ui.UiMenuItem(c, "Delete...", "Del") { state.confirm = true }
                    }
                    ui.UiPopTag(c)
                    ui.UiLabelDim(c, "Nothing chosen yet." if state.last == "" else ui.UiFormat(c, "Last: %s", state.last))
                }
            }
            if ui.UiCard(c, "Dialog") {
                if row(c) {
                    if ui.UiTagged(c, "danger") {
                        if ui.UiButton(c, "Delete file...") { state.confirm = true }
                    }
                    ui.UiTooltip(c, "Asks first: nothing is deleted without confirming")
                    ui.UiLabelDim(c, ui.UiFormat(c, "Deleted %d file(s).", state.deleted))
                }
            }
            if ui.UiCard(c, "Clickable card") {
                // the whole note takes a click, the cross in it keeps its own
                state.note_id = ui.UiId(c, "note")
                if ui.UiInteract(c, state.note_id).clicked { state.last = "Opened the message" }
                ui.ElementOpen(c, {
                    id = state.note_id,
                    layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 8, padding = ui.PaddingAll(12), align = {y = .CENTER}},
                    hit = {.INTERACTIVE},
                    draw = {kind = .SELECTABLE},
                })
                ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .TOP_TO_BOTTOM, gap = 2}})
                ui.UiTitle(c, "Ada", 1)
                ui.UiLabelDim(c, "Lunch at one?")
                ui.ElementClose(c)
                state.dismiss_id = ui.UiId(c, "##dismiss")
                if ui.UiTagged(c, "ghost") {
                    if ui.UiButton(c, "##dismiss", icon = .CLOSE) { state.last = "Dismissed the message" }
                }
                ui.ElementClose(c)
            }
        }
    }
    if ui.UiModal(c, "Delete this file?", &state.confirm, {ui.Fixed(380), {}}) {
        ui.UiTitle(c, "Delete this file?")
        ui.UiLabel(c, "The file is moved to the bin. You can restore it from there for 30 days.", .WORDS)
        if row(c, 8, .RIGHT) {
            if ui.UiTagged(c, "outline") {
                if ui.UiButton(c, "Cancel") { state.confirm = false }
            }
            if ui.UiTagged(c, "danger") {
                if ui.UiButton(c, "Delete") {
                    state.deleted += 1
                    state.confirm = false
                }
            }
        }
    }
}

// 02_theme_lab: the accent is picked by a tile or by its hue, the theme of the page is made from it (ui_default.ThemeFromAccent); a side bar, a card with every kind of
// button, chips, a field and a disabled button show what the theme does with them
themeLab :: proc(c: ^ui.Context) {
    theme: ^ui_default.Theme = &state.app.painter.theme
    ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .LEFT_TO_RIGHT}})
    // the side bar: a well with the places of an app, the first one chosen
    ui.ElementOpen(c, {layout = {size = {ui.Fixed(200), ui.Grow()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(16), gap = 4}, draw = {kind = .MENU_BAR}})
    ui.UiTitle(c, "Baldr", 1.25)
    ui.UiSpacer(c, {ui.Grow(), ui.Fixed(12)})
    places: [4]string = {"Overview", "Projects", "Activity", "Settings"}
    for place, i in places { ui.UiSelectable(c, place, i == 0) }
    ui.ElementClose(c)

    ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(24), gap = 16}})
    ui.UiTitle(c, "Good evening, Alex", 1.6)
    ui.UiLabelDim(c, "Three builds finished while you were away. Everything is green.")
    if ui.UiCard(c, "Accent") {
        if row(c, 8) {
            for accent, i in ACCENTS {
                name: string = ui.UiFormat(c, "##accent%d", i)
                state.swatch_ids[i] = ui.UiId(c, name)
                if ui.UiColorButton(c, name, {f32(accent.r) / 255, f32(accent.g) / 255, f32(accent.b) / 255}, 32) {
                    state.accent = accent
                    _, _, state.hue = ui_default.ColorToOklch(accent)
                }
            }
            ui.UiSpacer(c, {ui.Grow(), ui.Fixed(1)})
            ui.UiSegmented(c, "##mode", MODES[:], &state.mode)
        }
        if row(c) {
            ui.UiLabelDim(c, "Hue")
            if ui.UiTagged(c, "thin") {
                // any hue: the accent is a vivid color of that hue, the theme gives it the lightness of its mode
                if ui.UiSlider(c, "##hue", &state.hue, 0, 360, {ui.Grow(), {}}) { state.accent = ui_default.ColorFromOklch(0.62, 0.19, state.hue) }
            }
            ui.ElementOpen(c, {layout = {size = {ui.Fixed(48), ui.Fit()}, direction = .LEFT_TO_RIGHT, align = {x = .RIGHT}}})
            ui.UiLabelf(c, "%.0f", state.hue)
            ui.ElementClose(c)
        }
    }
    if ui.UiCard(c, "Project Baldr") {
        ui.UiLabelDim(c, ui.UiFormat(c, "Retained-mode GUI for Odin. %d nudges so far.", state.nudges))
        if row(c, 8) {
            if ui.UiTagged(c, "primary") {
                if ui.UiButton(c, "Continue") { state.nudges += 1 }
            }
            if ui.UiTagged(c, "secondary") { ui.UiButton(c, "Preview") }
            if ui.UiTagged(c, "outline") { ui.UiButton(c, "Settings") }
            if ui.UiTagged(c, "ghost") { ui.UiButton(c, "Skip") }
            if ui.UiTagged(c, "danger") { ui.UiButton(c, "Delete project", disabled = true) }
        }
    }
    if row(c, 8) {
        ui.UiBadge(c, "Wayland")
        ui.UiBadge(c, "Vulkan", .ACCENT)
        ui.UiBadge(c, "Pure Odin", .SUCCESS)
        ui.UiChip(c, "Chosen", true)
        ui.UiChip(c, "Not chosen", false)
    }
    if row(c) {
        ui.UiTextField(c, "Search projects##search", state.search[:], &state.search_length, {ui.Fixed(280), {}})
        ui.UiSwitch(c, "##lab switch", &state.lab_switch)
        ui.UiSpinner(c)
        // what the generator made, to read off
        ui.UiSpacer(c, {ui.Grow(), ui.Fixed(1)})
        ui.UiPushTag(c, "mono")
        ui.UiLabelf(c, "accent %d %d %d", theme.accent.r, theme.accent.g, theme.accent.b)
        ui.UiPopTag(c)
    }
    ui.ElementClose(c)
    ui.ElementClose(c)
}

drawRebind :: proc(ctx: ^kit.Context) {
    state.app.painter.theme = ui_default.THEME_DARK
    ctx.background = kit.Color(state.app.painter.theme.background)
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    ui.ElementOpen(c, {layout = {size = {ui.Fixed(ctx.screen.x), ui.Fixed(ctx.screen.y)}, direction = .TOP_TO_BOTTOM}})
    rebind(c, ctx)
    ui.ElementClose(c)
    ui_demo_end(&state.app)
}

draw :: proc(ctx: ^kit.Context) {
    state.app.painter.theme = ui_default.THEME_DARK if state.dark else ui_default.THEME_LIGHT
    if state.example == 5 { state.app.painter.theme = ui_default.ThemeFromAccent(state.accent, state.mode == 0) }
    state.paper_theme = reading_theme(state.paper)
    ctx.background = kit.Color(state.app.painter.theme.background)
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    metrics: ^ui.Metrics = &c.style.metrics
    ui.ElementOpen(c, {layout = {size = {ui.Fixed(ctx.screen.x), ui.Fixed(ctx.screen.y)}, direction = .TOP_TO_BOTTOM}})
    ui.ElementOpen(c, {
        layout = {size = {ui.Grow(), ui.Fixed(metrics.control_height + 24)}, direction = .LEFT_TO_RIGHT, padding = ui.PaddingXY(16, 0), gap = 16, align = {y = .CENTER}},
        draw = {kind = .MENU_BAR},
    })
    ui.UiTitle(c, "Baldr examples", 1.3)
    ui.UiDropdown(c, "##examples", EXAMPLES[:], &state.example, {ui.Fixed(220), {}})
    ui.ElementClose(c)
    switch state.example {
    case 0:
        rebind(c, ctx)
    case 1:
        hello(c)
    case 2:
        controls(c)
    case 3:
        scroll(c)
    case 4:
        toasts(c, ctx.screen)
    case 5:
        themeLab(c)
    case 6:
        overlays(c)
    case 7:
        charts(c)
    case 8:
        jobs(c, ctx.delta_time)
    case 9:
        markdown(c)
    case 10:
        chat(c)
    case 11:
        reading(c)
    case 12:
        shortcuts(c, &ctx.input)
    case 13:
        code(c)
    case 14:
        custom(c)
    case 15:
        mentions(c)
    case 16:
        spring(c)
    case 17:
        lines(c)
    case 18:
        terminal(c)
    }
    ui.ElementClose(c)
    ui_demo_end(&state.app)
}

// The script finds the widgets by where they were in the last frame: the pages are laid out by the widths of their texts
target: ui.Vec2

// The text of a cell and of a row of the big log (the cells with a tab between them: what a copy has)
log_cell :: proc(row: int, cell: int) -> string {
    return log_row_text(nil, row, cell)
}

log_text :: proc(row: int) -> string {
    return fmt.tprintf("%s\t%s\t%s", log_cell(row, 0), log_cell(row, 1), log_cell(row, 2))
}

count_lines :: proc(text: string) -> (count: int) {
    for character in transmute([]u8)text {
        if character == '\n' { count += 1 }
    }
    return
}

// `target` is the middle of the element with an id
ui_element_center :: proc(id: ui.Id) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, id)
    target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    return found
}

// `target` is the middle of a button of the editor
format_target :: proc(index: int) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, state.format_ids[index])
    target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    return found
}

// `target` is the middle of the shortcut field of a row
chord_target :: proc(row: int) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, state.chord_ids[row])
    target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    return found
}

// `target` is the middle of the field of a slot of an action in the rebinding page
bind_target :: proc(action: int, slot: int) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, state.bind_ids[action][slot])
    target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    return found && rect.z > 0
}

// A glyph with this label was drawn in the last frame with a picture of the program's own (a texture)
glyph_picture :: proc(label: string) -> bool {
    for command in ui.UiCommands(&state.app.ctx) {
        info: ui.DrawInfo = command.info
        if command.kind == .DRAW && info.kind == .GLYPH && info.text == label { return info.texture != 0 }
    }
    return false
}

// `target` is a place in a line of text that was drawn in the last frame: `part` of its width from its start
text_target :: proc(text: string, part: f32) -> bool {
    for command in ui.UiCommands(&state.app.ctx) {
        info: ui.DrawInfo = command.info
        if command.kind == .DRAW && info.kind == .LABEL && info.text == text {
            target = {info.rect.x + info.rect.z * part, info.rect.y + info.rect.w * 0.5}
            return true
        }
    }
    return false
}

contains :: proc(text: string, part: string) -> bool {
    if len(part) > len(text) { return false }
    for start in 0 ..= len(text) - len(part) {
        if text[start:start + len(part)] == part { return true }
    }
    return false
}

// Something of a kind with a name was drawn in the last frame: `target` is its middle
drawn :: proc(kind: ui.StyleKind, name: string) -> bool {
    for command in ui.UiCommands(&state.app.ctx) {
        info: ui.DrawInfo = command.info
        if command.kind == .DRAW && info.kind == kind && (info.name == name || info.text == name) {
            target = {info.rect.x + info.rect.z * 0.5, info.rect.y + info.rect.w * 0.5}
            return true
        }
    }
    return false
}

// A line of text was drawn in the last frame, with a tag ("" for any)
shown :: proc(text: string, tag: string) -> bool {
    for command in ui.UiCommands(&state.app.ctx) {
        info: ui.DrawInfo = command.info
        if command.kind == .DRAW && info.kind == .LABEL && info.text == text && (tag == "" || ui.DrawInfoHasTag(&info, tag)) { return true }
    }
    return false
}

aim :: proc(id: ui.Id) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, id)
    target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    return found && rect.z > 0
}

// The list of examples is a dropdown: the box opens it, `tab` is the option of an example in the open list
tabBox :: proc() -> bool {
    return aim(ui.UiId(&state.app.ctx, "##examples"))
}

tab :: proc(index: u32) -> bool {
    return aim(ui.IdFromIndex(index, ui.IdFromString("popup", ui.UiId(&state.app.ctx, "##examples"))))
}

script: []kit.Step = {
    kit.Wait(4),
    // rebind: the inputs are pictures; a click makes a field listen and the next key or pad button is the binding; one input does one thing; Backspace takes it away;
    // the switch gives the face buttons pictures of the program's own
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.GLYPH, "Space") && drawn(.GLYPH, "Start") && drawn(.GLYPH, "R") }, "the bindings are drawn as pictures of the inputs"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return bind_target(2, 1) }, "the pad field of Jump"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown(ui.SHORTCUT_LISTENING, "") && state.bind_listening }, "the field listens"),
    kit.Capture("examples_rebind"),
    kit.Wait(2),
    kit.PadTap(.FACE_UP),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[2][1] == ui.Binding{device = .GAMEPAD, code = u16(kit.PadButton.FACE_UP)} && drawn(.GLYPH, "Y") }, "the button that was pressed is the binding"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return bind_target(3, 0) }, "the key field of Shoot"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Tap(.K),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[3][0].code == u16(kit.Key.K) && drawn(.GLYPH, "K") }, "Shoot is on K"),
    // the same key for another action: the first one loses it
    kit.Check(proc(ctx: ^kit.Context) -> bool { return bind_target(4, 0) }, "the key field of Dash"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Tap(.K),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[4][0].code == u16(kit.Key.K) && state.binds[3][0].device == .NONE }, "an input belongs to one action"),
    // an action is done by its input, but not while a field listens
    kit.Tap(.K),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.bind_done[4] == 1 && state.bind_last == 4 }, "the key does the action"),
    kit.PadTap(.FACE_UP),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.bind_done[2] == 1 }, "the pad button does the action"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return bind_target(0, 0) }, "the key field of Move left"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Tap(.BACKSPACE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[0][0].device == .NONE && state.bind_done[0] == 0 && drawn(.LABEL, "None") }, "Backspace takes the input away"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("rebind", "Pictures for the face buttons")) }, "the pictures switch"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.bind_pictures && glyph_picture("Y") && !glyph_picture("Start") }, "the face buttons are pictures now, the others stay shapes"),
    kit.Capture("examples_rebind_pictures"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("rebind", "Defaults")) }, "the Defaults button"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[0][0].code == u16(kit.Key.A) && state.binds[3][0].code == u16(kit.Key.J) }, "Defaults bring the first inputs back"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(1) }, "the Hello tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    // hello: plus twice, minus once, reset
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("hello", "##plus")) }, "the plus button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.count == 2 }, "two clicks on plus count to 2"),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Capture("examples_hello"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("hello", "##minus")) }, "the minus button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.count == 1 }, "minus takes one away"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("hello", "Reset")) }, "the Reset button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.count == 0 }, "Reset sets the count to 0"),

    // controls: a check box, the switch (the theme of the page follows it), a slider, Reset
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(2) }, "the Controls tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("controls", "Account", "Remember me on this device")) }, "the first check box is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.remember }, "the check box was ticked"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("controls", "Account", "Two-factor (managed by your organisation)")) }, "the disabled check box is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.two_factor }, "a disabled check box does not take a click"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, ui.UiIdPath("controls", "Appearance", "##volume"))
        target = {rect.x + rect.z * 0.75, rect.y + rect.w * 0.5}
        return found
    }, "the volume slider is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(state.volume - 0.75) < 0.06 }, "a click at three quarters of the slider sets it there"),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Capture("examples_controls"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("controls", "Appearance", "Dark theme")) }, "the switch is on the page"),
    kit.ClickAt(&target),
    kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.dark && !state.app.painter.theme.dark }, "the switch turned the page to the light theme"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("controls", "Reset")) }, "the Reset button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.dark && !state.remember && state.volume == 0.4 }, "Reset puts every value back"),

    // scroll: a pick, then the wheel
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(3) }, "the Scroll tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(state.pick_id) }, "the Pick button of the second card is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.picked == 1 }, "a pick was counted"),
    kit.Scroll(-3),
    kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiScrollGet(&state.app.ctx, state.messages_id) > 10 }, "the wheel scrolls the list"),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Capture("examples_scroll"),
    kit.Wait(2),

    // toasts: one goes with a click, the button brings it back
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(4) }, "the Toasts tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Capture("examples_toasts"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.IdFromIndex(1, ui.UiId(&state.app.ctx, "toast"))) }, "the second toast is on the screen"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.toasts == [3]bool{true, false, true} }, "a click took the second toast away"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("toasts", "Show them again")) }, "the button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.toasts == [3]bool{true, true, true} }, "the toasts are back"),

    // theme lab: the page is in the blue of the style, a tile makes it green, the other mode makes it light
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(5) }, "the Theme tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.app.painter.theme.accent == ui_default.THEME_DARK.accent }, "the blue tile gives the dark theme of the style"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(state.swatch_ids[2]) }, "the green tile is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        accent: ui.Color = state.app.painter.theme.accent
        _, _, hue := ui_default.ColorToOklch(accent)
        return accent.g > accent.r && accent.g > accent.b && abs(hue - state.hue) < 12 && state.app.painter.theme.dark
    }, "the green tile makes a green dark theme"),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Capture("examples_theme_green"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.IdFromIndex(1, ui.UiIdPath("Accent", "##mode"))) }, "the Light segment is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.app.painter.theme.dark && state.app.painter.theme.panel.r > 240 }, "the other segment makes the theme light"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(state.swatch_ids[4]) }, "the violet tile is on the page"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Capture("examples_theme_violet_light"),
    kit.Wait(2),

    // overlays: the menu from its button, the card and its cross, the dialog
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.mode, state.accent = 0, ACCENTS[3]
        return tab(6)
    }, "the Overlays tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("overlays", "Popover menu", "Actions...")) }, "the button of the menu is on the page"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(state.duplicate_id) }, "the menu is open: its Duplicate entry is on the screen"),
    kit.MoveTo({900, 650}),
    kit.Wait(3),
    kit.Capture("examples_overlays_menu"),
    kit.Wait(2),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.last == "Duplicate" }, "the entry of the menu was used"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        _, open := ui.UiElementRect(&state.app.ctx, state.duplicate_id)
        return !open
    }, "using an entry closes the menu"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.note_id)
        target = {rect.x + 40, rect.y + rect.w * 0.5}
        return found
    }, "the note is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.last == "Opened the message" }, "a click on the note opens the message"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(state.dismiss_id) }, "the cross of the note is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.last == "Dismissed the message" }, "the cross keeps its own click"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("overlays", "Dialog", "Delete file...")) }, "the Delete file button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.confirm && state.deleted == 0 }, "the dialog asks first"),
    kit.MoveTo({900, 650}),
    kit.Wait(3),
    kit.Capture("examples_overlays_dialog"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("Delete this file?", "Delete")) }, "the Delete button of the dialog is on the screen"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.confirm && state.deleted == 1 }, "Delete in the dialog deletes and closes it"),

    // charts: a point of the line is picked by a click and the arrows walk on, then the bars
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(7) }, "the Charts tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.chart_id)
        plot: ui.Rect = ui_chart.ChartPlotRect(&state.chart, rect, state.app.ctx.style.metrics.font_size)
        target = ui_chart.ChartPosition(&state.chart, plot, state.sales[5])
        return found && rect.w == 300
    }, "the chart is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.chart.picked.series == 0 && state.chart.picked.point == 5 && string(state.chart_picked[:state.chart_picked_length]) == fmt.tprintf("Sales: %.1f at Jun", state.sales[5].y)
    }, "a click on the June point of Sales picks it and its value is read out"),
    kit.Tap(.RIGHT),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.chart.picked.point == 6 }, "the right arrow walks to July"),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Capture("examples_charts_line"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("charts", "Bar")) }, "the Bar button is on the page"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.chart_kind == .BAR && state.chart.low.y == 0 }, "the bars stand on 0"),
    kit.Capture("examples_charts_bar"),
    kit.Wait(2),

    // jobs: all three start, the small one is done at once, the page takes clicks meanwhile, the big one is cancelled
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(8) }, "the Jobs tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("jobs", "Download all")) }, "the Download all button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.downloads[0].running && state.downloads[1].running }, "the downloads are running"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aim(ui.UiIdPath("jobs", "Clicked 0 times: still responsive##bump")) }, "the counting button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(8),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        small: Download = state.downloads[2]
        return state.bumps == 1 && !small.running && small.got == small.size && state.downloads[0].got > 0
    }, "the page took a click while the downloads went on, and the small file is done"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the Cancel button of the first download, found by its place in the last frame
        return aim(ui.IdFromString("Cancel##0", ui.IdFromIndex(0, ui.IdFromString("download", ui.UiIdPath("jobs")))))
    }, "the first download has a Cancel button while it runs"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        first: Download = state.downloads[0]
        return !first.running && first.cancelled && first.got > 0 && first.got < first.size
    }, "Cancel stops the first download where it was"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the pictures are taken with the same numbers on every machine: the second download is put at a half
        state.downloads[1].got, state.downloads[1].seconds, state.downloads[1].running = 4_750_000, 1, false
        state.downloads[1].cancelled = true
        state.downloads[0].got = 6_000_000
        state.downloads[2].seconds = 0.1          // how long the small file took depends on the frames of the machine
        return true
    }, "fixed numbers for the picture"),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Capture("examples_jobs"),
    kit.Wait(2),

    // markdown: the note is shown as titles, a list and a code block; what is typed into the source is on the right at once
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(9) }, "the Markdown tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("Release notes", "title") && shown("write Markdown", "") && shown("ui.UiMarkdown(&ctx, source)", "mono") }, "the note is shown as a title, a list and code"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("Shown as", "strong") && shown("# Title", "mono") && shown("a table", "") }, "the table has its header and its cells"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("look", "strong") && shown("Baldr", "italic") && shown("the README", "link") }, "the marks inside of a paragraph are styles"),
    kit.Capture("examples_markdown"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.source_id)
        target = {rect.x + rect.z * 0.5, rect.y + rect.w - 12}
        return found
    }, "the source is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Tap(.END),
    kit.Type(" Typed."),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown(". Typed.", "") }, "what is typed into the source is read on the right"),
    // the buttons of the editor: Bold writes its marks at the caret and the typing goes on between them
    kit.Check(proc(ctx: ^kit.Context) -> bool { return format_target(0) }, "the Bold button"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Type("new"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("new", "strong") && ui.UiIsFocused(&state.app.ctx, state.source_id) }, "the typed word is strong, the source kept the focus"),
    // Heading makes the line of the caret a heading, and a line again
    kit.Check(proc(ctx: ^kit.Context) -> bool { return format_target(4) }, "the Heading button"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("See the README. Typed.new", "title") }, "the line is a heading"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !shown("See the README. Typed.new", "title") && shown("the README", "link") }, "and a line again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for command in ui.UiCommands(&state.app.ctx) {
            info: ui.DrawInfo = command.info
            if command.kind == .DRAW && info.kind == .LABEL && info.text == "the README" && ui.DrawInfoHasTag(&info, "link") {
                target = {info.rect.x + info.rect.z * 0.5, info.rect.y + info.rect.w * 0.5}
                return true
            }
        }
        return false
    }, "the link is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return string(state.opened[:state.opened_length]) == "immediate_ui/README.md" && shown("Link clicked: immediate_ui/README.md", "dim") }, "a clicked link gives its address"),
    // Stream: the note arrives some characters a frame and is shown at every length
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "Stream") }, "the Stream button is on the page"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.arrived > 0 && state.arrived < 100 && shown("Release notes", "title") && !shown("the README", "link") }, "the start of the note is shown, its end is not there yet"),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.arrived == -1 && shown("the README", "link") && ui.UiProblems(&state.app.ctx) == ui.Problems{} }, "the whole note arrived"),

    // chat: bubbles with styles inside, the list at its newest message; a sent message and its answer are added and the list follows
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(10) }, "the Chat tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("Send me a picture when it is in.", "") && shown("links", "link") }, "the newest message is in view, with the styles of the one before"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiScrollGet(&state.app.ctx, state.chat_list) > 0 }, "the list is at its end"),
    kit.Capture("examples_chat"),
    kit.Wait(2),
    // a drag from one message into another selects the text between, over the bubbles
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target("Nice. What is left?", 0.3) }, "a message to start in"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target("Send me a picture when it is in.", 0.6) }, "a message to end in"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.Capture("examples_chat_selected"),
    kit.Wait(2),
    kit.MouseUpStep(),
    kit.Wait(2),
    kit.MoveTo({640, 700}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text, whole := ui.UiTextSelected(&state.app.ctx)
        // the end of the first message, the whole one between with its styles as plain text, the start of the last
        return whole && len(text) > 100 && text[len(text) - 9:] != "it is in." && contains(text, "is left?\nThe editor with syntax colors.") && contains(text, "strong, italic, code and links is done") && contains(text, "one.\nSend me a pic")
    }, "the selection runs from the first message into the last, a new line between the messages"),
    kit.Click({640, 700}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text, _ := ui.UiTextSelected(&state.app.ctx)
        return text == ""
    }, "a press somewhere else lets the selection go"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.draft_id)
        target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        return found
    }, "the field is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Type("On *it*."),
    kit.Tap(.ENTER),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.message_count == len(CHAT_SEED) + 2 && state.draft_length == 0 }, "the message and its answer are added, the field is empty"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("it", "italic") && shown("Noted.", "") }, "both are in view: the list followed"),
    // an @ in the field offers the people; Enter takes the first and sends nothing
    kit.Type("@a"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.DROPDOWN_ITEM, "Ada") && drawn(.DROPDOWN_ITEM, "Grace") && !drawn(.DROPDOWN_ITEM, "Linus") }, "the people with the letter are offered"),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return string(state.draft[:state.draft_length]) == "@Ada " && state.message_count == len(CHAT_SEED) + 2 }, "the name is in the field, nothing was sent"),

    // reading: the page has a theme of its own inside of the window; another paper and the next page
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(11) }, "the Reading tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("On margins", "title") && shown("Page 1 of 2", "dim") }, "the first page is shown"),
    kit.Capture("examples_reading"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.SEGMENT, "Night") }, "the papers are in the bar of the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.paper == 3 && state.paper_theme.panel.r < 20 && !state.app.painter.theme.dark == !state.dark }, "the page is dark, the window kept its theme"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "Next") }, "the buttons of the page"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.page == 1 && shown("On type", "title") && shown("like this", "mono") }, "the next page is shown"),
    kit.Capture("examples_reading_night"),
    kit.Wait(2),

    // shortcuts: a row listens after a click and takes the next key; a shortcut another row had is taken from it; Backspace takes one away
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(12) }, "the Keys tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "Ctrl+S") && drawn(.BUTTON, "Ctrl+Shift+B") && drawn(.BUTTON, ui.SHORTCUT_NONE) }, "the shortcuts are written as their keys"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chord_target(4) }, "the row of Reload"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, ui.SHORTCUT_LISTENING) }, "the row listens"),
    kit.Capture("examples_shortcuts"),
    kit.Wait(2),
    kit.Tap(.F5),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.chords[4] == ui.Chord{{}, u16(kit.Key.F5)} && drawn(.BUTTON, "F5") }, "the key that was pressed is the shortcut"),
    // the same key for another action: the first one loses it
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chord_target(2) }, "the row of Find"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Tap(.F5),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.chords[2].key == u16(kit.Key.F5) && state.chords[4] == ui.Chord{} }, "a shortcut belongs to one action"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chord_target(0) }, "the row of Save"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Tap(.BACKSPACE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.chords[0] == ui.Chord{} && state.chord_changes == 3 }, "Backspace takes the shortcut away"),

    // code: the words of the rows are drawn by what they are; what is typed is colored in the same frame
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(13) }, "the Code tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return shown("package", ui_text.SYNTAX_KEYWORD) && shown("   The longest one is kept. */", ui_text.SYNTAX_COMMENT) && shown("\"core:fmt\"", ui_text.SYNTAX_STRING) && shown("0x10", ui_text.SYNTAX_NUMBER) && shown("string", ui_text.SYNTAX_TYPE)
    }, "keywords, comments, strings, numbers and types have their tags"),
    kit.Capture("examples_code"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.code_id)
        target = {rect.x + rect.z * 0.5, rect.y + rect.w - 12}
        return found
    }, "the editor is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Tap(.END),
    kit.Type(" // typed"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("// typed", ui_text.SYNTAX_COMMENT) }, "what is typed is a comment at once"),

    // custom: a star rating made in the demo; a click on a star rates, the arrows change it while it has the focus
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(14) }, "the Custom tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("3 of 5", "dim") && shown("not rated", "dim") }, "the ratings are shown"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.rating_ids[1])
        target = {rect.x + RATING_STAR * 3.5, rect.y + rect.w * 0.5}
        return found
    }, "the rating of the service is on the page"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.ratings[1] == 4 }, "a click on the fourth star rates four"),
    kit.MoveTo({640, 700}),
    kit.Tap(.RIGHT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.ratings[1] == 5 && ui.UiIsFocused(&state.app.ctx, state.rating_ids[1]) }, "the arrow adds a star and the focus stays"),
    kit.Capture("examples_custom"),
    kit.Wait(2),
    kit.Tap(.LEFT),
    kit.Tap(.LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.ratings[1] == 3 && state.ratings[0] == 3 }, "the other arrow takes stars away"),

    // mentions: the list opens at the @, the letters narrow it, the arrow chooses, Enter writes the name in
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(15) }, "the Mentions tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.mention_id)
        target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        return found
    }, "the text is on the page"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(2),
    kit.Type("Look at @r"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.DROPDOWN_ITEM, "render.odin") && drawn(.DROPDOWN_ITEM, "README.md") && !drawn(.DROPDOWN_ITEM, "layout.odin") }, "the files with the letter are offered, those that start with it first"),
    kit.Tap(.DOWN),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.app.ctx.time = 0                              // the caret blinks by the time: it is shown in the picture on every machine
        return true
    }, "the caret is shown"),
    kit.Capture("examples_mentions"),
    kit.Wait(2),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return string(state.mention[:state.mention_length]) == "Look at @richtext.odin " && state.mentions == 1 }, "Enter writes the chosen name in (the second of the ones that start with the letter)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawn(.DROPDOWN_ITEM, "render.odin") && shown("1 mentioned, the last one: richtext.odin", "dim") }, "the list is closed"),

    // spring: a file is dragged over a folder and held there: the folder opens under the drag; let go on the empty part and the file is in that folder
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(16) }, "the Spring tab is in the bar"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.spring_seconds = 1000                         // not while the picture is taken: the time of a frame differs between machines
        return drawn(.BUTTON, "report.pdf")
    }, "the file is in Home"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "Projects") }, "the folder is in Home"),
    kit.MoveAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        _, dragging := ui.UiDragging(&state.app.ctx)
        return dragging && state.spring_over == 1 && state.folder == 0
    }, "the file is dragged over the folder"),
    kit.Capture("examples_spring"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.spring_seconds = 0.02
        return true
    }, "now it springs"),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        _, dragging := ui.UiDragging(&state.app.ctx)
        // the folder under the pointer in Projects is 2026, in there Reports: held still, the drag goes as deep as there are folders under it
        return dragging && state.folder == 4 && !drawn(.BUTTON, "budget.xlsx")
    }, "the folders opened under the drag, one after the other"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the empty part of the page, under the rows
        found: bool = drawn(.BUTTON, "Up")
        target.x += 150
        target.y += 150
        state.spring_seconds = 1000
        return found
    }, "the page"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.MouseUpStep(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.file_parents[0] == 4 && state.folder == 4 && drawn(.BUTTON, "report.pdf") }, "the file landed in the folder that is open"),

    // lines: the overlays are drawn (the picture is taken with the dashes standing still); the slider turns the box
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(17) }, "the Lines tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.turn == 12 && !state.march && drawn(.TOGGLE, "March") }, "the page is shown"),
    kit.Capture("examples_lines"),
    kit.Wait(2),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.march }, "the toggle makes the dashes march"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.SLIDER, "Turn") }, "the slider"),
    kit.ClickAt(&target),
    kit.Tap(.RIGHT),
    kit.Tap(.RIGHT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.turn > 0 && state.turn != 12 }, "the slider turns the box"),

    // terminal: the output in its colors and styles; a command adds its line and an answer, the screen follows
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tabBox() }, "the list of examples"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tab(18) }, "the Terminal tab is in the bar"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown("   Compiling", "strong") && shown("text_storage", "italic") && shown(" FAIL ", "strong") && shown("immediate_ui/shortcut.odin:76:5", "underline") && drawn(.FILL, "") && shown("1 test failed.", "mono") }, "the output has its styles"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for command in ui.UiCommands(&state.app.ctx) {
            info: ui.DrawInfo = command.info
            if command.kind == .DRAW && info.kind == .LABEL && info.text == "warning" { return info.color == ui_terminal.ANSI_COLORS_DARK[3] }
        }
        return false
    }, "and its colors"),
    kit.Capture("examples_terminal"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, state.command_id)
        target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        return found
    }, "the prompt is on the page"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(2),
    kit.Type("test"),
    kit.Tap(.ENTER),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.term_count == len(TERM_SEED) + 2 && state.command_length == 0 && shown("   247 tests", "mono") }, "the command and its answer are on the screen, which followed"),
    // the screen of cells: a program that moves the cursor; Tick redraws its progress line in place
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.SEGMENT, "Screen") }, "the Screen segment"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown(" top - 3 tasks, load 0.42", "strong") && shown("compiler", "strong") && shown(" building [....................]   0%", "mono") }, "the screen shows what the program put in its places"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.tick_id != 0 && ui_element_center(state.tick_id) }, "the Tick button"),
    kit.ClickAt(&target),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown(" building [##..................]  10%", "mono") }, "the progress line was drawn again in place"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.app.ctx.time = 0; return true }, "the cursor shows"),
    kit.Capture("examples_terminal_screen"),
    kit.Wait(2),
    // a drag over the cells selects them (the text of the rows, without the empty end), a click lets go
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target(" top - 3 tasks, load 0.42", 0.05) }, "the start of the header"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target("compiler", 0.4) }, "a place in the next row"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        buffer: [128]u8
        text: string = ui_terminal.AnsiScreenSelected(&state.screen, buffer[:])
        return strings.contains(text, "load 0.42\n") && strings.contains(text, "comp")
    }, "the cells between the ends are selected"),
    kit.Capture("examples_terminal_screen_selected"),
    kit.Wait(2),
    kit.MouseUpStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target("compiler", 0.4) }, "a place to click"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.screen.select_active }, "a click lets the selection go"),
    // Lines logs twelve lines: the header and the rest of the page scroll into the history; the wheel over the screen goes back to them, and forward again
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.lines_id != 0 && ui_element_center(state.lines_id) }, "the Lines button"),
    kit.ClickAt(&target),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.screen.history_count == 12 && shown("logged line 12", "") && !shown(" top - 3 tasks, load 0.42", "strong") }, "the header scrolled off the top"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target("logged line 12", 0.5) }, "a place on the screen"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.Scroll(1),
    kit.Wait(2),
    kit.Scroll(1),
    kit.Wait(2),
    kit.Scroll(1),
    kit.Wait(2),
    kit.Scroll(1),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.screen.back == 12 && shown(" top - 3 tasks, load 0.42", "strong") && !shown("logged line 12", "") }, "the wheel scrolled back to the header"),
    kit.Capture("examples_terminal_history"),
    kit.Wait(2),
    kit.Scroll(-1),
    kit.Wait(2),
    kit.Scroll(-1),
    kit.Wait(2),
    kit.Scroll(-1),
    kit.Wait(2),
    kit.Scroll(-1),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.screen.back == 0 && shown("logged line 12", "") }, "and forward to the live screen"),
    // a pager: the alternate screen shows its own page, the wheel finds no history behind it, and quitting brings the screen back as it was
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "Pager") }, "the Pager button"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui_terminal.AnsiScreenAlternate(&state.screen) && shown(" pager: lines.txt", "strong") && shown("(END)", "") && !shown("logged line 12", "") }, "the pager has the screen to itself"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target("when it quits", 0.5) }, "a place on its page"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.Scroll(1),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.screen.back == 0 && !shown("logged line 6", "") }, "the wheel finds no history behind the alternate screen"),
    kit.Capture("examples_terminal_pager"),
    kit.Wait(2),
    // More: the lines go up inside of the page (the scroll region, rows 2 to 10); the header and the (END) of the pager stay where they are
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "More") }, "the More button"),
    kit.ClickAt(&target),
    kit.ClickAt(&target),
    kit.ClickAt(&target),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.paged == 12 && shown(" pager: lines.txt", "strong") && shown("(END)", "") && shown("pager line 12", "") && !shown("when it quits", "") && state.screen.history_count == 12
    }, "the page scrolled between its header and its end, which stayed"),
    kit.Capture("examples_terminal_pager_scrolled"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "Quit pager") }, "the Quit pager button is still there"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.BUTTON, "Quit pager") }, "the button quits it now"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ui_terminal.AnsiScreenAlternate(&state.screen) && shown("logged line 12", "") && !shown("(END)", "") && state.screen.history_count == 12 }, "the screen is as it was, with its history"),
    // the big log: a drag over three rows, the list scrolls away, Shift + click extends the selection to a row that was not there: the rows between are copied
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.SEGMENT, "Big log") }, "the Big log segment"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown(log_cell(0, 2), "") && shown(log_cell(0, 0), "") }, "the first rows of the log are shown, in cells"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target(log_cell(2, 2), 0.3) }, "a cell to start in"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target(log_cell(4, 2), 0.6) }, "a cell to end in"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.MouseUpStep(),
    kit.Wait(2),
    kit.MoveTo({640, 700}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text, _ := ui.UiTextSelected(&state.app.ctx)
        // the end of the message of row 2, row 3 with its three cells, the start of the message of row 4: the cells of a row are apart by tabs
        return contains(text, log_text(3)) && count_lines(text) == 2 && contains(text, "\t")
    }, "three rows are selected"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        ui.UiScrollSet(&state.app.ctx, state.log_id, 30 * 20)       // row 30 at the top: the selected rows are out of the table
        return true
    }, "the list scrolls"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text, whole := ui.UiTextSelected(&state.app.ctx)
        return whole && count_lines(text) == 2 && shown(log_cell(30, 2), "") && !shown(log_cell(3, 2), "")
    }, "the selection is the same with its rows out of view"),
    kit.KeyDownStep(.LEFT_SHIFT),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text_target(log_cell(36, 2), 0.5) }, "a cell further on"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.KeyUpStep(.LEFT_SHIFT),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text, whole := ui.UiTextSelected(&state.app.ctx)
        // from the middle of row 2 to the middle of row 36: 34 line breaks, the rows between that were never in view with them
        return whole && count_lines(text) == 34 && contains(text, log_text(20)) && contains(text, log_text(35)) && !contains(text, log_text(37))
    }, "Shift + click took the rows between from the program's text"),
    kit.MoveTo({640, 700}),
    kit.Wait(2),
    kit.Capture("examples_terminal_biglog"),
    kit.Wait(2),
    // Shift + down, sixteen times: the end goes row by row past the last row in view and the table scrolls after it
    kit.KeyDownStep(.LEFT_SHIFT),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.Tap(.DOWN),
    kit.KeyUpStep(.LEFT_SHIFT),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text, whole := ui.UiTextSelected(&state.app.ctx)
        // from row 2 to row 52: 50 line breaks, and the table is scrolled to show row 52
        return whole && count_lines(text) == 50 && contains(text, log_text(45)) && ui.UiScrollGet(&state.app.ctx, state.log_id) > 36 * 20 && shown(log_cell(52, 2), "")
    }, "the end moved out of view row by row and the table followed it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&state.app.ctx) == {} }, "the frames had no problems"),
}

// The rebinding page alone: listen, take a key, take a pad button, one input one action, the action runs, Backspace clears, Defaults
rebindScript: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn(.GLYPH, "Space") && drawn(.GLYPH, "Start") && drawn(.GLYPH, "R") }, "the bindings are drawn as pictures of the inputs"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return bind_target(2, 1) }, "the pad field of Jump"),
    kit.ClickAt(&target),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.bind_listening }, "the field listens"),
    kit.Capture("rebind_listening"),
    kit.Wait(2),
    kit.PadTap(.FACE_UP),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[2][1] == ui.Binding{device = .GAMEPAD, code = u16(kit.PadButton.FACE_UP)} }, "the button that was pressed is the binding"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return bind_target(3, 0) }, "the key field of Shoot"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Tap(.K),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[3][0].code == u16(kit.Key.K) }, "Shoot is on K"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return bind_target(4, 0) }, "the key field of Dash"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Tap(.K),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.binds[4][0].code == u16(kit.Key.K) && state.binds[3][0].device == .NONE }, "an input belongs to one action"),
    kit.Tap(.K),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.bind_done[4] == 1 }, "the key does the action"),
    kit.MoveTo({640, 700}),
    kit.Wait(3),
    kit.Capture("rebind_done"),
    kit.Wait(2),
}
