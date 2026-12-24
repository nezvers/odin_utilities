package main

import "core:fmt"
import "core:os"
import "core:time"
import tui "../.."
import widgets "../../widgets"
import vt "../../../virtual_terminal"

// A small tour of the library in a real terminal: a menu bar with submenus, a box, colors, wide characters, the last events, a button and a line you
// can type in. Esc or Ctrl+C quits. Run it in cmd, PowerShell, Windows Terminal or any Linux/macOS terminal: `odin run tool/demo`.
//
// `odin run tool/demo -define:DEMO_TEST=true` plays a script instead of waiting for a person: the same loop and the same drawing, but the events come
// from a `widgets.Player` (clicks by the name of the button, typed text), the report goes to stderr and the exit code is 0 when every check held.

MAX_COLUMNS :: 400
MAX_ROWS :: 120
DEMO_TEST :: #config(DEMO_TEST, false)
// The legacy console path (no escape sequences, cells written with WriteConsoleOutput) on any Windows console. On Windows DEMO_TEST also
// compares what the console shows with the cells of the last frame, on either path.
DEMO_LEGACY :: #config(DEMO_LEGACY, false)

LOG_LINES :: 8
LOG_WIDTH :: 96

MENU_ITEMS :: 32

// What the menus say they did.
Action :: enum { NEW, OPEN, EXPORT_TEXT, EXPORT_PNG, EXPORT_SVG, QUIT, CLEAR_EVENTS, RESET_CLICKS, PASTE, ABOUT }

Demo :: struct {
    menu_items: [MENU_ITEMS]widgets.MenuItem,            // the menus keep slices of these between frames
    menus: [3]widgets.Menu,
    menu: widgets.MenuState,
    chosen: string,
    quit: bool,
    log_text: [LOG_LINES][LOG_WIDTH]u8,
    log_length: [LOG_LINES]int,
    log_count: int,
    log_items: [LOG_LINES]string,
    log_state: widgets.ListState,
    button: widgets.ButtonState,
    clicks: int,
    input: widgets.TextInputState,
    input_buffer: [256]byte,
    undo: [1024]byte,
    mouse_x, mouse_y: int,
    frames: int,
    color: widgets.SelectState,
    about: bool,                                         // the About dialog is open
    about_ok: widgets.ButtonState,
    planet: widgets.ListState,
    date: widgets.CalendarState,
}

COLORS := []string{"Red", "Green", "Blue", "Yellow"}
PLANETS := []string{"Mercury", "Venus", "Earth", "Mars", "Jupiter", "Saturn", "Uranus", "Neptune"}

main :: proc() {
    os.exit(Run())
}

