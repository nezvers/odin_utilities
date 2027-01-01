# device_monitoring: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md.

- Files: `device_monitoring.odin` (package `device_monitor`: types, the parsers, `History` and the events, `Summary`, `Runner`, `MonitorPoll`), `simulated.odin` (a made up device and `ProbeText`, the reverse of `ParseProbe`), `local.odin` with `local_linux.odin` and `local_windows.odin` (`LocalSample`, `#+build !js`), `demo_common/` (`panels.odin` is shared by both demos), `tool/monitor`.
- The tests are in `device_monitoring_test.odin` (`#+build !js`): the demo builds for the web and `core:testing` does not.
- One probe script, sections cut at `##name` lines: a device lacks some commands, and each section is parsed on its own, so what is missing is just not in `Sample.known`. The script ends with `true`: adb gives back the exit code of the LAST command, and a phone without `BAT*` files in sysfs made `grep` exit 1, so every poll counted as no answer (found on the phone 2027-01-01).
- `ParseProbe` takes the sections as slices of the input text (no copies). `ProbeText` is its reverse and is what the simulated runner answers with, so a test of a poll goes through the parsers too.
- The CPU percent is worked out by `HistoryAdd` from the counters of two samples; a restart clears it (the counters start again). A device that does not give the counters gives no percent, not a wrong one.
- Android 9 (the test phone): the shell user cannot read `/sys/class/thermal` (SELinux), so `TEMPERATURE` is unknown there and the battery temperature (`dumpsys battery`, tenths of a degree) is what there is; `Limits.battery_temperature_c` is the limit for it (0: none).
- A restart is `uptime < previous - 1`: one second of slack for a clock that is read a little unevenly.
- `LocalSample` on Windows: kernel time includes idle time; the 100 ns units are turned to hundredths of a second so that Linux and Windows counters mean the same. No temperature there.
- `tool/test` starts a sampling thread for a run (`tool/test/machine.odin`) and prints one line at the end when the run took 20 s or more. It is the computer as a whole, not the test processes: 4 jobs on a machine of 32 processors read about 12 %.
- Demos: `simulated device` (heat, plug in, restart, cut the connection; the script does each with the keyboard by the id of the control, never a fixed pixel) and `this computer`. The web page has the simulated one only (`demos_web.odin`).
- `demo_kit/tool/random` skips a library that has file or process calls; this library's `LocalSample` reads files, so the random play of the demos may be left out for it.
