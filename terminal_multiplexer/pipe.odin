package mux

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import vt_lib "../virtual_terminal"

// `pipe-pane` (tmux's `cmd-pipe-pane.c`): what the program of a pane writes goes to the input of another program too. The server is one thread, so the
// writing never waits: what the other program has not taken yet is held here, and what does not fit is dropped (tmux's buffer has no limit).

PIPE_WAITING_MAX :: 256 * 1024
@(private = "file")
CLOSE_WAIT :: 200 * time.Millisecond                     // for what is still held when the pipe is closed

PanePipe :: struct {
    to: ^os.File,                                        // the input of the program, written without waiting (pipe_windows.odin, pipe_posix.odin)
    start, count: int,                                   // what waits in `bytes`
    bytes: [PIPE_WAITING_MAX]byte,
}

// What the pane's program wrote, for the pipe if there is one.
@(private)
PanePipeAdd :: proc(p: ^Pane, data: []byte) {
    pipe: ^PanePipe = p.pipe
    if pipe == nil {
        return
    }
    if pipe.start + pipe.count + len(data) > len(pipe.bytes) {
        copy(pipe.bytes[:], pipe.bytes[pipe.start:pipe.start + pipe.count])
        pipe.start = 0
    }
    pipe.count += copy(pipe.bytes[pipe.start + pipe.count:], data)
    PanePipeFlush(p)
}

// Writes what the other program takes now. One that ended closes the pipe.
@(private)
PanePipeFlush :: proc(p: ^Pane) {
    pipe: ^PanePipe = p.pipe
    for pipe != nil && pipe.count > 0 {
        written, ok := PipeWrite(pipe.to, pipe.bytes[pipe.start:pipe.start + min(pipe.count, 4096)])
        if !ok {
            pipe.count = 0
            PanePipeClose(p)
            return
        }
        if written == 0 {
            return
        }
        pipe.start, pipe.count = pipe.start + written, pipe.count - written
    }
    if pipe != nil {
        pipe.start = 0
    }
}

// The program on the other side reads the end of its input.
@(private)
PanePipeClose :: proc(p: ^Pane) {
    if p.pipe == nil {
        return
    }
    began: time.Tick = time.tick_now()
    for p.pipe != nil && p.pipe.count > 0 && time.tick_since(began) < CLOSE_WAIT {
        PanePipeFlush(p)
        time.sleep(time.Millisecond)
    }
    if p.pipe == nil {
        return                                           // the flush found the other side gone
    }
    os.close(p.pipe.to)
    free(p.pipe, p.allocator)
    p.pipe = nil
}

// `pipe-pane [-IOo] [-t target] [command]`: the pipe the pane has is closed; with a command a new one is opened, with `-o` only when there was none (so that
// one key switches a log on and off). Reading what the command writes into the pane (`-I`) is not here.
@(private)
CmdPipePane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("IOot:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int = TargetPane(c, &a) or_return
    p: ^Pane = c.window.panes[index]
    if p.exited || p.dead {
        c.message = "target pane has exited"
        return false
    }
    had: bool = p.pipe != nil
    PanePipeClose(p)
    if len(a.positional) == 0 || a.positional[0] == "" || (had && a.present['o']) {
        return true
    }
    if a.present['I'] {
        c.message = "pipe-pane: -I is not supported"
        return false
    }
    line: string = FormatExpand({c.session, c.window, index}, a.positional[0])
    input, to, made := PipeMake()
    if !made {
        c.message = "pipe-pane: no pipe"
        return false
    }
    defer os.close(input)                                // the program has its own handle of it
    if !JobStartBeside(c, c.session.server, {kind = .PIPE, line = line}, "", false, input) {
        os.close(to)
        return false
    }
    p.pipe = new(PanePipe, p.allocator)
    p.pipe.to = to
    return true
}

// Starts `command` with `text` as its input (`copy-pipe`): through a file, which takes any length and is removed when the program ended.
@(private)
PipeText :: proc(c: ^CommandContext, command: string, text: string) -> bool {
    directory, directory_error := os.temp_dir(context.temp_allocator)
    if directory_error != nil {
        return false
    }
    file, error := os.create_temp_file(directory, "mux-pipe-*")
    if error != nil {
        c.message = "copy-pipe: no temporary file"
        return false
    }
    path: string = os.name(file)
    _, write_error := os.write(file, transmute([]byte)text)
    _, seek_error := os.seek(file, 0, .Start)
    started: bool = write_error == nil && seek_error == nil &&
        JobStartBeside(c, c.home.server, {kind = .PIPE, line = command, path = path}, "", false, file)
    if !started {
        path = strings.clone(path, context.temp_allocator)
    }
    os.close(file)
    if !started {
        os.remove(path)
    }
    return started
}

