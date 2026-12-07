package godot_ntsc

// What the signal chain does along a row, measured: the CPU filters (all linear) are fed a spike, and what comes out is what the shaders have to do. So any preset is followed without a table of
// constants: the input filters, the pre-emphasis (which makes the colour stronger or weaker), the demodulation, the smear, the ringing and the bandwidth and delays of a tape.

import ntsc "../../openfx/example_ntsc"
import "core:math"
import "core:testing"

RESPONSE_BEFORE :: 64           // samples of the picture before the spike that are kept
RESPONSE_LENGTH :: 256
@(private="file") PROBE_WIDTH :: 512
@(private="file") PROBE_ROWS :: 8
@(private="file") PROBE_AT :: 128

Response :: [RESPONSE_LENGTH]f32

// The settings of the chain with only what filters along a row: everything that is random, moves rows or is another stage is off
@(private="file")
probeSettings :: proc(settings: ^ntsc.Settings, height: int) -> (probe: ntsc.Settings) {
    probe = settings^
    probe.signal = true
    probe.head_switching.enabled, probe.tracking_noise.enabled = false, false
    probe.composite_noise.enabled, probe.luma_noise.enabled, probe.chroma_noise.enabled = false, false, false
    probe.snow_intensity, probe.chroma_phase_noise, probe.chroma_phase_error = 0, 0, 0
    probe.chroma_delay_vertical = 0
    probe.vhs.edge_wave, probe.vhs.chroma_loss, probe.chroma_vert_blend = false, 0, false
    probe.tv.enabled, probe.resolution.enabled, probe.crt.enabled = false, false, false
    // of the aerial: the colour knob, smear, softness and edge crawl filter along a row; the ghost is measured on its own (SignalGhost) and the mistuning wanders
    probe.rf.ghost, probe.rf.offset = 0, 0
    probe.camera.enabled, probe.compression.enabled, probe.vcr.enabled = false, false, false
    // the widths of the filters follow the height of the picture, which the probe does not have
    size: f32 = f32(height) / 480 if settings.scale.enabled && settings.scale.with_video_size else 1
    across: f32 = settings.scale.horizontal if settings.scale.enabled else 1
    probe.scale = {enabled = true, horizontal = across * size, vertical = 1}
    return
}

// The reflection of a badly aimed aerial (rf.odin), as one more sample for a shader: what it adds to the response of the filters. It arrives `offset` samples later, adds `luma` of the brightness
// and turns and scales the colour by `color` (I from I, I from Q, Q from I, Q from Q). `direct` is what is left of the picture itself. `ok` is false without a ghost.
Ghost :: struct {
    offset, luma, direct: f32,
    color: [4]f32,
}

SignalGhost :: proc(settings: ^ntsc.Settings, height: int) -> (ghost: Ghost, ok: bool) {
    ghost.direct = 1
    if !settings.signal || !settings.rf.enabled || settings.rf.ghost <= 0 { return }
    clean: ntsc.Settings = probeSettings(settings, height)
    mirrored: ntsc.Settings = clean
    mirrored.rf.ghost = settings.rf.ghost
    ghost.direct = 1 / (1 + settings.rf.ghost)
    storage: [4 * PROBE_WIDTH * PROBE_ROWS]f32
    // out[plane] of a spike in `kind`, summed over the four phases of the carrier: with the reflection minus the direct picture
    sums: [3][3]f32
    arrives: Response           // the brightness that comes again, against the place of the spike
    for kind in 0 ..< 3 {
        for shift in 0 ..< 4 {
            difference: [3][PROBE_WIDTH]f32
            for pass in 0 ..< 4 {
                spike: f32 = 0.1 if pass % 2 == 1 else 0
                workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage[:], PROBE_WIDTH, PROBE_ROWS)
                for &v in workspace.y { v = 0.5 }
                for &v in workspace.i { v = 0.1 }
                for &v in workspace.q { v = 0 }
                planes: [3][]f32 = {workspace.y, workspace.i, workspace.q}
                for row in 0 ..< PROBE_ROWS { planes[kind][row * PROBE_WIDTH + PROBE_AT + shift] += spike }
                ntsc.EffectRun(&workspace, &clean if pass < 2 else &mirrored, .BOTH, 0, {1, 1})
                // (with the ghost, spike - flat) - direct * (without it, spike - flat)
                share: f32 = (1 if pass % 2 == 1 else -1) * (1 if pass >= 2 else -ghost.direct)
                base: int = (PROBE_ROWS / 2) * PROBE_WIDTH
                for plane, n in planes {
                    for x in 0 ..< PROBE_WIDTH { difference[n][x] += share * plane[base + x] / 0.1 / 4 }
                }
            }
            // the samples near the edges hold what the filters do there
            for x in PROBE_AT - RESPONSE_BEFORE ..< PROBE_AT + RESPONSE_LENGTH - RESPONSE_BEFORE {
                for n in 0 ..< 3 { sums[kind][n] += difference[n][x] }
                at: int = x - PROBE_AT - shift + RESPONSE_BEFORE
                if kind == 0 && at >= 0 && at < RESPONSE_LENGTH { arrives[at] += difference[0][x] / 4 }
            }
        }
    }
    // one sample for the shader: where the most of it arrives (the middle of the whole would be pulled late by the ringing behind it), between samples by the parabola through three
    peak: int = 1
    for k in 1 ..< RESPONSE_LENGTH - 1 { if arrives[k] > arrives[peak] { peak = k } }
    if arrives[peak] <= 0 { return }
    a, b, c: f32 = arrives[peak - 1], arrives[peak], arrives[peak + 1]
    bend: f32 = a - 2 * b + c
    ghost.offset = f32(peak - RESPONSE_BEFORE) + (0.5 * (a - c) / bend if bend < 0 else 0)
    ghost.luma = sums[0][0]
    ghost.color = {sums[1][1], sums[2][1], sums[1][2], sums[2][2]}
    return ghost, true
}

