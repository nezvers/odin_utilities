// IIR filters of the effect: a transfer function of at most four taps, applied to a row in place (direct form II transposed, the form of scipy's lfilter), and the
// makers of the filters the effect needs (constant-k low-pass, Butterworth, notch). Plain data, no allocation.
package ntsc

import "core:math"
import "core:simd"
import "core:testing"

NTSC_RATE :: 315000000.0 / 88.0 * 4.0       // the sample rate the cutoffs of the effect are given for (ntsc-rs does the same)

FILTER_TAPS :: 4

// y[n] = num[0] x[n] + ... - den[0] y[n-1] - ...; `length` is the number of numerator taps the filter has (the denominator has length - 1 more than its leading 1)
Filter :: struct {
    num: [FILTER_TAPS]f32,
    den: [FILTER_TAPS - 1]f32,
    length: int,
}

// A filter from numerator and denominator (without its leading 1); trailing zeros are dropped, a numerator longer than the denominator allows is a bug of the caller
FilterMake :: proc(num: []f32, den: []f32) -> (filter: Filter) {
    assert(len(num) <= FILTER_TAPS && len(den) <= FILTER_TAPS - 1 && len(num) <= len(den) + 1, "the filter is too large")
    filter.length = len(den) + 1
    copy(filter.num[:], num)
    copy(filter.den[:], den)
    return
}

// The filter blended with its input: scale 1 is the filter, 0 the input, more than 1 exaggerates (the effect sharpens with a negative scale of a low-pass)
FilterScale :: proc(filter: Filter, scale: f32) -> Filter {
    result: Filter = {length = filter.length}
    result.num[0] = scale * filter.num[0] + (1 - scale)
    for i in 1 ..< filter.length {
        result.num[i] = scale * filter.num[i] + (1 - scale) * filter.den[i - 1]
    }
    result.den = filter.den
    return result
}

// Two filters one after the other as one: the polynomials multiply
FilterCascade :: proc(a, b: Filter) -> Filter {
    a_den: [FILTER_TAPS]f32 = {1, a.den[0], a.den[1], a.den[2]}
    b_den: [FILTER_TAPS]f32 = {1, b.den[0], b.den[1], b.den[2]}
    num: [2 * FILTER_TAPS]f32
    den: [2 * FILTER_TAPS]f32
    for i in 0 ..< a.length {
        for j in 0 ..< b.length {
            num[i + j] += a.num[i] * b.num[j]
            den[i + j] += a_den[i] * b_den[j]
        }
    }
    length: int = FILTER_TAPS
    for length > 1 && den[length - 1] == 0 && num[length - 1] == 0 { length -= 1 }      // the order is that of the denominator
    for k in length ..< len(den) { assert(den[k] == 0 && num[k] == 0, "the cascade is too large") }
    result: Filter = {length = length}
    copy(result.num[:], num[:length])
    for i in 1 ..< length { result.den[i - 1] = den[i] }
    return result
}

FilterCascadeSelf :: proc(filter: Filter, times: int) -> Filter {
    result: Filter = filter
    for _ in 1 ..< times { result = FilterCascade(result, filter) }
    return result
}

// The state of the filter that makes it start as if the signal had always been `value` (scipy's lfilter_zi)
@(private="file")
filterInitial :: proc(filter: Filter, value: f32) -> (z: [FILTER_TAPS]f32) {
    if value == 0 || filter.length < 2 { return }
    length: int = filter.length
    b_sum: f32
    for i in 1 ..< length {
        b_sum += filter.num[i] - filter.den[i - 1] * filter.num[0]
    }
    den_sum: f32 = 1
    for i in 0 ..< length - 1 { den_sum += filter.den[i] }
    z[0] = b_sum / den_sum
    a_sum: f32 = 1
    c_sum: f32
    for i in 1 ..< length - 1 {
        a_sum += filter.den[i - 1]
        c_sum += filter.num[i] - filter.den[i - 1] * filter.num[0]
        z[i] = (a_sum * z[0] - c_sum) * value
    }
    z[0] *= value
    return
}

