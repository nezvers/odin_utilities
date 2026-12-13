# Mic peak meter

## Build and run

Run from this folder (`cd microphone_meter`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

MiniAudio based mic peak meter.
Usable for user microphone volume as an app input.
`odin run demo_karl2d` (Karl2D needs to be next to the other libraries).
For Linux first time using MiniAudio, Odin will suggest to compile MiniAudio in the vendors directory.

## API
```odin
mic: mic_meter.MicContext           // yours: it must not move after MicInit, the device keeps a pointer to it
if mic_meter.MicInit(&mic) {        // opens miniaudio and starts the first capture device
    defer mic_meter.MicFinit(&mic)
    peak: f32 = mic_meter.MicGetPeak(&mic)             // 0 .. 1, up at once, down by MicSetPeakDropSpeed units per second
    for i in 0 ..< mic_meter.MicGetDeviceCount(&mic) { name := mic_meter.MicGetDeviceName(&mic, i) }
    mic_meter.MicSetDevice(&mic, 1)                    // listen to another one
    mic_meter.MicRefresh(&mic)                         // now and then (once a second): devices plugged in or removed
}
```
`MicRefresh` keeps the chosen device listening wherever it moved in the list; when it is removed the system's default stands in until it returns. It answers true when the list or the listening device changed (read the names again then). A `MicInit` that failed because there was no microphone is simply tried again.
`MicInitSimulated(&mic, 2)` + `MicFeed(&mic, rate, channels, samples)` give a context without hardware (made up devices, your own sound, `MicSimulatePlug`): for tests and demos.
A failed `MicInit` (no device, or it does not start) has already released miniaudio: no `MicFinit` after it. The peak falls once per frame of audio, so a stereo device falls as fast as a mono one.

## Demos and tests
`odin test . -strict-style -vet` tests the peak logic with fed samples (no hardware). `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the demo from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Its script of simulated input chooses devices with the mouse and with the keyboard:
`odin test demo_common -strict-style -vet` plays it headless on whatever microphone the machine has.

There is no `demo_raylib`: the static raylib library contains its own copy of miniaudio (raudio), and linking it with `vendor:miniaudio` fails with "symbol ma_version is multiply defined". The demo runs with Karl2D only.
