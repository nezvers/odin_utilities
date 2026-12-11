package pty

import "core:os"
import "core:strings"
import "core:sys/windows"

// ConPTY: the console host (conhost) runs the program and turns what it does to its console into a stream of escape sequences (output pipe),
// keys arrive through the input pipe. conhost draws its own idea of the screen and sends the differences, so the stream is not what the program wrote
// byte for byte: the emulator sees a complete, consistent terminal output, which is all `vt` needs.
foreign import kernel32 "system:Kernel32.lib"

foreign kernel32 {
    ResizePseudoConsole :: proc(hPC: windows.HPCON, size: windows.COORD) -> windows.HRESULT ---
}

Pty :: struct {
    pc: windows.HPCON,
    input: windows.HANDLE,                               // written by us: the program's keys
    output: windows.HANDLE,                              // read by us: what the program shows
    process: windows.HANDLE,
    thread: windows.HANDLE,
    columns: int,
    rows: int,
    ended: bool,
    exit_code: int,
}

DefaultShell :: proc() -> string {
    if shell := os.get_env("COMSPEC", context.temp_allocator); shell != "" {
        return shell
    }
    return "cmd.exe"
}

// One command line as CreateProcess wants it: arguments with spaces or quotes are quoted the way the C runtime reads them back.
@(private)
CommandLine :: proc(command: []string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for argument, index in command {
        if index > 0 {
            strings.write_byte(&builder, ' ')
        }
        if argument != "" && !strings.contains_any(argument, " \t\"") {
            strings.write_string(&builder, argument)
            continue
        }
        strings.write_byte(&builder, '"')
        backslashes: int
        for b in transmute([]u8)argument {
            switch b {
            case '\\':
                backslashes += 1
            case '"':
                for _ in 0 ..< backslashes * 2 + 1 {
                    strings.write_byte(&builder, '\\')
                }
                backslashes = 0
                strings.write_byte(&builder, '"')
                continue
            case:
                for _ in 0 ..< backslashes {
                    strings.write_byte(&builder, '\\')
                }
                backslashes = 0
            }
            if b != '\\' {
                strings.write_byte(&builder, b)
            }
        }
        for _ in 0 ..< backslashes * 2 {
            strings.write_byte(&builder, '\\')
        }
        strings.write_byte(&builder, '"')
    }
    return strings.to_string(builder)
}

// The command line to start. A line for the shell goes to cmd.exe as it was written: it does not read the quoting of the C runtime, and with `/s` it takes
// everything between the first and the last quote.
@(private)
StartLine :: proc(config: PtyConfig) -> string {
    // another shell (PowerShell, bash) takes the line as `-c`, which `PtyCommand` writes
    shell: string = ShellOf(config)
    cmd: bool = strings.has_suffix(strings.to_lower(shell, context.temp_allocator), "cmd.exe") || strings.equal_fold(shell, "cmd")
    if len(config.command) == 0 && config.line != "" && cmd {
        return strings.concatenate({CommandLine({shell}), ` /d /s /c "`, config.line, `"`}, context.temp_allocator)
    }
    return CommandLine(PtyCommand(config))
}

// True when the line of an environment block ("NAME=value") is about a name one of the changes names. Names do not differ by case on Windows. A line may start
// with `=` (the folders of the drives): the name ends at the next one.
@(private)
Changed :: proc(line: []u16, changes: []string) -> bool {
    text, _ := windows.utf16_to_utf8(line, context.temp_allocator)
    end: int = strings.index_byte(text[min(1, len(text)):], '=')
    name: string = text[:end + 1] if end >= 0 else text
    for change in changes {
        other: string = change
        if equals := strings.index_byte(change, '='); equals >= 0 {
            other = change[:equals]
        }
        if strings.equal_fold(name, other) {
            return true
        }
    }
    return false
}

