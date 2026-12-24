package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:time"
import tui "../.."
import widgets "../../widgets"
import vt "../../../virtual_terminal"

// Every loading state, spinner and effect of the cli-kit translation (widgets/progress_art.odin and the files it names), moving in a real
// terminal, with the timings of cli-kit's own videos. Left/Right or Tab change the page, the keys of the page names jump to it, q or Esc quits.
// `odin run tool/showcase` from terminal_ui; the subway page reads `git log` of the folder it runs in.
//
// `-define:SHOWCASE_TEST=true` plays a script instead: it visits every page and checks that its widgets listed themselves; report on stderr,
// exit code 0 or 1 (needs a real console, reads no input).

MAX_COLUMNS :: 400
MAX_ROWS :: 120
SHOWCASE_TEST :: #config(SHOWCASE_TEST, false)

Page :: enum {
    BARS,
    ANIMALS,
    TQDM,
    TOYS,
    SPINNERS,
    TEXT,
    WAVES,
    BORDER,
    MONITOR,
    CAT,
    SUBWAY,
}

PAGE_KEY := [Page]rune{.BARS = '1', .ANIMALS = '2', .TQDM = '3', .TOYS = '4', .SPINNERS = '5', .TEXT = '6', .WAVES = '7', .BORDER = '8', .MONITOR = '9', .CAT = '0', .SUBWAY = 's'}
PAGE_NAME := [Page]string{.BARS = "loading", .ANIMALS = "animals", .TQDM = "tqdm", .TOYS = "toys", .SPINNERS = "spinners", .TEXT = "print", .WAVES = "waves", .BORDER = "border", .MONITOR = "monitor", .CAT = "cat", .SUBWAY = "subway"}

// Seconds of one run and where it is at the start, as in the videos of cli-kit.
BAR_RUN := [widgets.LoadingBarKind][2]f64 {
    .SMOOTH = {12, 0.50}, .FADE = {4, 0.30}, .WATER = {12, 0.44}, .BRICKS = {12, 0.36}, .SNAKE = {6, 0.52}, .TRAIN = {6, 0.60},
    .DOMINO = {4, 0.42}, .ZIP = {6, 0.30}, .MOW = {6, 0.24}, .LIGHTS = {12, 0.62}, .FUSE = {12, 0.46}, .ALMOST = {12, 0.56},
    .PACMAN = {12, 0.42}, .CLASSIC = {12, 0.30}, .PONG = {12, 0.36}, .DECODE = {6, 0.40}, .FISH = {12, 0.52}, .HEARTS = {6, 0.48},
    .BARCODE = {6, 0.42}, .BATTERY = {6, 0.56}, .DISCO = {12, 0.60}, .BOWLING = {4, 0.34}, .POPCORN = {6, 0.30}, .VOLUME = {4, 0.50},
    .BUNNY = {12, 0.40}, .WORM = {12, 0.30}, .FROG = {6, 0.52}, .LIZARD = {6, 0.36}, .SPIDER = {12, 0.58}, .DUCKS = {12, 0.46},
    .SNAIL = {12, 0.24}, .BAT = {6, 0.30}, .MOUSE = {6, 0.62}, .CRAB = {4, 0.42},
    .EIGHTHS = {12, 0.52}, .ARROW = {6, 0.30}, .PIES = {12, 0.62}, .SHADE = {4, 0.44}, .TILES = {12, 0.36}, .BUBBLES = {6, 0.56},
    .BRAILLE = {12, 0.24}, .LINES = {4, 0.70}, .STARS = {12, 0.48}, .RISE = {6, 0.40}, .DOTS = {12, 0.66}, .STICKS = {4, 0.20},
}

TEXT_RUN := [widgets.TextEffectKind][2]f64 {
    .TYPEWRITER = {4, 0.9}, .FLIP = {3, 0.55}, .DECODE = {2.4, 0.75}, .SLIDE = {2, 0.22}, .UNFOLD = {2.4, 0.42}, .SQUEEZE = {3, 0.1},
    .WAVE = {3, 0.85}, .FADE = {2.4, 0.62}, .HIGHLIGHT = {3, 0.95}, .SHUFFLE = {3, 0.35}, .GLITCH = {2, 0.4}, .RAIN = {3, 0.62},
}

