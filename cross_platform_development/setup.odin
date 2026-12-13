#+build !js
// Setup: walks through the tools that are missing. What can be downloaded is, after a question and checked against the published checksum; for the rest the person is told what to do and the
// setup waits, then looks for the result instead of taking their word. Quitting loses nothing: the next run starts at what is still missing. Without a person at the keyboard nothing is
// asked: the steps are listed.
package cross_dev

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

Setup_Options :: struct {
    dir:         string,        // ToolsDir
    interactive: bool,
    // one line the person typed; false when there is nothing more to read
    read_line:   proc(user: rawptr) -> (line: string, ok: bool),
    open_page:   proc(user: rawptr, url: string),
    user:        rawptr,
    out:         ^strings.Builder,      // nil: the screen
}

Setup_Result :: struct {
    ready, skipped, missing: int,
    quit: bool,
}

@(private)
say :: proc(options: ^Setup_Options, format: string, args: ..any) {
    if options.out != nil {
        fmt.sbprintfln(options.out, format, ..args)
    } else {
        fmt.printfln(format, ..args)
    }
}

// The archive of this system, false when the tool has none
DownloadFor :: proc(tool: Tool) -> (download: Download, ok: bool) {
    for entry in tool.downloads {
        if entry.os == ODIN_OS && entry.arch == ODIN_ARCH { return entry, true }
    }
    return {}, false
}

// What the person has to do for a tool that is not downloaded
@(private)
instructions :: proc(options: ^Setup_Options, tool: Tool) {
    switch {
    case tool.kind == .PROBE && ODIN_OS == .Windows:
        say(options, "  In a terminal of your own (the first only when you have no WSL, it needs administrator rights and a restart):")
        say(options, "      wsl --install -d %s", LinuxDistro())
        say(options, "      wsl -d %s -- sudo apt-get install -y gcc-aarch64-linux-gnu qemu-user", LinuxDistro())
    case tool.kind == .PROBE:
        say(options, "  In a terminal of your own:")
        say(options, "      sudo apt-get install -y gcc-aarch64-linux-gnu qemu-user")
    case tool.command != "":
        say(options, "  In a terminal of your own (%s):", "PowerShell as administrator if it asks for rights" if ODIN_OS == .Windows else "it may ask for your password")
        say(options, "      %s", tool.command)
    case:
        if tool.kind == .MANUAL { say(options, "  Its licence is yours to accept, so it is not downloaded for you.") }
        say(options, "  1. Get it from this page%s:", fmt.tprintf(" (last used here: %s)", tool.pinned) if tool.pinned != "" else "")
        say(options, "         %s", tool.page)
        say(options, "  2. Unpack it into: %s/%s/", options.dir, tool.id)
    }
    if tool.command != "" && tool.page != "" { say(options, "  Other ways to get it: %s", tool.page) }
}

FileSha256 :: proc(path: string, allocator := context.temp_allocator) -> (hex: string, ok: bool) {
    file, open_error := os.open(path)
    if open_error != nil { return "", false }
    defer os.close(file)
    ctx: sha2.Context_256
    sha2.init_256(&ctx)
    piece: [64 * 1024]u8
    for {
        count, read_error := os.read(file, piece[:])
        if count > 0 { sha2.update(&ctx, piece[:count]) }
        if read_error != nil || count <= 0 { break }
    }
    digest: [sha2.DIGEST_SIZE_256]u8
    sha2.final(&ctx, digest[:])
    builder: strings.Builder
    strings.builder_init(&builder, allocator)
    for byte in digest { fmt.sbprintf(&builder, "%02x", byte) }
    return strings.to_string(builder), true
}

// Downloads a file and checks it against its SHA-256; "" when `path` holds it now, else what failed (and nothing is left there)
DownloadFile :: proc(url, sha256, path: string) -> string {
    // curl shows its progress on the screen itself
    process, start_error := os.process_start({command = {"curl", "-fL", "--retry", "3", "--progress-bar", "-o", path, url}, stderr = os.stderr})
    if start_error != nil { return "curl could not be started" }
    state, wait_error := os.process_wait(process)
    if wait_error != nil || state.exit_code != 0 { return "the download failed" }
    actual, hashed := FileSha256(path)
    if !hashed || actual != sha256 {
        os.remove(path)
        return "the file does not have the published checksum, it was deleted"
    }
    return ""
}

