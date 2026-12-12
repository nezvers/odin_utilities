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

JOBS_MAX :: 32
JOB_WAIT :: 10 * time.Second
JOB_OUTPUT_MAX :: 16 * 1024                              // of what a program writes, the rest is dropped

JobKind :: enum {
    IF,
    RUN,
    PIPE,                                                // of `pipe-pane` and `copy-pipe`: nothing comes of it
}

// A program of `if-shell` or `run-shell` and what is to be done when it ends. The strings are the server's.
Job :: struct {
    active: bool,
    kind: JobKind,
    process: JobProcess,
    path: string,                                        // the file it writes to (PIPE: the one it reads, "" for a pipe)
    line: string,                                        // as it was given to the shell
    then_text: string,                                   // IF: the commands for a program that ends with 0
    else_text: string,                                   // IF: for the others
    slot: int,                                           // the client that sees what comes of it,
    attached: bool,                                      // when one asked
    session_id: int,                                     // -1: none
    background: bool,                                    // RUN: `-b`
}

// Starts `line` with the folder and environment a command of `c` has, writing to a new file at `path` (temp memory). With `discard` what it writes goes
// nowhere (`path` is ""). `input`: what it reads, nil: nothing.
@(private)
JobStart :: proc(c: ^CommandContext, p: ^JobProcess, line: string, folder: string, errors_too: bool, input: ^os.File = nil, discard: bool = false) -> (path: string, ok: bool) {
    s: ^Session = c.session
    server: ^Server = c.server if c.server != nil else (s.server if s != nil else nil)
    start: PaneStart = SpawnStart(c, server, s, &s.environment if s != nil else nil, folder, nil)
    file: ^os.File
    defer if file != nil {
        os.close(file)
    }
    if !discard {
        directory, directory_error := os.temp_dir(context.temp_allocator)
        if directory_error != nil {
            return
        }
        error: os.Error
        file, error = os.create_temp_file(directory, "mux-job-*")
        if error != nil {
            return
        }
        path = strings.clone(os.name(file), context.temp_allocator)
    }
    if !JobProcessStart(p, line, start.folder, start.environment, input, file, errors_too) {
        if path != "" {
            os.remove(path)
        }
        return "", false
    }
    return path, true
}

// What the program wrote, without the carriage returns of Windows and the last line ends. Removes the file. Temp memory.
@(private)
JobOutput :: proc(path: string) -> string {
    defer os.remove(path)
    text, _ := strings.remove_all(JobRead(path), "\r", context.temp_allocator)
    return strings.trim_right(text, "\n")
}

