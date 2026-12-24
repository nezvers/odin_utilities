package widgets

import "core:log"
import "core:testing"
import tui ".."
import vt "../../virtual_terminal"

// A Ui on a memory terminal, for the tests of the widgets: push events, draw a frame, read the rows back. It allocates (the memory backend
// grows): tests only. Keep it on the heap (`new(UiRig)`): it holds two screens. The bytes the renderer writes also go through an emulator of
// `virtual_terminal` (`mirror`): `UiRigEnd` presents the frame and compares that screen with it; a difference is logged as an error, which
// fails the test that drew it (once a rig), unless `mirror_quiet`. `mirror_differ` keeps the count of the last frame.

RIG_COLUMNS_MAX :: 120
RIG_ROWS_MAX :: 40

UiRig :: struct {
    memory: tui.MemoryBackend,
    screen: tui.Tui,
    ui: Ui,
    cells: [2 * RIG_COLUMNS_MAX * RIG_ROWS_MAX]tui.Cell,
    output: [8192]byte,
    events: [256]tui.Event,
    paste: [4096]byte,
    clusters: [256]tui.Cluster,
    links: [64]tui.Link,
    row_text: [RIG_COLUMNS_MAX * 4]byte,
    mirror: vt.VtMirror,
    mirror_cells: [2 * RIG_COLUMNS_MAX * RIG_ROWS_MAX]tui.Cell,
    mirror_differ: int,
    mirror_quiet: bool,                                  // a test that makes a difference on purpose
    mirror_logged: bool,
}

UiRigInit :: proc(rig: ^UiRig, columns: int, rows: int) {
    assert(columns <= RIG_COLUMNS_MAX && rows <= RIG_ROWS_MAX)
    tui.MemoryBackendInit(&rig.memory, columns, rows)
    _, ok := tui.TuiInit(&rig.screen, {backend = vt.VtMirrorBackend(&rig.mirror, tui.TuiMemoryBackend(&rig.memory), rig.mirror_cells[:]), options = tui.OPTIONS_DEFAULT, cells = rig.cells[:], output = rig.output[:], events = rig.events[:], paste = rig.paste[:], clusters = rig.clusters[:], links = rig.links[:]})
    assert(ok)
    UiInit(&rig.ui, &rig.screen)
}

UiRigDestroy :: proc(rig: ^UiRig) {
    tui.MemoryBackendDestroy(&rig.memory)
}

// Starts a frame: the screen is blank, the events pushed since the last frame are the ones of this one.
UiRigBegin :: proc(rig: ^UiRig) {
    tui.TuiClear(&rig.screen)
    UiBegin(&rig.ui, rig.ui.now)
}

// Ends the frame and presents it, so the renderer runs in every test; the bytes it wrote must give the frame in the emulator.
UiRigEnd :: proc(rig: ^UiRig) {
    UiEnd(&rig.ui)
    tui.TuiPresent(&rig.screen)
    differ, x, y, shown, want, mirrored := vt.VtMirrorCompare(&rig.mirror, &rig.screen)
    rig.mirror_differ = differ if mirrored else 0
    if rig.mirror_differ > 0 && !rig.mirror_quiet && !rig.mirror_logged {
        rig.mirror_logged = true
        log.errorf("the renderer's bytes give another screen: %d cells differ, the first at %d,%d: %q %v %v, not %q %v %v", differ, x, y, tui.TuiCharacter(shown), shown.style.fg, shown.style.attrs, tui.TuiCharacter(want), want.style.fg, want.style.attrs)
    }
}

UiRigPush :: proc(rig: ^UiRig, event: tui.Event) {
    tui.TuiPushEvent(&rig.screen, event)
}

UiRigKey :: proc(rig: ^UiRig, code: tui.KeyCode, character: rune = 0, modifiers: tui.Modifiers = {}) {
    tui.TuiPushEvent(&rig.screen, tui.Key{code = code, character = character, modifiers = modifiers})
}

UiRigType :: proc(rig: ^UiRig, text: string) {
    for character in text {
        tui.TuiPushEvent(&rig.screen, tui.Key{code = .CHARACTER, character = character})
    }
}

UiRigMouse :: proc(rig: ^UiRig, kind: tui.MouseKind, x: int, y: int, button: tui.MouseButton = .LEFT) {
    tui.TuiPushEvent(&rig.screen, tui.Mouse{kind = kind, button = button, x = x, y = y})
}

// The text of a row of the screen as drawn (trailing spaces cut).
UiRigRow :: proc(rig: ^UiRig, y: int) -> string {
    text: string = tui.TuiRowText(&rig.screen, y, rig.row_text[:])
    end: int = len(text)
    for end > 0 && text[end - 1] == ' ' {
        end -= 1
    }
    return text[:end]
}

// The cell at (x, y) as drawn.
UiRigCell :: proc(rig: ^UiRig, x: int, y: int) -> tui.Cell {
    return tui.TuiCellAt(&rig.screen, x, y)
}

@(test)
UiTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 6)
    defer UiRigDestroy(rig)

    UiRigBegin(rig)
    inner: tui.Rect = Box(&rig.ui, {0, 0, 12, 4}, "[b]Hi[/]")
    UiRigEnd(rig)
    testing.expect_value(t, inner, tui.Rect{1, 1, 10, 2})
    testing.expect_value(t, UiRigRow(rig, 0), "╭ Hi ──────╮")
    testing.expect_value(t, UiRigRow(rig, 3), "╰──────────╯")
    testing.expect(t, .BOLD in UiRigCell(rig, 2, 0).style.attrs)
    // the box lists itself with the title as a person reads it
    group, found := UiAccessFind(&rig.ui, .GROUP, "Hi")
    testing.expect(t, found)
    testing.expect_value(t, group.rect, tui.Rect{0, 0, 12, 4})
    testing.expect_value(t, MarkupPlain("[b]CPU[/] [[1] [x] [red on #202020]r[/]"), "CPU [1] [x] r")
    testing.expect_value(t, MarkupPlain("no tags"), "no tags")

    // a double click: two presses on one cell in time
    UiRigMouse(rig, .PRESS, 3, 2)
    UiRigMouse(rig, .PRESS, 3, 2)
    UiRigMouse(rig, .PRESS, 4, 2)
    UiRigBegin(rig)
    clicks: [3]u8
    for event, index in rig.ui.events {
        clicks[index] = event.(tui.Mouse).clicks
    }
    testing.expect_value(t, clicks, [3]u8{1, 2, 1})

    // focus order: Tab moves, Shift+Tab goes back
    first, second: int
    order: [2]rawptr = {&first, &second}
    UiRigEnd(rig)
    UiRigKey(rig, .TAB)
    UiRigBegin(rig)
    UiFocusOrder(&rig.ui, order[:])
    testing.expect(t, UiFocused(&rig.ui, &second))
    UiRigEnd(rig)
    UiRigKey(rig, .TAB, modifiers = {.SHIFT})
    UiRigBegin(rig)
    UiFocusOrder(&rig.ui, order[:])
    testing.expect(t, UiFocused(&rig.ui, &first))
    it: EventIter
    _, more := UiUnhandled(&rig.ui, &it)
    testing.expect(t, !more)
    UiRigEnd(rig)
}
