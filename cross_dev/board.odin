#+build !js
// Boards with no operating system: the objects a program was compiled to are assembled and linked with its own startup code and linker script, then run in QEMU (the output comes back
// through semihosting) or written to the real board over USB. The startup code and the memory map belong to the project, not to this library.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

Board :: struct {
    toolchain:    string,       // the folder of the compiler (Find of arm_none_eabi or aarch64_none_elf)
    prefix:       string,       // "arm-none-eabi-" or "aarch64-none-elf-"
    cpu_flags:    []string,     // cpu and float options, for the assembler and the linker
    link_flags:   []string,
    link_script:  string,
    assembly:     string,       // startup or semihosting code, "" when none
}

QEMU_Board :: struct {
    qemu:      string,          // the folder of QEMU
    program:   string,          // "qemu-system-arm"
    arguments: []string,        // {"-M", "mps2-an500", "-cpu", "cortex-m7"}
}

@(private)
tool_program :: proc(folder, name: string) -> string {
    return fmt.tprintf("%s/%s%s", folder, name, ".exe" if ODIN_OS == .Windows else "")
}

// Every `.o` in `out_dir` (and the assembly) linked into `<out_dir>/<name>.elf`. The text is what failed, or the sizes.
BoardLink :: proc(board: Board, out_dir, name: string, allocator := context.temp_allocator) -> (elf: string, text: string, ok: bool) {
    gcc: string = tool_program(board.toolchain, fmt.tprintf("%sgcc", board.prefix))
    if board.assembly != "" {
        assemble: [dynamic]string
        assemble.allocator = context.temp_allocator
        append(&assemble, gcc)
        append(&assemble, ..board.cpu_flags)
        append(&assemble, "-c", board.assembly, "-o", fmt.tprintf("%s/start.o", out_dir))
        if ran := Run(assemble[:], {}, allocator); ran.code != 0 { return "", ran.text, false }
    }
    link: [dynamic]string
    link.allocator = context.temp_allocator
    append(&link, gcc)
    append(&link, ..board.cpu_flags)
    append(&link, ..board.link_flags)
    append(&link, "-nostartfiles", fmt.tprintf("-T%s", board.link_script), "-Wl,--gc-sections")
    entries, error := os.read_directory_by_path(out_dir, -1, context.temp_allocator)
    if error != nil { return "", fmt.aprintf("cannot read %s", out_dir, allocator = allocator), false }
    for entry in entries { if strings.has_suffix(entry.name, ".o") { append(&link, fmt.tprintf("%s/%s", out_dir, entry.name)) } }
    elf = fmt.aprintf("%s/%s.elf", out_dir, name, allocator = allocator)
    append(&link, "-lm", "-lc", "-lgcc", "-o", elf)
    if ran := Run(link[:], {}, allocator); ran.code != 0 { return "", ran.text, false }
    size: Ran = Run({tool_program(board.toolchain, fmt.tprintf("%ssize", board.prefix)), elf}, {}, allocator)
    return elf, size.text, true
}

// The raw image a board boots or a bootloader takes
BoardBinary :: proc(board: Board, elf, binary: string) -> bool {
    return Run({tool_program(board.toolchain, fmt.tprintf("%sobjcopy", board.prefix)), "-O", "binary", elf, binary}).code == 0
}

// Runs the program in QEMU until it ends itself (semihosting exit) or the time limit stops it
BoardEmulate :: proc(board: QEMU_Board, kernel: string, timeout := 60 * time.Second, allocator := context.temp_allocator) -> Ran {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, tool_program(board.qemu, board.program))
    append(&command, ..board.arguments)
    append(&command, "-nographic", "-semihosting-config", "enable=on,target=native", "-kernel", kernel)
    return Run(command[:], {timeout = timeout}, allocator)
}

// The Daisy bootloader starts programs from here (QSPI flash). To write here the board has to be in that bootloader: press RESET, then BOOT while the LED is pulsing. Holding BOOT while
// pressing RESET is the chip's built in bootloader instead, which writes only the internal flash (0x08000000: that is how the Daisy bootloader itself is put on a board).
DAISY_QSPI_ADDRESS :: "0x90040000"

// Writes a binary through the USB bootloader (DFU) of an STM32 and starts it. `dfu_util` is its folder.
BoardFlash :: proc(dfu_util, binary: string, address := DAISY_QSPI_ADDRESS, allocator := context.temp_allocator) -> (text: string, ok: bool) {
    if !os.is_file(binary) { return fmt.aprintf("no file %s", binary, allocator = allocator), false }
    ran: Ran = Run({tool_program(dfu_util, "dfu-util"), "-a", "0", "-s", fmt.tprintf("%s:leave", address), "-D", binary, "-d", ",0483:df11"}, {timeout = 120 * time.Second}, allocator)
    return ran.text, FlashSucceeded(ran.code, ran.text)
}

// With `:leave` the board restarts before it answers the last question, dfu-util then ends with an error although everything was written
FlashSucceeded :: proc(code: int, text: string) -> bool {
    return code == 0 || strings.contains(text, "File downloaded successfully")
}

@(test)
test_a_flash_that_left_the_bootloader_counts :: proc(t: ^testing.T) {
    testing.expect(t, FlashSucceeded(0, ""))
    testing.expect(t, FlashSucceeded(74, "File downloaded successfully\nError during download get_status"))
    testing.expect(t, !FlashSucceeded(74, "No DFU capable USB device available"))
    _, ok := BoardFlash("nowhere", "cross_dev_no_such_file.bin")
    testing.expect(t, !ok)
}