MONITOR_DEMO := []Maybe(f64){23.9, 24.6, 22.8, 25.1, 23.4, 24.2, nil, 31.7, 24.9, 23.6}

INSTALL_NAMES := [16]string{"react", "react-dom", "vite", "typescript", "eslint", "prettier", "tailwindcss", "postcss", "zod", "vitest", "esbuild", "rollup", "chalk", "semver", "glob", "yaml"}

Showcase :: struct {
    page: Page,
    tab: int,                                            // the page as the header's `Tabs` select it (click, drag along it, wheel)
    page_start: time.Tick,                               // pages that play once (waves, border, cat) start over when shown
    quit: bool,
    commits: [40]widgets.SubwayCommit,
    commit_count: int,
    git_said: string,
    // names that widgets list for the whole frame and the script reads in the next: kept for the run, not in temp memory
    bar_names: [widgets.LoadingBarKind]string,
    toy_names: [widgets.LoadingToyKind]string,
    page_titles: [len(Page)]string,                      // by page number, for `Tabs`
    native: ^tui.NativeBackend,                          // the script compares the console with the frame (Windows)
    mirror: ^vt.VtMirror,                                //   and what the bytes written give in an emulator (any platform)
}

main :: proc() {
    os.exit(Run())
}

Run :: proc() -> int {
    @(static) cells: [2 * MAX_COLUMNS * MAX_ROWS]tui.Cell
    @(static) output: [64 * 1024]byte
    @(static) events: [64]tui.Event
    @(static) paste: [4096]byte
    @(static) clusters: [256]tui.Cluster
    @(static) links: [16]tui.Link
    @(static) show: Showcase
    @(static) ui: widgets.Ui
    @(static) native: tui.NativeBackend
    @(static) screen: tui.Tui

    // the git history is read once, before the screen is taken
    ReadGitLog(&show)
    for kind in widgets.LoadingBarKind {
        show.bar_names[kind] = strings.to_lower(fmt.tprintf("%v", kind))
    }
    for kind in widgets.LoadingToyKind {
        show.toy_names[kind] = strings.to_lower(fmt.tprintf("%v", kind))
    }
    for page in Page {
        show.page_titles[int(page)] = fmt.aprintf("%c %s", PAGE_KEY[page], PAGE_NAME[page])
    }

    @(static) mirror: vt.VtMirror
    @(static) mirror_cells: [2 * MAX_COLUMNS * MAX_ROWS]tui.Cell
    backend: tui.Backend = tui.TuiNativeBackend(&native)
    if SHOWCASE_TEST {
        backend = vt.VtMirrorBackend(&mirror, backend, mirror_cells[:])
    }
    show.mirror = &mirror
    reason, ok := tui.TuiInit(&screen, {
        backend = backend,
        options = tui.OPTIONS_DEFAULT,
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
    show.native = &native
    start: time.Tick = time.tick_now()
    show.page_start = start

    player: widgets.Player
    if SHOWCASE_TEST {
        widgets.PlayerStart(&player, ShowcaseScript())
    }
    for {
        if SHOWCASE_TEST {
            finished: bool = widgets.PlayerFinished(&player) || player.frame >= 2000
            widgets.PlayerFrame(&player, &ui, &show)
            if finished {
                break
            }
            time.sleep(8 * time.Millisecond)
        } else {
            tui.TuiPoll(&screen, 33)
        }
        widgets.UiBegin(&ui)
        for event in ui.events {
            if key, is_key := event.(tui.Key); is_key {
                ShowcaseKey(&show, key)
            }
        }
        Draw(&ui, &show, time.tick_since(start))
        widgets.UiEnd(&ui)
        if show.quit && !SHOWCASE_TEST {
            return 0
        }
        tui.TuiPresent(&screen)
        free_all(context.temp_allocator)
    }
    // the screen of the console against the last frame (the animated pages redraw most cells every frame): read before the close
    mirror_differ, _, _, _, _, mirrored := vt.VtMirrorCompare(&mirror, &screen)
    when ODIN_OS == .Windows {
        differ, x, y, shown, want, read := tui.TuiNativeCompare(&native, &screen)
    }
    tui.TuiClose(&screen)
    when ODIN_OS == .Windows {
        if !read || differ > 0 {
            fmt.eprintfln("showcase test FAILED: the console shows something else than the last frame (%d cells, the first at row %d column %d: %q, not %q; read %v)", differ, y, x, shown, want, read)
            return 1
        }
    }
    if !mirrored || mirror_differ > 0 {
        fmt.eprintfln("showcase test FAILED: the bytes written give something else than the last frame in an emulator (%d cells; mirrored %v)", mirror_differ, mirrored)
        return 1
    }
    report: widgets.Report = player.report
    if !(report.ok && report.finished && report.failure_count == 0) {
        fmt.eprintfln("showcase test FAILED: %d of %d steps, %d frames", report.steps, len(player.script), report.frames)
        for index in 0 ..< report.failure_count {
            failure: widgets.Failure = report.failures[index]
            fmt.eprintfln("  step %d frame %d: %s", failure.step, failure.frame, widgets.FailureMessage(&failure))
        }
        return 1
    }
    fmt.eprintfln("showcase test ok: %d steps, %d frames%s%s", report.steps, report.frames, (", narrow glyphs" if screen.narrow_glyphs else ", basic glyphs") if screen.basic_glyphs else "", ", screen read back matches" when ODIN_OS == .Windows else ", emulator matches")
    return 0
}

ShowcaseKey :: proc(show: ^Showcase, key: tui.Key) {
    count: int = len(Page)
    switch {
    case key.code == .ESCAPE, key.code == .CHARACTER && key.character == 'q':
        show.quit = true
    case key.code == .CHARACTER && key.character == 'c' && .CTRL in key.modifiers:
        show.quit = true
    case key.code == .RIGHT || (key.code == .TAB && .SHIFT not_in key.modifiers):
        ShowcaseGo(show, Page((int(show.page) + 1) % count))
    case key.code == .LEFT || (key.code == .TAB && .SHIFT in key.modifiers):
        ShowcaseGo(show, Page((int(show.page) + count - 1) % count))
    case key.code == .CHARACTER:
        for page in Page {
            if PAGE_KEY[page] == key.character {
                ShowcaseGo(show, page)
            }
        }
    }
}

ShowcaseGo :: proc(show: ^Showcase, page: Page) {
    show.page = page
    show.page_start = time.tick_now()
}

ReadGitLog :: proc(show: ^Showcase) {
    state, stdout, stderr, err := os.process_exec({command = []string{"git", "log", "--topo-order", "-n", "40", "--format=%h%x1f%p%x1f%s%x1f%D"}}, context.allocator)
    delete(stderr)
    if err != nil || state.exit_code != 0 {
        delete(stdout)
        show.git_said = "Run this inside a git project that has commits."
        return
    }
    // the commits point into the output: it is kept for the whole run
    show.commit_count = widgets.SubwayParseLog(string(stdout), show.commits[:])
}

// Where a loading state is at `t` seconds in its loop: 86% of the loop loads, the rest is after.
BarAt :: proc(kind: widgets.LoadingBarKind, t: f64) -> (ratio: f64, after: f64) {
    run: [2]f64 = BAR_RUN[kind]
    u: f64 = math.mod(t / run[0] + run[1], 1)
    return min(1, u / 0.86), max(0, (u - 0.86) / 0.14)
}

Seconds :: proc(s: f64) -> time.Duration {
    return time.Duration(s * f64(time.Second))
}

Draw :: proc(ui: ^widgets.Ui, show: ^Showcase, elapsed: time.Duration) {
    screen: ^tui.Tui = ui.t
    tui.TuiClear(screen)
    all: tui.Rect = tui.TuiScreenRect(screen)
    header, rest := tui.TuiRectCutTop(all, 1)
    footer, body := tui.TuiRectCutBottom(rest, 1)
    dim: tui.Style = {attrs = {.DIM}}

    // the page names, the current one marked: click one, drag along them or turn the wheel over them
    show.tab = int(show.page)
    if widgets.Tabs(ui, {header.x + 1, header.y, max(header.width - 1, 0), 1}, show.page_titles[:], &show.tab) {
        ShowcaseGo(show, Page(show.tab))
    }
    if ui.focus == &show.tab {
        ui.focus = nil                                   // the page keys are the showcase's (they wrap around, Tab steps): the row never keeps them
    }
    tui.TuiText(screen, footer.x + 1, footer.y, "Left/Right or Tab: page   the keys above jump   click or drag the names   q or Esc quits   (a translation of cli-kit by Ben Gordon, MIT)", dim)

    t: f64 = time.duration_seconds(elapsed)
    since_page: f64 = time.duration_seconds(time.tick_since(show.page_start))
    inner: tui.Rect = {body.x + 1, body.y + 1, max(body.width - 2, 0), max(body.height - 2, 0)}
    switch show.page {
    case .BARS:
        // all 24 side by side when they fit, else one column
        two: bool = inner.width >= 85
        for index in 0 ..< 24 {
            kind: widgets.LoadingBarKind = widgets.LoadingBarKind(index)
            x: int = inner.x + (40 if two && index >= 12 else 0)
            y: int = inner.y + (index % 12 if two else index)
            DrawBarRow(ui, show, x, y, kind, t)
        }
    case .ANIMALS:
        for index in 0 ..< 10 {
            DrawBarRow(ui, show, inner.x, inner.y + index, widgets.LoadingBarKind(int(widgets.LoadingBarKind.BUNNY) + index), t)
        }
    case .TQDM:
        for index in 0 ..< 12 {
            kind: widgets.LoadingBarKind = widgets.LoadingBarKind(int(widgets.LoadingBarKind.EIGHTHS) + index)
            DrawBarRow(ui, show, inner.x, inner.y + index, kind, t)
            tui.TuiText(screen, inner.x + 42, inner.y + index, fmt.tprintf("ascii='%s'", widgets.LOADING_BAR_TQDM[kind]), dim)
        }
    case .TOYS:
        // nine seconds to load, then a second and a half at rest
        u: f64 = math.mod(t, 10.5)
        ratio: f64 = min(1, u / 9)
        after: f64 = clamp(u - 9, 0, 1)
        for kind, index in widgets.LoadingToyKind {
            y: int = inner.y + index * 3
            tui.TuiText(screen, inner.x, y + 1, show.toy_names[kind], {})
            widgets.LoadingToy(ui, {inner.x + 14, y, 22, 2}, kind, ratio, Seconds(t), {after = after, name = show.toy_names[kind]})
            tui.TuiText(screen, inner.x + 37, y + 1, fmt.tprintf("%3d%%", int(ratio * 100 + 1e-9)), dim)
        }
    case .SPINNERS:
        for kind, index in widgets.SpinnerKind {
            x: int = inner.x + (40 if index >= 13 else 0)
            y: int = inner.y + index % 13
            widgets.Spinner(ui, {x, y, 38, 1}, elapsed, "", {kind = kind, verb = true})
        }
    case .TEXT:
        for kind, index in widgets.TextEffectKind {
            run: [2]f64 = TEXT_RUN[kind]
            frame: int = int(t * 30)
            loop: int = int(math.floor(run[0] * 30 + 0.5))
            s: f64 = f64((frame + int(math.floor(run[1] * 30 + 0.5))) % loop) / 30
            tui.TuiText(screen, inner.x, inner.y + index, fmt.tprintf("%v", kind), dim)
            widgets.TextEffect(ui, {inner.x + 13, inner.y + index, 30, 1}, kind, "hello, world", Seconds(s), {tick = frame})
        }
    case .WAVES:
        // 840 MB in nine seconds, then the water settles
        w: int = clamp(inner.width - 1, 24, 43)
        h: int = clamp(inner.height - 2, 6, 21)
        u: f64 = clamp(since_page / 9, 0, 1)
        ratio: f64 = 1 if since_page >= 9 else 0.08 + 0.92 * (u + 0.035 * math.sin(u * math.PI * 4))
        size: string = fmt.tprintf("%d of 840 MB", int(840 * ratio + 1e-6))
        tui.TuiText(screen, inner.x, inner.y, "downloading" if ratio < 1 else "downloaded", dim)
        tui.TuiText(screen, inner.x + w - len(size), inner.y, size, {} if ratio < 1 else {fg = tui.COLOR_GREEN})
        widgets.DownloadWaves(ui, {inner.x, inner.y + 2, w, h}, ratio, Seconds(since_page), {after = clamp((since_page - 9) / 1.3, 0, 1)})
    case .BORDER:
        // an install of 212 packages in eight seconds around the whole page
        u: f64 = clamp(since_page / 8, 0, 1)
        ratio: f64 = 1 if since_page >= 8 else 0.12 + 0.88 * (u + 0.05 * math.sin(u * math.PI * 4))
        inside: tui.Rect = widgets.BorderProgress(ui, body, ratio, {name = "npm install"})
        tui.TuiTitle(screen, fmt.tprintf("npm install — %d%%", int(ratio * 100 + 1e-9)))
        green: tui.Style = {fg = tui.COLOR_GREEN}
        tui.TuiText(screen, inside.x, inside.y, "npm install", {})
        column: int
        if since_page >= 8 {
            column = tui.TuiText(screen, inside.x, inside.y + 2, "✔", green)
            tui.TuiText(screen, column, inside.y + 2, " added 212 packages", {})
            tui.TuiText(screen, inside.x, inside.y + 4, "in 8s", dim)
            tui.TuiText(screen, inside.x, inside.y + 8, "100%", green)
        } else {
            widgets.Spinner(ui, {inside.x, inside.y + 2, 1, 1}, Seconds(since_page), "", {kind = .DOTS, style = green})
            column = tui.TuiText(screen, inside.x + 2, inside.y + 2, "installing ", {})
            tui.TuiText(screen, column, inside.y + 2, INSTALL_NAMES[int(ratio * 212 / 3) % len(INSTALL_NAMES)], dim)
            tui.TuiText(screen, inside.x, inside.y + 4, fmt.tprintf("%d of 212 packages", min(212, int(ratio * 212))), dim)
            tui.TuiText(screen, inside.x, inside.y + 8, fmt.tprintf("%d%%", int(ratio * 100 + 1e-9)), {})
            ui.animating = true
        }
    case .MONITOR:
        // the ten replies of the video, looping, a second and a bit behind
        widgets.HeartMonitor(ui, inner, MONITOR_DEMO, math.mod(t, 11) - 1.15, {first = 20})
    case .CAT:
        // the poses one after another, each shown for three seconds
        pose: widgets.CatPose = widgets.CatPose(int(since_page / 3) % len(widgets.CatPose))
        commands := [widgets.CatPose]string{.SIT = "cat", .TOUCH = "touch cat", .MORE = "more cat", .SLEEP = "sleep 3", .MEOW = "echo cat"}
        tui.TuiText(screen, inner.x, inner.y, fmt.tprintf("$ %s", commands[pose]), dim)
        widgets.Cat(ui, {inner.x, inner.y + 2, inner.width, inner.height - 2}, pose, math.mod(since_page, 3))
        ui.animating = true
    case .SUBWAY:
        if show.commit_count == 0 {
            tui.TuiText(screen, inner.x, inner.y, show.git_said if show.git_said != "" else "No commits here.", {})
        } else if !widgets.SubwayMap(ui, {inner.x, inner.y, min(inner.width, 72), inner.height}, show.commits[:show.commit_count]) {
            tui.TuiText(screen, inner.x, inner.y, "More than 8 branches run side by side here: `git log --graph` draws this one.", {})
        }
    }
    if show.page != .BORDER {
        tui.TuiTitle(screen, "")
    }
}

DrawBarRow :: proc(ui: ^widgets.Ui, show: ^Showcase, x: int, y: int, kind: widgets.LoadingBarKind, t: f64) {
    ratio, after := BarAt(kind, t)
    name: string = show.bar_names[kind]
    tui.TuiText(ui.t, x, y, name, {})
    widgets.LoadingBar(ui, {x + 9, y, 26, 1}, kind, ratio, Seconds(t), {after = after, name = name})
    tui.TuiText(ui.t, x + 36, y, fmt.tprintf("%3d%%", int(ratio * 100 + 1e-9)), {attrs = {.DIM}})
}

// In a basic font (the classic Windows console) no braille is left on the screen: the pictures are blocks there.
FontKept :: proc(c: ^widgets.ScriptContext) -> bool {
    if !c.ui.t.basic_glyphs {
        return true
    }
    for y in 0 ..< c.ui.t.rows {
        for x in 0 ..< c.ui.t.columns {
            if character: rune = tui.TuiCharacter(tui.TuiCellAt(c.ui.t, x, y)); character >= '⠀' && character <= '⣿' {
                return false
            }
        }
    }
    return true
}

// The console against the frame presented last (a check runs before the next one is drawn): on Windows, where the console can be read.
ConsoleShowsFrame :: proc(c: ^widgets.ScriptContext) -> bool {
    show: ^Showcase = cast(^Showcase)c.data
    if differ, x, y, shown, want, mirrored := vt.VtMirrorCompare(show.mirror, c.ui.t); mirrored && differ > 0 {
        fmt.eprintfln("  emulator: %d cells differ from the frame, the first at row %d column %d: %v, not %v", differ, x, y, shown, want)
        return false
    }
    when ODIN_OS == .Windows {
        differ, x, y, shown, want, read := tui.TuiNativeCompare(show.native, c.ui.t)
        if read && differ > 0 {
            fmt.eprintfln("  %d cells differ, the first at row %d column %d: the console shows %q, the frame %q", differ, y, x, shown, want)
        }
        return read && differ == 0
    } else {
        return true
    }
}

// Visits every page and checks what it lists.
ShowcaseScript :: proc() -> []widgets.Step {
    @(static) script: [47]widgets.Step
    script = {
        widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { _, ok := widgets.UiAccessFind(c.ui, .GAUGE, "hearts"); return ok }, "the loading page lists its bars"),
        widgets.KeyChar('2'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { _, ok := widgets.UiAccessFind(c.ui, .GAUGE, "crab"); return ok }, "the animals page lists the crab"),
        widgets.KeyChar('3'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "ascii='○*'" if c.ui.t.basic_glyphs else "ascii='☆★'") }, "the tqdm page shows the strings (in a basic font as it has them)"),
        widgets.KeyChar('4'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { _, ok := widgets.UiAccessFind(c.ui, .GAUGE, "reindeer"); return ok && FontKept(c) }, "the toys page lists the reindeer, in the font's characters"),
        widgets.KeyChar('5'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { _, ok := widgets.UiAccessFind(c.ui, .STATUS, "Finding the bug"); return ok }, "the spinners page lists the verbs"),
        widgets.KeyChar('6'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { _, ok := widgets.UiAccessFind(c.ui, .TEXT, "hello, world"); return ok }, "the print page lists its lines"),
        widgets.KeyChar('7'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "downloading") && widgets.ThingShown(c, .GAUGE, "Download") && FontKept(c) }, "the waves page downloads, in the font's characters"),
        widgets.Wait(2),
        widgets.Expect(ConsoleShowsFrame, "the console shows the last frame of the waves while they move"),
        widgets.KeyChar('8'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.ThingShown(c, .GAUGE, "npm install") && widgets.TextShown(c, 0, "installing") }, "the border page installs"),
        widgets.KeyChar('9'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.ThingShown(c, .CHART, "1.1.1.1") && FontKept(c) }, "the monitor page shows the monitor, in the font's characters"),
        widgets.Expect(ConsoleShowsFrame, "the console shows the last frame of the monitor"),
        widgets.KeyChar('0'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.ThingShown(c, .CHART, "Cat") && widgets.TextShown(c, 0, "$ cat") }, "the cat sits"),
        widgets.KeyChar('s'), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.ThingShown(c, .CHART, "Subway map") && widgets.ThingShown(c, .TAB, "s subway") }, "the subway map of this repository is drawn, its name scrolled into view"),
        // the page names take the mouse: a click, a drag along them that ends below the row, the wheel (from the first page: at 80 columns the
        // row is scrolled to the subway's name now)
        widgets.KeyChar('1'), widgets.Wait(3),
        widgets.ClickOn(.TAB, "2 animals"), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return (^Showcase)(c.data).page == .ANIMALS && widgets.ThingShown(c, .GAUGE, "crab") }, "a click on a page name shows it"),
        widgets.DragOn(.TAB, "1 loading", 31, 3, 8), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return (^Showcase)(c.data).page == .TOYS && c.ui.active == nil && widgets.ThingShown(c, .GAUGE, "reindeer") }, "a drag along the names shows the page it ends at"),
        widgets.Expect(ConsoleShowsFrame, "the console shows the frame after the drag"),
        widgets.Scroll(37, 0, 1), widgets.Wait(3),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return (^Showcase)(c.data).page == .SPINNERS }, "the wheel over the names steps to the next page"),
    }
    return script[:]
}
