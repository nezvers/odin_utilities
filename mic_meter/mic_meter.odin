package mic_meter

// A peak meter for a capture device (a microphone), over miniaudio. The device calls `MicDataCallback` on its own thread; the meter rises at once to the loudest sample
// and falls at a fixed speed, so a program can read `MicGetPeak` once per frame and draw a bar. No allocations: everything is in the `MicContext` the caller owns.
// The context must not move or be copied after `MicInit`: the device keeps a pointer to it.

import ma "vendor:miniaudio"
import "core:testing"

MicContext :: struct {
    ma_ctx: ma.context_type,
    device: ma.device,
    config: ma.device_config,
    playback_info: [^]ma.device_info,
    capture_info: [^]ma.device_info,
    playback_count: u32,
    capture_count: u32,
    current_idx: u32,
    device_started: bool,       // `device` is initialised and running: the only state in which it may be uninitialised (a simulated context: a device is "listening")
    simulated: bool,            // MicInitSimulated: no miniaudio, the devices are made up and the sound comes from MicFeed
    // Peak meter. Written by the audio thread, read by the program: one aligned 32 bit value, a torn read cannot happen on the targets we build for
    peak: f32,
    peak_drop_speed: f32,       // units per second
}

// Opens the miniaudio context, lists the capture devices and starts the first one. False when there is none or it does not start; the context is released then,
// so a failed MicInit needs no MicFinit.
MicInit :: proc(ctx: ^MicContext, peak_drop_speed: f32 = 1) -> (ok: bool) {
    ctx^ = {
        peak_drop_speed = peak_drop_speed,
    }
    if ma.context_init(nil, 0, nil, &ctx.ma_ctx) != ma.result.SUCCESS {
        return false
    }
    defer if !ok { ma.context_uninit(&ctx.ma_ctx) }

    ctx.config = ma.device_config_init(.capture)
    ctx.config.capture.format = .f32    // the callback reads 32 bit floats whatever the hardware has: miniaudio converts
    ctx.config.capture.channels = 0     // 0: the native channel count of the device
    ctx.config.sampleRate = 0           // 0: its native sample rate
    ctx.config.dataCallback = MicDataCallback
    ctx.config.pUserData = cast(rawptr)ctx

    // TODO: Refresh device info for added devices
    if !MicUpdateDeviceInfo(ctx) { return false }
    if !MicSetDevice(ctx, 0) { return false }
    return true
}

// A context without hardware or miniaudio: `device_count` made up capture devices ("Simulated microphone 1" ...), the first one listening. The sound is whatever the program gives to
// MicFeed, so a test or a demo can check the meter against a known signal and switch devices on any machine. Same peak logic as a real device.
MicInitSimulated :: proc(ctx: ^MicContext, device_count: u32 = 2, peak_drop_speed: f32 = 1) -> (ok: bool) {
    if device_count == 0 || device_count > SIMULATED_DEVICES_MAX { return false }
    ctx^ = {
        peak_drop_speed = peak_drop_speed,
        simulated = true,
        capture_count = device_count,
        device_started = true,
    }
    return true
}

SIMULATED_DEVICES_MAX :: 4
@(private = "file")
SIMULATED_NAMES := [SIMULATED_DEVICES_MAX]cstring{"Simulated microphone 1", "Simulated microphone 2", "Simulated microphone 3", "Simulated microphone 4"}

// Interleaved f32 samples as a device would deliver them (`channels` per frame): moves the peak. For a simulated context; harmless for a real one (it adds to what the device gives)
MicFeed :: proc(ctx: ^MicContext, sample_rate: u32, channels: u32, samples: []f32) {
    if channels == 0 || sample_rate == 0 { return }
    micPeakUpdate(ctx, sample_rate, channels, raw_data(samples), u32(len(samples)) / channels)
}

MicFinit :: proc(ctx: ^MicContext) {
    if ctx.simulated {
        ctx^ = {}
        return
    }
    if ctx.device_started {
        ma.device_uninit(&ctx.device)
        ctx.device_started = false
    }
    ma.context_uninit(&ctx.ma_ctx)
}

// Reads the list of devices again: the names and ids that MicGetDeviceName and MicSetDevice use
MicUpdateDeviceInfo :: proc(ctx: ^MicContext) -> bool {
    return ma.context_get_devices(&ctx.ma_ctx, &ctx.playback_info, &ctx.playback_count, &ctx.capture_info, &ctx.capture_count) == ma.result.SUCCESS
}

