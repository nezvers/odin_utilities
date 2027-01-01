# device_monitoring

## Build and run

Run from this folder (`cd device_monitoring`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin run tool/monitor -- 10 1             # this computer for 10 seconds, a sample a second
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/heated_device.png" alt="The made up device under load: the processor and the temperature charts climb, the list names the events the history found (Karl2D)." width="480">

The health of a machine that code is tried on: uptime, processor, memory, temperature, battery, as numbers over time and as events (it restarted, it is hot, its battery is low, it
stopped answering). For the phones, handhelds and old computers of a test setup, and for the computer the tests run on.

- Library (`device_monitoring/`): framework agnostic, no allocation (the caller gives the buffers), no thread, no clock. Works for the web as well (the demo has a made up device there).
- `PROBE_SCRIPT`: one shell script that prints everything at once, so a round trip through adb or ssh gives a whole sample. `ParseProbe` (and the single parsers `ParseUptime`,
  `ParseCpuTimes`, `ParseMemInfo`, `ParseLoadAvg`, `ParseTemperatures`, `ParseBatteryDumpsys`, `ParsePowerSupply`) read what it printed.
- `History`: a ring of the last samples; `HistoryAdd` works out the processor percent from two samples and returns the events, `HistoryMiss` counts a poll without an answer.
- `Runner`: a proc that runs a script on a device (`cross_platform_development` has the adb one: `AndroidMonitorRunner`); `LocalSample` is this computer; `Simulated` is a made up
  device for tests and the demo.
- `tool/monitor`: this computer on the command line. `odin run tool/cross_dev -- android monitor [seconds] [interval]` (in `cross_platform_development`) does the same for a phone.
- Used by: `cross_platform_development` (a phone page check says when the phone restarted or is warm), `tool/test` (a line at the end of a run: the processor and memory peak of the computer).

## Watching a device
```odin
buffer: [120]device_monitor.Sample
history: device_monitor.History
device_monitor.HistoryInit(&history, buffer[:])          // limits: device_monitor.LIMITS_DEFAULT, or your own

events := device_monitor.MonitorPoll(&history, runner, device, time_s)     // a sample, or a miss when the device did not answer
if .RESTARTED in events { ... }                                           // the uptime went down

points: [120][2]f32
count := device_monitor.HistoryPoints(&history, .TEMPERATURE, points[:])  // for a chart (x: seconds before the newest sample)
```
A `Runner` is `proc(data: rawptr, script: string) -> (output: string, ok: bool)`: run the script with the shell of the device and return what it printed. The exit code of the script
is `true` (the script ends with it), so a device without a battery is not a failed run.

## Events
| Event | When |
|---|---|
| `RESTARTED` | the uptime is lower than in the sample before (a panic, a watchdog, a reboot) |
| `HOT` | the hottest thermal zone or the battery is over its limit |
| `BATTERY_LOW` | under the limit and not charging |
| `MEMORY_LOW` | the available memory is under a share of the whole |
| `UNREACHABLE` | `limits.misses` polls in a row got no answer (said once) |
| `REACHABLE_AGAIN` | an answer after `UNREACHABLE` |

## Known limits
- No sampling thread: the program polls when it wants a sample (a poll through adb takes 100 to 300 ms).
- Temperature is the hottest thermal zone, not a named sensor. A phone whose shell cannot read the zones (Android 9, SELinux) still gives the battery's temperature, which has its own limit.
- Windows gives no temperature and no battery (that needs WMI or a driver); Linux reads `/proc` and sysfs; macOS gives nothing from `LocalSample` (a remote device through a runner works).
- The processor percent needs two samples, and there is none over a restart (the counters start again).
- No GPU numbers (frequency, load) yet.
