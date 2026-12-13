# pseudo_terminal: notes for agents

Rules for every library are in [../AGENTS.md](../AGENTS.md); the user facing description is README.md. Step 2 of `terminal_ui/docs/MULTIPLEXER.md`.

## Shape
- `pty.odin`: the common API (`PtyOpen/Read/Write/Resize/Wait/Alive/Close`) over `Native*` procs of `pty_posix.odin` (fork, `ioctl` declared by hand since `core:sys/posix` has none; Linux and BSD/macOS request numbers differ) and `pty_windows.odin` (ConPTY). Tests at the bottom of `pty.odin`.
- Nothing blocks: the POSIX master is non blocking, ConPTY output is read after `PeekNamedPipe`; `PtyWait` polls (POSIX `poll`, Windows 1 ms sleeps).
- The child of `fork` allocates nothing and takes no lock: argv and the whole environment are made before, the child only sets `environ`. `putenv` there hung about 1 test run in 8 on ARM64 (its lock was held by a thread that does not exist in the child).

## Found by trying
- `PtyConfig.line` on Windows bypasses `CommandLine`: cmd.exe does not read the C runtime's `\"`, so the line goes in verbatim inside `/d /s /c "..."`. A program that writes and exits at once may lose its last redraw (see below).
- ConPTY: a parent whose own stdout is redirected (a pipe or file, as under a test runner) hands it down although `bInheritHandles` is false, the program then writes there and not into the pty. `STARTF_USESTDHANDLES` with three `INVALID_HANDLE_VALUE` fixes it.
- ConPTY output is conhost's redraw stream (clear screen, title OSC, cursor moves), not the bytes the program wrote: only the emulator result is comparable.
- The exit of a program closes the pipe: `PtyRead` says `CLOSED` only after `PeekNamedPipe` has nothing more; `ptyrun` waits 300 ms more for the last redraw.
- POSIX: `ptsname` uses a static buffer, so tests opening ptys on several threads got each other's slave (output lost): the name is copied under `open_lock`; the master is close on exec so no other child keeps it.
- POSIX: reading a master whose program is gone gives EIO on Linux, 0 on macOS: both are `CLOSED`.

## Not done
- POSIX also runs in the ARM VM (`odin run cross_platform_development/tool/cross_dev -- vm exec "odin run tool/test -- pseudo_terminal"` from odin_utilities). Passes 3 times in a row.
- Process groups and signals other than HUP/KILL at close, Windows job objects (grandchildren live on after a close).