// Fetches the archive, checks it and unpacks it into `<dir>/<id>/<version>`. "" on success, else what went wrong. It is unpacked beside that and renamed when complete, so an interrupted run
// leaves nothing that looks installed.
Fetch :: proc(tool: Tool, download: Download, dir: string) -> string {
    target: string = fmt.tprintf("%s/%s", dir, tool.id)
    if !os.exists(target) && os.make_directory_all(target) != nil { return fmt.tprintf("cannot make %s", target) }
    archive: string = fmt.tprintf("%s/download%s", target, ".zip" if strings.has_suffix(download.url, ".zip") else ".tar.xz")
    defer os.remove(archive)
    if problem := DownloadFile(download.url, download.sha256, archive); problem != "" { return problem }
    // on Windows the tar of the system reads zip files, the tar of Git for Windows (often first in PATH) does not
    tar: string = "C:/Windows/System32/tar.exe" when ODIN_OS == .Windows else "tar"
    partial: string = fmt.tprintf("%s/%s", target, UNPACKING)
    os.remove_all(partial)
    if os.make_directory_all(partial) != nil { return fmt.tprintf("cannot make %s", partial) }
    defer os.remove_all(partial)
    unpacked, _, errors, run_error := os.process_exec({command = {tar, "-xf", archive, "-C", partial}}, context.temp_allocator)
    if run_error != nil || unpacked.exit_code != 0 { return fmt.tprintf("unpacking failed: %s", strings.trim_space(string(errors))) }
    complete: string = fmt.tprintf("%s/%s", target, tool.pinned)
    os.remove_all(complete)
    if os.rename(partial, complete) != nil { return fmt.tprintf("cannot rename %s", partial) }
    return ""
}

@(private)
Answer :: enum { AGAIN, SKIP, QUIT, OPEN, FOLDER, DOWNLOAD }

@(private)
ask :: proc(options: ^Setup_Options, question: string) -> (answer: Answer, folder: string) {
    say(options, "  %s", question)
    line, ok := options.read_line(options.user)
    if !ok { return .QUIT, "" }
    text: string = strings.trim_space(line)
    switch text {
    case "": return .AGAIN, ""
    case "s", "S": return .SKIP, ""
    case "q", "Q": return .QUIT, ""
    case "o", "O": return .OPEN, ""
    case "d", "D": return .DOWNLOAD, ""
    }
    // a path dragged into a terminal comes in quotes
    return .FOLDER, strings.trim(text, `"'`)
}

// One missing tool with a person: asks, waits, looks again, until it is there, skipped or the person quits
@(private)
walk :: proc(options: ^Setup_Options, tool: Tool) -> (ready, quit: bool) {
    download, downloadable := DownloadFor(tool)
    downloadable = downloadable && tool.kind == .DOWNLOAD
    if downloadable {
        say(options, "  Download %s from:", tool.pinned)
        say(options, "      %s", download.url)
        say(options, "  into %s/%s/ (a few hundred MB, checked against the published checksum).", options.dir, tool.id)
    } else {
        instructions(options, tool)
    }
    for {
        question: string = "d = download    <folder> = I have it there    s = skip    q = quit" if downloadable else
            "Enter = I have done it    <folder> = it is there    o = open the page    s = skip    q = quit"
        answer, folder := ask(options, question)
        switch answer {
        case .SKIP: return false, false
        case .QUIT: return false, true
        case .OPEN:
            if tool.page != "" && options.open_page != nil { options.open_page(options.user, tool.page) }
            continue
        case .DOWNLOAD:
            if !downloadable { continue }
            if problem := Fetch(tool, download, options.dir); problem != "" {
                say(options, "  %s. You can get it by hand instead:", problem)
                downloadable = false
                instructions(options, tool)
                continue
            }
        case .FOLDER:
            // the Linux side keeps a path of Linux, the others the folder that really holds the programs
            where_: string = folder if tool.kind == .PROBE else FolderUnder(folder, tool.programs)
            if where_ == "" {
                say(options, "  %s not found in %s", strings.join(tool.programs, ", ", context.temp_allocator), folder)
                continue
            }
            if !Remember(options.dir, tool.id, where_) { say(options, "  the folder could not be remembered (%s)", options.dir) }
        case .AGAIN:
            if downloadable { continue }
        }
        if found := Find(tool, options.dir); found.ok {
            say(options, "  found: %s %s", found.folder, found.version)
            return true, false
        }
        if tool.kind == .PROBE {
            say(options, "  still not answering: aarch64-linux-gnu-gcc and qemu-aarch64 in %s", "WSL" if ODIN_OS == .Windows else "the system")
        } else {
            say(options, "  still not found: %s", strings.join(tool.programs, ", ", context.temp_allocator))
        }
    }
}

// An installed compiler that is behind: offers the pinned one beside it. The folder is remembered, so it is used before the older one in PATH. True when the person quits.
@(private)
upgrade :: proc(options: ^Setup_Options, tool: Tool, found: Found) -> (quit: bool) {
    download, ok := DownloadFor(tool)
    if !ok { return false }
    say(options, "  It is older than %s: %s", tool.pinned, found.version)
    answer, _ := ask(options, "d = download the newer one beside it    Enter = keep this one    q = quit")
    if answer == .QUIT { return true }
    if answer != .DOWNLOAD { return false }
    if problem := Fetch(tool, download, options.dir); problem != "" {
        say(options, "  %s; the old one stays in use", problem)
        return false
    }
    folder: string = FolderUnder(fmt.tprintf("%s/%s/%s", options.dir, tool.id, tool.pinned), tool.programs)
    if folder != "" && Remember(options.dir, tool.id, folder) { say(options, "  now used: %s", folder) }
    return false
}