// How much the noises of the signal move a flat grey picture, as standard deviations, measured the same way: the composite noise goes through the demodulation and every filter after it.
// `luma_alike` is the correlation of neighbours along a row (0: single pixels, near 1: broad grain). Jitter of the hue, snow and the tracking noise are not in it.
SignalNoise :: proc(settings: ^ntsc.Settings, height: int) -> (luma, color, luma_alike: f32) {
    quiet: ntsc.Settings = probeSettings(settings, height)
    // a colour row averaged with the one before it (inside its field) keeps less of the noise
    quiet.chroma_vert_blend = settings.chroma_vert_blend
    noisy: ntsc.Settings = quiet
    noisy.composite_noise, noisy.luma_noise, noisy.chroma_noise = settings.composite_noise, settings.luma_noise, settings.chroma_noise
    storage: [4 * PROBE_WIDTH * PROBE_ROWS]f32
    flat: [3][PROBE_WIDTH * PROBE_ROWS]f32
    sum: [3]f32
    next, count: f32
    // three fields, so the numbers do not hang on one throw of the noise
    for frame in 0 ..< 3 {
        for pass in 0 ..< 2 {
            workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage[:], PROBE_WIDTH, PROBE_ROWS)
            for &v in workspace.y { v = 0.5 }
            for &v in workspace.i { v = 0 }
            for &v in workspace.q { v = 0 }
            ntsc.EffectRun(&workspace, &quiet if pass == 0 else &noisy, .BOTH, frame, {1, 1})
            planes: [3][]f32 = {workspace.y, workspace.i, workspace.q}
            if pass == 0 {
                for plane, n in planes { copy(flat[n][:], plane) }
                continue
            }
            for plane, n in planes {
                for row in 1 ..< PROBE_ROWS {       // the first row has none before it
                    for x in PROBE_AT ..< PROBE_WIDTH - PROBE_AT {
                        at: int = row * PROBE_WIDTH + x
                        d: f32 = plane[at] - flat[n][at]
                        sum[n] += d * d
                        if n == 0 {
                            next += d * (plane[at + 1] - flat[n][at + 1])
                            count += 1
                        }
                    }
                }
            }
        }
    }
    if count == 0 { return }
    luma = math.sqrt(sum[0] / count)
    color = math.sqrt((sum[1] + sum[2]) / (2 * count))
    if sum[0] > 0 { luma_alike = clamp(next / sum[0], 0, 1) }
    return
}

