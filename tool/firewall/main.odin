// Windows Defender Firewall rules for programs, made in one elevated step so that the person is not asked about every program:
//
//     odin run tool/firewall -- list [folder]            the inbound rules of programs (only those under `folder`), what Windows made when somebody
//                                                        answered its question included; needs no rights
//     odin run tool/firewall -- allow <program.exe> ...  an inbound allow rule for each program (private and public networks), made new when it is there
//     odin run tool/firewall -- remove <program.exe> ... removes every rule of those programs
//     odin run tool/firewall -- prune <folder>           removes every rule of the programs under `folder` (Windows made one or two for each test program
//                                                        that was run from a folder of its own, a new one every run)
//
// `allow`, `remove` and `prune` change the firewall and need an elevated process: add `--elevate` and Windows asks the person once (UAC) before this
// tool runs again with the rights; without it the tool says so and stops. A rule belongs to a program path, so a program that is replaced in place
// (same path) keeps its rule. Rules of one program are named `odin allow: <file name>`.
//
// Why: a program that listens on all interfaces makes Windows ask "allow private and public networks"; a rule made here answers it ahead of time for the
// programs that stay where they are. Test programs should bind 127.0.0.1 instead (`p2p.LinkConfig.loopback_only`): no question, no rule.
package firewall

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import pc "../../process_capture"

RULE_PREFIX :: "odin allow: "

Rule :: struct {
    name: string,
    program: string,
    action: string,
    profiles: string,
}

report: strings.Builder

say :: proc(format: string, args: ..any) {
    fmt.sbprintfln(&report, format, ..args)
}

main :: proc() {
    when ODIN_OS != .Windows {
        fmt.eprintln("Windows Defender Firewall only")
        os.exit(2)
    }
    arguments: []string = os.args[1:]
    elevate: bool
    out_path: string
    rest: [dynamic]string
    for i := 0; i < len(arguments); i += 1 {
        switch {
        case arguments[i] == "--elevate": elevate = true
        case arguments[i] == "--out" && i + 1 < len(arguments):
            i += 1
            out_path = arguments[i]
        case: append(&rest, arguments[i])
        }
    }
    if len(rest) == 0 { usage() }
    command: string = rest[0]
    targets: []string = rest[1:]
    changes: bool = command == "allow" || command == "remove" || command == "prune"
    if command != "list" && !changes { usage() }
    if changes && len(targets) == 0 { usage() }

    if changes && !isAdmin() {
        if !elevate {
            fmt.eprintln("changing the firewall needs an elevated process: run again with --elevate (Windows asks once)")
            os.exit(1)
        }
        os.exit(relaunchElevated(rest[:]))
    }

    switch command {
    case "list": commandList(targets)
    case "allow": commandAllow(targets)
    case "remove": commandRemove(targets)
    case "prune": commandPrune(targets[0])
    }
    text: string = strings.to_string(report)
    if out_path != "" {
        _ = os.write_entire_file(out_path, text)
    } else {
        fmt.print(text)
    }
}

usage :: proc() {
    fmt.eprintln("usage: odin run tool/firewall -- list [folder]")
    fmt.eprintln("       odin run tool/firewall -- allow|remove <program.exe> ... [--elevate]")
    fmt.eprintln("       odin run tool/firewall -- prune <folder> [--elevate]")
    os.exit(2)
}

// fltmc answers only to an elevated process
isAdmin :: proc() -> bool {
    state, _, _, err := pc.Exec({command = {"fltmc"}}, context.temp_allocator)
    return err == nil && state.exit_code == 0
}

