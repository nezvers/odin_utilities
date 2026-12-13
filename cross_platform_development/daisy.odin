#+build !js
// Writing to the QSPI flash of a Daisy Seed. That takes the Daisy bootloader (in the internal flash) and the board's own USB. With a debug probe connected nothing has to be pressed:
// the bootloader is asked through the probe to stay (DAISY_STAY_SCRIPT), whatever time it waits by itself. A board without the bootloader gets it through the probe.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// libDaisy's bootloader (MIT, Electrosmith) in two builds: one waits 2 seconds after a reset for an upload, the quick one 10 ms. With the quick one a program starts at once, but "RESET,
// then BOOT" no longer reaches the bootloader: what remains is a program that asks for it (libDaisy's System::ResetToBootloader) or a debug probe.
DAISY_BOOTLOADER_URL :: "https://raw.githubusercontent.com/electro-smith/libDaisy/v9.0.0/core/dsy_bootloader_v6_4-intdfu-2000ms.bin"
DAISY_BOOTLOADER_SHA256 :: "76296b6bd625e5e5dbeba2431619a0ed90ae2c0a3a99258df00a64a0b8b9ec35"
DAISY_BOOTLOADER_QUICK_URL :: "https://raw.githubusercontent.com/electro-smith/libDaisy/v9.0.0/core/dsy_bootloader_v6_4-intdfu-10ms.bin"
DAISY_BOOTLOADER_QUICK_SHA256 :: "e25df58331b8bbe70d477e218ab67e8c7e9e9a7864962459cc16ffbe5e4dff84"

// Resets the board into its bootloader, which then stays: the word 0xB0074EFA in the first place of the backup SRAM, what a program writes that asks for it. The SRAM's clock
// (RCC_AHB4ENR bit 28) and the right to write it (PWR_CR1 bit 8) are set first, a reset keeps the word.
DAISY_STAY_SCRIPT :: "reset halt; mmw 0x580244E0 0x10000000 0; mmw 0x58024800 0x100 0; mww 0x38800000 0xB0074EFA; reset run"

// Downloads a build of the bootloader once into the tools folder and returns its path, "" when that failed
DaisyBootloader :: proc(tools_dir: string, allocator := context.temp_allocator, quick := false) -> (path: string, problem: string) {
    folder: string = fmt.tprintf("%s/daisy_bootloader", tools_dir)
    path = fmt.aprintf("%s/%s", folder, "bootloader_quick.bin" if quick else "bootloader.bin", allocator = allocator)
    url: string = DAISY_BOOTLOADER_QUICK_URL if quick else DAISY_BOOTLOADER_URL
    hash: string = DAISY_BOOTLOADER_QUICK_SHA256 if quick else DAISY_BOOTLOADER_SHA256
    if hex, ok := FileSha256(path); ok && hex == hash { return }
    if !os.exists(folder) && os.make_directory_all(folder) != nil { return "", "cannot make the folder for it" }
    if problem = DownloadFile(url, hash, path); problem != "" { path = "" }
    return
}

// No bootloader answered on USB
NoDfuDevice :: proc(text: string) -> bool {
    return strings.contains(text, "No DFU capable USB device")
}

// Writes `binary` to QSPI. `probe` nil: the person brings the board into its bootloader. Each thing that can keep the bootloader from answering is said, and a person is offered the fix.
DaisyFlash :: proc(probe: ^Probe, dfu_util, binary: string, options: ^Setup_Options, address := DAISY_QSPI_ADDRESS) -> bool {
    if !os.is_file(binary) {
        say(options, "no file %s", binary)
        return false
    }
    for {
        reset: bool = probe != nil && ProbeRun(probe^, DAISY_STAY_SCRIPT).code == 0
        if !reset {
            say(options, "press RESET on the board, then BOOT while its LED pulses (a board with the 10 ms bootloader gives no time for that: use its program's own way into the bootloader, or a debug probe)")
        }
        started: time.Tick = time.tick_now()
        wait: time.Duration = 6 * time.Second if reset else 20 * time.Second
        text: string
        ok: bool
        for {
            text, ok = BoardFlash(dfu_util, binary, address, context.temp_allocator)
            if ok || !NoDfuDevice(text) || time.tick_since(started) > wait { break }
            time.sleep(200 * time.Millisecond)
        }
        if ok {
            say(options, "written")
            return true
        }
        if !NoDfuDevice(text) {
            say(options, "%s\nnot written; on Windows the driver of the bootloader has to be WinUSB (the Zadig program sets it)", strings.trim_space(text))
            return false
        }
        say(options, "no bootloader answered on USB. Either the board's own USB is not connected to this computer (a data cable, not a charging one), or it has no Daisy bootloader.")
        if !options.interactive { return false }
        say(options, "  Enter: try again%s, q: stop", ", i: install the Daisy bootloader through the probe (it replaces what is in the internal flash, a copy is kept)" if probe != nil else "")
        answer, more := options.read_line(options.user)
        if !more || strings.trim_space(answer) == "q" { return false }
        if strings.trim_space(answer) == "i" && probe != nil {
            path, problem := DaisyBootloader(options.dir)
            if problem != "" {
                say(options, "the bootloader could not be downloaded: %s", problem)
                return false
            }
            chip, ready := ProbeReady(probe, options)
            if !ready || !ProbeFlashKept(probe^, chip, options, path) { return false }
        }
    }
}

@(test)
test_a_missing_bootloader_is_told_from_other_failures :: proc(t: ^testing.T) {
    testing.expect(t, NoDfuDevice("dfu-util: No DFU capable USB device available"))
    testing.expect(t, !NoDfuDevice("dfu-util: Cannot open DFU device 0483:df11"))
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {dir = "cross_dev_test_daisy", out = &out}
    testing.expect(t, !DaisyFlash(nil, "nowhere", "cross_dev_no_such_file.bin", &options))
}

@(test)
test_the_probe_asks_the_bootloader_to_stay :: proc(t: ^testing.T) {
    // a dfu-util that is not there: the board is reset once, and the failure is not taken for a missing bootloader
    asked: [256]u8
    probe: Probe = {user = &asked, run = proc(user: rawptr, command: []string) -> Ran {
        text: ^[256]u8 = (^[256]u8)(user)
        for argument in command { if strings.contains(argument, "reset") { copy(text[:], argument) } }
        return {}
    }}
    binary: string = "cross_dev_test_daisy_binary.bin"
    testing.expect(t, os.write_entire_file(binary, "x") == nil)
    defer os.remove(binary)
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    options: Setup_Options = {dir = "cross_dev_test_daisy", out = &out}
    testing.expect(t, !DaisyFlash(&probe, "cross_dev_no_such_folder", binary, &options))
    testing.expect(t, strings.contains(string(asked[:]), "mww 0x38800000 0xB0074EFA; reset run"))
}