// Filters a row in place. `initial` is the value the signal is assumed to have had before the row; `delay` moves the output that many samples to the left (the filter's own
// delay is taken out, the end of the row is held while the filter runs on).
FilterRow :: proc(filter: Filter, row: []f32, initial: f32, delay: int) {
    width: int = len(row)
    if width == 0 { return }
    z: [FILTER_TAPS]f32 = filterInitial(filter, initial)
    length: int = filter.length
    for i in 0 ..< width + delay {
        sample: f32 = row[min(i, width - 1)]
        out: f32 = z[0] + filter.num[0] * sample
        for k in 0 ..< length - 1 {
            z[k] = z[k + 1] + filter.num[k + 1] * sample - filter.den[k] * out
        }
        if i >= delay { row[i - delay] = out }
    }
}

Lanes4 :: #simd[4]f32

// Four rows of the same width at once, one row in each lane of a vector: the filter is a chain of dependent steps along a row, so one row cannot be sped up, but rows are independent.
// Every lane does exactly the operations of FilterRow in the same order, so the result is the same bit for bit.
FilterRows4 :: proc(filter: Filter, rows: [4][]f32, initial: [4]f32, delay: int) {
    width: int = len(rows[0])
    if width == 0 { return }
    z: [FILTER_TAPS]Lanes4
    for lane in 0 ..< 4 {
        start: [FILTER_TAPS]f32 = filterInitial(filter, initial[lane])
        for k in 0 ..< FILTER_TAPS { z[k] = simd.replace(z[k], lane, start[k]) }
    }
    length: int = filter.length
    num: [FILTER_TAPS]Lanes4
    den: [FILTER_TAPS - 1]Lanes4
    for k in 0 ..< FILTER_TAPS { num[k] = Lanes4(filter.num[k]) }
    for k in 0 ..< FILTER_TAPS - 1 { den[k] = Lanes4(filter.den[k]) }
    for i in 0 ..< width + delay {
        at: int = min(i, width - 1)
        sample: Lanes4 = {rows[0][at], rows[1][at], rows[2][at], rows[3][at]}
        out: Lanes4 = z[0] + num[0] * sample
        for k in 0 ..< length - 1 {
            z[k] = z[k + 1] + num[k + 1] * sample - den[k] * out
        }
        if i >= delay {
            to: int = i - delay
            rows[0][to], rows[1][to], rows[2][to], rows[3][to] = simd.extract(out, 0), simd.extract(out, 1), simd.extract(out, 2), simd.extract(out, 3)
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// The filters of the effect

// A first order low-pass with the cutoff (Hz) at the sample rate
FilterLowpass :: proc(cutoff, rate: f32) -> Filter {
    interval: f32 = 1 / rate
    tau: f32 = 1 / (cutoff * 2 * math.PI)
    alpha: f32 = interval / (tau + interval)
    return FilterMake({alpha}, {-(1 - alpha)})
}

// Three of them one after the other (the constant-k filter of the original video simulators)
FilterLowpassTriple :: proc(cutoff, rate: f32) -> Filter {
    return FilterCascadeSelf(FilterLowpass(cutoff, rate), 3)
}

// A second order Butterworth low-pass
FilterButterworth :: proc(cutoff, rate: f32) -> Filter {
    freq: f32 = min(2 * cutoff, rate) / rate * math.PI
    omega_s, omega_c := math.sincos(freq)
    q: f32 = 0.70710678                       // 1 / sqrt 2: no peak in the pass band
    alpha: f32 = omega_s / (2 * q)
    gain: f32 = 1 / (1 + alpha)
    half: f32 = (1 - omega_c) * 0.5 * gain
    return FilterMake({half, (1 - omega_c) * gain, half}, {-2 * omega_c * gain, (1 - alpha) * gain})
}

// The low-pass of the chosen type
FilterLowpassFor :: proc(cutoff, rate: f32, type: FilterType) -> Filter {
    switch type {
    case .CONSTANT_K: return FilterLowpassTriple(cutoff, rate)
    case .BUTTERWORTH: return FilterButterworth(cutoff, rate)
    }
    return FilterLowpassTriple(cutoff, rate)
}

// A notch at `freq` (0 .. 1 of the half sample rate) with a quality factor
FilterNotch :: proc(freq, quality: f32) -> Filter {
    assert(freq >= 0 && freq <= 1, "the frequency of a notch is 0 .. 1")
    bandwidth: f32 = freq / quality * math.PI
    omega: f32 = freq * math.PI
    beta: f32 = math.tan(bandwidth * 0.5)
    gain: f32 = 1 / (1 + beta)
    c: f32 = -2 * math.cos(omega) * gain
    return FilterMake({gain, c, gain}, {c, 2 * gain - 1})
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
near :: proc(a, b: f32, tolerance: f32 = 1e-4) -> bool {
    return abs(a - b) <= tolerance
}

@(test)
test_a_low_pass_keeps_a_constant_and_a_step_rises_to_it :: proc(t: ^testing.T) {
    for type in FilterType {
        filter: Filter = FilterLowpassFor(1300000, NTSC_RATE, type)
        row: [64]f32
        for &sample in row { sample = 0.5 }
        FilterRow(filter, row[:], 0.5, 0)
        for sample in row { testing.expect(t, near(sample, 0.5), "a constant stays when the filter starts at it") }
        step: [128]f32
        for i in 64 ..< len(step) { step[i] = 1 }
        FilterRow(filter, step[:], 0, 0)
        testing.expect(t, near(step[10], 0), "nothing before the step")
        testing.expect(t, step[66] < 0.95 && step[66] > step[64], "the step is smeared")
        testing.expect(t, near(step[127], 1, 0.01), "the step ends at the level")
    }
}

@(test)
test_a_cascade_is_the_same_as_the_filter_run_three_times :: proc(t: ^testing.T) {
    one: Filter = FilterLowpass(600000, NTSC_RATE)
    three: Filter = FilterCascadeSelf(one, 3)
    testing.expect_value(t, three.length, 4)
    a: [48]f32
    b: [48]f32
    a[10] = 1
    b[10] = 1
    for _ in 0 ..< 3 { FilterRow(one, a[:], 0, 0) }
    FilterRow(three, b[:], 0, 0)
    for i in 0 ..< len(a) { testing.expectf(t, near(a[i], b[i], 1e-5), "sample %d: %v %v", i, a[i], b[i]) }
}

@(test)
test_a_delay_moves_the_output_to_the_left_and_a_scale_blends_with_the_input :: proc(t: ^testing.T) {
    gain: Filter = FilterMake({1}, {})
    row: [6]f32 = {1, 2, 3, 4, 5, 6}
    FilterRow(gain, row[:], 0, 2)
    testing.expect_value(t, row, [6]f32{3, 4, 5, 6, 6, 6})
    low: Filter = FilterLowpass(1000000, NTSC_RATE)
    same: Filter = FilterScale(low, 0)          // the input as it is
    signal: [8]f32 = {0, 1, 0, 1, 0, 1, 0, 1}
    copy_of: [8]f32 = signal
    FilterRow(same, signal[:], 0, 0)
    for i in 0 ..< 8 { testing.expect(t, near(signal[i], copy_of[i])) }
}

@(test)
test_a_notch_removes_its_frequency :: proc(t: ^testing.T) {
    notch: Filter = FilterNotch(0.5, 2)
    row: [256]f32
    for i in 0 ..< len(row) { row[i] = math.sin(f32(i) * math.PI * 0.5) }      // a quarter of the sample rate: the half of half
    FilterRow(notch, row[:], 0, 0)
    peak: f32
    for sample in row[128:] { peak = max(peak, abs(sample)) }
    testing.expect(t, peak < 0.01, "the carrier is gone")
    dc: [64]f32
    for &sample in dc { sample = 0.3 }
    FilterRow(notch, dc[:], 0.3, 0)
    testing.expect(t, near(dc[63], 0.3, 1e-3), "a level passes")
}