Run :: proc() -> int {
    @(static) cells: [2 * MAX_COLUMNS * MAX_ROWS]tui.Cell
    @(static) output: [16 * 1024]byte
    @(static) events: [64]tui.Event
    @(static) paste: [4096]byte
    @(static) clusters: [256]tui.Cluster
    @(static) links: [64]tui.Link
    @(static) demo: Demo
    @(static) ui: widgets.Ui                             // it points into itself during a frame: keep it where it is
    @(static) native: tui.NativeBackend
    @(static) screen: tui.Tui
    // a test also plays what it writes through an emulator, to compare with the last frame at the end (any platform)
    @(static) mirror: vt.VtMirror
    @(static) mirror_cells: [2 * MAX_COLUMNS * MAX_ROWS]tui.Cell
    backend: tui.Backend = tui.TuiNativeBackend(&native)
    if DEMO_TEST {
        backend = vt.VtMirrorBackend(&mirror, backend, mirror_cells[:])
    }
    reason, ok := tui.TuiInit(&screen, {
        backend = backend,
        options = tui.OPTIONS_DEFAULT + {.MOUSE, .FOCUS} + ({.LEGACY_CONSOLE} if DEMO_LEGACY else {}),
        cells = cells[:],
        output = output[:],
        events = events[:],
        paste = paste[:],
        clusters = clusters[:],
        links = links[:],
    })
    if !ok {
        fmt.eprintln("cannot start:", reason)
        return 1
    }
    defer tui.TuiClose(&screen)

    widgets.UiInit(&ui, &screen)
    widgets.TextInputInit(&demo.input, demo.input_buffer[:], demo.undo[:])
    DemoMenus(&demo)

    player: widgets.Player
    terminal: tui.Terminal
    if DEMO_TEST {
        widgets.PlayerStart(&player, DemoScript())
        tui.TuiPoll(&screen, 500)                        // the answers to the questions of the start
        terminal = tui.TuiTerminal(&screen)
    }

    for {
        if DEMO_TEST {
            if widgets.PlayerFinished(&player) || player.frame >= 3000 {
                widgets.PlayerFrame(&player, &ui, &demo)          // the checks after the last step
                break
            }
            widgets.PlayerFrame(&player, &ui, &demo)
            time.sleep(8 * time.Millisecond)             // slow enough to watch
        } else {
            tui.TuiPoll(&screen, 100)
        }
        widgets.UiBegin(&ui)
        for event in ui.events {
            if key, is_key := event.(tui.Key); is_key {
                if key.code == .CHARACTER && key.character == 'c' && .CTRL in key.modifiers {
                    return 0
                }
                if key.code == .CHARACTER && key.character == 'z' && .CTRL in key.modifiers {
                    tui.TuiSuspend(&screen)           // like a shell: fg brings it back
                }
            }
            DemoLog(&demo, event)
        }
        demo.frames += 1
        Draw(&ui, &demo)
        // Esc quits only when nothing wanted it: an open menu closes with it
        it: widgets.EventIter
        for event in widgets.UiUnhandled(&ui, &it) {
            if key, is_key := event.(tui.Key); is_key && key.code == .ESCAPE {
                demo.quit = true
            }
        }
        widgets.UiEnd(&ui)
        if demo.quit && !DEMO_TEST {
            return 0
        }
        tui.TuiPresent(&screen)
        free_all(context.temp_allocator)
    }

    if DEMO_TEST {
        mirror_differ, mirror_x, mirror_y, mirror_shown, mirror_want, mirrored := vt.VtMirrorCompare(&mirror, &screen)
        when ODIN_OS == .Windows {
            differ, x, y, shown, want, read := tui.TuiNativeCompare(&native, &screen)   // before the close gives the screen back
            shown_ok: bool = read && differ == 0
        }
        tui.TuiClose(&screen)                            // so the report lands on a normal terminal
        when ODIN_OS == .Windows {
            fmt.eprintln("legacy console:", screen.legacy, "screen read back", "matches" if shown_ok else "DIFFERS")
            if !read {
                fmt.eprintln("  the console could not be read")
            } else if differ > 0 {
                fmt.eprintfln("  %d cells, the first at row %d column %d: the console shows %q, the frame %q", differ, y, x, shown, want)
            }
            if screen.legacy != DEMO_LEGACY || !shown_ok {
                return 1
            }
        }
        switch {
        case !mirrored:
            fmt.eprintln("emulator: not mirrored (a legacy console writes no bytes)")
        case mirror_differ == 0:
            fmt.eprintln("emulator: the bytes written give the last frame")
        case:
            fmt.eprintfln("emulator: %d cells differ from the last frame, the first at row %d column %d: %v, not %v", mirror_differ, mirror_y, mirror_x, mirror_shown, mirror_want)
            return 1
        }
        fmt.eprintln("terminal:", terminal.answered, "sixel", terminal.sixel, "kitty graphics", terminal.kitty_graphics, "kitty keyboard", terminal.kitty_keyboard, "cell", terminal.cell_width, "x", terminal.cell_height, "name", tui.TerminalVersion(&terminal))
        return DemoReport(&player)
    }
    return 0
}

// The items of a submenu are added first and sit together; `MenuRange` takes them for their parent.
DemoMenus :: proc(demo: ^Demo) {
    store: widgets.MenuStore = {items = demo.menu_items[:]}
    Item :: proc(store: ^widgets.MenuStore, label: string, action: Action, shortcut: string = "", disabled: bool = false) {
        added: bool = widgets.MenuAdd(store, {label = label, id = int(action), shortcut = shortcut, disabled = disabled})
        assert(added)
    }

    from: int = store.count
    Item(&store, "&PNG", .EXPORT_PNG)
    Item(&store, "&SVG", .EXPORT_SVG)
    image: []widgets.MenuItem = widgets.MenuRange(&store, from)

    from = store.count
    Item(&store, "&Text", .EXPORT_TEXT)
    widgets.MenuAdd(&store, {label = "&Image", submenu = image})
    export: []widgets.MenuItem = widgets.MenuRange(&store, from)

    from = store.count
    Item(&store, "&New", .NEW, "Ctrl+N")
    Item(&store, "&Open…", .OPEN, "Ctrl+O")
    widgets.MenuAdd(&store, {separator = true})
    widgets.MenuAdd(&store, {label = "&Export", submenu = export})
    widgets.MenuAdd(&store, {separator = true})
    Item(&store, "&Quit", .QUIT, "Ctrl+Q")
    demo.menus[0] = {"&File", widgets.MenuRange(&store, from)}

    from = store.count
    Item(&store, "&Clear events", .CLEAR_EVENTS, "Ctrl+L")
    Item(&store, "&Reset clicks", .RESET_CLICKS)
    Item(&store, "&Paste", .PASTE, disabled = true)
    demo.menus[1] = {"&Edit", widgets.MenuRange(&store, from)}

    from = store.count
    Item(&store, "&About", .ABOUT)
    demo.menus[2] = {"&Help", widgets.MenuRange(&store, from)}
}

