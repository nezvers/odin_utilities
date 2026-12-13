package mic_meter

// A peak meter for a capture device (a microphone), over miniaudio. The device calls `MicDataCallback` on its own thread; the meter rises at once to the loudest sample
// and falls at a fixed speed, so a program can read `MicGetPeak` once per frame and draw a bar. No allocations: everything is in the `MicContext` the caller owns.
// The context must not move or be copied after `MicInit`: the device keeps a pointer to it.

import ma "vendor:miniaudio"
import "core:hash"
import "core:sync"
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
    wanted: ma.device_id,       // the device the program chose: gone back to when it is plugged in again
    listening: ma.device_id,    // the one that listens, which may be a stand in; meaningful while `device_started`
    list_hash: u64,             // of the capture devices last read, to tell when they change
    device_started: bool,       // `device` is initialised and running: the only state in which it may be uninitialised (a simulated context: a device is "listening")
    simulated: bool,            // MicInitSimulated: no miniaudio, the devices are made up and the sound comes from MicFeed
    simulated_plugged: bit_set[0 ..< SIMULATED_DEVICES_MAX; u8],
    simulated_infos: [SIMULATED_DEVICES_MAX]ma.device_info,
    // Peak meter. Written by the audio thread, read by the program: read it with MicGetPeak, which loads it atomically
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

    if !micReadDevices(ctx) { return false }
    ctx.list_hash = micListHash(ctx)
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
    }
    for i in 0 ..< int(device_count) {
        ctx.simulated_plugged += {i}
    }
    micReadDevices(ctx)
    ctx.list_hash = micListHash(ctx)
    return MicSetDevice(ctx, 0)
}

// Plugs a made up device in or out; MicRefresh notices, as it does with a real one
MicSimulatePlug :: proc(ctx: ^MicContext, device: u32, plugged: bool) {
    assert(ctx.simulated && device < SIMULATED_DEVICES_MAX)
    if plugged {
        ctx.simulated_plugged += {int(device)}
    } else {
        ctx.simulated_plugged -= {int(device)}
    }
}

SIMULATED_DEVICES_MAX :: 4
@(private = "file")
SIMULATED_NAMES := [SIMULATED_DEVICES_MAX]cstring{"Simulated microphone 1", "Simulated microphone 2", "Simulated microphone 3", "Simulated microphone 4"}

// Interleaved f32 samples as a device would deliver them (`channels` per frame): moves the peak. For a simulated context; harmless for a real one (it adds to what the device gives)
MicFeed :: proc(ctx: ^MicContext, sample_rate: u32, channels: u32, samples: []f32) {
    if channels == 0 || sample_rate == 0 || (ctx.simulated && !ctx.device_started) { return }
    micPeakUpdate(ctx, sample_rate, channels, raw_data(samples), u32(len(samples)) / channels)
}

MicFinit :: proc(ctx: ^MicContext) {
    if ctx.simulated {
        ctx^ = {}
        return
    }
    micStop(ctx)
    ma.context_uninit(&ctx.ma_ctx)
}

// Looks for devices that were plugged in or removed; call it now and then (once a second is plenty, it may take some milliseconds). The device the program chose
// keeps listening wherever it moved in the list. When it is gone the system's default stands in, and it is taken back when it returns; a device that stopped is
// started again. True when the list or the listening device changed: names and indexes read before are stale then.
MicRefresh :: proc(ctx: ^MicContext) -> (changed: bool) {
    was_listening: bool = ctx.device_started
    before: ma.device_id = ctx.listening
    if !micReadDevices(ctx) { return false }
    list_hash: u64 = micListHash(ctx)
    changed = list_hash != ctx.list_hash
    ctx.list_hash = list_hash

    target, found := micFind(ctx, &ctx.wanted)
    if !found {
        for i in 0 ..< ctx.capture_count {
            if ctx.capture_info[i].isDefault {
                target = i
                break
            }
        }
    }
    if ctx.capture_count == 0 {
        micStop(ctx)
        ctx.current_idx = 0
    } else if was_listening && ma.device_id_equal(&ctx.capture_info[target].id, &before) && (ctx.simulated || bool(ma.device_is_started(&ctx.device))) {
        ctx.current_idx = target
    } else {
        micStart(ctx, target)
    }
    return changed || ctx.device_started != was_listening || (ctx.device_started && !ma.device_id_equal(&ctx.listening, &before))
}

// Reads the list of devices: the names and ids that MicGetDeviceName and MicSetDevice use. `current_idx` is not kept up to date by this, MicRefresh does that
@(private = "file")
micReadDevices :: proc(ctx: ^MicContext) -> bool {
    if ctx.simulated {
        ctx.capture_count = 0
        for i in 0 ..< SIMULATED_DEVICES_MAX {
            if i not_in ctx.simulated_plugged { continue }
            info: ^ma.device_info = &ctx.simulated_infos[ctx.capture_count]
            info^ = {}
            (^u8)(&info.id)^ = u8(i + 1)                                                    // tells them apart, as a real id does
            for c, at in transmute([]u8)string(SIMULATED_NAMES[i]) { info.name[at] = auto_cast c }
            ctx.capture_count += 1
        }
        ctx.capture_info = raw_data(ctx.simulated_infos[:])
        return true
    }
    return ma.context_get_devices(&ctx.ma_ctx, &ctx.playback_info, &ctx.playback_count, &ctx.capture_info, &ctx.capture_count) == ma.result.SUCCESS
}

