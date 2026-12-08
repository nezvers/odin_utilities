#+build !js
// Looking around in a folder for a borrowed agent (embed.odin): list and search, done here by amsg, so that it needs no shell and, inside
// the working folder, no question. Both are bounded (time, entries, depth, size of the answer) because they run in the loop that also keeps
// the channel alive, and neither follows a link: a link in the folder must not be a way out of it.
package ai_messaging

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:text/regex"
import "core:time"

LOOK_MS :: 1500                        // the longest one call looks
LOOK_DEPTH :: 24
LOOK_ENTRIES :: 20000                  // files and folders looked at
LOOK_FILE_MAX :: 1024 * 1024           // a larger file is not searched
LOOK_LINE_MAX :: 200                   // of a line that matches
LOOK_PATTERN_MAX :: 200
GLOB_MAX :: 128

// Folders that are left out of a walk (unless the walk starts in one): large, and not what is looked for.
LOOK_SKIPPED :: [?]string{".git", "node_modules", "__pycache__"}

@(private = "file")
Walk :: struct {
    out: strings.Builder,                // allocated once: nothing of a walk grows it
    glob: string,
    searching: bool,
    expression: regex.Regular_Expression,
    capture: regex.Capture,
    started: time.Tick,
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

// `prefix` is what is put before the names shown (the path as the agent gave it), `relative` the path from where the walk started.
@(private = "file")
WalkFolder :: proc(w: ^Walk, full: string, prefix: string, relative: string, depth: int) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    entries, error := os.read_all_directory_by_path(full, context.temp_allocator)
    if error != nil {
        return
    }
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
    if w.skipped_files > 0 {
        fmt.sbprintf(&w.out, "(%d binary or large files not searched)\n", w.skipped_files)
    }
    if w.found == 0 {
        return fmt.tprintf("%s\n%s", nothing, strings.to_string(w.out))
    }
    return strings.to_string(w.out)
}

// Without a pattern: what is in the folder. With one: every file below it that the pattern fits. `shown` is the path as it was asked for.
EmbedList :: proc(full: string, shown: string, glob: string) -> string {
    if !os.is_dir(full) {
        return "error: no such folder"
    }
    if len(glob) > GLOB_MAX {
        return "error: the pattern is too long"
    }
    w: Walk = {glob = glob, started = time.tick_now()}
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
EmbedSearch :: proc(full: string, shown: string, pattern: string, glob: string, ignore_case: bool) -> string {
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
    w: Walk = {glob = glob, searching = true, expression = expression, started = time.tick_now()}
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