Setup :: proc(tools: []Tool, options: ^Setup_Options) -> (result: Setup_Result) {
    for tool, i in tools {
        found: Found = Find(tool, options.dir)
        if found.ok {
            result.ready += 1
            say(options, "[%d/%d] %s: ready (%s)", i + 1, len(tools), tool.name, found.folder)
            if Older(tool, found) && options.interactive && !result.quit { result.quit = upgrade(options, tool, found) }
            continue
        }
        if result.quit {
            result.missing += 1
            continue
        }
        say(options, "[%d/%d] %s: %s", i + 1, len(tools), tool.name, tool.purpose)
        if !options.interactive {
            if download, ok := DownloadFor(tool); ok && tool.kind == .DOWNLOAD {
                say(options, "  can be downloaded by running setup in a terminal: %s", download.url)
            } else {
                instructions(options, tool)
            }
            result.missing += 1
            continue
        }
        ready, quit := walk(options, tool)
        switch {
        case ready: result.ready += 1
        case quit:
            result.quit = true
            result.missing += 1
        case: result.skipped += 1
        }
    }
    say(options, "%d ready, %d skipped, %d missing", result.ready, result.skipped, result.missing)
    return result
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private = "file")
Script :: struct {
    lines: []string,
    at: int,
    opened: string,
}

@(private = "file")
script_line :: proc(user: rawptr) -> (string, bool) {
    script: ^Script = (^Script)(user)
    if script.at >= len(script.lines) { return "", false }
    script.at += 1
    return script.lines[script.at - 1], true
}

@(private = "file")
script_open :: proc(user: rawptr, url: string) { (^Script)(user).opened = url }

@(test)
test_setup_waits_looks_again_and_remembers_the_folder :: proc(t: ^testing.T) {
    dir: string = "cross_dev_test_setup"
    os.remove_all(dir)
    defer os.remove_all(dir)
    testing.expect(t, os.make_directory_all(fmt.tprintf("%s/elsewhere/bin", dir)) == nil)
    program: string = "cross_dev_fake.exe" if ODIN_OS == .Windows else "cross_dev_fake"
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/elsewhere/bin/%s", dir, program), "x") == nil)
    tools: []Tool = {
        {id = "first", name = "First", kind = .MANUAL, programs = {"cross_dev_fake"}, page = "https://example.org/first"},
        {id = "second", name = "Second", kind = .MANUAL, programs = {"cross_dev_absent"}},
        {id = "third", name = "Third", kind = .MANUAL, programs = {"cross_dev_absent"}},
        {id = "fourth", name = "Fourth", kind = .MANUAL, programs = {"cross_dev_absent"}},
    }
    // First: open the page, Enter too early, a wrong folder, the right one in quotes. Second: skipped. Third: quit.
    script: Script = {lines = {"o", "", fmt.tprintf("%s/nowhere", dir), fmt.tprintf("\"%s/elsewhere\"", dir), "s", "q"}}
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {dir = fmt.tprintf("%s/tools", dir), interactive = true, read_line = script_line, open_page = script_open, user = &script, out = &out}
    result: Setup_Result = Setup(tools, &options)
    testing.expect_value(t, result, Setup_Result{ready = 1, skipped = 1, missing = 2, quit = true})
    testing.expect_value(t, script.opened, "https://example.org/first")
    testing.expect_value(t, script.at, len(script.lines))
    testing.expect(t, strings.contains(strings.to_string(out), "still not found") && strings.contains(strings.to_string(out), "not found in"))
    testing.expect_value(t, Remembered(fmt.tprintf("%s/tools", dir), "first"), fmt.tprintf("%s/elsewhere/bin", dir))

    // the next run starts at what is still missing
    script = {}
    again: Setup_Result = Setup(tools[:1], &options)
    testing.expect_value(t, again, Setup_Result{ready = 1})
}

@(test)
test_setup_asks_nothing_without_a_person :: proc(t: ^testing.T) {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {dir = "cross_dev_test_quiet", out = &out}       // read_line is nil: asking would crash
    tools: []Tool = {{id = "first", name = "First", kind = .MANUAL, programs = {"cross_dev_absent"}, page = "https://example.org/first"}}
    result: Setup_Result = Setup(tools, &options)
    testing.expect_value(t, result, Setup_Result{missing = 1})
    testing.expect(t, strings.contains(strings.to_string(out), "https://example.org/first"))
}

@(test)
test_a_file_is_hashed :: proc(t: ^testing.T) {
    path: string = "cross_dev_hash_test.txt"
    testing.expect(t, os.write_entire_file(path, "abc") == nil)
    defer os.remove(path)
    hex, ok := FileSha256(path)
    testing.expect(t, ok)
    testing.expect_value(t, hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}