DemoRun :: proc(demo: ^Demo, action: Action) {
    switch action {
    case .NEW:          demo.chosen = "File > New"
    case .OPEN:         demo.chosen = "File > Open"
    case .EXPORT_TEXT:  demo.chosen = "File > Export > Text"
    case .EXPORT_PNG:   demo.chosen = "File > Export > Image > PNG"
    case .EXPORT_SVG:   demo.chosen = "File > Export > Image > SVG"
    case .QUIT:         demo.quit = true
    case .CLEAR_EVENTS: demo.chosen, demo.log_count = "Edit > Clear events", 0
    case .RESET_CLICKS: demo.chosen, demo.clicks = "Edit > Reset clicks", 0
    case .PASTE:
    case .ABOUT:        demo.chosen, demo.about = "Help > About", true
    }
}

// What the script does, by what the screen says and not by where it is: the tour, then the popups (select, menu, modal).
DemoScript :: proc() -> []widgets.Step {
    @(static) script: [22 + 62]widgets.Step
    tour := [22]widgets.Step{
        widgets.Wait(2),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.ThingShown(c, .BUTTON, "Click me") }, "the button lists itself"),
        widgets.ClickOn(.BUTTON, "Click me"),
        widgets.Wait(1),
        widgets.ClickOn(.BUTTON, "Click me"),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "clicked 2 times") && widgets.TextShown(c, 0, "mouse") }, "two clicks counted and the events list shows the mouse"),
        widgets.ClickOn(.TEXT_FIELD, ""),
        widgets.Type("héllo wörld"),
        widgets.Key(.BACKSPACE),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "héllo wörl") && widgets.IsFocused(c, .TEXT_FIELD, "") }, "the typed text shows and the field has the focus"),
        widgets.ClickOn(.MENU, "File"),
        widgets.ClickOn(.MENU_ITEM, "Export"),
        widgets.ClickOn(.MENU_ITEM, "Image"),
        widgets.ClickOn(.MENU_ITEM, "PNG"),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "menu: File > Export > Image > PNG") }, "an item two submenus deep is chosen"),
        widgets.Key(.F10),
        widgets.Key(.ESCAPE),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return !widgets.ThingShown(c, .MENU_ITEM, "New") && !(cast(^Demo)c.data).quit }, "Esc closes the menu and the demo goes on"),
    }
    popups := [62]widgets.Step{
        // the select: a click opens its options over the rest, a click on one chooses it
        widgets.ClickOn(.COMBO_BOX, "Color"),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.ThingShown(c, .OPTION, "Blue") && widgets.ThingShown(c, .OPTION, "Yellow") }, "the select shows its options"),
        widgets.ClickOn(.OPTION, "Blue"),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "picked Blue") && !widgets.ThingShown(c, .OPTION, "Red") }, "a click on an option chooses it and closes the options"),
        // by keys: open, one down, Enter
        widgets.ClickOn(.COMBO_BOX, "Color"),
        widgets.Key(.DOWN),
        widgets.Key(.ENTER),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "picked Yellow") && !widgets.ThingShown(c, .OPTION, "Red") }, "Down and Enter choose the next option"),
        // Esc closes the options without choosing, and does not quit the demo
        widgets.ClickOn(.COMBO_BOX, "Color"),
        widgets.Key(.UP),
        widgets.Key(.ESCAPE),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return !widgets.ThingShown(c, .OPTION, "Red") && widgets.TextShown(c, 0, "picked Yellow") && !(cast(^Demo)c.data).quit }, "Esc closes the options, keeps the choice and the demo goes on"),
        // the menu opens the About dialog; a press outside closes it and reaches nothing under it
        widgets.ClickOn(.MENU, "Help"),
        widgets.ClickOn(.MENU_ITEM, "About"),
        widgets.Wait(2),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { node, ok := widgets.UiAccessFind(c.ui, .DIALOG, "About"); return ok && node.open && widgets.TextShown(c, 0, "terminal_ui") }, "Help > About opens the dialog"),
        widgets.ClickOn(.MENU, "File"),                  // the top row: outside the dialog at any size
        widgets.Wait(2),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return !widgets.ThingShown(c, .DIALOG, "About") && !widgets.ThingShown(c, .MENU_ITEM, "New") }, "a press outside closes the dialog and the menu under it does not open"),
        // Esc closes it without quitting; its own button closes it too
        widgets.ClickOn(.MENU, "Help"),
        widgets.ClickOn(.MENU_ITEM, "About"),
        widgets.Wait(2),
        widgets.Key(.ESCAPE),
        widgets.Wait(2),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return !widgets.ThingShown(c, .DIALOG, "About") && !(cast(^Demo)c.data).quit }, "Esc closes the dialog and the demo goes on"),
        widgets.ClickOn(.MENU, "Help"),
        widgets.ClickOn(.MENU_ITEM, "About"),
        widgets.Wait(2),
        widgets.ClickOn(.BUTTON, "OK"),
        widgets.Wait(2),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return !widgets.ThingShown(c, .DIALOG, "About") && !(cast(^Demo)c.data).quit }, "OK closes the dialog"),
        // drag selection: down past the bottom of the planets scrolls them, up past the top back to the first
        widgets.DragOn(.LIST, "Planets", 0, 6, 6),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { demo: ^Demo = cast(^Demo)c.data; return demo.planet.offset > 0 && demo.planet.selected > 1 && widgets.TextShown(c, 0, fmt.tprintf("on %s", PLANETS[demo.planet.selected])) && c.ui.active == nil }, "a drag below the list scrolls it and the release ends the drag"),
        widgets.DragOn(.LIST, "Planets", 0, -12, 12),        // 8 planets, at least 1 row: 12 moves reach the top from anywhere
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { demo: ^Demo = cast(^Demo)c.data; return demo.planet.offset == 0 && demo.planet.selected == 0 && widgets.TextShown(c, 0, "on Mercury") }, "a drag above the list scrolls it back to the first"),
        // the date picker: the release of the click that opens it chooses nothing; a drag over the days chooses where it is released
        widgets.ClickOn(.COMBO_BOX, "pick a day"),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { demo: ^Demo = cast(^Demo)c.data; return demo.date.open && !widgets.DateValid(demo.date.selected) && widgets.ThingShown(c, .TABLE, "") }, "a click opens the calendar and chooses nothing"),
        widgets.DragOn(.TABLE, "", 3, 0, 3),             // from the middle of the third week (Thursday) one day to the right
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { demo: ^Demo = cast(^Demo)c.data; text: [16]u8; return !demo.date.open && widgets.DateValid(demo.date.selected) && widgets.DateWeekday(demo.date.selected) == .Friday && widgets.TextShown(c, 0, widgets.DateString(text[:], demo.date.selected)) }, "the release on Friday chose it and closed the calendar"),
        // the keys of the popup: it opens on the chosen day; Right and Down move a day and a week, Enter chooses (the Saturday a week later)
        widgets.ClickOn(.COMBO_BOX, "pick a day"),
        widgets.Wait(1),
        widgets.Key(.RIGHT),
        widgets.Key(.DOWN),
        widgets.Key(.ENTER),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { demo: ^Demo = cast(^Demo)c.data; text: [16]u8; return !demo.date.open && widgets.DateWeekday(demo.date.selected) == .Saturday && widgets.TextShown(c, 0, widgets.DateString(text[:], demo.date.selected)) }, "Right, Down and Enter chose the Saturday a week later"),
        // Enter on the focused field opens it again; PageDown shows the next month, Esc closes without a choice and does not quit
        widgets.Key(.ENTER),
        widgets.Wait(1),
        widgets.Key(.PAGE_DOWN),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { demo: ^Demo = cast(^Demo)c.data; return demo.date.open && demo.date.cursor.month != demo.date.selected.month }, "Enter opened it and PageDown went to the next month"),
        widgets.Key(.ESCAPE),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { demo: ^Demo = cast(^Demo)c.data; return !demo.date.open && widgets.DateWeekday(demo.date.selected) == .Saturday && !demo.quit }, "Esc closed it, kept the Saturday and the demo goes on"),
    }
    copy(script[:], tour[:])
    copy(script[len(tour):], popups[:])
    return script[:]
}

