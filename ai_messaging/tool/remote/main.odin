package main

// Driving a device that gave you remote control through amsg, in single commands that print only what matters (made for agents, fine for people). The device runs
// `amsg <channel> --name <device> --headless --host --remote <name> ...`; this side keeps one amsg joined (`up`, in the background) and the other commands talk through it.
//
//   remote up                            joins and stays (run it in the background)
//   remote run [--lock L] '<command>'    the output of the command, exit code of the command; a long or multi line one is sent as a script (POSIX device)
//   remote job [--lock L] <name> '<command>'
//                                        starts it on the device and returns at once; its output goes to a log there
//   remote wait <name> [--for text] [--tail 20] [--timeout 540]
//                                        until the job ends (or the log has the text): prints the end of the log, exit code of the job, 124 still running
//   remote put <local> <remote>          a file to the device
//   remote get <remote> <local>          a file from the device
//   remote shot <local.png>              wakes the screen and takes a picture of it (Linux desktop: spectacle or grim)
//   remote who                           the jobs that run on the device, by agent, and who holds which lock
//   remote down                          leaves
//
// Several agents on one device (it trusts every member: `--remote all`): each joins under its own name, `--as NAME` (or AMSG_REMOTE_NAME=NAME) in front
// of the command. The device runs one command of each member at the same time, so they do not wait for each other; the name also keeps apart what
// this side keeps (`<config>.<name>.state`) and the jobs on the device (`jobs/<name>/`). Work that must have the device to itself takes a named lock
// (`--lock gpu` for timing on the GPU, `--lock display` for a window on the screen, `--lock device` for timing the whole machine): it waits until
// nobody else holds that lock, and the job's log says who it waits for. Without `--as` the name is the `name` of the config. A name that is taken on
// the device is refused (`up` ends and says so): the host would have made it `name2`.
//
//   --config FILE (or AMSG_REMOTE=FILE): lines `key = value`; `channel`, `password` and `device` (the member to drive) are needed, `name` (goblin), `derp` (a relay number),
//   `inbox` (the --dir of the device, for put), `timeout` (the --remote-timeout of the device, 60), `amsg` (the program here), `shell` (`sh`, the default, or `powershell`
//   for a Windows device). Keep it out of any repository: it has the password.
//
// With `shell = sh` (a POSIX device) `job`, `wait`, `get`, `shot` and long commands need a POSIX shell on the device; `get` and `shot` also a Linux device whose amsg got the
// password from AMSG_PASSWORD. With `shell = powershell` every command is PowerShell code (`run 'Get-Date'`, any length: sent encoded, or as a file in the device's remote
// folder when it is too long for one command, so the quoting of cmd never matters), `job` and `wait` run on PowerShell, `put` needs the `inbox` as a Windows path, `get` and `shot`
// (a screenshot of the desktop of the logged in user) use a second amsg that starts on the device with the password of the config.

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

COMMAND_MAX :: 400          // what amsg takes for one --run
CHUNK :: 300                // of a script's base64 in one command
STILL_RUNNING :: 124

Config :: struct {
    channel, password, device, name, derp, inbox, amsg: string,
    timeout: int,
    powershell: bool,       // the device is Windows: scripts are PowerShell
    state: string,          // folder of this session, beside the config file
    lock: string,           // the named lock the command runs under ("" = none)
}

NAME_MAX :: 20              // of `--as`: room for `_get` within amsg's 24 bytes

Event :: struct {
    event, text, name, from, path: string,
    transfer, size: int,
    ok, incoming: bool,
}

main :: proc() {
    arguments: [dynamic]string
    config_path: string = os.get_env("AMSG_REMOTE", context.allocator)
    as_name: string = os.get_env("AMSG_REMOTE_NAME", context.allocator)
    named: bool = as_name != ""
    for i := 1; i < len(os.args); i += 1 {
        if os.args[i] == "--config" && i + 1 < len(os.args) {
            i += 1
            config_path = os.args[i]
        } else if os.args[i] == "--as" && i + 1 < len(os.args) {
            i += 1
            as_name, named = os.args[i], true
        } else {
            append(&arguments, os.args[i])
        }
    }
    if len(arguments) == 0 { usage() }
    if config_path == "" { fail("no config: --config FILE or AMSG_REMOTE") }
    data, read_error := os.read_entire_file(config_path, context.allocator)
    if read_error != nil { fail("cannot read %s", config_path) }
    config, problem := parseConfig(string(data))
    if problem != "" { fail("%s: %s", config_path, problem) }
    if named {
        if !plainName(as_name) || len(as_name) > NAME_MAX { fail("--as takes a name of letters, digits, - and _, %d at most", NAME_MAX) }
        config.name = as_name
    }
    config.state = statePlace(config_path, config.name if named else "")

    rest: []string = arguments[1:]
    if len(rest) >= 2 && rest[0] == "--lock" && (arguments[0] == "run" || arguments[0] == "job") {
        if !plainName(rest[1]) { fail("--lock takes a name of letters, digits, - and _") }
        config.lock = rest[1]
        rest = rest[2:]
    }
    switch arguments[0] {
    case "up":
        os.exit(serve(&config))
    case "down":
        _ = os.write_entire_file(statePath(&config, "down"), "")
    case "run":
        if len(rest) != 1 { usage() }
        code, output := run(&config, lockedFor(&config, "run", rest[0]))
        if output != "" { fmt.println(output) }
        os.exit(code)
    case "who":
        if len(rest) != 0 { usage() }
        code, output := run(&config, whoScriptFor(&config))
        if output != "" { fmt.println(output) }
        os.exit(code)
    case "job":
        if len(rest) != 2 || !plainName(rest[0]) { usage() }
        code, output := run(&config, jobScriptFor(&config, rest[0], lockedFor(&config, rest[0], rest[1])))
        if code != 0 { fail("could not start: %s", output) }
        fmt.printfln("started %s", rest[0])
    case "wait":
        os.exit(wait(&config, rest))
    case "put":
        if len(rest) != 2 { usage() }
        put(&config, rest[0], rest[1])
    case "get":
        if len(rest) != 2 { usage() }
        get(&config, "", rest[0], rest[1])
    case "shot":
        if len(rest) != 1 { usage() }
        if config.powershell {
            get(&config, shotScriptPowerShell(), SHOT_PATH_POWERSHELL, rest[0])
            return
        }
        take: string = "kscreen-doctor --dpms on >/dev/null 2>&1; busctl --user call org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver SimulateUserActivity >/dev/null 2>&1; sleep 2; f=/tmp/remote_shot.png; rm -f $f; spectacle -b -n -f -o $f >/dev/null 2>&1 || grim $f; sleep 2\n"
        get(&config, take, "/tmp/remote_shot.png", rest[0])
    case:
        usage()
    }
}

