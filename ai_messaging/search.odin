#+build !js
// Looking around in a folder for a borrowed agent (embed.odin): list and search, done here by amsg, so that it needs no shell and, inside
// the working folder, no question. A call runs on a thread of its own (a large tree takes many seconds, and the channel must stay alive),
// is bounded in time, entries, depth and size of the answer, leaves out what `.gitignore` files below its start name, and neither follows
// a link: a link in the folder must not be a way out of it.
package ai_messaging

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:text/regex"
import "core:thread"
import "core:time"

LOOK_MS :: 60000                       // the longest one call looks
LOOK_DEPTH :: 24
LOOK_ENTRIES :: 1000000                // files and folders looked at
LOOK_FILE_MAX :: 1024 * 1024           // a larger file is not searched
LOOK_LINE_MAX :: 200                   // of a line that matches
LOOK_PATTERN_MAX :: 200
GLOB_MAX :: 128
IGNORE_RULES :: 512                      // of the .gitignore files of the folders being walked; more are not obeyed (more is shown)
IGNORE_FILE_MAX :: 64 * 1024
LOOK_PATH_MAX :: 1024

// Folders that are left out of a walk (unless the walk starts in one): large, and not what is looked for.
LOOK_SKIPPED :: [?]string{".git", "node_modules", "__pycache__"}

@(private = "file")
IgnoreRule :: struct {
    pattern: [GLOB_MAX]byte,
    length: int,
    base: int,                           // bytes of the path (from the start of the walk) of the folder whose .gitignore says it
    anchored: bool,                      // about the path from that folder, else about a name at any depth
    folders_only: bool,
    keep: bool,                          // "!": taken back
}

@(private = "file")
Walk :: struct {
    out: strings.Builder,                // allocated once: nothing of a walk grows it
    glob: string,
    searching: bool,
    expression: regex.Regular_Expression,
    capture: regex.Capture,
    started: time.Tick,
    cancel: ^bool,                       // set from another thread: stop
    rules: []IgnoreRule,
    rule_count: int,
    ignored: int,
    entries: int,
    found: int,
    skipped_files: int,                  // binary or too large
    stopped: string,                     // why the answer is not complete
    at: [160]byte,                       // the folder it was in then, so that the rest can be asked for (temp memory is gone by then)
    at_length: int,
}

// "*" is any run without "/", "**" any run, "**/" any number of folders, "?" one character. The states of the pattern are walked together,
// so no pattern can make it slow. On Windows names do not care about case.
GlobMatch :: proc(pattern: string, name: string) -> bool {
    if len(pattern) > GLOB_MAX {
        return false
    }
    p, n: string = pattern, name
    when ODIN_OS == .Windows {
        p = strings.to_lower(pattern, context.temp_allocator)
        n = strings.to_lower(name, context.temp_allocator)
    }
    for strings.contains(p, "***") {
        p, _ = strings.replace_all(p, "***", "**", context.temp_allocator)
    }
    // A state is where a token starts. The one extra state, the second star of "**/", is "inside some folder": only a "/" leads on from it.
    reach :: proc(states: ^[GLOB_MAX + 1]bool, pattern: string, at: int) {
        states[at] = true
        rest: string = pattern[at:]
        switch {
        case strings.has_prefix(rest, "**/"):
            reach(states, pattern, at + 3)               // no folder at all
        case strings.has_prefix(rest, "**"):
            reach(states, pattern, at + 2)
        case strings.has_prefix(rest, "*"):
            reach(states, pattern, at + 1)
        }
    }
    now, next: [GLOB_MAX + 1]bool
    reach(&now, p, 0)
    for c in transmute([]byte)n {
        next = {}
        for i in 0 ..< len(p) {
            if !now[i] {
                continue
            }
            rest: string = p[i:]
            inside: bool = i > 0 && p[i - 1] == '*' && strings.has_prefix(rest, "*/")
            switch {
            case inside || strings.has_prefix(rest, "**/"):
                from: int = i - 1 if inside else i
                next[from + 1] = true
                if c == '/' {
                    reach(&next, p, from + 3)
                }
            case strings.has_prefix(rest, "**"):
                reach(&next, p, i)
            case p[i] == '*':
                if c != '/' {
                    reach(&next, p, i)
                }
            case p[i] == '?':
                if c != '/' {
                    reach(&next, p, i + 1)
                }
            case c == p[i]:
                reach(&next, p, i + 1)
            }
        }
        now = next
    }
    return now[len(p)]
}

