#+build !js
// A board on a debug probe (ST-Link and others openocd knows), over SWD: what is connected, loading a program into its RAM and starting it, writing its internal flash and reading words.
// Every way it can fail to connect has a `Problem` with what a person does about it; `ProbeBoard` walks through them and looks again.
package cross_dev

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

Probe :: struct {
    openocd:     string,        // the folder of openocd (Find of openocd)
    interface_:  string,        // "" : "interface/stlink.cfg"
    target:      string,        // "" : "target/stm32h7x.cfg"
    under_reset: bool,          // hold the chip in reset while connecting: for a program that sleeps or takes the debug pins
    // how openocd is run, nil: `Run`. The tests answer in its place.
    run:         proc(user: rawptr, command: []string) -> Ran,
    user:        rawptr,
}

Problem :: enum {
    NONE,
    NO_PROBE,       // openocd cannot open a probe
    NO_ACCESS,      // the system refuses the USB device
    BUSY,           // another program has it
    NO_POWER,       // the probe sees no voltage on the board
    NO_TARGET,      // probe and power, but the chip does not answer
    OTHER,
}

ST_DRIVER_PAGE :: "https://www.st.com/en/development-tools/stsw-link009.html"

Chip :: struct {
    voltage:  f64,
    core:     string,       // "Cortex-M7 r1p1"
    device:   string,       // "STM32H74x/75x"
    flash_kb: int,
}

// What the output of a run that failed says is wrong
Diagnose :: proc(code: int, text: string) -> Problem {
    if code == 0 { return .NONE }
    lower: string = strings.to_lower(text, context.temp_allocator)
    has :: proc(text: string, words: ..string) -> bool {
        for word in words { if strings.contains(text, word) { return true } }
        return false
    }
    if has(lower, "libusb_error_access") { return .NO_ACCESS }
    if has(lower, "libusb_error_busy", "already in use") { return .BUSY }
    if at := strings.index(lower, "target voltage:"); at >= 0 && voltage_at(lower[at:]) < 1.5 { return .NO_POWER }
    if has(lower, "target voltage may be too low") { return .NO_POWER }
    if has(lower, "open failed", "no device found", "unable to open", "no st-link") { return .NO_PROBE }
    if has(lower, "init mode failed", "unable to connect to the target", "error connecting dp", "examination failed") { return .NO_TARGET }
    return .OTHER
}

// What a person does about it, one step per line
Advice :: proc(problem: Problem) -> string {
    switch problem {
    case .NONE: return ""
    case .NO_PROBE:
        if ODIN_OS == .Windows { return "connect the probe's USB cable; if it is connected, install ST's driver (the page) and connect it again; close programs that use the probe" }
        return "connect the probe's USB cable, try another cable or port; close programs that use the probe"
    case .NO_ACCESS: return "allow your user to use the probe: copy openocd's `60-openocd.rules` to /etc/udev/rules.d/, then `sudo udevadm control --reload-rules` and connect the probe again"
    case .BUSY: return "close the other debugger or programmer that uses the probe (an IDE, another openocd, STM32CubeProgrammer)"
    case .NO_POWER: return "power the board (its own USB cable or supply): the probe does not power it; check that the debug cable's voltage pin is connected"
    case .NO_TARGET: return "check the debug cable and its direction (red stripe at pin 1), then press the board's RESET button and try again"
    case .OTHER: return "see the output above; unplugging the probe and the board and connecting them again clears most of these"
    }
    return ""
}

// Voltage, core, device and flash size from what openocd says
ParseChip :: proc(text: string) -> (chip: Chip) {
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        lower: string = strings.to_lower(line, context.temp_allocator)
        if at := strings.index(lower, "target voltage:"); at >= 0 { chip.voltage = voltage_at(lower[at:]) }
        if at := strings.index(line, "Cortex-"); at >= 0 {
            if end := strings.index(line[at:], " processor detected"); end >= 0 { chip.core = strings.trim_space(line[at:][:end]) }
        }
        if at := strings.index(line, "Device: "); at >= 0 { chip.device = strings.trim_space(line[at + len("Device: "):]) }
        if at := strings.index(line, "flash size probed value "); at >= 0 {
            number: string = strings.trim_space(line[at + len("flash size probed value "):])
            chip.flash_kb, _ = strconv.parse_int(strings.trim_right(number, "k"))
        }
    }
    return
}