usage :: proc() -> ! {
    fmt.eprintln("usage: remote [--config FILE] [--as NAME] up | run [--lock L] <command> | job [--lock L] <name> <command> | wait <name> [--for text] [--tail N] [--timeout s] | put <local> <remote> | get <remote> <local> | shot <png> | who | down")
    os.exit(2)
}

fail :: proc(format: string, args: ..any) -> ! {
    fmt.eprintfln(format, ..args)
    os.exit(1)
}

parseConfig :: proc(text: string) -> (config: Config, problem: string) {
    config = {name = "goblin", amsg = "amsg", timeout = 60}
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        trimmed: string = strings.trim_space(line)
        if trimmed == "" || trimmed[0] == '#' { continue }
        at: int = strings.index_byte(trimmed, '=')
        if at < 0 { return config, fmt.tprintf("not `key = value`: %s", trimmed) }
        key: string = strings.trim_space(trimmed[:at])
        value: string = strings.trim_space(trimmed[at + 1:])
        switch key {
        case "channel":  config.channel = value
        case "password": config.password = value
        case "device":   config.device = value
        case "name":     config.name = value
        case "derp":     config.derp = value
        case "inbox":    config.inbox = value
        case "amsg":     config.amsg = value
        case "shell":
            switch value {
            case "sh":         config.powershell = false
            case "powershell": config.powershell = true
            case: return config, "shell is sh or powershell"
            }
        case "timeout":
            number, ok := strconv.parse_int(value)
            if !ok || number < 10 { return config, "timeout is a number of seconds, 10 or more" }
            config.timeout = number
        case:
            return config, fmt.tprintf("unknown key %s", key)
        }
    }
    if config.channel == "" || config.password == "" || config.device == "" { return config, "channel, password and device are needed" }
    return
}

// The folder of what this side keeps: one per agent name, so two agents never share the input and output of their amsg. Without a name the
// folder of the time before names (one agent per config).
statePlace :: proc(config_path, name: string) -> string {
    return fmt.aprintf("%s.%s.state", config_path, name) if name != "" else fmt.aprintf("%s.state", config_path)
}

statePath :: proc(config: ^Config, file: string) -> string {
    return fmt.tprintf("%s/%s", config.state, file)
}