// `luma[k]`, `i[k]`, `q[k]`: how much of a spike arrives `k - RESPONSE_BEFORE` samples to its right, in a picture of `height` lines. A sample is a pixel of that picture.
// I and Q apart: NTSC gives them different bandwidths. What leaks from one into the other (the chain turns the hue a little) is returned as one share of the whole filtered colour:
// I gets `i_from_q` of the filtered Q added, Q gets `q_from_i` of the filtered I.
SignalResponse :: proc(settings: ^ntsc.Settings, height: int, luma, i, q: ^Response) -> (i_from_q, q_from_i: f32) {
    probe: ntsc.Settings = probeSettings(settings, height)

    storage: [4 * PROBE_WIDTH * PROBE_ROWS]f32
    flat: [PROBE_WIDTH * 3]f32
    // 0: nothing, then a spike in Y, I and Q, each at four places (the colour carrier repeats every four samples)
    SPIKE :: 0.1
    luma^, i^, q^ = {}, {}, {}
    responses: [3]^Response = {luma, i, q}
    for kind in 0 ..< 4 {
        for shift in 0 ..< 4 {
            workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage[:], PROBE_WIDTH, PROBE_ROWS)
            for &v in workspace.y { v = 0.5 }
            for &v in workspace.i { v = 0.1 }
            for &v in workspace.q { v = 0 }
            planes: [3][]f32 = {workspace.y, workspace.i, workspace.q}
            if kind > 0 {
                for row in 0 ..< PROBE_ROWS { planes[kind - 1][row * PROBE_WIDTH + PROBE_AT + shift] += SPIKE }
            }
            ntsc.EffectRun(&workspace, &probe, .BOTH, 0, {1, 1})
            base: int = (PROBE_ROWS / 2) * PROBE_WIDTH
            if kind == 0 {
                for plane, n in planes { copy(flat[n * PROBE_WIDTH:][:PROBE_WIDTH], plane[base:][:PROBE_WIDTH]) }
                break
            }
            out: []f32 = planes[kind - 1]
            before: []f32 = flat[(kind - 1) * PROBE_WIDTH:][:PROBE_WIDTH]
            for &v, k in responses[kind - 1] {
                x: int = PROBE_AT + shift + k - RESPONSE_BEFORE
                v += (out[base + x] - before[x]) / SPIKE / 4
                if kind == 2 { q_from_i += (planes[2][base + x] - flat[2 * PROBE_WIDTH + x]) / SPIKE / 4 }
                if kind == 3 { i_from_q += (planes[1][base + x] - flat[PROBE_WIDTH + x]) / SPIKE / 4 }
            }
        }
    }
    whole_i, whole_q: f32
    for v in i { whole_i += v }
    for v in q { whole_q += v }
    i_from_q = i_from_q / whole_q if abs(whole_q) > 0.1 else 0
    q_from_i = q_from_i / whole_i if abs(whole_i) > 0.1 else 0
    return
}

// A response as a few samples for a shader: the part that holds all but 2% at each end is cut into pieces, one sample a piece, narrower where the response is strong (half of a piece's share
// is its width, half what it holds: with 12 pieces a step stays within 0.07 of the filters, with equal widths within 0.17). `offsets[t]` is where to read (samples to the LEFT of the
// pixel, a spike arrives that much to its right) and `weights[n][t]` what to take of it for `responses[n]` (which share the places). The sum of each response is kept.
ResponseTaps :: proc(responses: []^Response, offsets: []f32, weights: [][]f32) {
    taps: int = len(offsets)
    size: Response
    total: f32
    for r in responses {
        for v, k in r { size[k] += abs(v); total += abs(v) }
    }
    for &v in offsets { v = 0 }
    for w in weights { for &v in w { v = 0 } }
    if total <= 0 { return }
    first, last: int
    passed: f32
    for v, k in size {
        if passed + v >= 0.02 * total && passed <= 0.02 * total { first = k }
        if passed < 0.98 * total { last = k }
        passed += v
    }
    count: int = min(taps, last - first + 1)
    samples: int = last - first + 1
    held: f32
    for k in first ..= last { held += size[k] }
    // `passed_at[k]`: the share of the whole that lies left of sample k
    passed_at: [RESPONSE_LENGTH + 1]f32
    for k in first ..= last { passed_at[k + 1] = passed_at[k] + 0.5 * size[k] / held + 0.5 / f32(samples) }
    low: f32 = f32(first) - 0.5
    at: int = first
    for t in 0 ..< count {
        high: f32 = f32(last) + 0.5
        if count == samples {
            high = low + 1
        } else if t < count - 1 {
            target: f32 = f32(t + 1) / f32(count)
            for at < last && passed_at[at + 1] < target { at += 1 }
            high = f32(at) - 0.5 + clamp((target - passed_at[at]) / (passed_at[at + 1] - passed_at[at]), 0, 1)
        }
        place, mass: f32
        for k in int(low + 0.5) ..= min(int(high + 0.5), RESPONSE_LENGTH - 1) {
            share: f32 = max(min(high, f32(k) + 0.5) - max(low, f32(k) - 0.5), 0)
            for r, n in responses { weights[n][t] += r[k] * share }
            place += size[k] * share * f32(k)
            mass += size[k] * share
        }
        offsets[t] = (place / mass if mass > 0 else (low + high) / 2) - RESPONSE_BEFORE
        low = high
    }
    for r, n in responses {
        whole, kept: f32
        for v in r { whole += v }
        for v in weights[n] { kept += v }
        if abs(kept) > 1e-3 {
            for &v in weights[n] { v *= whole / kept }
        }
    }
}