// The environment of this program with the changes, as the double zero terminated block CreateProcessW takes (UTF-16, temp memory). Also for a program started
// without a pseudo console.
EnvironmentBlock :: proc(extra: []string) -> []u16 {
    block: [dynamic]u16 = make([dynamic]u16, context.temp_allocator)
    strings_block: windows.LPWCH = windows.GetEnvironmentStringsW()
    if strings_block != nil {
        current: [^]u16 = ([^]u16)(strings_block)
        at: int
        for current[at] != 0 {
            start: int = at
            for current[at] != 0 {
                at += 1
            }
            if !Changed(current[start:at], extra) {
                append(&block, ..current[start:at])
                append(&block, 0)
            }
            at += 1
        }
        windows.FreeEnvironmentStringsW(strings_block)
    }
    for entry in extra {
        if strings.index_byte(entry, '=') < 0 {
            continue                                     // only removes
        }
        text: []u16 = windows.utf8_to_utf16(entry, context.temp_allocator)
        append(&block, ..text)
        append(&block, 0)
    }
    append(&block, 0)
    return block[:]
}

@(private)
NativeOpen :: proc(p: ^Pty, config: PtyConfig) -> bool {
    input_read, input_write, output_read, output_write: windows.HANDLE
    if !windows.CreatePipe(&input_read, &input_write, nil, 0) {
        return false
    }
    if !windows.CreatePipe(&output_read, &output_write, nil, 0) {
        windows.CloseHandle(input_read)
        windows.CloseHandle(input_write)
        return false
    }
    pc: windows.HPCON
    size: windows.COORD = {windows.SHORT(config.columns), windows.SHORT(config.rows)}
    hr: windows.HRESULT = windows.CreatePseudoConsole(size, input_read, output_write, 0, &pc)
    // conhost holds its own copies of these two ends now
    windows.CloseHandle(input_read)
    windows.CloseHandle(output_write)
    if hr < 0 {
        windows.CloseHandle(input_write)
        windows.CloseHandle(output_read)
        return false
    }

    attributes_size: windows.SIZE_T
    windows.InitializeProcThreadAttributeList(nil, 1, 0, &attributes_size)
    attributes_memory: []byte = make([]byte, int(attributes_size), context.temp_allocator)
    attributes: windows.LPPROC_THREAD_ATTRIBUTE_LIST = windows.LPPROC_THREAD_ATTRIBUTE_LIST(raw_data(attributes_memory))
    ok: bool = bool(windows.InitializeProcThreadAttributeList(attributes, 1, 0, &attributes_size))
    ok = ok && bool(windows.UpdateProcThreadAttribute(attributes, 0, windows.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, windows.PVOID(pc), size_of(windows.HPCON), nil, nil))
    process_information: windows.PROCESS_INFORMATION
    if ok {
        startup: windows.STARTUPINFOEXW
        startup.StartupInfo.cb = size_of(windows.STARTUPINFOEXW)
        startup.lpAttributeList = attributes
        // a parent whose own streams are redirected would hand them down: INVALID_HANDLE_VALUE says the program takes the ones of the pseudo console
        startup.StartupInfo.dwFlags = windows.STARTF_USESTDHANDLES
        startup.StartupInfo.hStdInput, startup.StartupInfo.hStdOutput, startup.StartupInfo.hStdError = windows.INVALID_HANDLE_VALUE, windows.INVALID_HANDLE_VALUE, windows.INVALID_HANDLE_VALUE
        command_line: windows.wstring = windows.utf8_to_wstring(StartLine(config), context.temp_allocator)
        folder: windows.wstring
        if config.folder != "" {
            folder = windows.utf8_to_wstring(config.folder, context.temp_allocator)
        }
        environment: []u16
        flags: windows.DWORD = windows.EXTENDED_STARTUPINFO_PRESENT
        extra: [dynamic]string = make([dynamic]string, context.temp_allocator)
        append(&extra, ..config.environment)
        has_term: bool
        for entry in config.environment {
            has_term ||= strings.has_prefix(entry, "TERM=")
        }
        if !has_term {
            append(&extra, "TERM=xterm-256color")
        }
        environment = EnvironmentBlock(extra[:])
        flags |= windows.CREATE_UNICODE_ENVIRONMENT
        ok = bool(windows.CreateProcessW(nil, command_line, nil, nil, false, flags, raw_data(environment), folder, &startup.StartupInfo, &process_information))
    }
    windows.DeleteProcThreadAttributeList(attributes)
    if !ok {
        windows.CloseHandle(output_read)
        windows.ClosePseudoConsole(pc)
        windows.CloseHandle(input_write)
        return false
    }
    p.pc, p.input, p.output = pc, input_write, output_read
    p.process, p.thread = process_information.hProcess, process_information.hThread
    return true
}

