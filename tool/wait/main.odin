// Waits for something a background run will do, and always ends: a line in a log, a file, a process that exits, or the timeout.
// It replaces a `tail -f | grep` watcher, which never ends by itself and was cut by the harness after 30 minutes. Run it from anywhere:
//
//     odin run tool/wait -- --timeout 600 --file run.log --match "EXIT" --fail "panic"
//     odin run tool/wait -- --timeout 900 --pid 30016 --file run.log --match "PASSED"
//     odin run tool/wait -- --timeout 60 --exists build/app.apk
//
// --timeout <seconds> is required (no wait without an end). Several --match, --fail and --file/--exists conditions may be given.
// A log from an earlier run still holds its old lines: empty it before the run starts.
// --pid is the id the system lists (the Windows id of a program, not the id a Git Bash `ps` shows). The tool only reads: it starts and stops no process.
//
// Exit code: 0 a match, the file, or the process ended with no match asked for; 1 the timeout; 2 a --fail line; 3 the process ended and the match never came;
// 64 a wrong argument. The last line printed says why it stopped (the matching line is printed whole).
package wait

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

EXIT_MATCH :: 0
EXIT_TIMEOUT :: 1
EXIT_FAIL :: 2
EXIT_ENDED :: 3
EXIT_USAGE :: 64

POLL_MS :: 500

Spec :: struct {
    file:     string,
    matches:  [dynamic]string,
    fails:    [dynamic]string,
    exists:   string,
    pid:      int,
    timeout:  time.Duration,
}

Outcome :: enum {
    Waiting,
    Matched,
    Failed,
    FileThere,
    Ended,
    EndedNoMatch,
    Timeout,
}

// The line of `text` that holds the first of `needles` (lines of the log are short, so the whole line is the answer).
LineWith :: proc(text: string, needles: []string) -> (line: string, found: bool) {
    best: int = -1
    for needle in needles {
        if needle == "" { continue }
        at: int = strings.index(text, needle)
        if at >= 0 && (best < 0 || at < best) { best = at }
    }
    if best < 0 { return "", false }
    start: int = strings.last_index(text[:best], "\n") + 1
    end: int = strings.index(text[best:], "\n")
    end = len(text) if end < 0 else best + end
    return strings.trim_right(text[start:end], "\r"), true
}

// One look at the log text and the state of the process: a failure line wins over a match (a log that says both failed).
Decide :: proc(spec: ^Spec, text: string, file_there: bool, process_ended: bool) -> (outcome: Outcome, line: string) {
    if found_line, found := LineWith(text, spec.fails[:]); found { return .Failed, found_line }
    if found_line, found := LineWith(text, spec.matches[:]); found { return .Matched, found_line }
    if spec.exists != "" && file_there { return .FileThere, spec.exists }
    if process_ended {
        if len(spec.matches) > 0 { return .EndedNoMatch, "" }
        return .Ended, ""
    }
    return .Waiting, ""
}

Parse :: proc(args: []string, spec: ^Spec) -> (error: string) {
    have_timeout: bool
    for i: int = 0; i < len(args); i += 1 {
        name: string = args[i]
        if i + 1 >= len(args) { return fmt.tprintf("%s needs a value", name) }
        value: string = args[i + 1]
        i += 1
        switch name {
        case "--timeout":
            seconds, ok := strconv.parse_int(value)
            if !ok || seconds <= 0 { return "--timeout is a number of seconds above 0" }
            spec.timeout = time.Duration(seconds) * time.Second
            have_timeout = true
        case "--file":   spec.file = value
        case "--match":  append(&spec.matches, value)
        case "--fail":   append(&spec.fails, value)
        case "--exists": spec.exists = value
        case "--pid":
            pid, ok := strconv.parse_int(value)
            if !ok || pid <= 0 { return "--pid is a process id" }
            spec.pid = pid
        case: return fmt.tprintf("unknown argument %s", name)
        }
    }
    if !have_timeout { return "--timeout <seconds> is required: a wait has to end" }
    if (len(spec.matches) > 0 || len(spec.fails) > 0) && spec.file == "" { return "--match and --fail read the --file" }
    if len(spec.matches) == 0 && len(spec.fails) == 0 && spec.exists == "" && spec.pid == 0 { return "nothing to wait for: give --match, --exists or --pid" }
    return ""
}

// The handle is opened once and asked with a zero wait each time: a timeout answer means the process still runs (the handle stays open until it ends).
ProcessEnded :: proc(process: os.Process) -> bool {
    _, error := os.process_wait(process, 0)
    return error != os.General_Error.Timeout
}