// A glob without "/" is about the name of a file, one with "/" about its path from where the walk started.
@(private = "file")
Wanted :: proc(w: ^Walk, relative: string) -> bool {
    if w.glob == "" {
        return true
    }
    if strings.contains_rune(w.glob, '/') {
        return GlobMatch(w.glob, relative)
    }
    slash: int = strings.last_index_byte(relative, '/')
    return GlobMatch(w.glob, relative[slash + 1:])
}

@(private = "file")
Emit :: proc(w: ^Walk, line: string) {
    if strings.builder_len(w.out) + len(line) + 1 > EMBED_OUTPUT_MAX {
        w.stopped = "the answer is full: narrow the path or the pattern"
        return
    }
    strings.write_string(&w.out, line)
    strings.write_byte(&w.out, '\n')
    w.found += 1
}

@(private = "file")
Spent :: proc(w: ^Walk) -> bool {
    if w.stopped == "" && w.cancel != nil && sync.atomic_load(w.cancel) {
        w.stopped = "stopped: the call was given up"
    }
    if w.stopped == "" && time.tick_since(w.started) > LOOK_MS * time.Millisecond {
        w.stopped = "stopped: too much to look through, narrow the path or the pattern"
    }
    if w.stopped == "" && w.entries > LOOK_ENTRIES {
        w.stopped = "stopped: too many files, narrow the path"
    }
    return w.stopped != ""
}

@(private = "file")
SearchFile :: proc(w: ^Walk, full: string, shown: string) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    info, stat_error := os.stat(full, context.temp_allocator)
    if stat_error != nil || info.size > LOOK_FILE_MAX {
        w.skipped_files += 1
        return
    }
    data, read_error := os.read_entire_file(full, context.temp_allocator)
    if read_error != nil || slice.contains(data[:min(len(data), 4096)], 0) {
        w.skipped_files += 1
        return
    }
    rest: string = string(data)
    number: int
    for line in strings.split_lines_iterator(&rest) {
        number += 1
        if number % 256 == 0 && Spent(w) {
            return
        }
        runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()          // the matcher allocates per line
        if _, matched := regex.match(w.expression, line, &w.capture); !matched {
            continue
        }
        cut: int = min(len(line), LOOK_LINE_MAX)
        for cut > 0 && cut < len(line) && line[cut] & 0xC0 == 0x80 {
            cut -= 1
        }
        Emit(w, fmt.tprintf("%s:%d: %s", shown, number, line[:cut]))
        if w.stopped != "" {
            return
        }
    }
}

// The rules of the folder's .gitignore, if it has one. Not all of git: no [classes] (such a rule fits nothing), and only the files at and
// below the start of the walk are read.
@(private = "file")
IgnoreLoad :: proc(w: ^Walk, full: string, relative: string) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    path: string = fmt.tprintf("%s/.gitignore", full)
    info, stat_error := os.lstat(path, context.temp_allocator)
    if stat_error != nil || info.type != .Regular || info.size > IGNORE_FILE_MAX {
        return
    }
    data, read_error := os.read_entire_file(path, context.temp_allocator)
    if read_error != nil {
        return
    }
    rest: string = string(data)
    for raw in strings.split_lines_iterator(&rest) {
        line: string = strings.trim_right_space(raw)
        if line == "" || line[0] == '#' || w.rule_count >= len(w.rules) {
            continue
        }
        rule: IgnoreRule = {base = 0 if relative == "" else len(relative) + 1}
        if line[0] == '!' {
            rule.keep = true
            line = line[1:]
        }
        if strings.has_suffix(line, "/") {
            rule.folders_only = true
            line = strings.trim_right(line, "/")
        }
        rule.anchored = strings.contains_rune(line, '/')
        line = strings.trim_prefix(line, "/")
        if line == "" || len(line) > GLOB_MAX {
            continue
        }
        rule.length = copy(rule.pattern[:], line)
        w.rules[w.rule_count] = rule
        w.rule_count += 1
    }
}

