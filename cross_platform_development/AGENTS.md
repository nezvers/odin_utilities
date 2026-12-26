# cross_platform_development: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the use is in README.md.

- Files: `cross_dev.odin` (the tool table, finding, the status report), `setup.odin` (the walk through), `run.odin` (processes), `linux.odin` (single Linux programs), `machine.odin` (the ARM64 machine), `board.odin` (no operating system), `probe.odin` (debug probe over openocd: every failure is a `Problem` with its advice), `session.odin` (a probe that stays connected: openocd's TCL port), `daisy.odin` (QSPI through the Daisy bootloader), `console.odin` (the walk at this keyboard, shared by programs), `desktop.odin` (window programs: libraries, compilers, Odin's vendor libraries; a new thing a demo needs on a fresh computer goes into its tables), `tool/cross_dev` (command line). `#+build !js`: it starts processes.
- `docs/READING_PLATFORMS.md`: how to see input, screen, crashes, logs and network of each system. Add a way there when one is found.
- Downloads are pinned: version, address and SHA-256 per system (Arm publishes `<url>.sha256asc`). A new version changes the table, then download one for real once (`setup` with `CROSS_DEV_DIR` on a throw away folder).
- A person's licence or administrator rights are never taken over: such steps are shown, waited for and checked.
- Setup gets input and output through `Setup_Options`, so the tests play a person; without `interactive` it must not read anything.
- WSL: commands go with `wsl --exec`; without it a shell of the distribution expands the script's variables first.
- `linux-arm-root` (`LinuxArmRootMake`): the ARM64 tools without rights, in a folder; `apt-get ... update` with `-o Dir::State::lists=<folder>/apt/lists` because the system lists go stale (404 for a replaced version) and `apt-get update` needs root. Tried on Ubuntu 26.04 in WSL (2026-12-26): `linux-test` of two packages on ARM64 ran in about 15 s. Linux side commands start with `wsl --cd ~` (WSL warns about slow file access when the shell starts on a Windows path).
- Other projects copy this package: nothing in it may be about one project. What a project needs (its environment variable names, startup code, linker scripts) is passed in, or appended to `Tool.variables`.
- `Run` sends output to a log file, not a pipe: a pipe handle is inherited by a child started meanwhile (the emulator) and the read ends only when that ends.
- The emulator is started by `start_detached` (machine_windows.odin): it gets its log and NUL and no other handle, otherwise it holds the caller's output pipe open until it ends.
- `MachineSync` makes the copy a git project (one commit): tools such as `tool/test` find their files through git.
- A trouble met with a board becomes code here, so that a person who runs a command is walked through it: a `Problem` and its `Advice`, or a step of `ProbeBoard` / `DaisyFlash`, with a test that plays the output.
- Tried on a Daisy Seed (rev 7) with an ST-Link V3SET: board, run, peek, clock, flash and restore, bootloader install, QSPI flash with the probe resetting. openocd's `mdw` inside `-c` prints only through `echo [capture {...}]`.
- Not tried: other chips than the STM32H750, Linux and macOS with a probe (udev rules are advice only).
