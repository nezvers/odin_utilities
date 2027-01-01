# cross_platform_development: tools for building and testing for other systems

## Build and run

```
odin run tool/cross_dev -- status           # what is here and which targets this computer can do
odin run tool/cross_dev -- setup            # walks through what is missing
odin run tool/cross_dev -- setup --no-input # asks nothing, lists the steps (scripts, CI); exit 1 when something is missing
odin run tool/cross_dev -- desktop [--check]        # what a window program (raylib, Karl2D) needs here: installs and builds it
odin run tool/cross_dev -- linux-test . [--arch amd64]   # the unit tests of packages on Linux (ARM64 under QEMU), built on this computer
odin run tool/cross_dev -- vm setup         # once, about 10 minutes: a Linux ARM64 computer in QEMU (also: start, stop, status, run <command>)
odin run tool/cross_dev -- vm exec "odin test ."         # copies the git project of this folder into it and runs the command there
odin run tool/cross_dev -- board                    # a board on a debug probe (ST-Link): what keeps it from answering, what chip, a copy of its flash
odin run tool/cross_dev -- run program.elf          # a program linked to RAM: loaded and started, the flash untouched
odin run tool/cross_dev -- flash program.elf        # internal flash through the probe (a copy of what was there is kept)
odin run tool/cross_dev -- flash firmware.bin       # Daisy Seed: QSPI through the Daisy bootloader on the board's USB, the probe resets the board
odin run tool/cross_dev -- bootloader               # Daisy Seed: puts the Daisy bootloader on the board through the probe (--quick: waits 10 ms, not 2 s; --external: upload over external USB pins)
odin run tool/cross_dev -- peek 0x20000000 8        # memory of the running chip
odin run tool/cross_dev -- clock                    # measures the core clock: did the program set it up?
odin run tool/cross_dev -- fetch adb             # Google's platform-tools (adb) for this computer: pinned version, SHA-256 checked, remembered
odin run tool/cross_dev -- android status       # an Android phone on the USB cable: model, Android version, CPU, Termux; says what the person must do (tap Allow, USB debugging)
odin run tool/cross_dev -- android shell ls /sdcard   # also: push <local> <phone>, pull <phone> <local>; --serial <serial> when several are listed
odin run tool/cross_dev -- android termux-setup  # Termux on the phone: installs the pinned APK, types the setup line into it, ssh key, sshd, glibc-runner; repeatable
odin run tool/cross_dev -- android termux-boot   # Termux:Boot + a boot script: sshd and the device start script run after the phone restarts
odin run tool/cross_dev -- android x11-install    # Termux:X11 (app + X server) and the glibc X libraries; x11-check starts the server and connects a glibc client (the phone must be awake)
odin run tool/cross_dev -- android toolchain [--setup] [--accept-licenses]   # JDK, Android SDK with NDK and a debug key in the folder for compilers (O:/compilers, C:/compilers, ~/compilers): what is there, with --setup the rest is downloaded (the SDK licence is yours to accept)
odin run tool/cross_dev -- android apk karl2d/examples/touch   # a Karl2D program as a native Android APK: built, installed, started and looked at on the phone
odin run tool/cross_dev -- android aab karl2d/examples/touch --keystore <file> --alias upload   # a release .aab for Google Play, signed and checked (release-key makes the key once, password in CROSS_DEV_KEYSTORE_PASSWORD): docs/ANDROID_RELEASE.md
odin run tool/cross_dev -- android firefox-install   # Firefox for Android (pinned release, checked SHA-256); a phone without a browser gets one
odin run tool/cross_dev -- android monitor [seconds] [interval]   # the phone's health: uptime, processor, memory, battery (device_monitoring); exit 1 when it restarted
odin run tool/cross_dev -- android page-check <folder>   # a built web page (a folder with index.html) served on loopback, reached over the cable (adb reverse), loaded in Firefox: passes when it sets window.odinStarted
odin run tool/cross_dev -- android demo tilemap/demo_raylib 15    # a raylib demo built for ARM64 and run in Termux:X11; says whether it was still running when the time ended
odin run tool/cross_dev -- android demo tilemap/demo_raylib --script    # the same, playing the demo script with simulated input; exit 0 when every check passed
odin run tool/cross_dev -- android run "grun ./program"   # a command in Termux over ssh (adb forward); put <local> <path> copies a file in
odin run tool/test -- --android <packages>   # the unit tests of packages on the phone, and the demo script of every selected <library>/demo_common (tool/test picks the packages, this library prepares the phone; --no-demos leaves the scripts out)
odin run tool/cross_dev -- linux-build <package>          # a Linux ARM64 program built here, linked on the Linux side; the phone runs it with grun
odin run tool/cross_dev -- android test <package> ...        # the unit tests of packages on the phone (built here for ARM64, run with grun)
odin test . -strict-style -vet
```

## What setup does

For each tool that is missing:

- **A download** (the Arm compilers): shows the address, asks, fetches, checks the file against Arm's published checksum and unpacks it. When that fails, it becomes a manual step.
- **A command** (QEMU, ssh, the Linux tools): shows what to run in a terminal of your own, waits, then looks for the result. It runs nothing that needs administrator rights itself.
- **A licence to accept** (Intel SDE): shows the page (`o` opens it) and where to unpack.