// The last rule that fits decides, so a deeper file and a later line win.
@(private = "file")
Ignored :: proc(w: ^Walk, relative: string, name: string, folder: bool) -> bool {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    for i := w.rule_count - 1; i >= 0; i -= 1 {
        rule: ^IgnoreRule = &w.rules[i]
        if rule.folders_only && !folder {
            continue
        }
        if GlobMatch(string(rule.pattern[:rule.length]), relative[rule.base:] if rule.anchored else name) {
            return !rule.keep
        }
    }
    return false
}

// `prefix` is what is put before the names shown (the path as the agent gave it), `relative` the path from where the walk started.
@(private = "file")
WalkFolder :: proc(w: ^Walk, full: string, prefix: string, relative: string, depth: int) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    entries, error := os.read_all_directory_by_path(full, context.temp_allocator)
    if error != nil {
        return
    }
    rules_before: int = w.rule_count
    defer w.rule_count = rules_before
    IgnoreLoad(w, full, relative)
    // a folder's own files before what is below it: a walk that is cut off has then seen the near ones
    slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {
        if (a.type == .Directory) != (b.type == .Directory) {
            return b.type == .Directory
        }
        return a.name < b.name
    })
    for entry in entries {
        w.entries += 1
        if Spent(w) {
            StoppedAt(w, relative)
            return
        }
        below: string = entry.name if relative == "" else fmt.tprintf("%s/%s", relative, entry.name)
        if (entry.type == .Directory || entry.type == .Regular) && Ignored(w, below, entry.name, entry.type == .Directory) {
            w.ignored += 1
            continue
        }
        #partial switch entry.type {
        case .Directory:
            skipped := LOOK_SKIPPED
            if depth < LOOK_DEPTH && !slice.contains(skipped[:], entry.name) {
                WalkFolder(w, entry.fullpath, prefix, below, depth + 1)
            }
        case .Regular:
            if !Wanted(w, below) {
                continue
            }
            shown: string = fmt.tprintf("%s%s", prefix, below)
            if w.searching {
                SearchFile(w, entry.fullpath, shown)
            } else {
                Emit(w, shown)
            }
        }
        if w.stopped != "" {
            StoppedAt(w, relative)
            return
        }
    }
}

// The deepest folder says it first.
@(private = "file")
StoppedAt :: proc(w: ^Walk, relative: string) {
    if w.at_length == 0 {
        w.at_length = copy(w.at[:], relative if relative != "" else ".")
    }
}

@(private = "file")
Prefix :: proc(shown: string) -> string {
    trimmed, _ := strings.replace_all(shown, "\\", "/", context.temp_allocator)
    trimmed = strings.trim_right(trimmed, "/")
    for strings.has_prefix(trimmed, "./") {
        trimmed = trimmed[2:]
    }
    return "" if trimmed == "." || trimmed == "" else fmt.tprintf("%s/", trimmed)
}

@(private = "file")
Finish :: proc(w: ^Walk, nothing: string) -> string {
    if w.stopped != "" {
        fmt.sbprintf(&w.out, "(%s)\n", w.stopped)
        if w.at_length > 0 {
            fmt.sbprintf(&w.out, "(it was in %s; what comes after it was not looked at)\n", string(w.at[:w.at_length]))
        }
    }
    if w.ignored > 0 {
        fmt.sbprintf(&w.out, "(%d files and folders that .gitignore names were left out: give the path of one to look inside)\n", w.ignored)
    }
    if w.skipped_files > 0 {
        fmt.sbprintf(&w.out, "(%d binary or large files not searched)\n", w.skipped_files)
    }
    if w.found == 0 {
        return fmt.tprintf("%s\n%s", nothing, strings.to_string(w.out))
    }
    return strings.to_string(w.out)
}

