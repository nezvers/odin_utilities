package mux

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// `if-shell` and `run-shell` (tmux's `cmd-if-shell.c`, `cmd-run-shell.c`). The shell is `cmd.exe` on Windows and `/bin/sh` elsewhere.
//
// tmux holds the commands behind one of these until its program ends, and goes on serving. The server here is one thread, so a job runs beside it only when
// nothing waits for it: with `-b`, or when it is the last command a client's key or prompt ran. Else the server waits (a configuration file, a command typed in
// a shell), at most `JOB_WAIT`: a program that talks to this server in that time would wait for itself.

JOBS_MAX :: 16
JOB_WAIT :: 10 * time.Second
JOB_OUTPUT_MAX :: 16 * 1024                              // of what a program writes, the rest is dropped

JobKind :: enum {
    IF,
    RUN,
}

// A program of `if-shell` or `run-shell` and what is to be done when it ends. The strings are the server's.
Job :: struct {
    active: bool,
    kind: JobKind,
    process: JobProcess,
    path: string,                                        // the file it writes to
    line: string,                                        // as it was given to the shell
    then_text: string,                                   // IF: the commands for a program that ends with 0
    else_text: string,                                   // IF: for the others
    slot: int,                                           // the client that sees what comes of it,
    attached: bool,                                      // when one asked
    session_id: int,                                     // -1: none
}

// Starts `line` with the folder and environment a command of `c` has, writing to a new file at `path` (temp memory).
@(private)
JobStart :: proc(c: ^CommandContext, p: ^JobProcess, line: string, folder: string, errors_too: bool) -> (path: string, ok: bool) {
    s: ^Session = c.session
    server: ^Server = c.server if c.server != nil else (s.server if s != nil else nil)
    start: PaneStart = SpawnStart(c, server, s, &s.environment if s != nil else nil, folder, nil)
    directory, directory_error := os.temp_dir(context.temp_allocator)
    if directory_error != nil {
        return
    }
    file, error := os.create_temp_file(directory, "mux-job-*")
    if error != nil {
        return
    }
    defer os.close(file)
    path = strings.clone(os.name(file), context.temp_allocator)
    if !JobProcessStart(p, line, start.folder, start.environment, file, errors_too) {
        os.remove(path)
        return "", false
    }
    return path, true
}

// What the program wrote, without the carriage returns of Windows and the last line ends. Removes the file. Temp memory.
@(private)
JobOutput :: proc(path: string) -> string {
    defer os.remove(path)
    file, error := os.open(path)
    if error != nil {
        return ""
    }
    defer os.close(file)
    buffer: []byte = make([]byte, JOB_OUTPUT_MAX, context.temp_allocator)
    count: int
    for count < len(buffer) {
        read, read_error := os.read(file, buffer[count:])
        count += max(read, 0)
        if read <= 0 || read_error != nil {
            break
        }
    }
    text, _ := strings.remove_all(string(buffer[:count]), "\r", context.temp_allocator)
    return strings.trim_right(text, "\n")
}

// Runs `line` and waits for it. `late`: it took longer than `JOB_WAIT` and was stopped.
@(private)
JobRunNow :: proc(c: ^CommandContext, line: string, folder: string, errors_too: bool) -> (code: int, output: string, late: bool, ok: bool) {
    p: JobProcess
    path, started := JobStart(c, &p, line, folder, errors_too)
    if !started {
        return
    }
    began: time.Tick = time.tick_now()
    for {
        ended, status := JobProcessEnded(&p)
        if ended {
            code = status
            break
        }
        if time.tick_since(began) > JOB_WAIT {
            JobProcessKill(&p)
            late = true
            break
        }
        time.sleep(2 * time.Millisecond)
    }
    return code, JobOutput(path), late, true
}

// Takes a free place of the server and starts the program there. False when there is none, or it does not start (`message` says).
@(private)
JobStartBeside :: proc(c: ^CommandContext, server: ^Server, job: Job, folder: string, errors_too: bool) -> bool {
    place: ^Job
    for &other in server.jobs {
        if !other.active {
            place = &other
            break
        }
    }
    if place == nil {
        c.message = "too many jobs"
        return false
    }
    p: JobProcess
    path, ok := JobStart(c, &p, job.line, folder, errors_too)
    if !ok {
        c.message = fmt.tprintf("failed to run command: %s", job.line)
        return false
    }
    place^ = job
    place.active, place.process = true, p
    place.path = strings.clone(path, server.allocator)
    place.line = strings.clone(job.line, server.allocator)
    place.then_text = strings.clone(job.then_text, server.allocator)
    place.else_text = strings.clone(job.else_text, server.allocator)
    place.slot, place.attached = c.slot, c.attached
    place.session_id = c.session.id if c.session != nil else -1
    return true
}

