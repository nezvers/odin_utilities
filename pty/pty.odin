package pty

import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// A pseudo terminal: a program runs on one end as if it had a terminal, the other end is read and written by this program. POSIX uses
// `posix_openpt` and `fork`, Windows uses ConPTY (`CreatePseudoConsole`). It is the other half of `vt`: the bytes read here are what `vt.VtWrite` takes, and
// the keys of a user (`tui` events turned into bytes) and the replies of `vt` are written here.
//
// Nothing is read by itself: `PtyRead` never blocks, so one thread can serve many panes (`PtyWait` sleeps until one has output). The memory of the
// handles is in the `Pty`; `PtyOpen` makes temporary strings (the command line), nothing else is allocated.

PtyConfig :: struct {
    command: []string,                                   // the program and its arguments; empty: `line`, else the shell (`$SHELL` or /bin/sh, `%COMSPEC%` or cmd.exe)
    line: string,                                        // used when `command` is empty: a line the shell runs (`$SHELL -c line`, `cmd /d /s /c "line"`)
    shell: string,                                       // "": `DefaultShell()`
    columns: int,
    rows: int,
    folder: string,                                      // the working folder; "" is this program's
    environment: []string,                               // changes to the environment the program gets from this one: "NAME=value" sets, "NAME" removes (TERM is set to xterm-256color unless given)
}

// What a read found.
PtyRead_Status :: enum u8 {
    DATA,                                                // some bytes
    EMPTY,                                               // nothing now, the program is still there
    CLOSED,                                              // the program is gone and everything it wrote was read
}

PTY_COLUMNS_MAX :: 1024

// Opens a pseudo terminal of the size and starts the program in it. False when anything failed (no such program, no more terminals).
PtyOpen :: proc(p: ^Pty, config: PtyConfig) -> bool {
    p^ = {}
    cfg: PtyConfig = config
    cfg.columns = clamp(cfg.columns, 1, PTY_COLUMNS_MAX)
    cfg.rows = clamp(cfg.rows, 1, PTY_COLUMNS_MAX)
    p.columns, p.rows = cfg.columns, cfg.rows
    return NativeOpen(p, cfg)
}

// Reads what the program wrote, up to the size of `buffer`.
PtyRead :: proc(p: ^Pty, buffer: []byte) -> (count: int, status: PtyRead_Status) {
    return NativeRead(p, buffer)
}

// Writes bytes to the program's input (keys, pasted text, the answers of the emulator). False when the program is gone.
PtyWrite :: proc(p: ^Pty, data: []byte) -> bool {
    return NativeWrite(p, data)
}

// The terminal got another size: the program is told (SIGWINCH on POSIX).
PtyResize :: proc(p: ^Pty, columns: int, rows: int) -> bool {
    c, r: int = clamp(columns, 1, PTY_COLUMNS_MAX), clamp(rows, 1, PTY_COLUMNS_MAX)
    if !NativeResize(p, c, r) {
        return false
    }
    p.columns, p.rows = c, r
    return true
}

// Waits up to `milliseconds` until the pseudo terminal has output or the program ended. True when a read would find something (or `CLOSED`).
PtyWait :: proc(p: ^Pty, milliseconds: int) -> bool {
    return NativeWait(p, milliseconds)
}

// Is the program still running? When it is not, `exit_code` is its exit code (on POSIX 128 + the signal when a signal ended it).
PtyAlive :: proc(p: ^Pty) -> (alive: bool, exit_code: int) {
    return NativeAlive(p)
}

// Ends the program (it gets a hang up, then is killed when it does not go) and releases everything.
PtyClose :: proc(p: ^Pty) {
    NativeClose(p)
    p^ = {}
}

@(private)
ShellOf :: proc(config: PtyConfig) -> string {
    return config.shell if config.shell != "" else DefaultShell()
}

// The command to run: the given one or the shell.
@(private)
PtyCommand :: proc(config: PtyConfig) -> []string {
    if len(config.command) > 0 {
        return config.command
    }
    command: []string = make([]string, 3 if config.line != "" else 1, context.temp_allocator)
    command[0] = ShellOf(config)
    if config.line != "" {
        command[1], command[2] = "-c", config.line
    }
    return command
}

// Reads until the program is gone (or the time is up); everything it wrote.
@(private)
ReadAll :: proc(p: ^Pty, until: string = "", limit: time.Duration = 10 * time.Second) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    buffer: [1024]byte
    started: time.Time = time.now()
    for time.since(started) < limit {
        count, status := PtyRead(p, buffer[:])
        if count > 0 {
            strings.write_bytes(&builder, buffer[:count])
            if until != "" && strings.contains(strings.to_string(builder), until) {
                break
            }
            continue
        }
        if status == .CLOSED {
            break
        }
        PtyWait(p, 20)
    }
    return strings.to_string(builder)
}

