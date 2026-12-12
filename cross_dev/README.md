# cross_dev: tools for building and testing for other systems

## Build and run

```
odin run tool/cross_dev -- status           # what is here and which targets this computer can do
odin run tool/cross_dev -- setup            # walks through what is missing
odin run tool/cross_dev -- setup --no-input # asks nothing, lists the steps (scripts, CI); exit 1 when something is missing
odin run tool/cross_dev -- linux-test . [--arch amd64]   # the unit tests of packages on Linux (ARM64 under QEMU), built on this computer
odin run tool/cross_dev -- vm setup         # once, about 10 minutes: a Linux ARM64 computer in QEMU (also: start, stop, status, run <command>)
odin run tool/cross_dev -- vm exec "odin test ."         # copies the git project of this folder into it and runs the command there
odin run tool/cross_dev -- flash firmware.bin [address]  # a board in its USB bootloader (Daisy bootloader: press RESET, then BOOT while the LED pulses)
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

## Where things are

Downloads and remembered folders are in the per user cache (`<cache>/odin_utilities/cross_dev`), or in `CROSS_DEV_DIR`. A folder can also be named by `CROSS_DEV_QEMU` (or `ODIN_QEMU_DIR`), `CROSS_DEV_ARM_NONE_EABI`,
`CROSS_DEV_AARCH64_NONE_ELF`, `CROSS_DEV_SDE`, `CROSS_DEV_DFU_UTIL`, and `CROSS_DEV_ARM_ROOT` (a Linux folder with `usr/bin/qemu-aarch64` and `aarch64-linux-gnu-gcc` unpacked without rights). `CROSS_DEV_WSL_DISTRO` names the WSL
distribution (default `Ubuntu`). The machine (image, disk, key) is in `CROSS_DEV_VM_DIR` (or `ODIN_VM_DIR`), by default `<home>/odin_vm` when that exists, else in the tools folder.

## Which to use

| For | Use | Speed |
|---|---|---|
| unit tests and benchmarks' correctness on Linux ARM64 | `linux-test` | seconds: the compiler runs here, only the program is emulated |
| what depends on the system (processes, files, sockets, a shell) | `vm exec` | about 10x slower than a real machine |
| a board with no operating system | `BoardLink`, `BoardEmulate`, `BoardBinary`, `flash` | the program brings its startup code and linker script |

## In code

```odin
tools: []cross_dev.Tool = cross_dev.Tools()
found: cross_dev.Found = cross_dev.Find(tools[0], cross_dev.ToolsDir())      // found.folder holds the programs
```

`LinuxTest` and `LinuxScript` (linux.odin), `MachineStart`, `MachineSync`, `MachineRun` (machine.odin), `BoardLink`, `BoardEmulate`, `BoardBinary`, `BoardFlash` (board.odin), `Run` with a timeout (run.odin).
Writing to a real board with `flash` has not been tried on hardware yet.
