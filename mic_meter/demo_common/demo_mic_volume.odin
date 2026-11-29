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
    draw = draw,
    script = script,
}

mic_ctx: mic.MicContext
mic_ok: bool

init :: proc(ctx: ^kit.Context) {
    mic_ok = mic.MicInit(&mic_ctx)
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
        if i == mic_ctx.current_idx {
            kit.DrawRect(ctx, {rect.x - 1, rect.y - 1, rect.z + 2, rect.w + 2}, kit.BLUE)
        }
        if kit.Button(ctx, rect, string(mic.MicGetDeviceName(&mic_ctx, i))) {
            mic.MicSetDevice(&mic_ctx, i)
        }
        rect.y += 30
    }
    kit.DrawRect(ctx, {rect.x, rect.y, rect.z * mic_ctx.peak, rect.w}, kit.GREEN)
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !mic_ok || mic_ctx.peak >= 0 && mic_ctx.peak <= 1.0001 }, "the peak is a value from 0 to 1"),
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !mic_ok || mic_ctx.peak >= 0 && mic_ctx.peak <= 1.0001 }, "and the peak is still a value from 0 to 1"),
}