// Runs on the audio thread. The peak goes up to the loudest channel of a frame at once and down by `peak_drop_speed` per second, once per FRAME (not per sample: a stereo
// device would otherwise fall twice as fast as a mono one)
@(private = "file")
MicDataCallback :: proc "c" (device: ^ma.device, output: rawptr, input: rawptr, frame_count: u32) {
    ctx: ^MicContext = cast(^MicContext)device.pUserData
    micPeakUpdate(ctx, device.sampleRate, device.capture.channels, input, frame_count)
}

@(private = "file")
micPeakUpdate :: proc "contextless" (ctx: ^MicContext, sample_rate: u32, channels: u32, input: rawptr, frame_count: u32) {
    if channels == 0 || sample_rate == 0 || input == nil { return }
    drop_amount: f32 = ctx.peak_drop_speed / f32(sample_rate)
    samples: [^]f32 = cast([^]f32)input
    for frame in 0 ..< frame_count {
        loudest: f32
        for channel in 0 ..< channels {
            sample: f32 = abs(samples[frame * channels + channel])
            if sample > loudest { loudest = sample }
        }
        if ctx.peak < loudest {
            ctx.peak = loudest
        } else if ctx.peak > drop_amount {
            ctx.peak -= drop_amount
        } else {
            ctx.peak = 0
        }
    }
}

MicGetDeviceCount :: proc(ctx: ^MicContext) -> u32 {
    return ctx.capture_count
}

MicGetPeak :: proc(ctx: ^MicContext) -> f32 {
    return ctx.peak
}

// The name of a capture device, empty for an index that does not exist. The memory is the context's (valid until the next MicUpdateDeviceInfo)
MicGetDeviceName :: proc(ctx: ^MicContext, idx: u32) -> cstring {
    if ctx.capture_count < 1 || idx >= ctx.capture_count { return {} }
    if ctx.simulated { return SIMULATED_NAMES[idx] }
    return cast(cstring)&ctx.capture_info[idx].name[0]
}

// Listens to another device. When it does not start the meter listens to none (the old device is already closed): `device_started` is false and the peak falls to 0
MicSetDevice :: proc(ctx: ^MicContext, idx: u32) -> bool {
    if ctx.capture_count < 1 || idx >= ctx.capture_count { return false }
    if ctx.simulated {
        ctx.current_idx = idx
        return true
    }
    if ctx.device_started {
        ma.device_uninit(&ctx.device)
        ctx.device_started = false
    }
    ctx.config.capture.pDeviceID = &ctx.capture_info[idx].id

    if ma.device_init(&ctx.ma_ctx, &ctx.config, &ctx.device) != ma.result.SUCCESS {
        return false
    }
    if ma.device_start(&ctx.device) != ma.result.SUCCESS {
        ma.device_uninit(&ctx.device)
        return false
    }
    ctx.device_started = true
    ctx.current_idx = idx
    return true
}

MicSetPeakDropSpeed :: proc(ctx: ^MicContext, value: f32) {
    ctx.peak_drop_speed = value
}

// --- Tests ---

@(private = "file")
feed :: proc(ctx: ^MicContext, sample_rate: u32, channels: u32, samples: []f32) {
    device: ma.device
    device.pUserData = ctx
    device.sampleRate = sample_rate
    device.capture.channels = channels
    MicDataCallback(&device, nil, raw_data(samples), u32(len(samples)) / channels)
}

@(test)
test_peak_rises_at_once_and_falls_slowly :: proc(t: ^testing.T) {
    ctx: MicContext
    MicSetPeakDropSpeed(&ctx, 1)                                                           // one unit per second, 0.01 per sample at 100 Hz
    feed(&ctx, 100, 1, {0.5})
    testing.expect_value(t, MicGetPeak(&ctx), f32(0.5))
    feed(&ctx, 100, 1, {-0.8})                                                             // the sign does not matter
    testing.expect_value(t, MicGetPeak(&ctx), f32(0.8))

    feed(&ctx, 100, 1, {0, 0, 0})
    testing.expect(t, abs(MicGetPeak(&ctx) - 0.77) < 1e-5, "three silent samples drop it by 3 * 0.01")

    feed(&ctx, 100, 1, {0.1})                                                              // a quieter sound does not pull the peak down by itself
    testing.expect(t, abs(MicGetPeak(&ctx) - 0.76) < 1e-5)
}

