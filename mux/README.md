# mux

## Build and run

Run from the folder of the library (`cd mux`).

```sh
odin test . -strict-style -vet
odin check . -no-entry-point -strict-style -vet
odin run tool/mux1                                      # a window of panes in this terminal (prefix Ctrl+B: % " x o arrows d)
odin run tool/layoutdiff -- [cases] [seed] [steps] [commands]     # compares the layout tree with a real tmux (WSL on Windows) on random commands
```

The parts of a terminal multiplexer (a tmux compatible one built on `tui` and `vt`, plan in `tui/docs/MULTIPLEXER.md`). So far: the layout tree of a window (how its panes share the screen), panes (a program in a `pty` and the `vt` that holds its screen), a window of panes, the keys turned back into bytes for the program (`KeyBytes`), sessions (`new-session`, `kill-session`, `list-sessions`, `switch-client`) of numbered windows (`new-window`, `select-window`, `next-window`, `last-window`, `kill-window`, `rename-window`, `resize-window`), formats (`display-message`, `list-windows -F`, `list-panes -F`, `#{?cond,a,b}` and the rest of tmux's format language), options (`set-option`, `show-options`, `source-file`, a tmux config file), and the command language (`CommandRunText(&ctx, "split-window -h -l 30%")`, key bindings as tmux text). `tool/mux1` is the first working multiplexer, one process and no server.

```odin
import mux "odin_utilities/mux"

cells: [32]mux.LayoutCell                         // the memory is yours: two cells per pane at least
layout: mux.Layout
mux.LayoutInit(&layout, cells[:], 80, 24, 0)      // one pane, number 0
mux.LayoutSplit(&layout, 0, .LEFT_RIGHT, 1)       // pane 1 right of pane 0
mux.LayoutSplit(&layout, 1, .TOP_BOTTOM, 2, 5)    // pane 2 below pane 1, 5 rows
text := mux.LayoutDump(&layout)                   // "7605,80x24,0,0{...}": what tmux's #{window_layout} prints
mux.LayoutParse(&layout, text, {0, 1, 2})         // and the other way: a string of tmux loads
mux.LayoutResizeWindow(&layout, 100, 30)
mux.LayoutResizePane(&layout, 0, .LEFT_RIGHT, 5, true)
mux.LayoutSelect(&layout, .TILED, {0, 1, 2})      // the presets of select-layout
x, y, w, h, _ := mux.LayoutPaneRect(&layout, 1)
mux.LayoutClose(&layout, 2)
```

The arithmetic is tmux 3.6's (`layout.c`, `layout-set.c`, `layout-custom.c`): a border takes one cell between neighbours, a new pane is half (`-l` gives its size), remainders go to the last child, a pane is never smaller than one cell. Pane numbers are yours (tmux's `%N`). Not here: pane border status lines and scrollbars (they take cells), floating panes (tmux master only), zoom.