@(private = "file")
voltage_at :: proc(line: string) -> f64 {
    fields: []string = strings.fields(line, context.temp_allocator)
    if len(fields) < 3 { return 0 }
    value, _ := strconv.parse_f64(fields[2])
    return value
}

// openocd with the probe and target, `script` after `init`; it ends by itself
ProbeRun :: proc(probe: Probe, script: string, allocator := context.temp_allocator) -> Ran {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, tool_program(probe.openocd, "openocd"))
    append(&command, "-f", probe.interface_ if probe.interface_ != "" else "interface/stlink.cfg")
    append(&command, "-f", probe.target if probe.target != "" else "target/stm32h7x.cfg")
    if probe.under_reset { append(&command, "-c", "reset_config srst_only srst_nogate connect_assert_srst") }
    append(&command, "-c", fmt.tprintf("init; %s; exit", script))
    if probe.run != nil { return probe.run(probe.user, command[:]) }
    return Run(command[:], {timeout = 180 * time.Second}, allocator)
}

// A path as openocd's script language takes it
@(private = "package")
tcl_path :: proc(path: string) -> string {
    absolute, _ := filepath.abs(path, context.temp_allocator)
    forward, _ := strings.replace_all(absolute, "\\", "/", context.temp_allocator)
    return fmt.tprintf("{{%s}}", forward)
}

// The words of `marker`'s line: `echo marker [capture {mdw ...}]` prints "0x08000000: 20020000 080006b9"
@(private = "file")
words_after :: proc(text, marker: string, out: []u32) -> int {
    rest: string = text
    count: int
    reading: bool
    for line in strings.split_lines_iterator(&rest) {
        trimmed: string = strings.trim_space(line)
        if strings.has_prefix(trimmed, marker) {
            reading = true
            trimmed = strings.trim_space(trimmed[len(marker):])
        } else if !reading || !strings.has_prefix(trimmed, "0x") {
            reading = false
            continue
        }
        colon: int = strings.index_byte(trimmed, ':')
        if colon < 0 { continue }
        for field in strings.fields(trimmed[colon + 1:], context.temp_allocator) {
            value, ok := strconv.parse_u64_of_base(field, 16)
            if ok && count < len(out) {
                out[count] = u32(value)
                count += 1
            }
        }
    }
    return count
}

// Where a program's vector table is: the lowest address of a 32 bit ELF file that is loaded with content
ElfVectors :: proc(data: []u8) -> (address: u32, ok: bool) {
    half :: proc(data: []u8, at: int) -> int { return int(data[at]) | int(data[at + 1]) << 8 }
    word :: proc(data: []u8, at: int) -> u32 { return u32(data[at]) | u32(data[at + 1]) << 8 | u32(data[at + 2]) << 16 | u32(data[at + 3]) << 24 }
    if len(data) < 52 || string(data[:4]) != "\x7fELF" || data[4] != 1 || data[5] != 1 { return }
    table: int = int(word(data, 0x1C))
    size: int = half(data, 0x2A)
    address = max(u32)
    for i in 0 ..< half(data, 0x2C) {
        at: int = table + i * size
        if size < 32 || at < 0 || at + 32 > len(data) { return 0, false }
        PT_LOAD :: 1
        if word(data, at) != PT_LOAD || word(data, at + 16) == 0 { continue }
        address = min(address, word(data, at + 12))
        ok = true
    }
    return address if ok else 0, ok
}

RAM_START :: 0x2000_0000        // where RAM begins on a Cortex-M that follows the standard map; TCM below it is not covered
RAM_END :: 0x4000_0000