@(private)
Available :: proc(p: ^Pty) -> (count: int, ok: bool) {
    available: u32
    if !windows.PeekNamedPipe(p.output, nil, 0, nil, &available, nil) {
        return 0, false
    }
    return int(available), true
}

@(private)
NativeRead :: proc(p: ^Pty, buffer: []byte) -> (count: int, status: PtyRead_Status) {
    if p.output == nil {
        return 0, .CLOSED
    }
    available, ok := Available(p)
    if ok && available > 0 && len(buffer) > 0 {
        got: windows.DWORD
        if windows.ReadFile(p.output, raw_data(buffer), windows.DWORD(min(len(buffer), available)), &got, nil) && got > 0 {
            return int(got), .DATA
        }
    }
    if !ok {
        return 0, .CLOSED
    }
    if alive, _ := NativeAlive(p); !alive {
        // the program ended: what conhost still had was written before it; nothing more is coming once the pipe is empty
        if available, ok = Available(p); ok && available > 0 {
            return 0, .EMPTY
        }
        return 0, .CLOSED
    }
    return 0, .EMPTY
}

@(private)
NativeWrite :: proc(p: ^Pty, data: []byte) -> bool {
    rest: []byte = data
    for len(rest) > 0 {
        wrote: windows.DWORD
        if !windows.WriteFile(p.input, raw_data(rest), windows.DWORD(len(rest)), &wrote, nil) || wrote == 0 {
            return false
        }
        rest = rest[wrote:]
    }
    return true
}

@(private)
NativeResize :: proc(p: ^Pty, columns: int, rows: int) -> bool {
    return ResizePseudoConsole(p.pc, {windows.SHORT(columns), windows.SHORT(rows)}) >= 0
}

@(private)
NativeWait :: proc(p: ^Pty, milliseconds: int) -> bool {
    waited: int
    for {
        available, ok := Available(p)
        if !ok || available > 0 {
            return true
        }
        if alive, _ := NativeAlive(p); !alive {
            return true
        }
        if waited >= milliseconds {
            return false
        }
        windows.Sleep(1)
        waited += 1
    }
}

@(private)
NativeAlive :: proc(p: ^Pty) -> (alive: bool, exit_code: int) {
    if p.ended {
        return false, p.exit_code
    }
    if p.process == nil {
        return false, 0
    }
    code: windows.DWORD
    if !windows.GetExitCodeProcess(p.process, &code) || code == 259 {       // STILL_ACTIVE
        return true, 0
    }
    p.ended, p.exit_code = true, int(code)
    return false, p.exit_code
}

@(private)
NativeClose :: proc(p: ^Pty) {
    if p.process == nil && p.pc == nil {
        return
    }
    if alive, _ := NativeAlive(p); alive {
        windows.TerminateProcess(p.process, 1)
        windows.WaitForSingleObject(p.process, 1000)
    }
    // the output pipe is closed first: ClosePseudoConsole could wait for somebody to read what conhost still wants to say
    windows.CloseHandle(p.output)
    windows.ClosePseudoConsole(p.pc)
    windows.CloseHandle(p.input)
    windows.CloseHandle(p.process)
    windows.CloseHandle(p.thread)
}

@(private)
NativeFolder :: proc(p: ^Pty) -> (folder: string, ok: bool) {
    return "", false                                     // only the memory of the program has it; shells that say it themselves (OSC 7) are heard
}