// Without a pattern: what is in the folder. With one: every file below it that the pattern fits. `shown` is the path as it was asked for.
EmbedList :: proc(full: string, shown: string, glob: string, cancel: ^bool = nil) -> string {
    if !os.is_dir(full) {
        return "error: no such folder"
    }
    if len(glob) > GLOB_MAX {
        return "error: the pattern is too long"
    }
    w: Walk = {glob = glob, started = time.tick_now(), cancel = cancel}
    w.rules = make([]IgnoreRule, IGNORE_RULES, context.temp_allocator)
    w.out = strings.builder_make_len_cap(0, EMBED_OUTPUT_MAX + 256, context.temp_allocator)
    if glob != "" {
        WalkFolder(&w, full, Prefix(shown), "", 0)
        return Finish(&w, "(no file fits)")
    }
    entries, error := os.read_all_directory_by_path(full, context.temp_allocator)
    if error != nil {
        return "error: cannot read the folder"
    }
    slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {
        return a.name < b.name
    })
    for entry in entries {
        #partial switch entry.type {
        case .Directory:
            Emit(&w, fmt.tprintf("%s/", entry.name))
        case .Symlink:
            Emit(&w, fmt.tprintf("%s (a link, not followed)", entry.name))
        case:
            Emit(&w, fmt.tprintf("%s  %d", entry.name, entry.size))
        }
        if w.stopped != "" {
            break
        }
    }
    return Finish(&w, "(empty)")
}

// The lines that fit the regular expression, in one file or in every file below a folder (those `glob` fits), as "path:line: text".
EmbedSearch :: proc(full: string, shown: string, pattern: string, glob: string, ignore_case: bool, cancel: ^bool = nil) -> string {
    if pattern == "" || len(pattern) > LOOK_PATTERN_MAX || len(glob) > GLOB_MAX {
        return "error: the pattern is empty or too long"
    }
    // agents write this from habit, and this engine has no flags inside the expression
    wanted: string = strings.trim_prefix(pattern, "(?i)")
    flags: regex.Flags = {.Unicode, .Case_Insensitive} if ignore_case || wanted != pattern else {.Unicode}
    expression, expression_error := regex.create(wanted, flags, context.temp_allocator, context.temp_allocator)
    if expression_error != nil {
        return fmt.tprintf("error: not a regular expression (%v)", expression_error)
    }
    w: Walk = {glob = glob, searching = true, expression = expression, started = time.tick_now(), cancel = cancel}
    w.rules = make([]IgnoreRule, IGNORE_RULES, context.temp_allocator)
    w.capture = regex.preallocate_capture(context.temp_allocator)
    w.out = strings.builder_make_len_cap(0, EMBED_OUTPUT_MAX + 256, context.temp_allocator)
    switch {
    case os.is_dir(full):
        WalkFolder(&w, full, Prefix(shown), "", 0)
    case os.is_file(full):
        SearchFile(&w, full, shown)
    case:
        return "error: no such file or folder"
    }
    return Finish(&w, "(nothing found)")
}

// ---------------------------------------------------------------------------------------------------------------- on a thread

// One list or search at a time, with everything it needs and gives back in here (the thread shares nothing else).
LookJob :: struct {
    active: bool,
    id: u32,
    worker: ^thread.Thread,
    done: bool,                          // atomic: the result is there
    cancel: bool,                        // atomic
    searching: bool,
    ignore_case: bool,
    full: [LOOK_PATH_MAX]byte,
    shown: [LOOK_PATH_MAX]byte,
    pattern: [LOOK_PATTERN_MAX + 1]byte, // one over: a pattern that is too long is still seen to be
    glob: [GLOB_MAX + 1]byte,
    full_length, shown_length, pattern_length, glob_length: int,
    result: [EMBED_OUTPUT_MAX + 1024]byte,
    result_length: int,
}

@(private = "file")
LookThread :: proc(data: rawptr) {
    job: ^LookJob = cast(^LookJob)data
    full: string = string(job.full[:job.full_length])
    shown: string = string(job.shown[:job.shown_length])
    glob: string = string(job.glob[:job.glob_length])
    result: string
    if job.searching {
        result = EmbedSearch(full, shown, string(job.pattern[:job.pattern_length]), glob, job.ignore_case, &job.cancel)
    } else {
        result = EmbedList(full, shown, glob, &job.cancel)
    }
    job.result_length = copy(job.result[:], result)
    sync.atomic_store(&job.done, true)
}