// The next program that ended, taken from the server: run what it was for with `JobComplete`, then `JobDestroy`. `output` is temp memory.
ServerJobEnded :: proc(sv: ^Server) -> (job: Job, code: int, output: string, ok: bool) {
    for &place in sv.jobs {
        if !place.active {
            continue
        }
        ended, status := JobProcessEnded(&place.process)
        if !ended {
            continue
        }
        job, code, output, ok = place, status, JobOutput(place.path), true
        place = {}
        return
    }
    return
}

// Does what a job that ended was for, as a command of `c`. False when a command failed (`message` says why).
JobComplete :: proc(c: ^CommandContext, job: Job, code: int, output: string) -> bool {
    switch job.kind {
    case .IF:
        text: string = job.then_text if code == 0 else job.else_text
        // the text is the job's, which goes after this: the commands may keep words of it
        return text == "" || CommandRunText(c, strings.clone(text, context.temp_allocator))
    case .RUN:
        c.message = RunMessage(job.line, code, output)
    }
    return true
}

JobDestroy :: proc(sv: ^Server, job: ^Job) {
    delete(job.path, sv.allocator)
    delete(job.line, sv.allocator)
    delete(job.then_text, sv.allocator)
    delete(job.else_text, sv.allocator)
    job^ = {}
}

// Stops the programs that still run.
JobsDestroy :: proc(sv: ^Server) {
    for &job in sv.jobs {
        if job.active {
            JobProcessKill(&job.process)
            os.remove(job.path)
            JobDestroy(sv, &job)
        }
    }
}

// What `run-shell` says: what the program wrote, and how it ended when not with 0. Temp memory.
@(private)
RunMessage :: proc(line: string, code: int, output: string) -> string {
    if code == 0 {
        return output
    }
    returned: string = fmt.tprintf("'%s' returned %d", line, code)
    return returned if output == "" else strings.concatenate({output, "\n", returned}, context.temp_allocator)
}

// The format context of `-t` (else the active pane), and the server a job of `c` can run beside. `ok` false: the target is not there (`message` says).
@(private)
JobTarget :: proc(c: ^CommandContext, a: ^Arguments) -> (ctx: FormatContext, server: ^Server, ok: bool) {
    server = c.server if c.server != nil else (c.session.server if c.session != nil else nil)
    pane: int = -1
    if c.window != nil && (a.present['t'] || c.session != nil) {
        pane = TargetPane(c, a) or_return
    }
    return {c.session, c.window, pane}, server, true
}

// A job runs beside the server when nothing is waiting for it.
@(private)
JobBeside :: proc(c: ^CommandContext, a: ^Arguments, server: ^Server) -> bool {
    return server != nil && (a.present['b'] || (c.attached && !c.outside && !c.more))
}

// `if-shell [-bF] [-t target] shell-command command [command]`
@(private)
CmdIfShell :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("bFt:", args)
    if !ok || len(a.positional) < 2 || len(a.positional) > 3 {
        c.message = reason if !ok else "usage: if-shell [-bF] [-t target-pane] shell-command command [command]"
        return false
    }
    ctx, server, found := JobTarget(c, &a)
    if !found {
        return false
    }
    line: string = FormatExpand(ctx, a.positional[0])
    then_text: string = a.positional[1]
    else_text: string = a.positional[2] if len(a.positional) == 3 else ""
    truth: bool
    if a.present['F'] {
        truth = line != "" && line[0] != '0'             // as tmux: the first character decides
    } else if JobBeside(c, &a, server) {
        return JobStartBeside(c, server, {kind = .IF, line = line, then_text = then_text, else_text = else_text}, "", false)
    } else {
        code, _, late, started := JobRunNow(c, line, "", false)
        if !started || late {
            c.message = fmt.tprintf("'%s' took too long (use -b)", line) if late else fmt.tprintf("failed to run command: %s", line)
            return false
        }
        truth = code == 0
    }
    text: string = then_text if truth else else_text
    return text == "" || CommandRunText(c, text)
}

