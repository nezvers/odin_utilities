#+build !js
// Writing to the QSPI flash of a Daisy Seed. That takes the Daisy bootloader (in the internal flash) and the board's own USB: the bootloader listens for a moment after every reset, so
// with a debug probe connected nothing has to be pressed. A board without the bootloader gets it through the probe.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// libDaisy's bootloader (MIT, Electrosmith): waits 2 seconds after a reset
DAISY_BOOTLOADER_URL :: "https://raw.githubusercontent.com/electro-smith/libDaisy/v9.0.0/core/dsy_bootloader_v6_4-intdfu-2000ms.bin"
DAISY_BOOTLOADER_SHA256 :: "76296b6bd625e5e5dbeba2431619a0ed90ae2c0a3a99258df00a64a0b8b9ec35"

// Downloads the bootloader once into the tools folder and returns its path, "" when that failed
DaisyBootloader :: proc(tools_dir: string, allocator := context.temp_allocator) -> (path: string, problem: string) {
    folder: string = fmt.tprintf("%s/daisy_bootloader", tools_dir)
    path = fmt.aprintf("%s/bootloader.bin", folder, allocator = allocator)
    if hex, ok := FileSha256(path); ok && hex == DAISY_BOOTLOADER_SHA256 { return }
    if !os.exists(folder) && os.make_directory_all(folder) != nil { return "", "cannot make the folder for it" }
    if problem = DownloadFile(DAISY_BOOTLOADER_URL, DAISY_BOOTLOADER_SHA256, path); problem != "" { path = "" }
    return
}

// No bootloader answered on USB
NoDfuDevice :: proc(text: string) -> bool {
    return strings.contains(text, "No DFU capable USB device")
}

// Writes `binary` to QSPI. `probe` nil: the person resets the board. Each thing that can keep the bootloader from answering is said, and a person is offered the fix.
DaisyFlash :: proc(probe: ^Probe, dfu_util, binary: string, options: ^Setup_Options, address := DAISY_QSPI_ADDRESS) -> bool {
    if !os.is_file(binary) {
        say(options, "no file %s", binary)
        return false
    }
    for {
        reset: bool = probe != nil && ProbeRun(probe^, "reset run").code == 0
        if !reset { say(options, "press RESET on the board, then BOOT while its LED pulses") }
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