// The folder the program is in now (temp memory): the one of the job in the foreground of its terminal, like a shell's current directory. Only where the system
// tells (Linux); false elsewhere.
PtyFolder :: proc(p: ^Pty) -> (folder: string, ok: bool) {
    return NativeFolder(p)
}

@(test)
PtyEnvironmentTest :: proc(t: ^testing.T) {
    testing.expect(t, os.set_env("PTY_TEST_GONE", "here") == nil)
    testing.expect(t, os.set_env("PTY_TEST_OVER", "old") == nil)
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "echo [%PTY_TEST_GONE%] [%PTY_TEST_OVER%]"}
        gone: string = "[%PTY_TEST_GONE%] [new]"
    } else {
        command: []string = {"/bin/sh", "-c", "echo [$PTY_TEST_GONE] [$PTY_TEST_OVER]"}
        gone: string = "[] [new]"
    }
    p: Pty
    testing.expect(t, PtyOpen(&p, {command = command, columns = 80, rows = 24, environment = {"PTY_TEST_GONE", "PTY_TEST_OVER=new"}}))
    defer PtyClose(&p)
    text: string = ReadAll(&p, gone)
    testing.expect(t, strings.contains(text, gone), text)
}

// A line is the shell's to read: operators and quotes in it mean what they mean when typed.
@(test)
PtyLineTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        // conhost redraws a moment after a write: the ping keeps the program there until it did
        line: string = `echo "a b"&& echo second&& ping -n 2 127.0.0.1 >nul`
        first: string = `"a b"`
    } else {
        line: string = `echo "a  b" && echo second`
        first: string = "a  b"
    }
    p: Pty
    testing.expect(t, PtyOpen(&p, {line = line, columns = 80, rows = 24}))
    defer PtyClose(&p)
    text: string = ReadAll(&p, "second")
    testing.expect(t, strings.contains(text, first) && strings.contains(text, "second"), text)
}

@(test)
PtyOutputTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "echo hello pty & exit 3"}
    } else {
        command: []string = {"/bin/sh", "-c", "echo hello pty; exit 3"}
    }
    p: Pty
    testing.expect(t, PtyOpen(&p, {command = command, columns = 80, rows = 24}))
    text: string = ReadAll(&p)
    testing.expect(t, strings.contains(text, "hello pty"))
    for _ in 0 ..< 200 {
        if alive, _ := PtyAlive(&p); !alive {
            break
        }
        time.sleep(10 * time.Millisecond)
    }
    alive, code := PtyAlive(&p)
    testing.expect(t, !alive)
    testing.expect_value(t, code, 3)
    PtyClose(&p)
}

@(test)
PtyInputTest :: proc(t: ^testing.T) {
    // a program that reads the keys: what is typed comes back (the terminal echoes it), the size is the one asked for
    when ODIN_OS == .Windows {
        command: []string = {"cmd"}
    } else {
        command: []string = {"/bin/sh", "-c", "read line; echo got:$line; stty size"}
    }
    p: Pty
    testing.expect(t, PtyOpen(&p, {command = command, columns = 100, rows = 30}))
    testing.expect(t, PtyWrite(&p, transmute([]byte)string("typed words\r")))
    text: string = ReadAll(&p, "typed words" if ODIN_OS == .Windows else "30 100")
    testing.expect(t, strings.contains(text, "typed words"), text)
    when ODIN_OS != .Windows {
        testing.expect(t, strings.contains(text, "got:typed words"), text)
        testing.expect(t, strings.contains(text, "30 100"), text)
    }
    testing.expect(t, PtyResize(&p, 60, 20))
    testing.expect_value(t, p.columns, 60)
    PtyClose(&p)                                         // a program that still runs is ended
    alive, _ := PtyAlive(&p)
    testing.expect(t, !alive)
}

@(test)
PtyMissingProgramTest :: proc(t: ^testing.T) {
    p: Pty
    opened: bool = PtyOpen(&p, {command = {"no_such_program_for_pty_test"}, columns = 80, rows = 24})
    if opened {
        // POSIX forks first: the child reports a missing program as exit code 127
        for _ in 0 ..< 200 {
            if alive, _ := PtyAlive(&p); !alive {
                break
            }
            time.sleep(10 * time.Millisecond)
        }
        alive, code := PtyAlive(&p)
        testing.expect(t, !alive)
        testing.expect_value(t, code, 127)
        PtyClose(&p)
    }
}
