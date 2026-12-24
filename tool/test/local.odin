// The rule of the `portable-repository` skill: no added line says something that holds only for the setup it was written on. What that is comes from the
// machine the check runs on (nothing about anyone's setup is written here): the home folder, the names of the user and the computer, where the clone is, the
// project folders next to it and the display of `demo_kit/monitor.txt`. A line that has to say one of them ends with the comment `local-ok`.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

LOCAL_ALLOWED :: "local-ok"

LocalFact :: struct {
    kind: string,                   // said in the failure
    text: string,                   // normalised
    path: bool,                     // found anywhere in a line, else only as a word of its own
    user: bool,                     // the owner's name in the address of a public repository is fine
}

// Lower case, one kind of slash, no doubled ones: `C:\\Users` of a string literal is `c:/users`.
localNormal :: proc(text: string) -> string {
    lower: string = strings.to_lower(text, context.temp_allocator)
    forward, _ := strings.replace_all(lower, "\\", "/", context.temp_allocator)
    for strings.contains(forward, "//") {
        forward, _ = strings.replace_all(forward, "//", "/", context.temp_allocator)
    }
    return forward
}

localPath :: proc(facts: ^[dynamic]LocalFact, kind: string, path: string) {
    text: string = strings.trim_right(localNormal(path), "/")
    // a drive or a top folder alone is part of too many other paths
    if strings.count(text, "/") < 2 && !(len(text) > 2 && text[1] == ':' && strings.count(text, "/") == 1) { return }
    append(facts, LocalFact{kind, text, true, false})
    // the same folder as Git Bash and WSL write it
    if len(text) > 2 && text[1] == ':' {
        append(facts, LocalFact{kind, fmt.aprintf("/%c%s", text[0], text[2:]), true, false})
    }
}

localWord :: proc(facts: ^[dynamic]LocalFact, kind: string, word: string, user: bool = false) {
    text: string = localNormal(strings.trim_space(word))
    switch text {
    case "root", "user", "users", "admin", "runner", "ubuntu", "home", "default", "localhost": return
    }
    if len(text) >= 4 { append(facts, LocalFact{kind, strings.clone(text), false, user}) }
}

localFacts :: proc() -> (facts: [dynamic]LocalFact) {
    home: string = os.get_env("USERPROFILE", context.allocator)
    if home == "" { home = os.get_env("HOME", context.allocator) }
    localPath(&facts, "your home folder", home)
    name: string = os.get_env("USERNAME", context.allocator)
    if name == "" { name = os.get_env("USER", context.allocator) }
    localWord(&facts, "your user name", name, user = true)
    for line in gitLines({"hostname"}) { localWord(&facts, "your computer's name", line) }
    root_lines: [dynamic]string = gitLines({"git", "rev-parse", "--show-toplevel"})
    if len(root_lines) == 0 { return }
    root: string = root_lines[0]
    localPath(&facts, "where this clone is", root)
    slash: int = strings.last_index_byte(root, '/')
    if slash <= 0 { return }
    parent: string = root[:slash]
    localPath(&facts, "the folder this clone is in", parent)
    // project folders next to the clone: only names that no ordinary word has
    entries, error := os.read_all_directory_by_path(parent, context.allocator)
    if error != nil { return }
    for entry in entries {
        if entry.type != .Directory || len(entry.name) < 6 || !strings.contains_any(entry.name, "_ ") { continue }
        if entry.name == root[slash + 1:] || os.exists(fmt.tprintf("%s/%s", root, entry.name)) { continue }
        localWord(&facts, "a folder next to this clone", entry.name)
    }
    // the display named in the local settings (or in the older monitor.txt)
    if data, read_error := os.read_entire_file(fmt.tprintf("%s/demo_kit/test_settings.txt", root), context.allocator); read_error == nil {
        rest: string = string(data)
        for line in strings.split_lines_iterator(&rest) {
            if strings.has_prefix(line, "monitor:") { localWord(&facts, "the monitor of demo_kit/test_settings.txt", line[len("monitor:"):]) }
        }
    }
    if data, read_error := os.read_entire_file(fmt.tprintf("%s/demo_kit/monitor.txt", root), context.allocator); read_error == nil {
        localWord(&facts, "the display of demo_kit/monitor.txt", string(data))
    }
    return
}