A compiler that is older than the pinned one is kept, and setup offers the newer download.

At every step you can type the folder where you already have the tool (it is remembered), skip it, or quit; the next run starts at what is still missing. In Git Bash's own window add `--interactive`, it does not look like a
terminal to programs.

## ARM64 tools without administrator rights

`odin run tool/cross_dev -- linux-arm-root [folder]` (default `~/cross_dev_arm_root` of the Linux side, WSL on Windows) fetches the packages of `qemu-user`, the aarch64 cross compiler and what they need that
the system lacks with `apt-get download`, on package lists of its own in that folder (the system's lists may be stale and cannot be updated without rights), unpacks them with `dpkg -x` and remembers the folder
for `linux-test`. Nothing outside the folder is written; Debian and Ubuntu; about 65 MB the first time. `linux-test --verbose` prints the output of a passing test too (its hashes, for example).

## Window programs on Linux

`desktop` looks for the window, input, graphics and sound libraries (by loading them), the programs that compile and link, and the C libraries of Odin's vendor collection (a compiler built from
source comes without them). Where packages can be installed without a password (a container, root) it installs them itself (pacman, apt-get, dnf); otherwise it shows the command, waits and
looks again. On a read only system (SteamOS, an ostree system) it says to work in a container. `--check` only lists what is missing. Windows and macOS have these already.
Odin links with clang, so clang has to be there before any of these tools can be built. Run on Ubuntu 24.04, Fedora 43 and Arch in containers (2026-12-14).

## Where things are

Downloads and remembered folders are in the per user cache (`<cache>/odin_utilities/cross_dev`), or in `CROSS_DEV_DIR`. A folder can also be named by `CROSS_DEV_QEMU` (or `ODIN_QEMU_DIR`), `CROSS_DEV_ARM_NONE_EABI`,
`CROSS_DEV_AARCH64_NONE_ELF`, `CROSS_DEV_SDE`, `CROSS_DEV_DFU_UTIL`, and `CROSS_DEV_ARM_ROOT` (a Linux folder with `usr/bin/qemu-aarch64` and `aarch64-linux-gnu-gcc` unpacked without rights). `CROSS_DEV_WSL_DISTRO` names the WSL
distribution (default `Ubuntu`). The machine (image, disk, key) is in `CROSS_DEV_VM_DIR` (or `ODIN_VM_DIR`), by default `<home>/odin_vm` when that exists, else in the tools folder.

How to see what happens on a system (input, picture, crashes, network): [docs/READING_PLATFORMS.md](docs/READING_PLATFORMS.md).

## Which to use

| For | Use | Speed |
|---|---|---|
| unit tests and benchmarks' correctness on Linux ARM64 | `linux-test` | seconds: the compiler runs here, only the program is emulated |
| what depends on the system (processes, files, sockets, a shell) | `vm exec` | about 10x slower than a real machine |
| a board with no operating system | `BoardLink`, `BoardEmulate`, `BoardBinary`, `flash` | the program brings its startup code and linker script |

## A board and its probe

Run `board` first; it needs nothing set up. It offers to download openocd, and for each thing that keeps the board from answering (no probe or driver, a probe another program holds, no power, a chip that sleeps) it says what to do, waits and looks again. The same happens at the start of `run`, `flash` and `peek`.

- `--target target/stm32f4x.cfg` for another chip than the STM32H7 (a script of openocd), `--under-reset` for a program that takes the debug pins.
- Nothing is written to the internal flash before a copy of it is in `<tools folder>/backups/`; `flash <that file>` puts it back.
- A brand new Daisy Seed has no Daisy bootloader. `flash` of a QSPI binary notices that no bootloader answers and offers to install it.
- A program that watches a running board keeps the probe connected: `SessionOpen`, `SessionRead`, `SessionWrite`, `SessionClose`. openocd stays up as a server, a read takes under a millisecond and does not stop the core; the data cache is not seen through it.

| Seen | Meaning |
|---|---|
| holding BOOT while pressing RESET, then writing `0x90040000` fails | that is the chip's own bootloader: internal flash only. The Daisy bootloader is RESET, then BOOT while the LED pulses (not needed with a probe) |
| RESET then BOOT does nothing, the program starts at once | the board has the `--quick` bootloader: its program's own way into the bootloader, a probe, or `bootloader` for the 2 s build again |
| `flash` of an `.elf` removed the Daisy bootloader | both live in the internal flash; `bootloader` puts it back |

## In code

```odin
tools: []cross_dev.Tool = cross_dev.Tools()
found: cross_dev.Found = cross_dev.Find(tools[0], cross_dev.ToolsDir())      // found.folder holds the programs
```

`LinuxTest` and `LinuxScript` (linux.odin), `MachineStart`, `MachineSync`, `MachineRun` (machine.odin), `BoardLink`, `BoardEmulate`, `BoardBinary`, `BoardFlash` (board.odin), `Run` with a timeout (run.odin).
Writing to a real board with `flash` has not been tried on hardware yet.