@(private = "file")
micListHash :: proc(ctx: ^MicContext) -> (result: u64) {
    result = u64(ctx.capture_count)
    for i in 0 ..< ctx.capture_count {
        info: ^ma.device_info = &ctx.capture_info[i]
        result = hash.fnv64a(([^]u8)(&info.id)[:size_of(info.id)], result)
        result = hash.fnv64a(([^]u8)(&info.name)[:size_of(info.name)], result)
    }
    return
}

@(private = "file")
micFind :: proc(ctx: ^MicContext, id: ^ma.device_id) -> (idx: u32, found: bool) {
    for i in 0 ..< ctx.capture_count {
        if ma.device_id_equal(&ctx.capture_info[i].id, id) { return i, true }
    }
    return 0, false
}

// The meter listens to none afterwards: no callback runs, so the peak is put to 0
@(private = "file")
micStop :: proc(ctx: ^MicContext) {
    if ctx.device_started && !ctx.simulated {
        ma.device_uninit(&ctx.device)
    }
    ctx.device_started = false
    sync.atomic_store_explicit(&ctx.peak, 0, .Relaxed)
}

@(private = "file")
micStart :: proc(ctx: ^MicContext, idx: u32) -> bool {
    if ctx.simulated {
        ctx.current_idx, ctx.listening, ctx.device_started = idx, ctx.capture_info[idx].id, true
        return true
    }
    micStop(ctx)
    ctx.config.capture.pDeviceID = &ctx.capture_info[idx].id

    if ma.device_init(&ctx.ma_ctx, &ctx.config, &ctx.device) != ma.result.SUCCESS {
        return false
    }
    if ma.device_start(&ctx.device) != ma.result.SUCCESS {
        ma.device_uninit(&ctx.device)
        return false
    }
    ctx.device_started = true
    ctx.current_idx, ctx.listening = idx, ctx.capture_info[idx].id
    return true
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
    drop_amount: f32 = sync.atomic_load_explicit(&ctx.peak_drop_speed, .Relaxed) / f32(sample_rate)
    peak: f32 = sync.atomic_load_explicit(&ctx.peak, .Relaxed)       // worked on here and stored once: the program sees no value from the middle of a buffer
    samples: [^]f32 = cast([^]f32)input
    for frame in 0 ..< frame_count {
        loudest: f32
        for channel in 0 ..< channels {
            sample: f32 = abs(samples[frame * channels + channel])
            if sample > loudest { loudest = sample }
        }
        if peak < loudest {
            peak = loudest
        } else if peak > drop_amount {
            peak -= drop_amount
        } else {
            peak = 0
        }
    }
    sync.atomic_store_explicit(&ctx.peak, peak, .Relaxed)
}

MicGetDeviceCount :: proc(ctx: ^MicContext) -> u32 {
    return ctx.capture_count
}

MicGetPeak :: proc(ctx: ^MicContext) -> f32 {
    return sync.atomic_load_explicit(&ctx.peak, .Relaxed)
}

// The name of a capture device, empty for an index that does not exist. The memory is the context's (valid until the next MicRefresh)
MicGetDeviceName :: proc(ctx: ^MicContext, idx: u32) -> cstring {
    if ctx.capture_count < 1 || idx >= ctx.capture_count { return {} }
    return cast(cstring)&ctx.capture_info[idx].name[0]
}

// Listens to another device. When it does not start the meter listens to none (the old device is already closed): `device_started` is false and the peak is 0
MicSetDevice :: proc(ctx: ^MicContext, idx: u32) -> bool {
    if ctx.capture_count < 1 || idx >= ctx.capture_count { return false }
    if !micStart(ctx, idx) { return false }
    ctx.wanted = ctx.capture_info[idx].id
    return true
}

MicSetPeakDropSpeed :: proc(ctx: ^MicContext, value: f32) {
    sync.atomic_store_explicit(&ctx.peak_drop_speed, value, .Relaxed)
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
test_refresh_follows_the_chosen_device_through_plugging :: proc(t: ^testing.T) {
    ctx: MicContext
    testing.expect(t, MicInitSimulated(&ctx, 3))
    testing.expect(t, MicSetDevice(&ctx, 1))
    testing.expect(t, !MicRefresh(&ctx), "nothing was plugged")

    MicSimulatePlug(&ctx, 0, false)
    testing.expect(t, MicRefresh(&ctx))
    testing.expect_value(t, ctx.current_idx, u32(0))                                       // the same device, one place up
    testing.expect_value(t, string(MicGetDeviceName(&ctx, ctx.current_idx)), "Simulated microphone 2")

    MicFeed(&ctx, 100, 1, {0.5})
    MicSimulatePlug(&ctx, 1, false)
    testing.expect(t, MicRefresh(&ctx) && ctx.device_started, "another one stands in")
    testing.expect_value(t, string(MicGetDeviceName(&ctx, ctx.current_idx)), "Simulated microphone 3")
    testing.expect_value(t, MicGetPeak(&ctx), f32(0.5))

    MicSimulatePlug(&ctx, 2, false)
    testing.expect(t, MicRefresh(&ctx) && !ctx.device_started, "none is left")
    MicFeed(&ctx, 100, 1, {0.5})
    testing.expect_value(t, MicGetPeak(&ctx), f32(0))
    testing.expect(t, !MicRefresh(&ctx), "still none")

    MicSimulatePlug(&ctx, 0, true)
    testing.expect(t, MicRefresh(&ctx) && ctx.device_started)
    MicSimulatePlug(&ctx, 1, true)
    testing.expect(t, MicRefresh(&ctx), "the chosen one is back")
    testing.expect_value(t, ctx.current_idx, u32(1))
    testing.expect_value(t, string(MicGetDeviceName(&ctx, ctx.current_idx)), "Simulated microphone 2")
    MicFinit(&ctx)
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