// The text of `path` once it has `want` in it, "" after a few seconds (temp memory).
@(private = "file")
Wait :: proc(sv: ^Server, path: string, want: string) -> string {
    began: time.Tick = time.tick_now()
    for time.tick_since(began) < 10 * time.Second {
        for {
            job, _, _ := ServerJobEnded(sv) or_break
            JobDestroy(sv, &job)
        }
        for i in 0 ..< sv.count {
            for window in sv.sessions[i].windows[:sv.sessions[i].count] {
                for pane in window.panes[:window.count] {
                    PanePump(pane)
                }
            }
        }
        data, _ := os.read_entire_file(path, context.temp_allocator)
        if strings.contains(string(data), want) {
            return string(data)
        }
        time.sleep(5 * time.Millisecond)
    }
    return ""
}

@(test)
PipeTest :: proc(t: ^testing.T) {
    // a program that copies its input to the file named behind it
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
        copier :: `findstr "^"`
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
        copier :: "cat"
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv, attached = true}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 40 -y 5"), c.message)
    p: ^Pane = WindowActive(sv.sessions[0].current)

    directory, _ := os.temp_dir(context.temp_allocator)
    piped: string = fmt.tprintf("%s/mux_pipe_test_%d.txt", directory, os.get_pid())
    copied: string = fmt.tprintf("%s/mux_copy_pipe_test_%d.txt", directory, os.get_pid())
    defer os.remove(piped)
    defer os.remove(copied)

    // `-o` opens one only when there is none
    open: string = fmt.tprintf(`pipe-pane -o '%s > "%s"'`, copier, piped)
    testing.expect(t, CommandRunText(&c, open), c.message)
    testing.expect_value(t, FormatExpand({sv.sessions[0], sv.sessions[0].current, 0}, "#{pane_pipe}"), "1")
    PanePipeAdd(p, transmute([]byte)string("first line\n"))
    testing.expect(t, CommandRunText(&c, open), c.message)
    testing.expect_value(t, FormatExpand({sv.sessions[0], sv.sessions[0].current, 0}, "#{pane_pipe}"), "0")
    testing.expect(t, strings.contains(Wait(&sv, piped, "first line"), "first line"))

    // `copy-pipe` copies and gives the text to a program, `pipe` only does the second
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[H\e[2Jalpha beta"))
    testing.expect(t, CommandRunText(&c, "set -w mode-keys vi ; copy-mode ; send-keys -X history-top ; send-keys -X begin-selection ; send-keys -X next-word-end"), c.message)
    testing.expect(t, CommandRunText(&c, fmt.tprintf(`send-keys -X copy-pipe-no-clear '%s > "%s"'`, copier, copied)), c.message)
    testing.expect_value(t, c.copied, "alpha")
    testing.expect(t, strings.contains(Wait(&sv, copied, "alpha"), "alpha"))
    // without a command of its own: `copy-command`. The first program may still hold the file (Windows: then it cannot be removed and the next `>` fails)
    began: time.Tick = time.tick_now()
    for slice.any_of_proc(sv.jobs[:], proc(job: Job) -> bool { return job.active }) && time.tick_since(began) < 10 * time.Second {
        for {
            job, _, _ := ServerJobEnded(&sv) or_break
            JobDestroy(&sv, &job)
        }
        time.sleep(5 * time.Millisecond)
    }
    os.remove(copied)
    c.copied = ""
    testing.expect(t, CommandRunText(&c, fmt.tprintf(`set -s copy-command '%s > "%s"' ; send-keys -X next-word-end ; send-keys -X pipe-and-cancel`, copier, copied)), c.message)
    testing.expect_value(t, c.copied, "")
    testing.expect(t, strings.contains(Wait(&sv, copied, "alpha beta"), "alpha beta"))

    // `load-buffer -` reads what the shell that ran it was given
    testing.expect(t, CommandReadsInput("load-buffer -b x -"))
    testing.expect(t, !CommandReadsInput("load-buffer -b x file ; show-buffer"))
    testing.expect(t, !CommandRunText(&c, "load-buffer -b typed -"))
    c.outside, c.input = true, "from outside\n"
    testing.expect(t, CommandRunText(&c, "load-buffer -b typed -"), c.message)
    testing.expect(t, CommandRunText(&c, "show-buffer -b typed"), c.message)
    testing.expect_value(t, c.message, "from outside\n")
}
