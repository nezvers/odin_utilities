# microphone_meter

Peak meter of a capture device over `vendor:miniaudio`; see README for the API (all procs are `Mic...`, the package is `mic_meter`).

- Tests: `odin test microphone_meter -strict-style -vet` (the data callback is fed samples by hand: no microphone needed) and `odin test microphone_meter/demo_common` (the demo script, on the real devices of the machine).
- `MicDataCallback` runs on the audio thread and writes `peak`; the program reads it. A single aligned f32, so no lock. The peak falls once per FRAME, not per sample: the first version looped over samples and made a stereo device fall twice as fast (test `test_a_stereo_device_falls_as_fast_as_a_mono_one`).
- There is no hot plug callback on every backend, so the program calls `MicRefresh`. Devices are matched by `ma.device_id`, never by index; `wanted` is what the program chose, `listening` what runs. Simulated devices go through the same list and matching code.
- `MicContext` is owned by the caller and must not move after `MicInit`: `config.pUserData` points at it. `device_started` is the only state in which `device` may be uninitialised again; `MicInit` releases the miniaudio context itself when it fails.
- No `demo_raylib`: the static raylib has its own miniaudio and the link fails ("ma_version is multiply defined"). Karl2D only; `.vscode` has the Karl2D tasks and `Debug Tests`.
- `MicInitSimulated` / `MicFeed`: a context with made up devices and the sound given by the program, the same peak logic (`micPeakUpdate` is shared with the audio callback). The demo `mic volume (simulated)` feeds a level per frame (`tone`) and its script checks the meter against it (rises at once, falls 1 per second, two devices switch by mouse and keyboard). The real demo `mic volume` still cannot look at the sound: it checks which device listens on whatever hardware the machine has (a machine with one microphone cannot switch: its "second device" step passes without checking).