@(test)
test_the_taps_of_the_signal_give_the_picture_of_the_filters_on_a_step :: proc(t: ^testing.T) {
    settings: ntsc.Settings = ntsc.SettingsDefault()
    luma, i, q: Response
    SignalResponse(&settings, 480, &luma, &i, &q)
    offsets, weights: [12]f32
    ResponseTaps({&luma}, offsets[:], {weights[:]})
    // a step through the response and through the taps (read between samples as a texture is)
    step :: proc(x: f32) -> f32 { return clamp(x + 0.5, 0, 1) }
    sum, most: f32
    for v in weights { sum += v }
    testing.expectf(t, abs(sum - 1) < 0.02, "the filters keep the level: %v", sum)
    for x in -20 ..= 40 {
        exact, sampled: f32
        for v, k in luma { exact += v * step(f32(x - (k - RESPONSE_BEFORE))) }
        for w, n in weights { sampled += w * step(f32(x) - offsets[n]) }
        most = max(most, abs(exact - sampled))
    }
    testing.expectf(t, most < 0.08, "at most %v of the step apart", most)
}

@(test)
test_the_ghost_is_measured_where_the_filters_put_it :: proc(t: ^testing.T) {
    settings: ntsc.Settings = ntsc.SettingsDefault()
    settings.signal = true
    _, none := SignalGhost(&settings, 480)
    testing.expect(t, !none, "no aerial, no ghost")
    settings.rf.enabled, settings.rf.ghost, settings.rf.ghost_delay, settings.rf.color = true, 0.5, 12, 1
    ghost, ok := SignalGhost(&settings, 480)
    testing.expect(t, ok)
    testing.expectf(t, abs(ghost.direct - 1 / 1.5) < 1e-5 && ghost.offset >= 12 && ghost.offset < 17, "the delay plus that of the filters: %v", ghost)
    testing.expectf(t, ghost.luma > 0.2 && ghost.luma < 0.45, "a third of the brightness comes again: %v", ghost.luma)
    // twelve samples are three turns of the colour carrier: the ghost has the colour of the picture, a third of what the filters make of it (about 1.7 times)
    testing.expectf(t, ghost.color[0] > 0.35 && ghost.color[0] < 1 && abs(ghost.color[1]) < 0.2, "%v", ghost.color)
}

@(test)
test_the_filters_and_the_leak_give_the_colour_of_a_flat_picture :: proc(t: ^testing.T) {
    settings: ntsc.Settings = ntsc.SettingsDefault()
    settings.signal = true
    values: ntsc.ControlValues = ntsc.ControlDefaults()
    _, read := ntsc.PresetRead(#load("../../openfx/example_ntsc/presets/ntscrt/dirty_vcr.json", string), &values)
    testing.expect(t, read)
    settings = ntsc.SettingsFromValues(values)
    luma, i, q: Response
    i_from_q, q_from_i := SignalResponse(&settings, 480, &luma, &i, &q)
    testing.expectf(t, abs(q_from_i) > 0.03, "this look turns the hue: %v %v", i_from_q, q_from_i)
    whole_i, whole_q: f32
    for v in i { whole_i += v }
    for v in q { whole_q += v }
    // a flat colour through the filters themselves
    probe: ntsc.Settings = probeSettings(&settings, 480)
    storage: []f32 = make([]f32, 4 * PROBE_WIDTH * PROBE_ROWS, context.temp_allocator)
    IN_I, IN_Q :: 0.08, -0.06
    out: [2][2]f32
    for pass in 0 ..< 2 {
        workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage, PROBE_WIDTH, PROBE_ROWS)
        for &v in workspace.y { v = 0.5 }
        for &v in workspace.i { v = 0.1 + (IN_I if pass == 1 else 0) }
        for &v in workspace.q { v = IN_Q if pass == 1 else 0 }
        ntsc.EffectRun(&workspace, &probe, .BOTH, 0, {1, 1})
        base: int = (PROBE_ROWS / 2) * PROBE_WIDTH
        for x in PROBE_AT ..< PROBE_AT + 16 {
            out[pass][0] += workspace.i[base + x] / 16
            out[pass][1] += workspace.q[base + x] / 16
        }
    }
    filtered_i, filtered_q: f32 = whole_i * IN_I, whole_q * IN_Q
    got: [2]f32 = out[1] - out[0]
    said: [2]f32 = {filtered_i + i_from_q * filtered_q, filtered_q + q_from_i * filtered_i}
    testing.expectf(t, abs(got.x - said.x) < 0.006 && abs(got.y - said.y) < 0.006, "the filters give %v, the numbers %v", got, said)
}