// `run-shell [-bCE] [-c folder] [-t target] [command]`
@(private)
CmdRunShell :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("bCEc:t:", args)
    if !ok || len(a.positional) > 1 {
        c.message = reason if !ok else "usage: run-shell [-bCE] [-c start-directory] [-t target-pane] [shell-command]"
        return false
    }
    if len(a.positional) == 0 {
        return true
    }
    if a.present['C'] {
        return CommandRunText(c, a.positional[0])
    }
    ctx, server, found := JobTarget(c, &a)
    if !found {
        return false
    }
    line: string = FormatExpand(ctx, a.positional[0])
    folder: string = FormatExpand(ctx, a.value['c']) if a.present['c'] else ""
    if JobBeside(c, &a, server) {
        return JobStartBeside(c, server, {kind = .RUN, line = line}, folder, a.present['E'])
    }
    code, output, late, started := JobRunNow(c, line, folder, a.present['E'])
    if !started || late {
        c.message = fmt.tprintf("'%s' took too long (use -b)", line) if late else fmt.tprintf("failed to run command: %s", line)
        return false
    }
    c.message = RunMessage(line, code, output)
    // a shell that asked gets the failure as the status of `mux`; elsewhere the commands behind go on, as in tmux
    return code == 0 || !c.outside
}

@(test)
JobTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
        fails: string = "exit 3"
        variable: string = "echo %JOB_TEST%"
        quoted: string = `echo "a b"`
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
        fails: string = "exit 3"
        variable: string = "echo $JOB_TEST"
        quoted: string = `echo '"a b"'`
    }
    s: Session
    testing.expect(t, SessionInit(&s, 40, 5, command, 10, context.allocator))
    defer SessionDestroy(&s)
    defer JobsDestroy(s.server)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    Run :: proc(t: ^testing.T, c: ^CommandContext, words: ..string, loc := #caller_location) -> bool {
        c.message = ""
        return CommandRun(c, words)
    }

    // the answer, how it ended, and the quoting of the shell
    testing.expect(t, Run(t, &c, "run-shell", quoted), c.message)
    testing.expect_value(t, c.message, `"a b"`)
    testing.expect(t, Run(t, &c, "run", fails), c.message)
    testing.expect_value(t, c.message, fmt.tprintf("'%s' returned 3", fails))
    testing.expect(t, Run(t, &c, "set-environment", "JOB_TEST", "from-session"), c.message)
    testing.expect(t, Run(t, &c, "run-shell", variable), c.message)
    testing.expect_value(t, c.message, "from-session")

    // the condition chooses the commands; `-F` is a format, no program
    testing.expect(t, Run(t, &c, "if-shell", "exit 0", "set -g @a yes", "set -g @a no"), c.message)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{@a}"), "yes")
    testing.expect(t, Run(t, &c, "if-shell", fails, "set -g @a again", "set -g @a no"), c.message)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{@a}"), "no")
    testing.expect(t, Run(t, &c, "if", "-F", "#{==:#{session_name},0}", "set -g @a format"), c.message)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{@a}"), "format")
    testing.expect(t, Run(t, &c, "if-shell", "-F", "0", "set -g @a no"), c.message)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{@a}"), "format")

    // `-b` runs beside the server and does the commands when it ends
    testing.expect(t, Run(t, &c, "if-shell", "-b", "exit 0", "set -g @a later"), c.message)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{@a}"), "format")
    testing.expect(t, Run(t, &c, "run-shell", "-b", "echo beside"), c.message)
    done: int
    answer: string
    started: time.Time = time.now()
    for done < 2 && time.since(started) < 10 * time.Second {
        job, code, output, ok := ServerJobEnded(s.server)
        if !ok {
            time.sleep(2 * time.Millisecond)
            continue
        }
        c.message = ""
        testing.expect(t, JobComplete(&c, job, code, output), c.message)
        if job.kind == .RUN {
            answer = strings.clone(c.message, context.temp_allocator)
        }
        JobDestroy(s.server, &job)
        done += 1
    }
    testing.expect_value(t, done, 2)
    testing.expect_value(t, answer, "beside")
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{@a}"), "later")

    // a client's last command is not waited for, one with commands behind it is
    c.attached, c.home = true, &s
    testing.expect(t, CommandRunText(&c, "run-shell 'echo one'"), c.message)
    testing.expect(t, s.server.jobs[0].active)
    testing.expect(t, CommandRunText(&c, "if-shell 'exit 0' 'set -g @a waited' ; set -g @b after"), c.message)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{@a} #{@b}"), "waited after")

    testing.expect(t, !Run(t, &c, "if-shell", "exit 0"))
}
