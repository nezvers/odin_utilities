# Reading each platform

How to see what really happens on a system, for tests and for finding out why something does nothing. **Tried** says the command was run and gave the answer; the rest is what to
try, not a promise.

## From inside the program (works everywhere, ask here first)
The program's own log and pictures need no system tool, no permission and no screen access.

| Read | How | Tried |
|---|---|---|
| Input that arrives | print every input event, without mouse motion and small stick values; Godot: `_input(event)` with `event.as_text()` | yes, Linux handheld |
| State over time | a line every few seconds that a test can search (positions, ping, path) | yes |
| Scripted play and pictures | `demo_kit` (`kit.Demo` scripts, `kit.Capture`) | yes |
| Picture from the engine | Godot: `get_viewport().get_texture().get_image().save_png(path)` | no |
| A web page | `browser_automation`: `DriverScreenshot`, `DriverEvaluate`, `DriverConsoleErrors`, `DriverWaitForLog` | yes, its tests |

## Windows (PowerShell)
| Read | How | Tried |
|---|---|---|
| Displays | `[System.Windows.Forms.Screen]::AllScreens` | yes |
| Input devices | `Get-PnpDevice -PresentOnly -Class HIDClass,Keyboard,Mouse` (does not say what a gamepad sends) | yes |
| Picture of one window, also a covered one | `PrintWindow` with flag 2 (`godot_extension/tool/window_test` places the windows) | yes |
| Crashes | `Get-WinEvent -FilterHashtable @{LogName='Application'; Id=1000}` | yes |
| Processes, ports | `Get-Process`, `Get-NetUDPEndpoint`, `Get-NetTCPConnection` | yes |
| Which network | `Get-NetIPConfiguration` (address and gateway) | yes |
| Sound devices, GPU | `Get-CimInstance Win32_SoundDevice`, `Win32_VideoController` | yes |

## Linux desktop and handheld (tried on SteamOS with KDE, Wayland)
| Read | How | Tried |
|---|---|---|
| System and model | `/etc/os-release`, `/sys/devices/virtual/dmi/id/product_name` | yes |
| Input devices | `/proc/bus/input/devices`, `ls /dev/input/by-id`, `udevadm info -q property /dev/input/eventN` (`ID_INPUT_JOYSTICK=1`) | yes |
| Raw events below the program | `evtest /dev/input/eventN` (does not take the device away without `--grab`; needs the right to read it, the session user of the desktop had it) | yes |
| Screens, asleep or not | `/sys/class/drm/card*-*/{status,dpms}`, `kscreen-doctor -o` | yes |
| Picture | `spectacle` (KDE) or `grim` (wlroots); wake the screen first (`demo_kit` `ScreenWake`) | yes, spectacle |
| Crashes, also of programs whose output nobody kept | `coredumpctl list`, `coredumpctl info <pid>` (command line and stack) | yes |
| Logs | `journalctl --user`, `journalctl -k` (USB, network, GPU) | yes |
| Processes, ports | `ps -eo pid,etimes,args`, `ss -lntu` | yes |
| Which network | `ip -4 -o addr show scope global`, `ip route show default` | yes |
| Sound | `wpctl status` (sinks and volume), `pw-record` for what is played | `wpctl` only |
| Load, heat, battery | `/proc/loadavg`, `free -m`, `/sys/class/thermal`, `/sys/class/power_supply` | yes |
| All of it from another computer | `ai_messaging/tool/remote` (`run`, `job`, `get`, `shot`) | yes |

## Linux without a desktop (WSL, virtual machine, CI)
WSL Ubuntu had no `/dev/input`, no DRM screens, no sound, no heat or battery files: processes, ports, logs and load read as above (tried). Input and pictures have to come from
inside the program or a headless browser. An ARM64 machine under QEMU: `cross_dev -- vm exec "<command>"`.

## Board without an operating system
`cross_dev` and `probe.odin`: `ProbeIdentify` (which chip), `ProbePeek` (memory and registers while it runs), semihosting output of `board run`. Tried on a Daisy Seed.

## macOS
Only reachable through CI: what the program prints and saves is all there is.

## Learned
- A handheld with Steam running gives a game **gamepad** events (a virtual Xbox pad, `js0`), not arrow keys, also on the desktop: a game that reads only the keyboard does nothing there.
- Look at what arrives before changing code: one log of input events told more than reading the code did.
- A window test leaves `override.cfg` in the Godot project while it runs: do not stage it.