// Joins with an amsg of its own and hands it the lines the other commands add to `in.txt`, until `down`
serve :: proc(config: ^Config) -> int {
    if !os.exists(config.state) && os.make_directory_all(config.state) != nil { fail("cannot make %s", config.state) }
    if connected(config) { fail("already up") }
    os.remove(statePath(config, "down"))
    os.remove(statePath(config, "refused"))
    if os.write_entire_file(statePath(config, "in.txt"), "") != nil { fail("cannot write in %s", config.state) }
    out, out_error := os.open(statePath(config, "out.txt"), {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
    if out_error != nil { fail("cannot write in %s", config.state) }
    input, to_amsg, pipe_error := os.pipe()
    if pipe_error != nil { fail("no pipe") }
    _ = os.set_env("AMSG_PASSWORD", config.password)
    _ = os.set_env("AMSG_CONFIG_DIR", statePath(config, "amsg"))
    command: [dynamic]string
    append(&command, config.amsg, config.channel, "--name", config.name, "--guest", "--json", "--auto-reconnect", "--dir", statePath(config, "files"))
    if config.derp != "" { append(&command, "--derp", config.derp) }
    process, start_error := os.process_start({command = command[:], stdin = input, stdout = out, stderr = out})
    os.close(input)
    os.close(out)
    if start_error != nil { fail("cannot start %s: %v", config.amsg, start_error) }
    fmt.println("joining; `remote down` ends this")
    sent, watched: int
    refused: string
    for {
        // the host gives a taken name a number ("goblin2"): then two agents would share the job folder on the device, and `get` would send to the other one
        for event in events(config, &watched) {
            if given, renamed := renamedBy(event, config.name); renamed {
                refused = fmt.tprintf("the name %s is taken on the device (this member became %s): pick another, `remote --as NAME up`", config.name, given)
            }
        }
        if refused != "" {
            fmt.eprintln(refused)
            _ = os.write_entire_file(statePath(config, "refused"), refused)
            break
        }
        data, _ := os.read_entire_file(statePath(config, "in.txt"), context.temp_allocator)
        // whole lines only: a command may be half written
        end: int = strings.last_index_byte(string(data), '\n') + 1
        if end > sent {
            os.write_string(to_amsg, string(data[sent:end]))
            sent = end
        }
        // whole or not at all: the other commands read it meanwhile
        if os.write_entire_file(statePath(config, "alive.new"), fmt.tprintf("%d", time.to_unix_seconds(time.now()))) == nil {
            _ = os.rename(statePath(config, "alive.new"), statePath(config, "alive"))
        }
        if state, error := os.process_wait(process, 0); error == nil && state.exited {
            fmt.printfln("amsg ended with %d, see %s", state.exit_code, statePath(config, "out.txt"))
            os.remove(statePath(config, "alive"))
            return 1
        }
        if os.exists(statePath(config, "down")) { break }
        free_all(context.temp_allocator)
        time.sleep(100 * time.Millisecond)
    }
    os.write_string(to_amsg, "--quit\n")
    _, _ = os.process_wait(process, 10 * time.Second)
    _ = os.process_kill(process)
    os.remove(statePath(config, "alive"))
    os.remove(statePath(config, "down"))
    return 1 if refused != "" else 0
}

// The `connected` event names the member as the host registered it; another name than the one asked for means it was taken.
renamedBy :: proc(event: Event, wanted: string) -> (given: string, renamed: bool) {
    if event.event != "connected" || event.name == "" || strings.equal_fold(event.name, wanted) { return }
    return event.name, true
}

connected :: proc(config: ^Config) -> bool {
    // the file is being replaced at this very moment now and then: asked again before the answer is no
    for _ in 0 ..< 20 {
        data, error := os.read_entire_file(statePath(config, "alive"), context.temp_allocator)
        if error == nil {
            when_, ok := strconv.parse_i64(strings.trim_space(string(data)))
            if ok { return time.to_unix_seconds(time.now()) - when_ < 10 }
        }
        time.sleep(10 * time.Millisecond)
    }
    return false
}

// The events after `seen` bytes of the output of amsg; `seen` moves past the whole lines
// Reads only what came after `seen`: `up` asks this every 100 ms of a session whose output keeps growing.
events :: proc(config: ^Config, seen: ^int) -> (list: [dynamic]Event) {
    list.allocator = context.temp_allocator
    file, open_error := os.open(statePath(config, "out.txt"), {.Read})
    if open_error != nil { return }
    defer os.close(file)
    size, _ := os.file_size(file)
    if size <= i64(seen^) { return }
    data: []byte = make([]byte, int(size) - seen^, context.temp_allocator)
    count, _ := os.read_at(file, data, i64(seen^))
    end: int = strings.last_index_byte(string(data[:count]), '\n') + 1
    if end == 0 { return }
    text: string = string(data[:end])
    seen^ += end
    for line in strings.split_lines_iterator(&text) {
        event: Event
        if json.unmarshal_string(line, &event, allocator = context.temp_allocator) == nil { append(&list, event) }
    }
    return
}

// Waits (for `up` started just before too) until the device has given remote control; the place in the output after it
ready :: proc(config: ^Config) {
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < 60 * time.Second {
        if refused, error := os.read_entire_file(statePath(config, "refused"), context.temp_allocator); error == nil { fail("%s", string(refused)) }
        if connected(config) {
            data, _ := os.read_entire_file(statePath(config, "out.txt"), context.temp_allocator)
            if strings.contains(string(data), "gave you remote control") { return }
        } else if time.tick_since(start) > 15 * time.Second {
            fail("not connected: start `remote up` in the background first")
        }
        time.sleep(200 * time.Millisecond)
    }
    fail("%s did not give remote control within 60 s: is its amsg running?", config.device)
}

say :: proc(config: ^Config, line: string) {
    file, error := os.open(statePath(config, "in.txt"), {.Write, .Append})
    if error != nil { fail("cannot write in %s", config.state) }
    os.write_string(file, fmt.tprintf("%s\n", line))
    os.close(file)
}

// "[run deck] exit 0:\n..." into the exit code and the output
parseResult :: proc(text, device: string) -> (code: int, output: string, ok: bool) {
    head: string = fmt.tprintf("[run %s] exit ", device)
    if !strings.has_prefix(text, head) { return }
    rest: string = text[len(head):]
    end: int = strings.index_byte(rest, '\n')
    first: string = rest[:end] if end >= 0 else rest
    number, parsed := strconv.parse_int(strings.trim_right(first, ":"))
    if !parsed { return }
    return number, rest[end + 1:] if end >= 0 else "", true
}

// One --run and its answer
send :: proc(config: ^Config, command: string, seen: ^int, on_event: proc(config: ^Config, event: Event, user: rawptr) = nil, user: rawptr = nil) -> (int, string) {
    busy_since: time.Tick = time.tick_now()
    say(config, fmt.tprintf("--run %s %s", config.device, command))
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < time.Duration(config.timeout + 20) * time.Second {
        for event in events(config, seen) {
            if code, output, ok := parseResult(event.text, config.device); ok {
                // one command at a time: an earlier one that nobody waits for any more is still running
                if code < 0 && strings.has_prefix(output, "busy:") && time.tick_since(busy_since) < time.Duration(config.timeout) * time.Second {
                    if time.tick_since(busy_since) < time.Second { fmt.eprintln("the device still runs an earlier command: waiting for it") }
                    time.sleep(2 * time.Second)
                    say(config, fmt.tprintf("--run %s %s", config.device, command))
                    start = time.tick_now()
                    continue
                }
                return code, strings.clone(output)
            }
            if strings.contains(event.text, "the command is too long") || strings.contains(event.text, "nobody is named") { fail("%s", event.text) }
            if on_event != nil { on_event(config, event, user) }
        }
        if !connected(config) { fail("the connection ended") }
        time.sleep(100 * time.Millisecond)
    }
    fail("no answer in %d s", config.timeout + 20)
}

// The commands that carry `script` over and run it: one when it fits, else its base64 in pieces and the run
commands :: proc(script: string, id: string, powershell := false) -> (list: [dynamic]string) {
    if powershell { return powershellCommands(script, id) }
    list.allocator = context.temp_allocator
    if len(script) <= COMMAND_MAX && !strings.contains_any(script, "\r\n") {
        append(&list, script)
        return
    }
    unix, _ := strings.replace_all(script, "\r\n", "\n", context.temp_allocator)
    encoded: string = base64.encode(transmute([]u8)unix, allocator = context.temp_allocator)
    file: string = fmt.tprintf("/tmp/remote_%s", id)
    for at := 0; at < len(encoded); at += CHUNK {
        append(&list, fmt.tprintf("printf %%s %s %s %s.b64", encoded[at:min(at + CHUNK, len(encoded))], ">" if at == 0 else ">>", file))
    }
    append(&list, fmt.tprintf("base64 -d %s.b64 > %s.sh; sh %s.sh; e=$?; rm -f %s.b64 %s.sh; exit $e", file, file, file, file, file))
    return
}

run :: proc(config: ^Config, script: string, on_event: proc(config: ^Config, event: Event, user: rawptr) = nil, user: rawptr = nil) -> (code: int, output: string) {
    ready(config)
    seen: int
    events(config, &seen)       // what was there before is not an answer
    list := commands(script, fmt.tprintf("%d", os.get_pid()), config.powershell)
    for command, i in list {
        code, output = send(config, command, &seen, on_event, user)
        if code != 0 && i + 1 < len(list) { fail("could not carry the script over: %s", output) }
    }
    return
}

plainName :: proc(name: string) -> bool {
    for c in name {
        switch c {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_':
        case: return false
        }
    }
    return name != ""
}

// For sh
quoted :: proc(text: string) -> string {
    inner, _ := strings.replace_all(text, "'", `'\''`, context.temp_allocator)
    return fmt.tprintf("'%s'", inner)
}

// The jobs of one agent: a folder of their own, so two agents' jobs of the same name never meet. The sweep goes over all of them.
JOBS_SH :: "${{XDG_CACHE_HOME:-$HOME/.cache}}/amsg/jobs"
LOCKS_SH :: "${{XDG_CACHE_HOME:-$HOME/.cache}}/amsg/locks"

jobScript :: proc(owner, name, command: string) -> string {
    return fmt.tprintf(
        "r=" + JOBS_SH + "; d=$r/%s; mkdir -p $d; find $r -type f -mtime +1 -delete 2>/dev/null; rm -f $d/%s.exit\ncat > $d/%s.sh <<'REMOTE_EOF'\n%s\nREMOTE_EOF\nsetsid nohup sh -c \"sh $d/%s.sh > $d/%s.log 2>&1; echo \\$? > $d/%s.exit\" >/dev/null 2>&1 </dev/null &\n",
        owner, name, name, command, name, name, name,
    )
}

// The command under a named lock of the device: it waits while another agent holds it and says for whom. The lock is the file's flock (POSIX) or
// a file opened without sharing (Windows), so it ends with the process that held it, also a killed one; the holder file only names who has it.
lockedFor :: proc(config: ^Config, job, command: string) -> string {
    if config.lock == "" { return command }
    if config.powershell {
        return fmt.tprintf(
            "$L = Join-Path $env:LOCALAPPDATA 'amsg\\locks'; New-Item -ItemType Directory -Force $L | Out-Null; $said = $false\n" +
            "while ($true) {{ try {{ $lock = [IO.File]::Open(\"$L\\%s.lock\", 'OpenOrCreate', 'ReadWrite', 'None'); break }} catch {{ if (-not $said) {{ 'waiting for lock %s held by ' + (Get-Content \"$L\\%s.holder\" -ErrorAction SilentlyContinue); $said = $true }}; Start-Sleep 2 }} }}\n" +
            "Set-Content \"$L\\%s.holder\" ('%s %s ' + (Get-Date -Format HH:mm:ss))\n" +
            "try {{\n%s\n}} finally {{ Remove-Item -Force -ErrorAction SilentlyContinue \"$L\\%s.holder\"; $lock.Close() }}",
            config.lock, config.lock, config.lock, config.lock, config.name, job, command, config.lock,
        )
    }
    return fmt.tprintf(
        "L=" + LOCKS_SH + "; mkdir -p $L; exec 9>$L/%s.lock\n" +
        "flock -n 9 || {{ echo \"waiting for lock %s held by $(cat $L/%s.holder 2>/dev/null)\"; flock 9; }}\n" +
        "echo \"%s %s $(date +%%H:%%M:%%S)\" > $L/%s.holder\n" +
        "(\n%s\n) 9>&-; e=$?; rm -f $L/%s.holder; exit $e",
        config.lock, config.lock, config.lock, config.name, job, config.lock, command, config.lock,
    )
}

// What runs on the device: the jobs without an end, by agent, and the locks that are held.
whoScriptFor :: proc(config: ^Config) -> string {
    if config.powershell {
        return "$r = Join-Path $env:LOCALAPPDATA 'amsg'; 'jobs:'\n" +
            "Get-ChildItem \"$r\\jobs\\*\\*.ps1\" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*.run.ps1' } | ForEach-Object { $n = $_.FullName -replace '\\.ps1$', ''; if (-not (Test-Path \"$n.exit\")) { '  ' + $_.Directory.Name + ' ' + $_.BaseName + ' since ' + $_.LastWriteTime.ToString('HH:mm:ss') } }\n" +
            "'locks:'\n" +
            "Get-ChildItem \"$r\\locks\\*.lock\" -ErrorAction SilentlyContinue | ForEach-Object { $f = $_; try { $s = [IO.File]::Open($f.FullName, 'Open', 'ReadWrite', 'None'); $s.Close() } catch { '  ' + $f.BaseName + ': ' + (Get-Content ($f.FullName -replace '\\.lock$', '.holder') -ErrorAction SilentlyContinue) } }\n"
    }
    return "r=${XDG_CACHE_HOME:-$HOME/.cache}/amsg; echo jobs:\n" +
        "for f in $r/jobs/*/*.sh; do [ -f \"$f\" ] || continue; n=${f%.sh}; [ -f $n.exit ] && continue; echo \"  $(basename $(dirname $f)) $(basename $n) since $(date -r $f +%H:%M:%S)\"; done\n" +
        "echo locks:\n" +
        "for l in $r/locks/*.lock; do [ -f \"$l\" ] || continue; flock -n $l true && continue; echo \"  $(basename $l .lock): $(cat ${l%.lock}.holder 2>/dev/null)\"; done\n"
}

// The waiting is done on the device, in one command of at most its time limit: no chatter in between
waitScript :: proc(owner, name, text: string, tail, seconds: int) -> string {
    found: string = fmt.tprintf("grep -q -F -- %s $d/%s.log && break; ", quoted(text), name) if text != "" else ""
    return fmt.tprintf(
        "d=" + JOBS_SH + "/%s; [ -f $d/%s.sh ] || {{ echo 'no such job'; exit 3; }}\ni=0; while [ $i -lt %d ]; do [ -f $d/%s.exit ] && break; %ssleep 2; i=$((i+2)); done\nif [ -f $d/%s.exit ]; then echo \"ended $(cat $d/%s.exit)\"; else echo running; fi\ntail -n %d $d/%s.log\n",
        owner, name, seconds, name, found, name, name, tail, name,
    )
}

wait :: proc(config: ^Config, arguments: []string) -> int {
    name, text: string
    tail, timeout: int = 20, 540
    for i := 0; i < len(arguments); i += 1 {
        switch {
        case arguments[i] == "--for" && i + 1 < len(arguments):
            i += 1
            text = arguments[i]
        case (arguments[i] == "--tail" || arguments[i] == "--timeout") && i + 1 < len(arguments):
            number, ok := strconv.parse_int(arguments[i + 1])
            if !ok || number < 0 { usage() }
            if arguments[i] == "--tail" { tail = number } else { timeout = number }
            i += 1
        case name == "" && plainName(arguments[i]): name = arguments[i]
        case: usage()
        }
    }
    if name == "" { usage() }
    step: int = max(2, config.timeout - 10)
    for left := timeout;; left -= step {
        code, output := run(config, waitScriptFor(config, name, text, tail, clamp(left, 0, step)))
        if code != 0 {
            fmt.println(output)
            return 1
        }
        first_end: int = strings.index_byte(output, '\n')
        first: string = output[:first_end] if first_end >= 0 else output
        rest: string = output[first_end + 1:] if first_end >= 0 else ""
        ended: bool = strings.has_prefix(first, "ended ")
        found: bool = text != "" && strings.contains(rest, text)
        if ended || found || left <= step {
            fmt.println(output)
            if ended {
                number, _ := strconv.parse_int(first[len("ended "):])
                return number
            }
            return 0 if found else STILL_RUNNING
        }
    }
}

// Git Bash turns an argument like /tmp/x into a path of this computer before the program sees it
rewritten :: proc(remote: string) -> bool {
    return len(remote) > 2 && remote[1] == ':' && (remote[2] == '/' || remote[2] == '\\')
}

// A path of the device for sh: `~/` stays the home folder, the rest is taken as written
remotePath :: proc(path: string) -> string {
    if strings.has_prefix(path, "~/") { return fmt.tprintf("\"$HOME\"/%s", quoted(path[2:])) }
    return quoted(path)
}

put :: proc(config: ^Config, local, remote: string) {
    if ODIN_OS == .Windows && !config.powershell && rewritten(remote) { fail("%s is a path of this computer: in Git Bash put MSYS_NO_PATHCONV=1 before the command, or write ~/...", remote) }
    if config.inbox == "" { fail("put needs `inbox` (the --dir of the device) in the config") }
    path, path_error := os.get_absolute_path(local, context.temp_allocator)
    if path_error != nil || !os.exists(path) { fail("no file %s (with MSYS_NO_PATHCONV=1 a path of this computer is written C:/..., not /c/...)", local) }
    ready(config)
    seen: int
    events(config, &seen)
    say(config, fmt.tprintf("--send %s %s", config.device, path))
    start: time.Tick = time.tick_now()
    for done := false; !done; {
        for event in events(config, &seen) {
            if event.event == "file_done" && !event.incoming {
                if !event.ok { fail("the file did not arrive: %s", event.text) }
                done = true
            }
        }
        if time.tick_since(start) > 10 * time.Minute { fail("the device did not take the file") }
        time.sleep(100 * time.Millisecond)
    }
    base: string = path[strings.last_index_any(path, "/\\") + 1:]
    if config.powershell {
        code, output := run(config, putScriptPowerShell(config.inbox, base, remote))
        if code != 0 { fail("%s", output) }
        return
    }
    code, output := run(config, fmt.tprintf("i=0; f=%s/%s; while [ ! -e \"$f\" ] && [ $i -lt 20 ]; do sleep 1; i=$((i+1)); done; mv \"$f\" %s", config.inbox, quoted(base), remotePath(remote)))
    if code != 0 { fail("%s", output) }
}

Fetch :: struct {
    accepted: bool,
    path:     string,
}

// A second member on the device sends the file, for the channel of amsg is the only way back that takes more than 3800 bytes
get :: proc(config: ^Config, before, remote, local: string) {
    if ODIN_OS == .Windows && !config.powershell && rewritten(remote) { fail("%s is a path of this computer: in Git Bash put MSYS_NO_PATHCONV=1 before the command, or write ~/...", remote) }
    derp: string = fmt.tprintf("--derp %s", config.derp) if config.derp != "" else ""
    script: string = getScriptPowerShell(config, before, remote) if config.powershell else fmt.tprintf(
        `%sf=%s; [ -f "$f" ] || {{ echo "no file $f"; exit 3; }}
p=$PPID; while [ $p -gt 1 ]; do a=$(readlink /proc/$p/exe); case $a in *amsg*) break;; esac; p=$(sed -n 's/^PPid:[^0-9]*//p' /proc/$p/status); done
pw=$(tr '\0' '\n' < /proc/$p/environ | sed -n 's/^AMSG_PASSWORD=//p'); [ -n "$pw" ] || {{ echo "the amsg of the device has no AMSG_PASSWORD"; exit 4; }}
t=$(mktemp -d); mkfifo $t/in; AMSG_PASSWORD=$pw AMSG_CONFIG_DIR=$t "$a" %s --name %s_get --guest --json %s < $t/in > $t/out 2>&1 &
m=$!; exec 3>$t/in
w() {{ i=0; while [ $i -lt $2 ] && ! grep -q "$1" $t/out; do sleep 1; i=$((i+1)); done; grep -q "$1" $t/out; }}
w 'gave you remote\|"%s"' 30; sleep 2; echo "--send %s $(realpath "$f")" >&3
w 'offering the file' 15 && w '"file_done"' %d; e=$?
[ $e = 0 ] || tail -n 3 $t/out
echo --quit >&3; wait $m; rm -rf $t; exit $e
`,
        before, remotePath(remote), config.channel, config.name, derp, config.name, config.name, max(30, config.timeout - 90),
    )
    fetch: Fetch
    code, output := run(config, script, proc(config: ^Config, event: Event, user: rawptr) {
        fetch: ^Fetch = (^Fetch)(user)
        if event.event == "file_offered" && event.from == fmt.tprintf("%s_get", config.name) && !fetch.accepted {
            say(config, fmt.tprintf("--yes %d", event.transfer))
            fetch.accepted = true
        }
        if event.event == "file_done" && event.incoming && event.ok { fetch.path = strings.clone(event.path) }
    }, &fetch)
    if code != 0 { fail("the file could not be fetched: %s", output) }
    // the last events may follow the end of the command
    seen: int
    for i := 0; fetch.path == "" && i < 50; i += 1 {
        seen = 0
        for event in events(config, &seen) {
            if event.event == "file_done" && event.incoming && event.ok { fetch.path = event.path }
        }
        time.sleep(200 * time.Millisecond)
    }
    if fetch.path == "" { fail("the file did not arrive") }
    data, read_error := os.read_entire_file(fetch.path, context.temp_allocator)
    if read_error != nil || os.write_entire_file(local, data) != nil { fail("cannot write %s", local) }
    os.remove(fetch.path)
    fmt.printfln("%s (%d bytes)", local, len(data))
}

// ---- a Windows device (`shell = powershell`) ----
// amsg runs a command through cmd on Windows, so the quoting of cmd (quotes, | and % inside a string) would decide what a PowerShell command means. Every script is
// PowerShell code instead and travels as lines of base64 that cmd appends to a file in the remote folder of the device (the working folder of a command), which certutil
// decodes and PowerShell runs with -File (two round trips for a short script). -EncodedCommand would save one for the shortest scripts, but its stderr is CLIXML.

SHOT_PATH_POWERSHELL :: "remote_shot.png"

// The script with what a command needs around it: UTF-8 output, and the exit code of the last native command or 1 after an error
psWrap :: proc(script: string, cleanup: string = "") -> string {
    return fmt.tprintf("$ProgressPreference=0;[Console]::OutputEncoding=[Text.Encoding]::UTF8;%s\n$ok=$?;$e=$LASTEXITCODE;if(!$e-and!$ok){{$e=1}};%sexit [int]$e", script, cleanup)
}

powershellCommands :: proc(script: string, id: string) -> (list: [dynamic]string) {
    list.allocator = context.temp_allocator
    file: string = fmt.tprintf("remote_%s", id)
    clean: string = fmt.tprintf("Remove-Item -Force -ErrorAction SilentlyContinue '%s.b64','%s.ps1';", file, file)
    // a byte order mark: Windows PowerShell reads a file without one as the ANSI code page
    body: string = fmt.tprintf("\xef\xbb\xbf%s", psWrap(script, clean))
    unix, _ := strings.replace_all(body, "\r\n", "\n", context.temp_allocator)
    encoded: string = base64.encode(transmute([]u8)unix, allocator = context.temp_allocator)
    for at := 0; at < len(encoded); at += CHUNK {
        append(&list, fmt.tprintf("echo %s%s%s.b64", encoded[at:min(at + CHUNK, len(encoded))], ">" if at == 0 else ">>", file))
    }
    append(&list, fmt.tprintf("certutil -f -decode %s.b64 %s.ps1 >nul && powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File %s.ps1", file, file, file))
    return
}

// For a PowerShell string in single quotes
psq :: proc(text: string) -> string {
    inner, _ := strings.replace_all(text, "'", "''", context.temp_allocator)
    return fmt.tprintf("'%s'", inner)
}

jobScriptFor :: proc(config: ^Config, name, command: string) -> string {
    if !config.powershell { return jobScript(config.name, name, command) }
    // the command in a file of its own, run by a hidden PowerShell that records the end in `name.exit`
    return fmt.tprintf(
        "$r = Join-Path $env:LOCALAPPDATA 'amsg\\jobs'; $d = Join-Path $r %s; New-Item -ItemType Directory -Force $d | Out-Null; Get-ChildItem $r -File -Recurse | Where-Object {{ $_.LastWriteTime -lt (Get-Date).AddDays(-2) }} | Remove-Item -Force -ErrorAction SilentlyContinue; Remove-Item -Force -ErrorAction SilentlyContinue \"$d\\%s.exit\"\n" +
        "Set-Content -Encoding UTF8 -Path \"$d\\%s.ps1\" -Value @'\n%s\n'@\n" +
        "Set-Content -Encoding UTF8 -Path \"$d\\%s.run.ps1\" -Value @'\n$global:LASTEXITCODE = 0\n& \"$env:LOCALAPPDATA\\amsg\\jobs\\%s\\%s.ps1\" *>&1 | Out-File -Encoding UTF8 \"$env:LOCALAPPDATA\\amsg\\jobs\\%s\\%s.log\"\n$ok = $?; $e = $LASTEXITCODE; if (-not $e -and -not $ok) {{ $e = 1 }}\nSet-Content \"$env:LOCALAPPDATA\\amsg\\jobs\\%s\\%s.exit\" ([int]$e)\n'@\n" +
        "Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',\"$d\\%s.run.ps1\"\n",
        config.name, name, name, command, name, config.name, name, config.name, name, config.name, name, name,
    )
}

waitScriptFor :: proc(config: ^Config, name, text: string, tail, seconds: int) -> string {
    if !config.powershell { return waitScript(config.name, name, text, tail, seconds) }
    found: string = fmt.tprintf("if (Select-String -Path $log -SimpleMatch -Pattern %s -Quiet) {{ break }}; ", psq(text)) if text != "" else ""
    return fmt.tprintf(
        "$d = Join-Path $env:LOCALAPPDATA ('amsg\\jobs\\' + %s); $log = \"$d\\%s.log\"; $end = \"$d\\%s.exit\"\n" +
        "if (-not (Test-Path \"$d\\%s.ps1\")) {{ 'no such job'; exit 3 }}\n" +
        "$i = 0; while ($i -lt %d) {{ if (Test-Path $end) {{ break }}; if (Test-Path $log) {{ %s}}; Start-Sleep 2; $i += 2 }}\n" +
        "if (Test-Path $end) {{ 'ended ' + (Get-Content $end) }} else {{ 'running' }}\n" +
        "if (Test-Path $log) {{ Get-Content $log -Tail %d }}\n",
        psq(config.name), name, name, name, seconds, found, tail,
    )
}

// The file arrives in the `--dir` of the device (the inbox), then moves to its place; a path starting with ~/ is the home folder
putScriptPowerShell :: proc(inbox, base, remote: string) -> string {
    place: string = fmt.tprintf("Join-Path $HOME %s", psq(remote[2:])) if strings.has_prefix(remote, "~/") else psq(remote)
    return fmt.tprintf("$f = Join-Path %s %s; $i = 0; while (-not (Test-Path $f) -and $i -lt 20) {{ Start-Sleep 1; $i++ }}; Move-Item -Force $f (%s)\n", psq(inbox), psq(base), place)
}

shotScriptPowerShell :: proc() -> string {
    return fmt.tprintf(
        "Add-Type -AssemblyName System.Windows.Forms, System.Drawing; $b = [Windows.Forms.SystemInformation]::VirtualScreen; $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height; " +
        "$g = [Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size); $bmp.Save((Join-Path (Get-Location) '%s'), [Drawing.Imaging.ImageFormat]::Png)\n",
        SHOT_PATH_POWERSHELL,
    )
}

// A second member on the device sends the file: a second amsg of the same program, with the password of the config, its input fed through a pipe of .NET and its output in a file
getScriptPowerShell :: proc(config: ^Config, before, remote: string) -> string {
    derp: string = fmt.tprintf(" --derp %s", config.derp) if config.derp != "" else ""
    return fmt.tprintf(
        "%s$f = %s; if (-not (Test-Path $f)) {{ \"no file $f\"; exit 3 }}; $f = (Resolve-Path $f).Path\n" +
        "$exe = (Get-CimInstance Win32_Process -Filter \"Name like '%%amsg%%'\" | Where-Object {{ $_.CommandLine -like '*%s *' -and $_.CommandLine -notlike '*--guest*' }} | Select-Object -First 1).ExecutablePath\n" +
        "if (-not $exe) {{ 'the amsg of the device is not found by its channel'; exit 4 }}\n" +
        "$t = Join-Path $env:TEMP ('remote_get_' + [guid]::NewGuid().ToString('N').Substring(0, 8)); New-Item -ItemType Directory $t | Out-Null; $out = \"$t\\out.txt\"; New-Item -ItemType File $out | Out-Null\n" +
        "$psi = New-Object Diagnostics.ProcessStartInfo 'cmd.exe', ('/c \"\"' + $exe + '\" %s%s --name %s_get --guest --json > \"' + $out + '\" 2>&1\"')\n" +
        "$psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.CreateNoWindow = $true\n" +
        "$psi.EnvironmentVariables['AMSG_PASSWORD'] = %s; $psi.EnvironmentVariables['AMSG_CONFIG_DIR'] = $t\n" +
        "$p = [Diagnostics.Process]::Start($psi)\n" +
        "function Wait-Out($pattern, $seconds) {{ $i = 0; while ($i -lt $seconds) {{ if (Select-String -Path $out -Pattern $pattern -Quiet) {{ return $true }}; Start-Sleep 1; $i++ }}; return $false }}\n" +
        "$e = 0; if (Wait-Out 'gave you remote|\"%s\"' 30) {{ Start-Sleep 2; $p.StandardInput.WriteLine('--send %s ' + $f); if (-not ((Wait-Out 'offering the file' 15) -and (Wait-Out '\"file_done\"' %d))) {{ $e = 1 }} }} else {{ $e = 1 }}\n" +
        "if ($e) {{ Get-Content $out -Tail 3 }}\n" +
        "$p.StandardInput.WriteLine('--quit'); if (-not $p.WaitForExit(10000)) {{ $p.Kill() }}; Remove-Item -Recurse -Force $t -ErrorAction SilentlyContinue; exit $e\n",
        before, psq(remote), config.channel, config.channel, derp, config.name, psq(config.password), config.name, config.name, max(30, config.timeout - 90),
    )
}

@(test)
test_the_config_and_the_answers :: proc(t: ^testing.T) {
    config, problem := parseConfig("# a device\nchannel = c\npassword= p = q \ndevice=deck\ntimeout = 900\n")
    testing.expect_value(t, problem, "")
    testing.expect_value(t, config.password, "p = q")
    testing.expect_value(t, config.name, "goblin")
    testing.expect_value(t, config.timeout, 900)
    _, problem = parseConfig("channel = c\ndevice = d\n")
    testing.expect(t, problem != "")
    code, output, ok := parseResult("[run deck] exit 2:\na\nb", "deck")
    testing.expect(t, ok && code == 2 && output == "a\nb")
    code, output, ok = parseResult("[run deck] exit 0", "deck")
    testing.expect(t, ok && code == 0 && output == "")
    _, _, ok = parseResult("sent to deck (job 1): the output comes back when it ends", "deck")
    testing.expect(t, !ok)
}

@(test)
test_a_long_script_is_carried_in_pieces_that_fit :: proc(t: ^testing.T) {
    testing.expect_value(t, len(commands("echo hi", "1")), 1)
    script: string = strings.repeat("echo 'a line of it'\n", 60, context.temp_allocator)
    list := commands(script, "7")
    testing.expect(t, len(list) > 3)
    for command in list { testing.expect(t, len(command) <= COMMAND_MAX) }
    encoded: strings.Builder = strings.builder_make(context.temp_allocator)
    for command in list[:len(list) - 1] {
        fields: []string = strings.fields(command, context.temp_allocator)
        strings.write_string(&encoded, fields[2])
    }
    decoded, _ := base64.decode(strings.to_string(encoded), allocator = context.temp_allocator)
    testing.expect_value(t, string(decoded), script)
    testing.expect(t, plainName("all-tests_1") && !plainName("a b") && !plainName("../x"))
    testing.expect_value(t, remotePath("~/a b"), `"$HOME"/'a b'`)
    testing.expect(t, rewritten("C:/Users/x") && !rewritten("/tmp/x") && !rewritten("~/x"))
}

@(test)
test_a_powershell_script_is_encoded_or_carried_as_a_file :: proc(t: ^testing.T) {
    short := commands("Get-Date", "1", true)
    testing.expect_value(t, len(short), 2)
    // nothing of cmd's quoting is left in what travels: only base64
    quoted_script := commands("'a | b' + \"%x%\"", "1", true)
    for command in quoted_script[:len(quoted_script) - 1] { testing.expect(t, !strings.contains_any(command[len("echo "):strings.index_any(command, ">")], "|\"%'")) }
    script: string = strings.repeat("Write-Output 'a line of it'\n", 40, context.temp_allocator)
    list := commands(script, "9", true)
    testing.expect(t, len(list) > 3)
    for command in list { testing.expect(t, len(command) <= COMMAND_MAX) }
    testing.expect(t, strings.has_prefix(list[0], "echo ") && strings.has_suffix(list[0], ">remote_9.b64"))
    testing.expect(t, strings.has_suffix(list[1], ">>remote_9.b64"))
    testing.expect(t, strings.contains(list[len(list) - 1], "certutil -f -decode remote_9.b64 remote_9.ps1"))
    encoded: strings.Builder = strings.builder_make(context.temp_allocator)
    for command in list[:len(list) - 1] {
        strings.write_string(&encoded, command[len("echo "):strings.index_any(command, ">")])
    }
    decoded, _ := base64.decode(strings.to_string(encoded), allocator = context.temp_allocator)
    testing.expect(t, strings.has_prefix(string(decoded), "\xef\xbb\xbf"))
    testing.expect(t, strings.contains(string(decoded), script))
    testing.expect(t, strings.contains(string(decoded), "Remove-Item -Force -ErrorAction SilentlyContinue 'remote_9.b64','remote_9.ps1';"))
    config, problem := parseConfig("channel = c\npassword = p\ndevice = d\nshell = powershell\n")
    testing.expect(t, problem == "" && config.powershell)
    _, problem = parseConfig("channel = c\npassword = p\ndevice = d\nshell = fish\n")
    testing.expect(t, problem != "")
}

@(test)
test_a_renamed_member_is_noticed :: proc(t: ^testing.T) {
    given, renamed := renamedBy({event = "connected", name = "goblin2"}, "goblin")
    testing.expect(t, renamed && given == "goblin2")
    _, renamed = renamedBy({event = "connected", name = "Goblin"}, "goblin")
    testing.expect(t, !renamed, "the host compares names without case")
    _, renamed = renamedBy({event = "joined", name = "goblin2"}, "goblin")
    testing.expect(t, !renamed, "another member that joined")
}

@(test)
test_agents_keep_their_jobs_apart_and_locks_name_the_holder :: proc(t: ^testing.T) {
    bad :: proc(text: string) -> bool { return strings.contains(text, "%!") }
    for powershell in ([]bool{false, true}) {
        config: Config = {name = "builder", powershell = powershell, lock = "gpu", channel = "c", password = "p", device = "d", timeout = 60}
        job: string = jobScriptFor(&config, "bench", lockedFor(&config, "bench", "echo hi"))
        testing.expect(t, !bad(job), job)
        testing.expect(t, strings.contains(job, "builder"), job)
        testing.expect(t, strings.contains(job, "gpu.lock") && strings.contains(job, "waiting for lock gpu held by"), job)
        wait: string = waitScriptFor(&config, "bench", "done", 20, 60)
        testing.expect(t, !bad(wait) && strings.contains(wait, "builder"), wait)
        who: string = whoScriptFor(&config)
        testing.expect(t, !bad(who) && strings.contains(who, "locks:"), who)
        config.lock = ""
        testing.expect_value(t, lockedFor(&config, "run", "echo hi"), "echo hi")
    }
    config: Config = {name = "builder", powershell = true, channel = "c", password = "p", device = "d", timeout = 120}
    get: string = getScriptPowerShell(&config, "", "C:/x.txt")
    testing.expect(t, !bad(get) && strings.contains(get, "--name builder_get"), get)
    plain: string = statePlace("remote.txt", "")
    defer delete(plain)
    named: string = statePlace("remote.txt", "builder")
    defer delete(named)
    testing.expect_value(t, plain, "remote.txt.state")
    testing.expect_value(t, named, "remote.txt.builder.state")
}