// What the line says that it should not: the first fact found, "" when there is none.
localDetail :: proc(line: string, facts: []LocalFact) -> string {
    if strings.contains(line, LOCAL_ALLOWED) { return "" }
    text: string = localNormal(line)
    Word :: proc(b: u8) -> bool { return b == '_' || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b >= 0x80 }
    for fact in facts {
        from: int = 0
        for {
            at: int = strings.index(text[from:], fact.text)
            if at < 0 { break }
            at += from
            end: int = at + len(fact.text)
            from = at + 1
            if end < len(text) && Word(text[end]) { continue }
            if !fact.path && at > 0 && Word(text[at - 1]) { continue }
            if fact.user {
                before: string = text[:at]
                // github.com/name, and name/repository; a folder of that name in a path is not either
                if strings.has_suffix(before, "github.com/") || (end < len(text) && text[end] == '/' && !strings.has_suffix(before, "/")) { continue }
            }
            return fact.kind
        }
    }
    return ""
}

// The lines the changes since `since` ("": the last commit) add, new files whole. True when one of them has a local detail. `committed`:
// only the lines of the commits since `since` (what a push sends), not what is uncommitted in the checkout.
localProblems :: proc(since: string, committed: bool = false) -> bool {
    facts: [dynamic]LocalFact = localFacts()
    problems: bool
    Report :: proc(path: string, number: int, line: string, facts: []LocalFact, problems: ^bool) {
        if kind: string = localDetail(line, facts); kind != "" {
            fmt.printfln("FAIL %s:%d: says %s (the portable-repository skill; end the line with `%s` when it has to)", path, number, kind, LOCAL_ALLOWED)
            problems^ = true
        }
    }
    path: string
    number: int
    only_commits: bool = committed && since != ""
    range: []string = {"git", "diff", "--no-color", "--no-ext-diff", "-U0", since, "HEAD", "--"} if only_commits else {"git", "diff", "--no-color", "--no-ext-diff", "-U0", since if since != "" else "HEAD", "--"}
    for line in gitLines(range) {
        switch {
        case strings.has_prefix(line, "+++ "):
            path = strings.trim_prefix(line[4:], "b/")
        case strings.has_prefix(line, "@@"):
            // @@ -old +new,count @@
            if plus: int = strings.index_byte(line, '+'); plus >= 0 {
                end: int = plus + 1
                for end < len(line) && line[end] >= '0' && line[end] <= '9' { end += 1 }
                number = strconv.parse_int(line[plus + 1:end]) or_else 0
            }
        case strings.has_prefix(line, "+"):
            Report(path, number, line[1:], facts[:], &problems)
            number += 1
        }
    }
    for new_file in gitLines({"git", "ls-files", "--others", "--exclude-standard"}) {
        if only_commits { break }
        data, error := os.read_entire_file(new_file, context.allocator)
        if error != nil || len(data) > 1 << 20 || strings.index_byte(string(data), 0) >= 0 { continue }
        text: string = string(data)
        count: int
        for line in strings.split_lines_iterator(&text) {
            count += 1
            Report(new_file, count, line, facts[:], &problems)
        }
    }
    return problems
}

@(test)
LocalDetailTest :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    facts: [dynamic]LocalFact
    localPath(&facts, "home", `C:\Users\someone`)
    localWord(&facts, "user", "someone", user = true)
    localWord(&facts, "computer", "DESK-1234")
    localWord(&facts, "neighbour", "other_project")
    localPath(&facts, "drive", `C:\`)                                      // too short to be a fact

    testing.expect_value(t, localDetail(`path :: "C:\\Users\\someone\\x"`, facts[:]), "home")
    testing.expect_value(t, localDetail("cd /c/Users/someone && ls", facts[:]), "home")
    testing.expect_value(t, localDetail("see /mnt/c/users/someone/notes", facts[:]), "home")
    testing.expect_value(t, localDetail("in /home/someone/work", facts[:]), "user")
    testing.expect_value(t, localDetail("Someone wrote it", facts[:]), "user")
    testing.expect_value(t, localDetail("https://github.com/someone/library", facts[:]), "")
    testing.expect_value(t, localDetail("the repository `someone/library`", facts[:]), "")
    testing.expect_value(t, localDetail("tested on desk-1234 only", facts[:]), "computer")
    testing.expect_value(t, localDetail("the pool of other_project (graph.odin)", facts[:]), "neighbour")
    testing.expect_value(t, localDetail("another_projects and someones", facts[:]), "")
    testing.expect_value(t, localDetail("C:\\Program Files\\tool.exe", facts[:]), "")
    testing.expect_value(t, localDetail("Someone wrote it // local-ok", facts[:]), "")
}
