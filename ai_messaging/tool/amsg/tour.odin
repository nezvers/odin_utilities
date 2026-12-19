package main

import "core:fmt"
import "core:strings"
import tui "../../../terminal_ui"
import widgets "../../../terminal_ui/widgets"

// MOCKUP of a guided tour (`--tour`): the screen is dimmed except for one part, a callout beside it explains that part, a step may wait for the
// person to type a command (`--help`, `--settings`), and the steps after that walk through the settings page.
//
// How it works: while drawing, the screen and the settings page tell `TourMark` where their parts are this frame. The last thing of a frame is
// `TourDraw`: it dims every cell outside the part of the current step and draws the callout. `TourKeys` runs at the start of a frame and uses up the
// keys that belong to the tour (Enter and the arrows go on, Esc ends it), so what is behind it does not react. A step that waits for typing leaves
// the keys alone, `TourSubmitted` (called with every sent line) moves on when the line is the expected one.

TourTarget :: enum {
    NONE,                                                // no part: the callout is in the middle
    LOG,
    INPUT,
    STATUS,
    SETTINGS_TABS,
    SETTINGS_GROUP,
    SETTINGS_ROLE,
    SETTINGS_CHECKS,
    SETTINGS_BUTTONS,
    SETTINGS_CONTROL,
    SETTINGS_BORROWED,
    SETTINGS_AGENT,
    SETTINGS_ALLOW,
    SETTINGS_SPAWN,
}

TourStep :: struct {
    title: string,
    body: string,
    target: TourTarget,
    expect: string,                                      // not empty: waits until this line is sent
    settings: bool,                                      // the settings page is open on this step...
    page: int,                                           // ...on this page
}

@(rodata)
TOUR_STEPS := [?]TourStep {
    {title = "Welcome to amsg", body = "A short tour: the screen first, then the settings. Enter or the right arrow goes on, the left arrow goes back, Esc ends it. Type --tour to see it again."},
    {title = "The log", target = .LOG, body = "Everything that happens is printed here: messages of your group, answers of agents, offers of files. The mouse wheel and PgUp / PgDn scroll it."},
    {title = "The status bar", target = .STATUS, body = "Who you are, which group you are in and how many are connected."},
    {title = "Your line", target = .INPUT, body = "Plain text goes to your agent or the shell. @name chats with a member. A line that starts with -- is a command of amsg. Tab completes."},
    {title = "Try a command", target = .INPUT, expect = "--help", body = "Type  --help  and press Enter. It lists every command."},
    {title = "That is the list", target = .LOG, body = "All commands are printed here. Scroll up whenever you forget one."},
    {title = "Open the settings", target = .INPUT, expect = "--settings", body = "Now type  --settings  and press Enter."},
    {title = "Three pages", target = .SETTINGS_TABS, settings = true, page = 0, body = "Connection, Agents and control, Start an agent. Tab moves between the fields of a page; the tour will switch pages for you."},
    {title = "Group", target = .SETTINGS_GROUP, settings = true, page = 0, body = "Members who write the same group name find each other. Tab completes the groups you used before. Add a password above to keep strangers out."},
    {title = "Role", target = .SETTINGS_ROLE, settings = true, page = 0, body = "Automatic joins a group, or hosts it when nobody is there. Host always hosts, Guest only joins."},
    {title = "Finding others", target = .SETTINGS_CHECKS, settings = true, page = 0, body = "Same network, public address, free relay over the internet. The defaults are fine for most; switch on what your network needs."},
    {title = "Connect", target = .SETTINGS_BUTTONS, settings = true, page = 0, body = "Connect (or Apply) joins the group. Copy config prints the command line that starts amsg just like this."},
    {title = "Who may do what", target = .SETTINGS_CONTROL, settings = true, page = 1, body = "Control: members who may run commands on this device. Lend: members who may use your agent. Share: members who see your agent and type to it. Names, Tab completes them."},
    {title = "Borrowed and hears", target = .SETTINGS_BORROWED, settings = true, page = 1, body = "Borrowed: how much a member may do before your agent asks you. Hears: which messages reach your agent."},
    {title = "Your agent", target = .SETTINGS_AGENT, settings = true, page = 2, body = "Pick the model your agent runs on, or a custom program that speaks the same stream."},
    {title = "Allow", target = .SETTINGS_ALLOW, settings = true, page = 2, body = "How free the agent is: ask for everything, or let it read, edit or do it all without asking."},
    {title = "Start it", target = .SETTINGS_SPAWN, settings = true, page = 2, body = "Start here: your own agent. Ask member: they start theirs. Borrow: theirs works on this device. Join: see theirs and type to it."},
    {title = "Done", body = "That is all. Esc closes the settings, --tour shows this again, --help lists the commands."},
}

Tour :: struct {
    active: bool,
    step: int,
    rects: [TourTarget]tui.Rect,                         // where the parts were drawn this frame (zero: not drawn)
}

tour: Tour

TourStart :: proc() {
    tour = {active = true}
    TourEnter()
}

TourEnd :: proc() {
    if tour.active && TOUR_STEPS[tour.step].settings {
        scr.settings_open = false
    }
    tour.active = false
}

// What a step needs when it begins: the settings page open on its page, or closed.
@(private = "file")
TourEnter :: proc(came_from_command: bool = false) {
    step: TourStep = TOUR_STEPS[tour.step]
    if step.settings {
        if !scr.settings_open && !came_from_command {
            SettingsOpen()
        }
        scr.settings.page = step.page
    } else if scr.settings_open {
        scr.settings_open = false
    }
}