// Loads a program that is linked to RAM and starts it, without touching the flash. `pc` is where the chip is half a second later.
ProbeRunRam :: proc(probe: Probe, elf: string, allocator := context.temp_allocator) -> (pc: u32, problem: Problem, text: string) {
    data, error := os.read_entire_file(elf, context.temp_allocator)
    if error != nil { return 0, .OTHER, fmt.aprintf("no file %s", elf, allocator = allocator) }
    vectors, ok := ElfVectors(data)
    if !ok || vectors < RAM_START || vectors >= RAM_END { return 0, .OTHER, fmt.aprintf("%s is not linked to RAM (link it there, or write it to flash)", elf, allocator = allocator) }
    ran: Ran = ProbeRun(probe, fmt.tprintf(
        "reset halt; load_image %s; verify_image %s; reg msp [lindex [read_memory 0x%x 32 1] 0]; reg pc [lindex [read_memory 0x%x 32 1] 0]; resume; sleep 500; halt; echo [capture {{reg pc}}]; resume",
        tcl_path(elf), tcl_path(elf), vectors, vectors + 4,
    ), allocator)
    problem = Diagnose(ran.code, ran.text)
    text = ran.text
    if at := strings.last_index(ran.text, "pc (/32): 0x"); at >= 0 {
        hex: string = ran.text[at + len("pc (/32): 0x"):]
        if end := strings.index_any(hex, " \r\n"); end >= 0 { hex = hex[:end] }
        value, _ := strconv.parse_u64_of_base(hex, 16)
        pc = u32(value)
    }
    return
}

INTERNAL_FLASH :: 0x0800_0000

// Writes the internal flash (an ELF linked there, or a binary at `address`), checks it and restarts the chip
ProbeFlash :: proc(probe: Probe, file: string, address: u32 = INTERNAL_FLASH, allocator := context.temp_allocator) -> (problem: Problem, text: string) {
    at: string = "" if strings.has_suffix(file, ".elf") else fmt.tprintf(" 0x%x", address)
    ran: Ran = ProbeRun(probe, fmt.tprintf("program %s verify reset%s", tcl_path(file), at), allocator)
    return Diagnose(ran.code, ran.text), ran.text
}

// Reads words while the program runs on (it is stopped for the moment of the read)
ProbePeek :: proc(probe: Probe, address: u32, words: []u32) -> (problem: Problem, text: string) {
    ran: Ran = ProbeRun(probe, fmt.tprintf("halt; echo peek[capture {{mdw 0x%x %d}}]; resume", address, len(words)))
    if problem = Diagnose(ran.code, ran.text); problem == .NONE && words_after(ran.text, "peek", words) != len(words) { problem = .OTHER }
    return problem, ran.text
}

// How fast the core of a Cortex-M runs, measured: its cycle counter read twice a second apart (switched on when it was off). A core that sleeps does not count.
ProbeCoreHz :: proc(probe: Probe) -> (hz: u64, problem: Problem, text: string) {
    ran: Ran = ProbeRun(probe, "mmw 0xE000EDFC 0x01000000 0; mmw 0xE0001000 1 0; echo first[capture {mdw 0xE0001004}]; set t0 [ms]; sleep 1000; echo second[capture {mdw 0xE0001004}]; echo elapsed=[expr {[ms] - $t0}]")
    if problem = Diagnose(ran.code, ran.text); problem != .NONE { return 0, problem, ran.text }
    first, second: [1]u32
    took: u64
    if at := strings.index(ran.text, "elapsed="); at >= 0 {
        number: string = ran.text[at + len("elapsed="):]
        if end := strings.index_any(number, " \r\n"); end >= 0 { number = number[:end] }
        took, _ = strconv.parse_u64(number)
    }
    if words_after(ran.text, "first", first[:]) != 1 || words_after(ran.text, "second", second[:]) != 1 || took == 0 { return 0, .OTHER, ran.text }
    return u64(second[0] - first[0]) * 1000 / took, .NONE, ran.text
}

// Saves the internal flash into `<tools_dir>/backups/`, named by its content: the same content is kept once. Returns the file.
ProbeBackup :: proc(probe: Probe, tools_dir: string, flash_kb: int, allocator := context.temp_allocator) -> (path: string, ok: bool) {
    if flash_kb <= 0 { return }
    folder: string = fmt.tprintf("%s/backups", tools_dir)
    if !os.exists(folder) && os.make_directory_all(folder) != nil { return }
    partial: string = fmt.tprintf("%s/partial.bin", folder)
    defer os.remove(partial)
    os.remove(partial)
    ran: Ran = ProbeRun(probe, fmt.tprintf("halt; dump_image %s 0x%x 0x%x; resume", tcl_path(partial), INTERNAL_FLASH, flash_kb * 1024))
    if ran.code != 0 { return }
    hex, hashed := FileSha256(partial)
    written, stat_error := os.stat(partial, context.temp_allocator)
    if !hashed || stat_error != nil || written.size != i64(flash_kb) * 1024 { return }
    path = fmt.aprintf("%s/flash_%s.bin", folder, hex[:12], allocator = allocator)
    if !os.exists(path) && os.rename(partial, path) != nil { return "", false }
    return path, true
}