@(test)
test_peak_settles_on_zero :: proc(t: ^testing.T) {
    ctx: MicContext = {peak = 0.05, peak_drop_speed = 1}
    silence: [20]f32
    feed(&ctx, 100, 1, silence[:])
    testing.expect_value(t, MicGetPeak(&ctx), f32(0))                                      // clamped, never negative

    loud: [4]f32 = {0.2, 0.9, 0.2, 0.2}
    feed(&ctx, 100, 2, loud[:])                                                            // stereo frames are all scanned
    testing.expect(t, MicGetPeak(&ctx) > 0.85)
}

@(test)
test_a_stereo_device_falls_as_fast_as_a_mono_one :: proc(t: ^testing.T) {
    mono: MicContext = {peak = 0.5, peak_drop_speed = 1}
    stereo: MicContext = {peak = 0.5, peak_drop_speed = 1}
    silence: [20]f32
    feed(&mono, 100, 1, silence[:])                                                        // 20 frames
    feed(&stereo, 100, 2, silence[:])                                                      // 10 frames of two channels
    testing.expect(t, abs(MicGetPeak(&mono) - 0.3) < 1e-5, "20 mono frames at 0.01")
    testing.expect(t, abs(MicGetPeak(&stereo) - 0.4) < 1e-5, "10 stereo frames fall by the same 0.01 each, not twice that")
}

@(test)
test_the_loudest_channel_of_a_frame_counts_and_a_missing_input_is_ignored :: proc(t: ^testing.T) {
    ctx: MicContext = {peak_drop_speed = 0}
    feed(&ctx, 100, 3, {0.1, -0.6, 0.3})                                                   // one frame, three channels
    testing.expect_value(t, MicGetPeak(&ctx), f32(0.6))

    device: ma.device
    device.pUserData = &ctx
    device.sampleRate = 100
    device.capture.channels = 2
    MicDataCallback(&device, nil, nil, 4)                                                  // no input buffer: nothing is read
    device.capture.channels = 0
    samples: [2]f32 = {1, 1}
    MicDataCallback(&device, nil, raw_data(samples[:]), 1)                                 // no channels: nothing is read, no division by zero
    testing.expect_value(t, MicGetPeak(&ctx), f32(0.6))
}

@(test)
test_a_simulated_context_has_devices_and_the_same_peak_logic :: proc(t: ^testing.T) {
    ctx: MicContext
    testing.expect(t, !MicInitSimulated(&ctx, 0), "no devices is not a microphone")
    testing.expect(t, !MicInitSimulated(&ctx, SIMULATED_DEVICES_MAX + 1), "and not more than the names there are")
    testing.expect(t, MicInitSimulated(&ctx, 3, 2))
    testing.expect_value(t, MicGetDeviceCount(&ctx), u32(3))
    testing.expect_value(t, string(MicGetDeviceName(&ctx, 1)), "Simulated microphone 2")
    testing.expect_value(t, len(MicGetDeviceName(&ctx, 3)), 0)
    testing.expect(t, ctx.device_started && ctx.current_idx == 0, "the first device listens")

    MicFeed(&ctx, 100, 1, {0.5})
    testing.expect_value(t, MicGetPeak(&ctx), f32(0.5))
    MicFeed(&ctx, 100, 1, {0})
    testing.expect(t, abs(MicGetPeak(&ctx) - 0.48) < 1e-5, "the drop speed of the init: 2 per second is 0.02 per sample at 100 Hz")
    testing.expect(t, MicSetDevice(&ctx, 2) && ctx.current_idx == 2)
    testing.expect(t, !MicSetDevice(&ctx, 3) && ctx.current_idx == 2, "a device that is not there changes nothing")
    MicFinit(&ctx)
    testing.expect(t, !ctx.simulated && ctx.capture_count == 0, "finished")
}

@(test)
test_device_queries_without_devices :: proc(t: ^testing.T) {
    ctx: MicContext
    testing.expect_value(t, MicGetDeviceCount(&ctx), u32(0))
    testing.expect_value(t, len(MicGetDeviceName(&ctx, 0)), 0)
    testing.expect(t, !MicSetDevice(&ctx, 0), "nothing to select")
    testing.expect(t, !ctx.device_started)
    MicSetPeakDropSpeed(&ctx, 3)
    testing.expect_value(t, ctx.peak_drop_speed, f32(3))
}