DemoReport :: proc(player: ^widgets.Player) -> int {
    report: widgets.Report = player.report
    if !PlayerFinishedOk(player) {
        fmt.eprintfln("demo test FAILED: %d of %d steps, %d frames", report.steps, len(player.script), report.frames)
        for index in 0 ..< report.failure_count {
            failure: widgets.Failure = report.failures[index]
            fmt.eprintfln("  step %d frame %d: %s", failure.step, failure.frame, widgets.FailureMessage(&failure))
        }
        return 1
    }
    fmt.eprintfln("demo test ok: %d steps, %d frames", report.steps, report.frames)
    return 0
}

PlayerFinishedOk :: proc(player: ^widgets.Player) -> bool {
    return player.report.ok && player.report.finished && player.report.failure_count == 0
}

// Keeps the last events as lines of fixed storage (the list reads them every frame).
DemoLog :: proc(demo: ^Demo, event: tui.Event) {
    line: [LOG_WIDTH]u8
    text: string
    switch e in event {
    case tui.Key:
        text = fmt.bprintf(line[:], "key %v %q %v", e.code, e.character if e.character != 0 else ' ', e.modifiers)
    case tui.Mouse:
        demo.mouse_x, demo.mouse_y = e.x, e.y
        text = fmt.bprintf(line[:], "mouse %v %v at %d,%d", e.kind, e.button, e.x, e.y)
    case tui.Resize:
        text = fmt.bprintf(line[:], "resize %dx%d", e.columns, e.rows)
    case tui.Paste:
        text = fmt.bprintf(line[:], "paste of %d bytes", len(e.text))
    case tui.Focus:
        text = fmt.bprintf(line[:], "focus %v", "gained" if e.gained else "lost")
    }
    if demo.log_count == LOG_LINES {
        copy(demo.log_text[:], demo.log_text[1:])
        copy(demo.log_length[:], demo.log_length[1:])
        demo.log_count -= 1
    }
    demo.log_length[demo.log_count] = copy(demo.log_text[demo.log_count][:], text)
    demo.log_count += 1
}

