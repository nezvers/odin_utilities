#+private file
package demo_common

// The capture devices as buttons (the chosen one has a blue outline) and the peak volume of the one that listens as a bar.
// There is no simulated microphone: the checks cannot look at the sound, so the script chooses devices with the mouse and with the keyboard and looks at which one is
// listening, on whatever hardware is there (no device: nothing to choose, nothing breaks, and the checks say so by passing).

import mic ".."
import kit "../../demo_kit"

@(private="package")
demo_mic_volume: kit.Demo = {
    name = "mic volume",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

@(private="package")
demo_mic_simulated: kit.Demo = {
    name = "mic volume (simulated)",
    init = init_simulated,
    finit = finit,
    update = update_simulated,
    draw = draw,
    script = script_simulated,
}

mic_ctx: mic.MicContext
mic_ok: bool
tone: f32               // the level of the made up sound: every sample has it
frames: int             // until the devices are looked at again

init :: proc(ctx: ^kit.Context) {
    mic_ok = mic.MicInit(&mic_ctx)
}

// plugged and removed microphones show up within a second; without any, try again
update :: proc(ctx: ^kit.Context) {
    frames += 1
    if frames < 60 { return }
    frames = 0
    if mic_ok {
        mic.MicRefresh(&mic_ctx)
    } else {
        mic_ok = mic.MicInit(&mic_ctx)
    }
}

// Two made up devices and a sound the script controls: the same buttons and bar, on any machine
init_simulated :: proc(ctx: ^kit.Context) {
    mic_ok = mic.MicInitSimulated(&mic_ctx, 2)
    tone = 0
}

// one frame of sound at 48 kHz, 60 frames a second
update_simulated :: proc(ctx: ^kit.Context) {
    mic.MicRefresh(&mic_ctx)
    samples: [800]f32
    for &sample in samples { sample = tone }
    mic.MicFeed(&mic_ctx, 48000, 1, samples[:])
}

finit :: proc(ctx: ^kit.Context) {
    if mic_ok { mic.MicFinit(&mic_ctx) }
}

draw :: proc(ctx: ^kit.Context) {
    rect: kit.Rect = {10, 10, 400, 25}
    if !mic_ok {
        kit.DrawText(ctx, "no microphone could be opened", rect.xy, 20, kit.RED)
        return
    }
    for i in 0 ..< mic_ctx.capture_count {
        if i == mic_ctx.current_idx && mic_ctx.device_started {
            kit.DrawRect(ctx, {rect.x - 1, rect.y - 1, rect.z + 2, rect.w + 2}, kit.BLUE)
        }
        if kit.Button(ctx, rect, string(mic.MicGetDeviceName(&mic_ctx, i))) {
            mic.MicSetDevice(&mic_ctx, i)
        }
        rect.y += 30
    }
    kit.DrawRect(ctx, {rect.x, rect.y, rect.z * mic.MicGetPeak(&mic_ctx), rect.w}, kit.GREEN)
    kit.DrawRectOutline(ctx, rect, 1, kit.GRAY)
}

// How many devices there are, so the steps know what is possible: a machine with one microphone has nothing to switch to
devices :: proc() -> u32 {
    return mic.MicGetDeviceCount(&mic_ctx) if mic_ok else 0
}

script: []kit.Step = {
    kit.Wait(10),
    kit.Click({100, 22}),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !mic_ok || mic.MicGetPeak(&mic_ctx) >= 0 && mic.MicGetPeak(&mic_ctx) <= 1.0001 }, "the peak is a value from 0 to 1"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !mic_ok || mic_ctx.current_idx == 0 && mic_ctx.device_started }, "a click on the first device listens to it"),
    // the keyboard: the click dropped the focus, so Tab starts at the first device button and the next Tab goes to the second device (if there is one)
    kit.Tap(.TAB),
    kit.Tap(.TAB),
    kit.Tap(.SPACE),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if devices() < 2 { return true }
        return mic_ctx.current_idx == 1 && mic_ctx.device_started
    }, "Tab, Tab and Space choose the second device"),
    kit.KeyDownStep(.LEFT_SHIFT), kit.Tap(.TAB), kit.KeyUpStep(.LEFT_SHIFT),
    kit.Tap(.ENTER),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !mic_ok || mic_ctx.current_idx == 0 && mic_ctx.device_started }, "Shift+Tab and Enter choose the first device again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !mic_ok || mic.MicGetPeak(&mic_ctx) >= 0 && mic.MicGetPeak(&mic_ctx) <= 1.0001 }, "and the peak is still a value from 0 to 1"),
}

// The sound is made up, so the checks can look at the meter: it rises at once to the level, falls at one unit a second, and the device buttons switch the listening device
script_simulated: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic_ok && devices() == 2 && mic_ctx.current_idx == 0 }, "two made up devices, the first one listens"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic.MicGetPeak(&mic_ctx) < 0.001 }, "silence: the meter is at 0"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { tone = 0.6; return true }, "a sound of 0.6"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(mic.MicGetPeak(&mic_ctx) - 0.6) < 0.01 }, "the peak is at the level"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { tone = 0; return true }, "silence again"),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic.MicGetPeak(&mic_ctx) > 0.05 && mic.MicGetPeak(&mic_ctx) < 0.2 }, "after half a second it fell by about 0.5 of the 0.6"),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic.MicGetPeak(&mic_ctx) == 0 }, "and after a second and a half it is at 0"),
    // a click on the second device
    kit.Check(proc(ctx: ^kit.Context) -> bool { tone = 0.3; return true }, "a sound of 0.3"),
    kit.Click({100, 52}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic_ctx.current_idx == 1 && abs(mic.MicGetPeak(&mic_ctx) - 0.3) < 0.01 }, "a click on the second device listens to it, the meter shows the sound"),
    // the keyboard: the click dropped the focus, Tab starts at the first device
    kit.Tap(.TAB),
    kit.Tap(.SPACE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic_ctx.current_idx == 0 }, "Tab and Space listen to the first device"),
    kit.Tap(.TAB),
    kit.Tap(.ENTER),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic_ctx.current_idx == 1 }, "Tab and Enter listen to the second one"),
    kit.KeyDownStep(.LEFT_SHIFT), kit.Tap(.TAB), kit.KeyUpStep(.LEFT_SHIFT),
    kit.Tap(.SPACE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mic_ctx.current_idx == 0 && abs(mic.MicGetPeak(&mic_ctx) - 0.3) < 0.01 }, "Shift+Tab goes back to the first and Space listens to it"),
    // plugging: the chosen second device is removed and comes back
    kit.Click({100, 52}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { mic.MicSimulatePlug(&mic_ctx, 1, false); return true }, "the second device is removed"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return devices() == 1 && mic_ctx.current_idx == 0 && mic_ctx.device_started }, "the one that is left stands in"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { mic.MicSimulatePlug(&mic_ctx, 1, true); return true }, "and is plugged in again"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return devices() == 2 && mic_ctx.current_idx == 1 && abs(mic.MicGetPeak(&mic_ctx) - 0.3) < 0.01 }, "it is taken back"),
}
