package main

// Plain text typed where no agent is: a command for this device's shell (cmd on Windows, sh elsewhere), one at a time. Its output is printed when
// it ends; each command is a shell of its own, so `cd` is kept here.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import p2p "../../../peer_to_peer"
import ai "../.."

TERMINAL_LIMIT_MS :: 24 * 3600 * 1000
TERMINAL_OUTPUT_MAX :: 64 * 1024
TERMINAL_QUIET_MS :: 2000                                // then it is said that the command still runs

terminal_job: ai.ShellJob
terminal_folder: string                                  // of the next command; "" is where the program started
terminal_told: bool

// `cd folder` on its own (no `&&`, pipe or the like): the folder, without quotes; "" for the home folder.
TerminalCd :: proc(line: string) -> (folder: string, is_cd: bool) {
    if line != "cd" && !strings.has_prefix(line, "cd ") || strings.contains_any(line, "&|;<>\n") {
        return "", false
    }
    folder = strings.trim_space(line[2:])
    if strings.has_prefix(folder, "/d ") {                // cmd's switch for another drive
        folder = strings.trim_space(folder[3:])
    }
    return strings.trim(folder, "\"'"), true
}

TerminalRun :: proc(line: string) {
    if terminal_job.active {
        Info("a command is still running: --stop (or Esc) stops it")
        return
    }
    if folder, is_cd := TerminalCd(line); is_cd && !(folder == "" && ODIN_OS == .Windows) {   // cmd's bare cd prints the folder
        if folder == "" || folder == "~" {
            folder = os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
        }
        rooted: bool = strings.has_prefix(folder, "/") || strings.has_prefix(folder, "\\") || len(folder) > 1 && folder[1] == ':'
        if !rooted && terminal_folder != "" {
            folder = Join(terminal_folder, folder)
        }
        full, error := os.get_absolute_path(folder, context.temp_allocator)
        if error != nil || !os.is_dir(full) {
            Info(fmt.tprintf("no folder %s", folder))
            return
        }
        delete(terminal_folder)
        terminal_folder = strings.clone(full)
        Info(fmt.tprintf("commands run in %s", terminal_folder))
        return
    }
    terminal_told = false
    if reason := ai.ShellStart(session, &terminal_job, terminal_folder, "terminal", line, p2p.LinkNow()); reason != "" {
        Info(reason)
    }
}

// Once a round: prints what a command that ended wrote.
TerminalUpdate :: proc(now_ms: i64) {
    if !terminal_job.active {
        return
    }
    done, exit_code, text := ai.ShellPoll(session, &terminal_job, "terminal", TERMINAL_LIMIT_MS, TERMINAL_OUTPUT_MAX, now_ms)
    if !done {
        if !terminal_told && now_ms - terminal_job.started_ms > TERMINAL_QUIET_MS {
            terminal_told = true
            Info("the command is running; its output comes when it ends (--stop or Esc stops it)")
        }
        return
    }
    EndWriting()
    if written := strings.trim_right_space(text); written != "" {
        Println(written)
    }
    if exit_code != 0 {
        Info(fmt.tprintf("exit code %d", exit_code))
    }
}

TerminalStop :: proc() {
    if !terminal_job.active {
        Info("no command is running")
        return
    }
    ai.ShellKill(session, &terminal_job, "terminal")
    Info("command stopped")
}

// Does a typed line start with `@name` or `@name-agent` of one of these? Then it is a message, not for the agent or the shell.
AddressedTo :: proc(text: string, names: []string) -> bool {
    if len(text) < 2 || text[0] != '@' {
        return false
    }
    end: int = strings.index_any(text, " \t\n,:")
    word: string = text[1:end if end >= 0 else len(text)]
    for name in names {
        if strings.equal_fold(word, name) || strings.equal_fold(word, strings.concatenate({name, "-agent"}, context.temp_allocator)) {
            return true
        }
    }
    return false
}

// A line that starts with `@host-agent` while that member's agent is borrowed: the rest of it is for the borrowed agent (and not a group message).
BorrowedHandle :: proc(text: string, host: string) -> (rest: string, ok: bool) {
    if host == "" || len(text) < 2 || text[0] != '@' {
        return
    }
    end: int = strings.index_any(text, " \t\n,:")
    word: string = text[1:end if end >= 0 else len(text)]
    if !strings.equal_fold(word, strings.concatenate({host, "-agent"}, context.temp_allocator)) {
        return
    }
    if end < 0 {
        return "", true
    }
    return strings.trim_left(text[end:], " \t\n,:"), true
}

@(test)
BorrowedHandleTest :: proc(t: ^testing.T) {
    rest, ok := BorrowedHandle("@Pc-agent, list the files", "pc")
    testing.expect(t, ok && rest == "list the files", rest)
    rest, ok = BorrowedHandle("@pc-agent", "pc")
    testing.expect(t, ok && rest == "")
    for line in ([?]string{"@pc hi", "@pc-agents hi", "hi @pc-agent", "@bob-agent hi", ""}) {
        _, ok = BorrowedHandle(line, "pc")
        testing.expect(t, !ok, line)
    }
    _, ok = BorrowedHandle("@-agent hi", "")
    testing.expect(t, !ok)
}

@(test)
TerminalLineTest :: proc(t: ^testing.T) {
    folder, is_cd := TerminalCd("cd \"my folder\"")
    testing.expect(t, is_cd && folder == "my folder", folder)
    folder, is_cd = TerminalCd("cd /d D:\\x")
    testing.expect(t, is_cd && folder == "D:\\x", folder)
    folder, is_cd = TerminalCd("cd")
    testing.expect(t, is_cd && folder == "")
    for line in ([?]string{"cdr", "cd x && ls", "echo cd", "cd x | y"}) {
        _, is_cd = TerminalCd(line)
        testing.expect(t, !is_cd, line)
    }
    names: []string = {"bob", "carol", "all", "all-agents"}
    testing.expect(t, AddressedTo("@bob hi", names) && AddressedTo("@Carol-agent, run it", names) && AddressedTo("@bob", names) && AddressedTo("@all stop", names) && AddressedTo("@all-agents stop", names))
    for line in ([?]string{"hi @bob", "@bobby hi", "@src/main.odin explain", "@", "bob hi"}) {
        testing.expect(t, !AddressedTo(line, names), line)
    }
}
