# cross_dev: tools for building and testing for other systems

## Build and run

```
odin run tool/cross_dev -- status           # what is here and which targets this computer can do
odin run tool/cross_dev -- setup            # walks through what is missing
odin run tool/cross_dev -- setup --no-input # asks nothing, lists the steps (scripts, CI); exit 1 when something is missing
odin test . -strict-style -vet
```

## What setup does

For each tool that is missing:

- **A download** (the Arm compilers): shows the address, asks, fetches, checks the file against Arm's published checksum and unpacks it. When that fails, it becomes a manual step.
- **A command** (QEMU, ssh, the Linux tools): shows what to run in a terminal of your own, waits, then looks for the result. It runs nothing that needs administrator rights itself.
- **A licence to accept** (Intel SDE): shows the page (`o` opens it) and where to unpack.

At every step you can type the folder where you already have the tool (it is remembered), skip it, or quit; the next run starts at what is still missing. In Git Bash's own window add `--interactive`, it does not look like a
terminal to programs.

## Where things are

Downloads and remembered folders are in the per user cache (`<cache>/odin_utilities/cross_dev`), or in `CROSS_DEV_DIR`. A folder can also be named by `CROSS_DEV_QEMU` (or `ODIN_QEMU_DIR`), `CROSS_DEV_ARM_NONE_EABI`,
`CROSS_DEV_AARCH64_NONE_ELF`, `CROSS_DEV_SDE`, and `CROSS_DEV_ARM_ROOT` (a Linux folder with `usr/bin/qemu-aarch64` and `aarch64-linux-gnu-gcc` unpacked without rights). `CROSS_DEV_WSL_DISTRO` names the WSL
distribution (default `Ubuntu`).

## In code

```odin
tools: []cross_dev.Tool = cross_dev.Tools()
found: cross_dev.Found = cross_dev.Find(tools[0], cross_dev.ToolsDir())      // found.folder holds the programs
```

Running programs under these tools (single ARM64 Linux programs, the Linux machine of `tool/vm`, bare boards) is not part of the library yet.
