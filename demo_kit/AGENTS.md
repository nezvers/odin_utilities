# demo_kit: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md.

## Backend
- `Backend` (table of procs: shapes, text, textures, sound, camera, clip, mouse capture) is implemented by `glue_raylib`, `glue_karl2d` and `HeadlessInit` (no window, drawing counted). `Input` is plain data per frame; `Context` is what a demo proc gets. `gui.odin`: Button/Toggle/Slider/Spinner (keyboard: Tab/Shift+Tab walk the widgets in call order of the last frame, widgets are known by their rectangle, Space/Enter press, Left/Right move a slider; a mouse press drops the focus so a game key like Space never presses the last clicked button; `ctx.ui_focus` is true while a widget of the last frame holds the focus (set by the runner before `update`, the widgets are called in draw): a demo reads its own Tab, Space, Enter and arrow keys only when `!ctx.ui_focus` (a button that Tab focused owns Space: it presses and the demo does not also jump), and the runner skips its own PageUp/PageDown demo switching then (test `test_the_demo_menu_keys_wait_while_a_widget_has_the_focus` steps a Runner by hand: a scripted run plays no menu keys, so it sets `ctx.input` between `RunnerStep` calls); letters and digits stay the demo's; TextField keeps its own `focused`; test `test_the_gui_widgets_take_tab_space_enter_and_arrows`).
- The raylib backend draws text from glyphs made at the drawn size with the exact advances of the font file (`sizedFace`, `drawText`, `measureText` in `glue_raylib`), as Karl2D dynamic fonts do. Do not go back to `DrawTextEx` on a scaled atlas (blurred letters, pictures differing from Karl2D). `FontLoad` bytes must outlive the font. `ui/glue_raylib` does the same for `Fonts` (cache in the struct).

## Scripted runtime tests
- A demo's `script` is a `[]kit.Step` (Wait, Tap, Hold, Click, Drag, MoveTo, Scroll, LookBy, Type, Check(proc, message)); a Player turns it into input. Constructors are contextless so a script can be a global.
- `odin test <lib>/demo_common` runs it headless; `odin run <lib>/demo_raylib -define:DEMO_TEST=true` plays it in the window (exit 1 on a failed check). No script = 60 frame smoke test.

## Screen capture tests
- Step `kit.Capture("name")` compares the frame with `captures/<backend>/<name>.png` next to the script; only in a window with `-define:DEMO_CAPTURE=true` (missing goldens are written, `DEMO_CAPTURE_UPDATE=true` replaces them). Headless skips it.
- `odin run demo_kit/tool/captures` (from odin_utilities; `-- ui reports`, `-- --karl2d`, `-- --update ui`, `-- --allow-new`, `-- --monitor <name>`) runs every library with Capture steps; exit 1 = changed picture, 2 = new one. Run it before committing a change to drawing, text layout or a style and look at every `.actual.png` it leaves.
- A test window is passive on Windows (`passive_windows.odin`, called by both glues under `DEMO_TEST`): `PassiveWindowBegin` remembers the focused window before the window opens, `PassiveWindowEnd` sets NOACTIVATE + LAYERED + TRANSPARENT (clicks pass through) and gives the focus back, so a run does not steal the keyboard or mouse of whoever works meanwhile. Input of a test is simulated (the Player clears the real one every frame). Checked by sampling the foreground window during a run: it never changed. Do not remove it; never run window tests in a way that skips it. `MouseCapture` is a no-op under `DEMO_TEST` in both glues (it would lock, hide and move the real cursor). A capture run starts the karl2d 3D layer itself (`r3d_init` in the glue): a 3D demo must not start it again under `DEMO_CAPTURE`.
- Windows go to the display named by `--monitor`, `DEMO_MONITOR` or the git ignored `demo_kit/monitor.txt`, sized independent of display scaling (Karl2D `disable_auto_scale_hint`, raylib resized after move): goldens are 1280 x 720 on every display.

## Log of a scripted run
- `log.odin`: `DEMO_LOG=stdout|stderr|<file>`, `DEMO_LOG_KINDS=input,reaction,frame` dump steps, input, checks, captures with timing; `kit.LogNote(ctx, ...)` adds a line from a demo; time in a line is simulated (two runs diff equal).

## Gotcha
- Strings with apostrophes break multi file bash heredocs: write demo files with the Write tool.

## Clipboard and text field
- `Backend.clipboard_get/clipboard_set` are optional (raylib: its own, Karl2D on Windows: `glue_karl2d/clipboard_windows.odin`, elsewhere nil); `ClipboardGet/ClipboardSet` always keep a copy inside the program too, so the headless backend and the fields of a demo paste between each other. `TextField(ctx, rect, buffer, &length, &focused, placeholder)` in gui.odin: ASCII typing, Backspace, Ctrl+V / Ctrl+C, Enter returns true; a script chords with `KeyDownStep(.LEFT_CTRL)`, `Tap(.V)`, `KeyUpStep(.LEFT_CTRL)`.
- Scripts: anything that takes real time (a server, a network, a login, movement decided by a server's steps) is a `WaitUntil`, never a long `Wait` / `Hold`; a `WaitUntil` is polled every frame, so its check has no side effects (a Check that restarts something or writes a file goes after it). `Hold` and `Wait` count frames, not milliseconds. The runner calls `InputRepeat` after the player, and `WaitUntil` reads the state of the previous frame (the check runs before the demo updates).
