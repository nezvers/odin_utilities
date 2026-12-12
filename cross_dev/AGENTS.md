# cross_dev: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the use is in README.md.

- Files: `cross_dev.odin` (the tool table, finding, the status report), `setup.odin` (the walk through), `run.odin` (processes), `linux.odin` (single Linux programs), `machine.odin` (the ARM64 machine), `board.odin` (no operating system), `tool/cross_dev` (command line). `#+build !js`: it starts processes.
- Downloads are pinned: version, address and SHA-256 per system (Arm publishes `<url>.sha256asc`). A new version changes the table, then download one for real once (`setup` with `CROSS_DEV_DIR` on a throw away folder).
- A person's licence or administrator rights are never taken over: such steps are shown, waited for and checked.
- Setup gets input and output through `Setup_Options`, so the tests play a person; without `interactive` it must not read anything.
- WSL: commands go with `wsl --exec`; without it a shell of the distribution expands the script's variables first.
- Other projects copy this package: nothing in it may be about one project. What a project needs (its environment variable names, startup code, linker scripts) is passed in, or appended to `Tool.variables`.
- `Run` sends output to a log file, not a pipe: a pipe handle is inherited by a child started meanwhile (the emulator) and the read ends only when that ends.
- The emulator is started by `start_detached` (machine_windows.odin): it gets its log and NUL and no other handle, otherwise it holds the caller's output pipe open until it ends.
- `MachineSync` makes the copy a git project (one commit): tools such as `tool/test` find their files through git.
- Not tried on hardware: `BoardFlash`.