// The same command in an elevated copy of this program (its report goes through a file: the elevated window is not ours).
relaunchElevated :: proc(arguments: []string) -> int {
    out_path: string = fmt.tprintf("%s/firewall_%d.txt", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
    _ = os.remove(out_path)
    quoted: [dynamic]string
    for argument in arguments {
        doubled, _ := strings.replace_all(argument, "'", "''", context.temp_allocator)
        append(&quoted, fmt.tprintf("'%s'", doubled))
    }
    append(&quoted, "'--out'", fmt.tprintf("'%s'", out_path))
    script: string = fmt.tprintf("Start-Process -FilePath '%s' -ArgumentList %s -Verb RunAs -Wait", os.args[0], strings.join(quoted[:], ",", context.temp_allocator))
    state, _, stderr, err := pc.Exec({command = {"powershell", "-NoProfile", "-Command", script}}, context.temp_allocator)
    if err != nil || state.exit_code != 0 {
        fmt.eprintln("the elevated start failed or was refused:", strings.trim_space(string(stderr)))
        return 1
    }
    data, read_err := os.read_entire_file(out_path, context.temp_allocator)
    if read_err != nil {
        fmt.eprintln("the elevated run left no report")
        return 1
    }
    _ = os.remove(out_path)
    fmt.print(string(data))
    return 0
}

netsh :: proc(arguments: ..string) -> (output: string, ok: bool) {
    command: [dynamic]string
    append(&command, "netsh", "advfirewall", "firewall")
    append(&command, ..arguments)
    state, stdout, _, err := pc.Exec({command = command[:]}, context.temp_allocator)
    return string(stdout), err == nil && state.exit_code == 0
}

allRules :: proc() -> []Rule {
    text, _ := netsh("show", "rule", "name=all", "dir=in", "verbose")
    return rulesParse(text)
}

commandList :: proc(targets: []string) {
    folder: string = targets[0] if len(targets) > 0 else ""
    count: int
    for rule in allRules() {
        if rule.program == "" || (folder != "" && !pathUnder(rule.program, folder)) { continue }
        say("%-6s %-15s %s", rule.action, rule.profiles, rule.program)
        count += 1
    }
    say("%d rules", count)
}

commandAllow :: proc(targets: []string) {
    for program in targets {
        path: string = programPath(program)
        name: string = fmt.tprintf("%s%s", RULE_PREFIX, fileName(path))
        if !os.exists(path) { say("skipped, there is no such file: %s", path); continue }
        netsh("delete", "rule", fmt.tprintf("name=%s", name), fmt.tprintf("program=%s", path))
        _, ok := netsh("add", "rule", fmt.tprintf("name=%s", name), "dir=in", "action=allow", fmt.tprintf("program=%s", path), "enable=yes", "profile=private,public")
        say("%s: %s", "allowed" if ok else "FAILED", path)
    }
}

commandRemove :: proc(targets: []string) {
    for program in targets {
        path: string = programPath(program)
        removed: int = removeRulesOf(proc(rule: Rule, path: string) -> bool { return pathSame(rule.program, path) }, path)
        say("%d rule names removed for %s", removed, path)
    }
}

commandPrune :: proc(folder: string) {
    path: string = programPath(folder)
    removed: int = removeRulesOf(proc(rule: Rule, path: string) -> bool { return pathUnder(rule.program, path) }, path)
    say("%d rule names removed under %s", removed, path)
}

// netsh deletes by name and program: once for each pair, however many rules (profiles, protocols) carry it.
removeRulesOf :: proc(matches: proc(rule: Rule, path: string) -> bool, path: string) -> (removed: int) {
    done: map[string]bool
    for rule in allRules() {
        if rule.program == "" || !matches(rule, path) { continue }
        key: string = fmt.tprintf("%s|%s", rule.name, rule.program)
        if key in done { continue }
        done[key] = true
        if _, ok := netsh("delete", "rule", fmt.tprintf("name=%s", rule.name), fmt.tprintf("program=%s", rule.program)); ok { removed += 1 }
    }
    return
}

// `show rule ... verbose`: blocks that start with "Rule Name:", one "Key:   value" line each.
rulesParse :: proc(text: string, allocator := context.temp_allocator) -> []Rule {
    rules: [dynamic]Rule
    rules.allocator = allocator
    current: Rule
    started: bool
    lines: string = text
    for line in strings.split_lines_iterator(&lines) {
        key, _, value := strings.partition(line, ":")
        value = strings.trim_space(value)
        switch strings.trim_space(key) {
        case "Rule Name":
            if started { append(&rules, current) }
            current, started = {name = strings.clone(value, allocator)}, true
        case "Program": current.program = strings.clone(program(line), allocator)
        case "Action": current.action = strings.clone(value, allocator)
        case "Profiles": current.profiles = strings.clone(value, allocator)
        }
    }
    if started { append(&rules, current) }
    return rules[:]
}

// A value that holds a drive letter keeps its colon: "Program:   C:\x\a.exe".
program :: proc(line: string) -> string {
    at: int = strings.index(line, ":")
    return strings.trim_space(line[at + 1:]) if at >= 0 else ""
}

programPath :: proc(path: string) -> string {
    absolute, ok := os.get_absolute_path(path, context.temp_allocator)
    return absolute if ok == nil else path
}

fileName :: proc(path: string) -> string {
    at: int = strings.last_index_any(path, "/\\")
    return path[at + 1:]
}

// Windows keeps the path in the case it was made in and may show it in another: compare as the file system does.
pathNormal :: proc(path: string) -> string {
    lowered, _ := strings.replace_all(strings.to_lower(path, context.temp_allocator), "/", "\\", context.temp_allocator)
    return strings.trim_right(lowered, "\\")
}

pathSame :: proc(a, b: string) -> bool {
    return pathNormal(a) == pathNormal(b)
}

pathUnder :: proc(path, folder: string) -> bool {
    return strings.has_prefix(pathNormal(path), fmt.tprintf("%s\\", pathNormal(folder)))
}

@(test)
test_rules_are_read_from_the_netsh_text :: proc(t: ^testing.T) {
    text: string = "Rule Name:                            a.exe\n----------\nEnabled:                              Yes\nProfiles:                             Private,Public\nProgram:                              C:\\Users\\x\\Temp\\a.exe\nAction:                               Block\n\nRule Name:                            Web\nProgram:                              Any\nAction:                               Allow\n"
    rules: []Rule = rulesParse(text)
    testing.expect_value(t, len(rules), 2)
    testing.expect_value(t, rules[0].name, "a.exe")
    testing.expect_value(t, rules[0].program, "C:\\Users\\x\\Temp\\a.exe")
    testing.expect_value(t, rules[0].action, "Block")
    testing.expect_value(t, rules[0].profiles, "Private,Public")
    testing.expect_value(t, rules[1].action, "Allow")
}

@(test)
test_paths_compare_like_windows_paths :: proc(t: ^testing.T) {
    testing.expect(t, pathSame("C:\\Temp\\A.exe", "c:/temp/a.exe"))
    testing.expect(t, pathUnder("C:\\Temp\\run_1\\a.exe", "c:/temp"))
    testing.expect(t, !pathUnder("C:\\Temporary\\a.exe", "C:\\Temp"))
    testing.expect_value(t, fileName("C:\\x\\y.exe"), "y.exe")
}
