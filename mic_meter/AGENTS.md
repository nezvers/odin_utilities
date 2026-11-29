# mic_meter

Peak meter of a capture device over `vendor:miniaudio`; see README for the API (all procs are `Mic...`, the package is `mic_meter`).

- Tests: `odin test mic_meter -strict-style -vet` (the data callback is fed samples by hand: no microphone needed) and `odin test mic_meter/demo_common` (the demo script, on the real devices of the machine).
- `MicDataCallback` runs on the audio thread and writes `peak`; the program reads it. A single aligned f32, so no lock. The peak falls once per FRAME, not per sample: the first version looped over samples and made a stereo device fall twice as fast (test `test_a_stereo_device_falls_as_fast_as_a_mono_one`).
- `MicContext` is owned by the caller and must not move after `MicInit`: `config.pUserData` points at it. `device_started` is the only state in which `device` may be uninitialised again; `MicInit` releases the miniaudio context itself when it fails.
- No `demo_raylib`: the static raylib has its own miniaudio and the link fails ("ma_version is multiply defined"). Karl2D only; `.vscode` has the Karl2D tasks and `Debug Tests`.
- The demo script cannot look at the sound. It checks which device listens, by mouse and by keyboard; a machine with one microphone cannot switch, so the "second device" step passes without checking (this machine has one).
