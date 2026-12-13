# pseudo_terminal

## Build and run

Run from this folder (`cd terminal_multiplexer/pseudo_terminal`). It is the multiplexer's own package and does not depend on it.

```sh
odin test . -strict-style -vet
odin check . -no-entry-point -strict-style -vet
odin run tool/ptyrun -- -t 5 -- cmd /c "echo hello"     # runs a program in a pty, plays its output through `virtual_terminal`, prints the screen
```

A pseudo terminal: a program runs as if it had a terminal and this program reads what it shows and writes its keys. POSIX uses `posix_openpt` and `fork`, Windows uses ConPTY. The other half of `virtual_terminal` (`vt.VtWrite` takes what `PtyRead` returns) for the terminal multiplexer around it (plan: `terminal_ui/docs/MULTIPLEXER.md`).

```odin
import pty "odin_utilities/terminal_multiplexer/pseudo_terminal"

p: pty.Pty
pty.PtyOpen(&p, {command = {"git", "status"}, columns = 80, rows = 24})    // no command: the shell (`shell` names another), or `line = "cd src && make"` for it to run
buffer: [4096]byte
for {
    count, status := pty.PtyRead(&p, buffer[:])      // never blocks
    if count > 0 { /* vt.VtWrite(&emulator, buffer[:count]) */ continue }
    if status == .CLOSED { break }
    pty.PtyWait(&p, 20)                              // sleeps until there is output
}
pty.PtyWrite(&p, {'l', 's', '\r'})                   // keys
pty.PtyResize(&p, 100, 30)
alive, code := pty.PtyAlive(&p)
pty.PtyClose(&p)
```

`TERM` is `xterm-256color` unless the environment of the config sets it. `environment` changes what the program gets from yours: `"NAME=value"` sets, `"NAME"` removes. `PtyFolder` is the folder the program is in now (Linux only).