// Connects, and tries once under reset when the chip does not answer
ProbeIdentify :: proc(probe: ^Probe, allocator := context.temp_allocator) -> (chip: Chip, problem: Problem, text: string) {
    for {
        ran: Ran = ProbeRun(probe^, "flash probe 0", allocator)
        problem = Diagnose(ran.code, ran.text)
        if problem == .NO_TARGET && !probe.under_reset {
            probe.under_reset = true
            continue
        }
        return ParseChip(ran.text), problem, ran.text
    }
}

// The walk a person is taken through: connect, and on each failure say what to do, wait and look again; then say what the chip is and what its flash holds, and keep a copy of it.
ProbeBoard :: proc(probe: ^Probe, options: ^Setup_Options) -> (ok: bool) {
    for {
        chip, problem, text := ProbeIdentify(probe)
        if problem == .NONE {
            say(options, "chip: %s (%s), %d KB of internal flash, board at %.2f V%s", chip.device, chip.core, chip.flash_kb, chip.voltage, ", connected under reset" if probe.under_reset else "")
            words: [2]u32
            if peek, _ := ProbePeek(probe^, INTERNAL_FLASH, words[:]); peek == .NONE {
                if words == {max(u32), max(u32)} { say(options, "internal flash: empty") }
                else { say(options, "internal flash: a program (stack 0x%08x, starts at 0x%08x)", words[0], words[1]) }
            }
            if path, saved := ProbeBackup(probe^, options.dir, chip.flash_kb); saved {
                say(options, "a copy of the internal flash is in %s (`flash <that file>` puts it back)", path)
            } else {
                say(options, "the internal flash could not be copied (read protected?): nothing was changed")
            }
            return true
        }
        say(options, "cannot reach the board: %v", problem)
        if problem == .OTHER { say(options, "%s", strings.trim_space(text)) }
        say(options, "  %s", Advice(problem))
        if problem == .NO_PROBE && ODIN_OS == .Windows { say(options, "  driver: %s", ST_DRIVER_PAGE) }
        if !options.interactive { return false }
        say(options, "  Enter: look again, o: open the driver page, q: stop")
        answer, more := options.read_line(options.user)
        if !more || strings.trim_space(answer) == "q" { return false }
        if strings.trim_space(answer) == "o" && options.open_page != nil { options.open_page(options.user, ST_DRIVER_PAGE) }
    }
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_clock_is_measured_across_a_wrap_of_the_counter :: proc(t: ^testing.T) {
    fake: Fake = {answers = {{code = 0, text = "Info : the selected transport took over 1 control\nfirst0xe0001004: ffffff00 \n\nsecond0xe0001004: 1c9c3700 \n\nelapsed=1000\n"}}}
    hz, problem, _ := ProbeCoreHz({openocd = "nowhere", run = fake_run, user = &fake})
    testing.expect_value(t, problem, Problem.NONE)
    testing.expect_value(t, hz, u64(0x1c9c3700) + 0x100)
}

@(test)
test_failures_are_recognised :: proc(t: ^testing.T) {
    testing.expect_value(t, Diagnose(0, "anything"), Problem.NONE)
    testing.expect_value(t, Diagnose(1, "Error: open failed"), Problem.NO_PROBE)
    testing.expect_value(t, Diagnose(1, "Info : Target voltage: 0.012000\nError: init mode failed (unable to connect to the target)"), Problem.NO_POWER)
    testing.expect_value(t, Diagnose(1, "Info : Target voltage: 3.187276\nError: init mode failed (unable to connect to the target)"), Problem.NO_TARGET)
    testing.expect_value(t, Diagnose(1, "Error: libusb_open() failed with LIBUSB_ERROR_ACCESS"), Problem.NO_ACCESS)
    testing.expect_value(t, Diagnose(1, "something new"), Problem.OTHER)
    for problem in Problem { testing.expect(t, problem == .NONE || Advice(problem) != "") }
}

@(test)
test_the_chip_and_words_are_read :: proc(t: ^testing.T) {
    chip: Chip = ParseChip("Info : Target voltage: 3.187276\nInfo : [stm32h7x.cpu0] Cortex-M7 r1p1 processor detected\nInfo : Device: STM32H74x/75x\nInfo : flash size probed value 128k\n")
    testing.expect_value(t, chip.core, "Cortex-M7 r1p1")
    testing.expect_value(t, chip.device, "STM32H74x/75x")
    testing.expect_value(t, chip.flash_kb, 128)
    testing.expect(t, chip.voltage > 3.1 && chip.voltage < 3.3)
    words: [5]u32
    testing.expect_value(t, words_after("Info : x\npeek0x08000000: 20020000 080006b9 00000001 00000002 \n0x08000010: 0000002a \n\nInfo : y", "peek", words[:]), 5)
    testing.expect_value(t, words, [5]u32{0x20020000, 0x080006b9, 1, 2, 0x2a})
}

@(test)
test_the_vector_table_of_an_elf_is_found :: proc(t: ^testing.T) {
    data: [52 + 64]u8
    copy(data[:], "\x7fELF\x01\x01\x01")
    put :: proc(data: []u8, at: int, value: u32) { for i in 0 ..< 4 { data[at + i] = u8(value >> uint(8 * i)) } }
    put(data[:], 0x1C, 52)
    data[0x2A], data[0x2C] = 32, 2
    put(data[:], 52, 1); put(data[:], 52 + 12, 0x2000_0000); put(data[:], 52 + 16, 0)        // nothing to load: the zeroed data
    put(data[:], 84, 1); put(data[:], 84 + 12, 0x2400_0000); put(data[:], 84 + 16, 0x100)
    address, ok := ElfVectors(data[:])
    testing.expect(t, ok)
    testing.expect_value(t, address, u32(0x2400_0000))
    _, ok = ElfVectors(data[:40])
    testing.expect(t, !ok)
}

@(private = "file")
Fake :: struct {
    answers: []Ran,
    at: int,
}

@(private = "file")
fake_run :: proc(user: rawptr, command: []string) -> Ran {
    fake: ^Fake = (^Fake)(user)
    fake.at += 1
    return fake.answers[min(fake.at, len(fake.answers)) - 1]
}

@(test)
test_the_walk_says_what_to_do_and_looks_again :: proc(t: ^testing.T) {
    // no probe; a person connects it; the chip answers only under reset
    fake: Fake = {answers = {{code = 1, text = "Error: open failed"}, {code = 1, text = "Error: init mode failed (unable to connect to the target)"}, {code = 0, text = "Info : Device: STM32H74x/75x"}}}
    probe: Probe = {openocd = "nowhere", run = fake_run, user = &fake}
    lines: Line_Script = {lines = {""}}
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {dir = "cross_dev_test_probe", interactive = true, read_line = line_script, user = &lines, out = &out}
    testing.expect(t, ProbeBoard(&probe, &options))
    testing.expect(t, probe.under_reset)
    text: string = strings.to_string(out)
    testing.expect(t, strings.contains(text, "NO_PROBE") && strings.contains(text, "connect the probe") && strings.contains(text, "under reset"))

    // without a person it says what to do and stops
    fake = {answers = {{code = 1, text = "Error: open failed"}}}
    probe = {openocd = "nowhere", run = fake_run, user = &fake}
    options = {dir = "cross_dev_test_probe", out = &out}
    testing.expect(t, !ProbeBoard(&probe, &options))
}

@(private = "file")
Line_Script :: struct {
    lines: []string,
    at: int,
}

@(private = "file")
line_script :: proc(user: rawptr) -> (string, bool) {
    script: ^Line_Script = (^Line_Script)(user)
    if script.at >= len(script.lines) { return "", false }
    script.at += 1
    return script.lines[script.at - 1], true
}