// False: a path too long to hand over.
LookStart :: proc(job: ^LookJob, id: u32, searching: bool, full: string, shown: string, pattern: string, glob: string, ignore_case: bool) -> bool {
    assert(!job.active)
    if len(full) > LOOK_PATH_MAX || len(shown) > LOOK_PATH_MAX {
        return false
    }
    job.id, job.searching, job.ignore_case = id, searching, ignore_case
    job.done, job.cancel = false, false
    job.full_length = copy(job.full[:], full)
    job.shown_length = copy(job.shown[:], shown)
    job.pattern_length = copy(job.pattern[:], pattern)
    job.glob_length = copy(job.glob[:], glob)
    job.worker = thread.create_and_start_with_data(job, LookThread)
    job.active = job.worker != nil
    return job.active
}

// The result, once, when it is there. The string is the job's.
LookPoll :: proc(job: ^LookJob) -> (result: string, done: bool) {
    if !job.active || !sync.atomic_load(&job.done) {
        return
    }
    LookEnd(job)
    return string(job.result[:job.result_length]), true
}

// Gives the call up (it notices at the next file) and takes the thread back.
LookEnd :: proc(job: ^LookJob) {
    if !job.active {
        return
    }
    sync.atomic_store(&job.cancel, true)
    thread.join(job.worker)
    thread.destroy(job.worker)
    job.worker = nil
    job.active = false
}

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
GlobTest :: proc(t: ^testing.T) {
    fits: [][2]string = {
        {"*.odin", "a.odin"}, {"a?c", "abc"}, {"src/*.odin", "src/a.odin"}, {"**/*.odin", "a.odin"}, {"**/*.odin", "x/y/a.odin"},
        {"src/**", "src/x/y"}, {"src/**/a", "src/a"}, {"src/**/a", "src/x/y/a"}, {"*", "name"}, {"**", "x/y"}, {"a**b", "a/x/b"}, {"***", "x/y"}, {"**/b", "x/b"}, {"**/*", "a"},
    }
    for pair in fits {
        testing.expectf(t, GlobMatch(pair[0], pair[1]), "%q should fit %q", pair[0], pair[1])
    }
    misses: [][2]string = {
        {"*.odin", "a.md"}, {"*.odin", "x/a.odin"}, {"a?c", "a/c"}, {"src/*.odin", "src/x/a.odin"}, {"**/a.txt", "xa.txt"}, {"src/**/a", "srca"},
        {"a", "ab"}, {"ab", "a"}, {"**/b", "ab"}, {"a/**/b", "a/xb"}, {"*.txt", "txt"},
    }
    for pair in misses {
        testing.expectf(t, !GlobMatch(pair[0], pair[1]), "%q should not fit %q", pair[0], pair[1])
    }
    // many stars against a long name: bounded work, no backtracking
    stars: string = strings.repeat("*a", 40, context.temp_allocator)
    testing.expect(t, !GlobMatch(stars, strings.concatenate({strings.repeat("a", 39, context.temp_allocator), "b"}, context.temp_allocator)))
}

