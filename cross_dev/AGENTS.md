# cross_dev: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the use is in README.md.

- Files: `cross_dev.odin` (the tool table, finding, the status report), `setup.odin` (the walk through), `tool/cross_dev` (command line). `#+build !js`: it starts processes.
- Downloads are pinned: version, address and SHA-256 per system (Arm publishes `<url>.sha256asc`). A new version changes the table, then download one for real once (`setup` with `CROSS_DEV_DIR` on a throw away folder).
- A person's licence or administrator rights are never taken over: such steps are shown, waited for and checked.
- Setup gets input and output through `Setup_Options`, so the tests play a person; without `interactive` it must not read anything.
- WSL: commands go with `wsl --exec`; without it a shell of the distribution expands the script's variables first.
- Planned next: run single programs under QEMU, the Linux machine (now `tool/vm`), bare metal boards.