Draw :: proc(ui: ^widgets.Ui, demo: ^Demo) {
    screen: ^tui.Tui = ui.t
    dim: tui.Style = {fg = tui.COLOR_GRAY}
    tui.TuiClear(screen)
    all: tui.Rect = tui.TuiScreenRect(screen)
    header, rest := tui.TuiRectCutTop(all, 1)
    footer, body := tui.TuiRectCutBottom(rest, 1)
    // before the widgets it covers; it also takes Alt+letter, F10 and the shortcuts
    if id, ok := widgets.MenuBar(ui, header, demo.menus[:], &demo.menu); ok {
        DemoRun(demo, Action(id))
    }
    status: string = fmt.tprintf("tui demo   %dx%d   frame %d", screen.columns, screen.rows, demo.frames)
    tui.TuiText(screen, max(header.width - len(status) - 1, 24), header.y, status, ui.theme.status_bar)
    tui.TuiText(screen, 1, footer.y, "Esc or Ctrl+C quits, Ctrl+Z suspends. F10 or Alt+F opens the menu. Type, click, drag, scroll, paste, resize.", dim)

    events_box, left := tui.TuiRectCutLeft(body, body.width / 2)
    tui.TuiBox(screen, events_box, .ROUNDED, {fg = tui.COLOR_CYAN})
    tui.TuiText(screen, events_box.x + 2, events_box.y, " events ", {attrs = {.BOLD}})
    for index in 0 ..< demo.log_count {
        demo.log_items[index] = string(demo.log_text[index][:demo.log_length[index]])
    }
    demo.log_state.selected = max(demo.log_count - 1, 0)       // the newest line stays in view
    widgets.List(ui, tui.TuiRect(events_box.x + 1, events_box.y + 1, events_box.width - 2, events_box.height - 2), demo.log_items[:demo.log_count], &demo.log_state)

    tui.TuiBox(screen, left, .DOUBLE, {fg = tui.COLOR_YELLOW})
    tui.TuiText(screen, left.x + 2, left.y, " colors and text ", {attrs = {.BOLD}})
    for i in 0 ..< 16 {
        tui.TuiFill(screen, tui.TuiRect(left.x + 2 + i * 2, left.y + 2, 2, 1), ' ', {bg = tui.TuiColorIndexed(u8(i))})
    }
    for i in 0 ..< 32 {
        shade: u8 = u8(i * 8)
        tui.TuiPut(screen, left.x + 2 + i, left.y + 3, '▀', {fg = tui.TuiColorRgb(shade, 255 - shade, 128), bg = tui.TuiColorRgb(255 - shade, shade, 64)})
    }
    tui.TuiText(screen, left.x + 2, left.y + 5, "bold", {attrs = {.BOLD}})
    tui.TuiText(screen, left.x + 7, left.y + 5, "underline", {attrs = {.UNDERLINE}})
    tui.TuiText(screen, left.x + 17, left.y + 5, "reverse", {attrs = {.REVERSE}})
    tui.TuiText(screen, left.x + 25, left.y + 5, "italic", {attrs = {.ITALIC}})
    tui.TuiText(screen, left.x + 2, left.y + 7, "wide: 世界 こんにちは 😀 🇩🇪 👍🏽 👨\u200D👩\u200D👧 e\u0301", {})
    tui.TuiTextLink(screen, left.x + 2, left.y + 8, "a link: odin-lang.org", "https://odin-lang.org", {attrs = {.UNDERLINE}})
    tui.TuiText(screen, left.x + 2, left.y + 9, fmt.tprintf("mouse at %d,%d", demo.mouse_x, demo.mouse_y), dim)
    if widgets.Button(ui, tui.TuiRect(left.x + 2, left.y + 11, 12, 1), "Click me", &demo.button) {
        demo.clicks += 1
    }
    tui.TuiText(screen, left.x + 16, left.y + 11, fmt.tprintf("clicked %d times", demo.clicks), dim)
    tui.TuiText(screen, left.x + 2, left.y + 12, "date:", dim)
    if demo.chosen != "" {
        tui.TuiText(screen, left.x + 2, left.y + 13, fmt.tprintf("menu: %s", demo.chosen), {})
    }
    tui.TuiText(screen, left.x + 2, left.y + 14, "color:", dim)
    widgets.Select(ui, tui.TuiRect(left.x + 9, left.y + 14, 12, 1), COLORS, &demo.color, {name = "Color"})
    tui.TuiText(screen, left.x + 23, left.y + 14, fmt.tprintf("picked %s", COLORS[demo.color.selected]), dim)
    prompt_y: int = left.y + left.height - 3
    // a short list to drag through: past its bottom or top edge it scrolls
    planet_height: int = clamp(prompt_y - 1 - (left.y + 16), 1, 4)
    tui.TuiText(screen, left.x + 2, left.y + 16, "planet:", dim)
    widgets.List(ui, tui.TuiRect(left.x + 10, left.y + 16, 12, planet_height), PLANETS, &demo.planet, {name = "Planets"})
    tui.TuiText(screen, left.x + 23, left.y + 16, fmt.tprintf("on %s", PLANETS[demo.planet.selected]), dim)
    tui.TuiText(screen, left.x + 2, prompt_y, "type here:", dim)
    widgets.TextInput(ui, tui.TuiRect(left.x + 13, prompt_y, max(left.width - 15, 1), 1), &demo.input, {placeholder = "..."})
    if demo.mouse_x > 0 || demo.mouse_y > 0 {
        if tui.TuiRectContains(all, demo.mouse_x, demo.mouse_y) {
            cell: tui.Cell = tui.TuiCellAt(screen, demo.mouse_x, demo.mouse_y)
            cell.style.attrs += {.REVERSE}
            tui.TuiPut(screen, demo.mouse_x, demo.mouse_y, tui.TuiCharacter(cell), cell.style)
        }
    }
    // after the widgets its popup covers
    widgets.DatePicker(ui, tui.TuiRect(left.x + 9, left.y + 12, 14, 1), &demo.date, {placeholder = "pick a day"})
    // last, so it is over everything and the widgets drawn before it get no events
    if demo.about {
        dialog: tui.Rect = tui.TuiRect(max((all.width - 44) / 2, 0), max((all.height - 7) / 2, 0), min(44, all.width), min(7, all.height))
        inside: tui.Rect = widgets.Modal(ui, dialog, &demo.about, "About")
        tui.TuiText(screen, inside.x + 1, inside.y, "the terminal_ui demo: widgets, menus, popups", {})
        if widgets.Button(ui, tui.TuiRect(inside.x + inside.width - 7, inside.y + inside.height - 1, 6, 1), "OK", &demo.about_ok) {
            demo.about = false
        }
    }
}
