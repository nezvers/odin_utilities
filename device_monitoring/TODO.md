# device_monitoring: to do

- [x] (medium) The phone test runs (`tool/test --android`) keep a History of the phone over the whole run and say at the end what it did (`tool/test/android_watch.odin`): restarts with their time (a restart is a failure), the hottest battery, the battery used, the least memory.
- [ ] (medium) The Steam Deck, the ThinkPad and the Intel Mac through the runner of their remote tool: the script works on Linux and macOS (`/proc` on macOS does not exist: a `sysctl` / `vm_stat` section), Windows needs a PowerShell probe.
- [ ] (medium) A capture of each demo for the README and the golden check (the simulated one while hot).
- [ ] (medium) The GPU: frequency and load where the system gives them (`/sys/class/kgsl`, `mali` devfreq, `nvidia-smi`, `rocm-smi`), since the phone's Mali makes the frame times.
- [ ] (low) Windows temperature and battery through WMI or `Win32_Battery` (a PowerShell probe run by a runner).
- [ ] (low) A line per test in `tool/test` that says which package was running at the peak of the processor.
- [ ] (low) The fans and power draw where a handheld tells (Steam Deck: `hwmon`).
