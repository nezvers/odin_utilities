# terminal_ui

## Build and run

Run from the folder of the library (`cd terminal_ui`).

```sh
odin test . -strict-style -vet              # the library tests (parser, drawing, renderer against a simulated terminal, Windows key translation)
odin check . -no-entry-point -strict-style -vet
odin run tool/demo                          # a live tour: run it in a real terminal (cmd, PowerShell, Windows Terminal, Linux, macOS)
odin run tool/demo -define:DEMO_TEST=true   # the same tour driven by a script (clicks by name, typed text): report on stderr, exit code 0 or 1; needs a real console, no real input is read
odin run tool/showcase                      # every loading bar, spinner and text effect of widgets (the cli-kit set) moving; Left/Right change the page
odin run tool/showcase -define:SHOWCASE_TEST=true   # visits every page by script: report on stderr, exit code 0 or 1
```

A terminal user interface for Odin: a screen of cells, a renderer that writes only what changed, keys, mouse, paste and resize as events. First class on Windows (`cmd.exe`, PowerShell and Windows Terminal through the console API) and on Linux and macOS (raw terminal, escape sequences). No allocation: you give it the memory.

```odin
import tui "odin_utilities/tui"

cells: [2 * 200 * 60]tui.Cell                    // two screens of the biggest size you want to support
output: [16 * 1024]byte
events: [64]tui.Event
paste: [4096]byte
clusters: [256]tui.Cluster                        // what is drawn together: accents, flags, emoji sequences
native: tui.NativeBackend

screen: tui.Tui
reason, ok := tui.TuiInit(&screen, {
    backend = tui.TuiNativeBackend(&native),
    options = tui.OPTIONS_DEFAULT,                    // the mouse is on by default; without it: tui.OPTIONS_DEFAULT - {.MOUSE}, or tui.TuiMouse(&screen, false) while running
    cells = cells[:], output = output[:], events = events[:], paste = paste[:], clusters = clusters[:],
})
if !ok { fmt.eprintln(reason); return }
defer tui.TuiClose(&screen)                      // gives the terminal back as it was

for {
    tui.TuiPoll(&screen, 100)                    // waits up to 100 ms for input; a resize is an event too
    for {
        event, more := tui.TuiNextEvent(&screen)
        if !more { break }
        if key, is_key := event.(tui.Key); is_key && key.code == .ESCAPE { return }
    }
    tui.TuiClear(&screen)
    tui.TuiBox(&screen, tui.TuiScreenRect(&screen), .ROUNDED, {fg = tui.COLOR_CYAN})
    tui.TuiText(&screen, 2, 0, " hello ", {attrs = {.BOLD}})
    tui.TuiPresent(&screen)                      // writes only the cells that differ from what the terminal shows
}
```


**Symbols in the classic Windows console.** A PowerShell or cmd window of its own draws with one font, which lacks some symbols (check marks, spinner frames, the finest chart blocks); they are replaced by plain ones there. With Lucida Console or a raster font as the console's font also heavy and rounded lines, small triangles and the large dot are. Windows Terminal shows all of them. `TUI_GLYPHS=full`, `basic` (Consolas) or `narrow` forces one.
## What is in it
- **Cells and styles:** `Cell` (character, `Style` with default, 256 and RGB colors and bold, dim, italic, underline, blink, reverse, strike). Wide characters (Chinese, emoji) take two cells. Grapheme clusters are one character: a letter with its accent, a flag, an emoji with a skin tone or a joined family are one cell group (`TuiPutCluster`, `TuiText` cuts the text at cluster breaks; give `TuiConfig.clusters` a table of a few hundred entries). Hyperlinks: `TuiLinkRect`, `TuiTextLink` (OSC 8, give `TuiConfig.links` a table of urls). `TuiTitle` sets the window title, `TuiCursorShape` the cursor (block, underline, bar, blinking or not); the terminal gets both back at the end. Widths come from `unicode_data`.
- **Drawing:** `TuiClear`, `TuiPut`, `TuiText`, `TuiFill`, `TuiBox` (single, double, rounded, heavy, ASCII), `TuiDefaultColors` (colours for the cells that have none), a clip stack (`TuiClip`, `TuiClipEnd`), `TuiCursor`, and rectangle cutting for layouts (`TuiRectCutTop`, `...Bottom`, `...Left`, `...Right`).
- **Renderer:** `TuiPresent` diffs the screen against what the terminal shows and writes the cheapest cursor moves and color changes; a frame that changed nothing writes nothing; frames are wrapped in the synchronized-update mode where a terminal knows it.
- **Input:** `Key` (with modifiers: Shift+Enter, Ctrl+letter, Alt are told apart where the terminal can say so; always on Windows, with the kitty keyboard protocol and modifyOtherKeys elsewhere), `Mouse` (press, release, drag, move, wheel), `Paste` (one event with the text; the Windows console has none, a paste is keys there and an Enter with text waiting behind it has `Key.followed`), `Resize`, `Focus`.
- **Backends:** a table of procedures (`Backend`, like the platform interface of Karl2D). `TuiNativeBackend` is the console of Windows or the terminal of POSIX; `TuiMemoryBackend` is memory only (tests, frames without a terminal); a terminal program of our own is one more backend.

## Windows
The console is read through its event API, so every key arrives exactly (no guessing from sequences): Shift+Enter, Ctrl+C as a key, AltGr characters, the mouse, focus. The screen is written as escape sequences, which every supported Windows (10 and later) understands in `cmd.exe`, PowerShell and Windows Terminal; an older console is refused with a reason from `TuiInit`. The console's code page is set to UTF-8 while the program runs and restored by `TuiClose` (also when the window is closed).

## Limits
- Images are real pixels when the terminal answers it can (or the program picks sixel or kitty) (`TuiRaw`, `widgets.ImageOptions.graphics`); `TuiTerminal` tells what the terminal answered at the start (`Options.QUERY`, also on the Windows console) and `Graphics.AUTO` uses it. A console without escape sequences (before Windows 10, or `Options.LEGACY_CONSOLE`) gets 16 colors and no links, pictures or combined characters.
- Tried in a real Linux terminal (pty) and under test; not yet tried in a real Windows console window.