@(private = "file")
TourGo :: proc(to: int, came_from_command: bool = false) {
    if to >= len(TOUR_STEPS) {
        TourEnd()
        return
    }
    tour.step = max(to, 0)
    TourEnter(came_from_command)
}

// A line was sent: the step that waits for it goes on.
TourSubmitted :: proc(text: string) {
    if !tour.active {
        return
    }
    step: TourStep = TOUR_STEPS[tour.step]
    if step.expect != "" && strings.trim_space(text) == step.expect {
        TourGo(tour.step + 1, came_from_command = true)     // the command itself opens the settings
    }
}

// The part of the screen the program drew: called while drawing.
TourMark :: proc(target: TourTarget, rect: tui.Rect) {
    if tour.active {
        tour.rects[target] = rect
    }
}

// The start of a frame: the keys of the tour are used up so nothing else sees them.
TourKeys :: proc() {
    if !tour.active {
        return
    }
    ui: ^widgets.Ui = &scr.ui
    waiting: bool = TOUR_STEPS[tour.step].expect != ""
    for index in 0 ..< ui.store_count {
        #partial switch event in ui.store[index] {
        case tui.Key:
            if .CTRL in event.modifiers {
                continue                                 // Ctrl+C still quits
            }
            if event.code == .ESCAPE {
                ui.handled_store[index] = true
                TourEnd()
                return
            }
            if waiting {
                continue                                 // the person types
            }
            ui.handled_store[index] = true
            #partial switch event.code {
            case .ENTER, .RIGHT:
                TourGo(tour.step + 1)
            case .LEFT:
                TourGo(tour.step - 1)
            case .CHARACTER:
                switch event.character {
                case ' ', 'n':
                    TourGo(tour.step + 1)
                case 'p':
                    TourGo(tour.step - 1)
                case 'q':
                    TourEnd()
                }
            }
            if !tour.active {
                return
            }
        case tui.Mouse:
            if !waiting {
                ui.handled_store[index] = true
            }
        }
    }
}

// The last thing of a frame (after everything else is drawn): dim all but the part, then the callout.
TourDraw :: proc() {
    if !tour.active {
        return
    }
    t: ^tui.Tui = &scr.terminal
    ui: ^widgets.Ui = &scr.ui
    step: TourStep = TOUR_STEPS[tour.step]
    spot: tui.Rect = tour.rects[step.target] if step.target != .NONE else {}
    tour.rects = {}                                      // drawn again next frame

    // dim everything outside `spot`
    for y in 0 ..< t.rows {
        for x in 0 ..< t.columns {
            if spot.width > 0 && tui.TuiRectContains(spot, x, y) {
                continue
            }
            cell: ^tui.Cell = &t.back[y * t.columns + x]
            if cell.style.fg.kind == .RGB {
                cell.style.fg = TourScale(cell.style.fg)
            } else {
                cell.style.attrs += {.DIM}
            }
            if cell.style.bg.kind == .RGB {
                cell.style.bg = TourScale(cell.style.bg)
            } else {
                cell.style.bg = {}
            }
        }
    }

    // the callout
    width: int = clamp(t.columns - 4, 20, 58)
    lines: []string = TourWrap(step.body, width - 4)
    height: int = len(lines) + 4 + 2                     // border, a blank row and the hints
    x: int = (t.columns - width) / 2
    y: int = (t.rows - height) / 2
    if spot.width > 0 {
        x = clamp(spot.x, 1, max(t.columns - width - 1, 1))
        below: int = spot.y + spot.height + 1
        above: int = spot.y - height - 1
        if below + height <= t.rows {
            y = below
        } else if above >= 0 {
            y = above
        } else {
            y = max((t.rows - height) / 2, 0)           // no room beside it: over the middle of it
        }
    }
    area: tui.Rect = {x, y, width, min(height, t.rows)}
    title: string = fmt.tprintf(" %d/%d  %s ", tour.step + 1, len(TOUR_STEPS), step.title)
    inner: tui.Rect = widgets.Box(ui, area, title, {focused = true, fill = ui.theme.modal})
    body_style: tui.Style = ui.theme.text
    body_style.bg = ui.theme.modal.bg
    hint_style: tui.Style = ui.theme.muted
    hint_style.bg = ui.theme.modal.bg
    for line, row in lines {
        tui.TuiText(t, inner.x + 1, inner.y + row, line, body_style)
    }
    hint: string = "Esc: end the tour" if step.expect != "" else "Enter/→ next   ← back   Esc: end"
    if step.expect != "" {
        hint = "waiting for you to type it   Esc: end the tour"
    }
    tui.TuiText(t, inner.x + 1, inner.y + inner.height - 1, hint, hint_style)
}

@(private = "file")
TourScale :: proc(color: tui.Color) -> tui.Color {
    return tui.TuiColorRgb(color.r / 3, color.g / 3, color.b / 3)
}

// Words onto lines of at most `width` cells.
@(private = "file")
TourWrap :: proc(text: string, width: int) -> []string {
    lines: [dynamic]string
    lines.allocator = context.temp_allocator
    line: strings.Builder
    strings.builder_init(&line, context.temp_allocator)
    rest: string = text
    for word in strings.fields_iterator(&rest) {
        if strings.builder_len(line) > 0 && tui.TuiTextWidth(strings.to_string(line)) + 1 + tui.TuiTextWidth(word) > width {
            append(&lines, strings.clone(strings.to_string(line), context.temp_allocator))
            strings.builder_reset(&line)
        }
        if strings.builder_len(line) > 0 {
            strings.write_byte(&line, ' ')
        }
        strings.write_string(&line, word)
    }
    if strings.builder_len(line) > 0 {
        append(&lines, strings.clone(strings.to_string(line), context.temp_allocator))
    }
    return lines[:]
}