main :: proc() {
    spec: Spec
    if error: string = Parse(os.args[1:], &spec); error != "" {
        fmt.eprintln("wait:", error)
        os.exit(EXIT_USAGE)
    }
    process: os.Process
    if spec.pid > 0 {
        opened, error := os.process_open(spec.pid)
        if error != nil {
            fmt.printfln("process %d is not running", spec.pid)
            if len(spec.matches) == 0 { os.exit(EXIT_MATCH) }
            // the log may already hold the answer: look once before giving up
            text: string = readLog(spec.file)
            outcome, line := Decide(&spec, text, false, true)
            os.exit(report(outcome, line))
        }
        process = opened
    }
    start: time.Time = time.now()
    for {
        text: string = readLog(spec.file)
        file_there: bool = spec.exists != "" && os.exists(spec.exists)
        ended: bool = spec.pid > 0 && ProcessEnded(process)
        outcome, line := Decide(&spec, text, file_there, ended)
        if outcome != .Waiting { os.exit(report(outcome, line)) }
        if time.since(start) >= spec.timeout {
            fmt.printfln("timeout after %d s", int(time.duration_seconds(spec.timeout)))
            os.exit(EXIT_TIMEOUT)
        }
        free_all(context.temp_allocator)
        time.sleep(POLL_MS * time.Millisecond)
    }
}

readLog :: proc(path: string) -> string {
    if path == "" { return "" }
    data, error := os.read_entire_file(path, context.temp_allocator)
    if error != nil { return "" }
    return string(data)
}

report :: proc(outcome: Outcome, line: string) -> int {
    switch outcome {
    case .Matched:      fmt.printfln("matched: %s", line); return EXIT_MATCH
    case .FileThere:    fmt.printfln("there: %s", line); return EXIT_MATCH
    case .Ended:        fmt.println("the process ended"); return EXIT_MATCH
    case .Failed:       fmt.printfln("failed: %s", line); return EXIT_FAIL
    case .EndedNoMatch: fmt.println("the process ended and the match never came"); return EXIT_ENDED
    case .Timeout, .Waiting: return EXIT_TIMEOUT
    }
    return EXIT_TIMEOUT
}

@(test)
test_a_log_line_is_found_whole_and_a_failure_wins_over_a_match :: proc(t: ^testing.T) {
    spec: Spec
    append(&spec.matches, "PASSED")
    append(&spec.fails, "panic")
    defer delete(spec.matches)
    defer delete(spec.fails)
    outcome, line := Decide(&spec, "start\r\nDEMO_TEST_RESULT PASSED\r\nEXIT 0\r\n", false, false)
    testing.expect_value(t, outcome, Outcome.Matched)
    testing.expect_value(t, line, "DEMO_TEST_RESULT PASSED")
    outcome, line = Decide(&spec, "PASSED\npanic: index out of range\n", false, false)
    testing.expect_value(t, outcome, Outcome.Failed)
    testing.expect_value(t, line, "panic: index out of range")
    outcome, _ = Decide(&spec, "still going\n", false, false)
    testing.expect_value(t, outcome, Outcome.Waiting)
}

@(test)
test_an_ended_process_is_told_from_one_that_ended_before_its_match :: proc(t: ^testing.T) {
    spec: Spec
    defer delete(spec.matches)
    spec.pid = 1
    outcome, _ := Decide(&spec, "", false, true)
    testing.expect_value(t, outcome, Outcome.Ended)
    append(&spec.matches, "PASSED")
    outcome, _ = Decide(&spec, "no result here\n", false, true)
    testing.expect_value(t, outcome, Outcome.EndedNoMatch)
    // a match in the log wins over the end of the process that wrote it
    outcome, _ = Decide(&spec, "PASSED\n", false, true)
    testing.expect_value(t, outcome, Outcome.Matched)
}

@(test)
test_a_file_and_the_arguments_are_checked :: proc(t: ^testing.T) {
    spec: Spec
    defer delete(spec.matches)
    spec.exists = "out.apk"
    outcome, _ := Decide(&spec, "", true, false)
    testing.expect_value(t, outcome, Outcome.FileThere)
    outcome, _ = Decide(&spec, "", false, false)
    testing.expect_value(t, outcome, Outcome.Waiting)

    none: Spec
    defer delete(none.matches)
    testing.expect(t, Parse({"--match", "x"}, &none) != "", "no timeout")
    testing.expect(t, Parse({"--timeout", "0"}, &none) != "", "timeout 0")
    testing.expect(t, Parse({"--timeout", "5"}, &none) != "", "nothing to wait for")
    testing.expect(t, Parse({"--timeout", "5", "--match", "x"}, &none) != "", "match without file")
    ok: Spec
    defer delete(ok.matches)
    testing.expect_value(t, Parse({"--timeout", "5", "--file", "a.log", "--match", "x"}, &ok), "")
}

@(test)
test_device_a_running_process_is_open_and_not_ended_and_a_missing_one_cannot_be_opened :: proc(t: ^testing.T) {
    process, error := os.process_open(os.get_pid())
    testing.expect(t, error == nil, "the own process opens")
    testing.expect(t, !ProcessEnded(process), "the own process runs")
    _, missing := os.process_open(0x7ffffff0)
    testing.expect(t, missing != nil, "a process that is not there does not open")
}