@(test)
EmbedListSearchTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("search")
    defer os.remove_all(folder)
    defer delete(folder)
    files: [][2]string = {
        {"readme.md", "Hello World\n"},
        {"src/main.odin", "package main\n// TODO: greet the world\nmain :: proc() {}\n"},
        {"src/deep/more.odin", "package deep\n// todo later\n"},
        {"node_modules/junk.odin", "TODO in a skipped folder\n"},
        {"data.bin", "TODO\x00binary"},
    }
    for file in files {
        testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/%s", folder, file[0]), file[1], false), "wrote"))
    }
    testing.expect_value(t, EmbedList(folder, ".", ""), "data.bin  11\nnode_modules/\nreadme.md  12\nsrc/\n")
    testing.expect_value(t, EmbedList(folder, ".", "*.odin"), "src/main.odin\nsrc/deep/more.odin\n")
    testing.expect_value(t, EmbedList(fmt.tprintf("%s/src", folder), "src", "**/*.odin"), "src/main.odin\nsrc/deep/more.odin\n")
    testing.expect_value(t, EmbedList(folder, ".", "*.zig"), "(no file fits)\n")
    testing.expect_value(t, EmbedList(fmt.tprintf("%s/readme.md", folder), "readme.md", ""), "error: no such folder")

    testing.expect_value(t, EmbedSearch(folder, ".", "TODO", "", false), "src/main.odin:2: // TODO: greet the world\n(1 binary or large files not searched)\n")
    testing.expect_value(t, EmbedSearch(folder, "./", "todo", "*.odin", true), "src/main.odin:2: // TODO: greet the world\nsrc/deep/more.odin:2: // todo later\n")
    testing.expect_value(t, EmbedSearch(fmt.tprintf("%s/readme.md", folder), "readme.md", `W\w+d$`, "", false), "readme.md:1: Hello World\n")
    testing.expect_value(t, EmbedSearch(folder, ".", "^main ::", "src/*.odin", false), "src/main.odin:3: main :: proc() {}\n")
    testing.expect_value(t, EmbedSearch(folder, ".", "nowhere", "*.md", false), "(nothing found)\n")
    testing.expect_value(t, EmbedSearch(folder, ".", "(?i)hello", "*.md", false), "readme.md:1: Hello World\n")
    testing.expect(t, strings.has_prefix(EmbedSearch(folder, ".", "(", "", false), "error: not a regular expression"))

    // an answer that would be too long says so
    testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/long.txt", folder), strings.repeat("match this line please\n", 2000, context.temp_allocator), false), "wrote"))
    long: string = EmbedSearch(folder, ".", "match", "long.txt", false)
    testing.expect(t, len(long) <= EMBED_OUTPUT_MAX + 256 && strings.contains(long, "(the answer is full: narrow the path or the pattern)\n(it was in .; "))
}

@(test)
LookIgnoreTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("ignore")
    defer os.remove_all(folder)
    defer delete(folder)
    files: [][2]string = {
        {".gitignore", "# built\r\n*.log\n!keep.log\nbuild/\n/top.txt\ndocs/*.tmp\n"},
        {"a.txt", "needle\n"},
        {"top.txt", "needle\n"},
        {"x.log", "needle\n"},
        {"keep.log", "needle\n"},
        {"build/out.txt", "needle\n"},
        {"docs/n.tmp", "needle\n"},
        {"docs/top.txt", "needle\n"},
        {"sub/.gitignore", "own.txt\n!deep.log\n"},
        {"sub/own.txt", "needle\n"},
        {"sub/deep.log", "needle\n"},
        {"own.txt", "needle\n"},
    }
    for file in files {
        testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/%s", folder, file[0]), file[1], false), "wrote"))
    }
    listed: string = EmbedList(folder, ".", "**/*.*")
    testing.expect(t, strings.has_prefix(listed, ".gitignore\na.txt\nkeep.log\nown.txt\ndocs/top.txt\nsub/.gitignore\nsub/deep.log\n(5 files and folders that .gitignore names were left out"), listed)
    testing.expect(t, strings.has_prefix(EmbedSearch(folder, ".", "needle", "*.log", false), "keep.log:1: needle\nsub/deep.log:1: needle\n"))
    // asked for by its path, an ignored folder or file is looked into
    testing.expect_value(t, EmbedSearch(fmt.tprintf("%s/build", folder), "build", "needle", "", false), "build/out.txt:1: needle\n")
    testing.expect_value(t, EmbedSearch(fmt.tprintf("%s/x.log", folder), "x.log", "needle", "", false), "x.log:1: needle\n")

    // on its thread: the same answer, and a call that is given up says so
    job: ^LookJob = new(LookJob)
    defer free(job)
    testing.expect(t, LookStart(job, 7, true, folder, ".", "needle", "a.txt", false))
    result: string
    done: bool
    for deadline := time.tick_now(); !done && time.tick_since(deadline) < 20 * time.Second; {
        result, done = LookPoll(job)
        time.sleep(time.Millisecond)
    }
    testing.expect(t, done && !job.active)
    testing.expect(t, strings.has_prefix(result, "a.txt:1: needle\n"), result)
    given_up: bool = true
    testing.expect(t, strings.contains(EmbedSearch(folder, ".", "needle", "", false, &given_up), "stopped: the call was given up"))
    testing.expect(t, LookStart(job, 8, false, folder, ".", "", "**", false))
    LookEnd(job)
    testing.expect(t, !job.active)
}