// The file of a program as it is, `JOB_OUTPUT_MAX` of it. Temp memory.
@(private)
JobRead :: proc(path: string) -> string {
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
    return string(buffer[:count])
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
JobStartBeside :: proc(c: ^CommandContext, server: ^Server, job: Job, folder: string, errors_too: bool, input: ^os.File = nil) -> bool {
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
    path, ok := JobStart(c, &p, job.line, folder, errors_too, input, job.kind == .PIPE)
    if !ok {
        c.message = fmt.tprintf("failed to run command: %s", job.line)
        return false
    }
    place^ = job
    place.active, place.process = true, p
    place.path = strings.clone(job.path if job.kind == .PIPE else path, server.allocator)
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
        job, code, ok = place, status, true
        if place.kind == .PIPE {
            os.remove(place.path)
        } else {
            output = JobOutput(place.path)
        }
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
        c.message, c.shell_output = RunMessage(job.line, code, output), !job.background
    case .PIPE:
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

// Stops the programs that still run. Those that were given something to read get a moment to finish it (the pipes of the panes are closed by now).
JobsDestroy :: proc(sv: ^Server) {
    began: time.Tick = time.tick_now()
    for &job in sv.jobs {
        if job.active {
            for job.kind == .PIPE && job.process != {} && time.tick_since(began) < time.Second {
                if ended, _ := JobProcessEnded(&job.process); !ended {
                    time.sleep(2 * time.Millisecond)
                }
            }
            JobProcessKill(&job.process)
            os.remove(job.path)
            JobDestroy(sv, &job)
        }
    }
}

// ---- `#()` of formats ---------------------------------------------------------------------------------------------------------------------------------

// tmux's `format_job_get`: a program runs beside the server and the format shows the last line it printed, which stays while it runs again. It runs when a format
// that names it is expanded and it did not for `status-interval` seconds (the status line asks for it at that pace). tmux's runs again at most once a second.

FORMAT_JOBS_MAX :: 32
FORMAT_JOB_LINE_MAX :: 1024

FormatJob :: struct {
    command: string,                                     // as the shell gets it, "": a free place
    process: JobProcess,
    running: bool,
    path: string,                                        // the file it writes to, while it runs
    output: string,                                      // the last line it printed
    started: i64,                                        // seconds since 1970
    looked: i64,                                         // when the file of a running one was read last
    used: i64,                                           // when a format asked: the place used longest ago goes first
}

// What `#(command)` shows now in a format of `s`; starts the program when it is time. Temp memory.
FormatJobText :: proc(s: ^Session, command: string) -> string {
    sv: ^Server = s.server
    place: ^FormatJob
    for &job in sv.format_jobs {
        if job.command == command {
            place = &job
            break
        }
        if place == nil || (place.command != "" && (job.command == "" || job.used < place.used)) {
            place = &job
        }
    }
    now: i64 = Now()
    if place.command != command {
        FormatJobFree(sv, place)
        place.command = strings.clone(command, sv.allocator)
    }
    place.used = now
    interval: int = OptionNumber(&s.options, "status-interval")
    if !place.running && (place.started == 0 || (interval > 0 && now - place.started >= i64(interval))) {
        c: CommandContext = {server = sv, session = s}
        path, ok := JobStart(&c, &place.process, command, "", false)
        place.started, place.running = now, ok
        if ok {
            place.path = strings.clone(path, sv.allocator)
        } else {
            FormatJobSet(sv, place, fmt.tprintf("<'%s' didn't start>", command))
        }
    }
    if place.running && place.output == "" && now - place.started > 1 {
        return fmt.tprintf("<'%s' not ready>", command)
    }
    return strings.clone(place.output, context.temp_allocator)
}

// True when the text is another one than before.
@(private)
FormatJobSet :: proc(sv: ^Server, job: ^FormatJob, text: string) -> bool {
    if job.output == text {
        return false
    }
    delete(job.output, sv.allocator)
    job.output = strings.clone(text, sv.allocator)
    return true
}

// The last line of what a program wrote.
@(private)
LastLine :: proc(text: string) -> string {
    line: string = text[strings.last_index_byte(text, '\n') + 1:]
    return line[:min(len(line), FORMAT_JOB_LINE_MAX)]
}

// Takes what the programs of `#()` printed: the ones that ended, and the newest line of the ones that go on. True when a format shows something else now.
FormatJobsPump :: proc(sv: ^Server) -> (changed: bool) {
    for &job in sv.format_jobs {
        if !job.running {
            continue
        }
        if ended, _ := JobProcessEnded(&job.process); ended {
            job.running = false
            changed = FormatJobSet(sv, &job, LastLine(JobOutput(job.path))) || changed
            delete(job.path, sv.allocator)
            job.path = ""
        } else if now := Now(); now > job.looked {
            job.looked = now
            // only whole lines: the program may be in the middle of one
            text: string = JobRead(job.path)
            if end := strings.last_index_byte(text, '\n'); end >= 0 {
                whole, _ := strings.remove_all(text[:end], "\r", context.temp_allocator)
                changed = FormatJobSet(sv, &job, LastLine(whole)) || changed
            }
        }
    }
    return
}

@(private)
FormatJobFree :: proc(sv: ^Server, job: ^FormatJob) {
    if job.running {
        JobProcessKill(&job.process)
        os.remove(job.path)
    }
    delete(job.command, sv.allocator)
    delete(job.path, sv.allocator)
    delete(job.output, sv.allocator)
    job^ = {}
}

FormatJobsDestroy :: proc(sv: ^Server) {
    for &job in sv.format_jobs {
        FormatJobFree(sv, &job)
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
        return JobStartBeside(c, server, {kind = .RUN, line = line, background = a.present['b']}, folder, a.present['E'])
    }
    code, output, late, started := JobRunNow(c, line, folder, a.present['E'])
    if !started || late {
        c.message = fmt.tprintf("'%s' took too long (use -b)", line) if late else fmt.tprintf("failed to run command: %s", line)
        return false
    }
    c.message, c.shell_output = RunMessage(line, code, output), true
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

@(test)
FormatJobTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
        lines: string = "echo first& echo second (2)"
        nested: string = "echo #(echo no)"
        goes_on: string = "echo early& ping -n 20 127.0.0.1 >nul"
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
        lines: string = "echo first; echo 'second (2)'"
        nested: string = "echo '#(echo no)'"
        goes_on: string = "echo early; sleep 20"
    }
    s: Session
    testing.expect(t, SessionInit(&s, 40, 5, command, 10, context.allocator))
    defer SessionDestroy(&s)

    // nothing until the program has printed; then its last line, with the formats and styles in it
    Wait :: proc(s: ^Session, template: string, wanted: string) -> string {
        started: time.Time = time.now()
        shown: string
        for time.since(started) < 10 * time.Second {
            FormatJobsPump(s.server)
            shown = FormatExpand({s, s.current, -1}, template)
            if shown == wanted {
                break
            }
            time.sleep(5 * time.Millisecond)
        }
        return shown
    }
    template: string = strings.concatenate({"[#(", lines, ")]"}, context.temp_allocator)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, template), "[]")
    testing.expect_value(t, Wait(&s, template, "[second (2)]"), "[second (2)]")

    // what a program printed starts no other program
    template = strings.concatenate({"<#(", nested, ")>"}, context.temp_allocator)
    FormatExpand({&s, s.current, -1}, template)
    started: time.Time = time.now()
    for time.since(started) < 10 * time.Second && FormatExpand({&s, s.current, -1}, template) == "<>" {
        FormatJobsPump(s.server)
        time.sleep(5 * time.Millisecond)
    }
    used: int
    for job in s.server.format_jobs {
        used += 1 if job.command != "" else 0
    }
    testing.expect_value(t, used, 2)

    // a program that goes on shows its newest line
    template = strings.concatenate({"#(", goes_on, ")"}, context.temp_allocator)
    testing.expect_value(t, Wait(&s, template, "early"), "early")

    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "a #(open"), "a ")
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "a ##(not one)"), "a #(not one)")
}
