# process_capture: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the use is in README.md.

- Why it exists: `os.process_exec` of the Odin of 2026-12 polls its two pipes in a loop with no sleep. A child that is quiet (a compile, a download, `gh run watch`, a remote wait) holds a core at 100 % for as long as it runs; on a shared PC that adds up (tools of `test_devices` used 330 s of CPU in six minutes while only waiting). `Exec` has the same arguments and results, so a call site only changes its name.
- The output is read after the child ended: use it for tools that print a result or a log at the end. Output that must appear live (a long build whose lines the person watches) is started with `os.process_start` and files or a pipe the caller reads with its own sleeps.
- The two capture files are in the temp folder named with the process id and a counter, removed before it returns: several calls at once (threads) and several programs at once do not meet. Never use a fixed name there.
- `#+build !js` (processes); the tests are at the bottom of the file and run the `odin` of the PATH.
