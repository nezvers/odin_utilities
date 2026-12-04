// Compares this effect with ntsc-rs, the real one, on the same pictures: `odin run openfx/example_ntsc/tool/compare` from odin_utilities.
// The reference is `reference/` (a few lines of Rust around the clone in references/ntsc-rs, built with cargo here); it reads a raw f32 RGBA picture, applies a configuration of
// `NtscEffect` and writes the result. This program makes the same configuration for `EffectRun` and prints how far every channel is from the reference. It fails when a difference
// is larger than TOLERANCE and says it was skipped (exit 3) when there is no cargo or no clone.
//
// Arguments: `compare [mode [width height frame]]`. Without a mode it runs MODES. A mode is "default", "novhs" or "clean" followed by `+token` parts that switch things on again:
//   composite luma chroma snow snowy phase head tracking vhs noloss noedge nowave nosnowt nonoiset (the tracking noise parts) blend delay hscale vscale phaseerr sharp0 smear0 noring
//   demodN (0 box, 1 notch, 2 and 3 comb, 4 2D, 5 adaptive) fieldN lpinN lpoutN lumainN tapeN kindN (the numbers of the enums), e.g. `clean+demod5+vhs+head`.
package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import ntsc "../.."

TOLERANCE :: 1e-3       // the largest difference of a channel that counts as the same (a color is 0 .. 1; measured: about 4e-5, the rounding of fused multiply add in ntsc-rs)

MODES :: [?]string{
    "default", "novhs", "clean",
    "clean+composite", "clean+luma", "clean+chroma", "clean+snowy", "clean+phase", "clean+head", "clean+tracking", "clean+vhs", "clean+vhs+tape1+noedge", "clean+vhs+tape3",
    "clean+demod0", "clean+demod2", "clean+demod3", "clean+demod4", "clean+demod5", "clean+blend", "clean+delay", "clean+hscale", "clean+vscale+vhs", "clean+phaseerr",
    "clean+kind0", "clean+lumain0", "clean+lpin0+lpout1", "clean+field0", "clean+field1", "clean+field2", "clean+field3", "clean+field5",
    "clean+demod5+vhs+tracking+head+snowy+composite+luma+chroma+phase+delay+blend",
}

SIZES :: [?][3]int{{320, 240, 3}, {253, 131, 7}}      // width, height, frame: one even and one odd size

main :: proc() {
    root: string = strings.trim_suffix(#directory, "/tool/compare/")
    reference_dir: string = fmt.tprintf("%s/tool/compare/reference", root)
    if !os.exists(fmt.tprintf("%s/../../references/ntsc-rs/crates/ntscrs", root)) {
        fmt.println("skipped: references/ntsc-rs is not cloned")
        os.exit(3)
    }
    if !buildReference(reference_dir) { os.exit(3) }
    reference_exe: string = fmt.tprintf("%s/target/release/ntsc_ref%s", reference_dir, ".exe" when ODIN_OS == .Windows else "")

    failures, runs: int
    if len(os.args) > 1 {
        width, height, frame: int = 320, 240, 3
        if len(os.args) > 4 {
            width, _ = strconv.parse_int(os.args[2])
            height, _ = strconv.parse_int(os.args[3])
            frame, _ = strconv.parse_int(os.args[4])
        }
        runs += 1
        if !compareMode(reference_exe, os.args[1], width, height, frame, true) { failures += 1 }
    } else {
        for size in SIZES {
            for mode in MODES {
                runs += 1
                if !compareMode(reference_exe, mode, size[0], size[1], size[2], false) { failures += 1 }
            }
        }
    }
    if failures > 0 {
        fmt.printfln("FAILED: %d of %d runs differ from ntsc-rs by more than %v", failures, runs, TOLERANCE)
        os.exit(1)
    }
    fmt.printfln("all %d runs match ntsc-rs within %v", runs, TOLERANCE)
}

buildReference :: proc(folder: string) -> bool {
    state, _, stderr, err := os.process_exec({command = {"cargo", "build", "--release", "--quiet"}, working_dir = folder}, context.allocator)
    defer delete(stderr)
    if err != nil {
        fmt.println("skipped: cargo was not found")
        return false
    }
    if state.exit_code != 0 {
        fmt.eprintfln("building the reference failed:\n%s", string(stderr))
        os.exit(1)
    }
    return true
}

// One run: the same configuration on both sides. Returns false when the largest difference is above TOLERANCE.
compareMode :: proc(reference_exe, mode: string, width, height, frame: int, verbose: bool) -> bool {
    // a picture with smooth ramps, hard edges and saturated colors
    input: []f32 = make([]f32, width * height * 4)
    defer delete(input)
    for y in 0 ..< height { for x in 0 ..< width {
        i: int = (y * width + x) * 4
        r, g, b: f32 = f32(x) / f32(width), f32(y) / f32(height), 0.5 + 0.5 * math.sin(f32(x + y) * 0.05)
        if (x / 40 + y / 40) & 1 == 1 { r, g, b = 1 - r, 1 - g, 0.2 }
        if y > height * 3 / 4 { r, g, b = f32((x / 20) & 1), f32((x / 20 / 2) & 1), f32((x / 20 / 4) & 1) }
        input[i], input[i + 1], input[i + 2], input[i + 3] = r, g, b, 1
    } }
    in_path, out_path: string = "compare_in.f32", "compare_ref.f32"
    defer { _ = os.remove(in_path); _ = os.remove(out_path) }
    if err := os.write_entire_file(in_path, slice.to_bytes(input)); err != nil { fmt.eprintln("cannot write", in_path); os.exit(1) }
    command: []string = {reference_exe, fmt.tprint(width), fmt.tprint(height), fmt.tprint(frame), mode, in_path, out_path}
    state, stdout, stderr, err := os.process_exec({command = command}, context.allocator)
    defer { delete(stdout); delete(stderr) }
    if err != nil || state.exit_code != 0 {
        fmt.eprintfln("the reference program failed on %s: %v\n%s", mode, err, string(stderr))
        os.exit(1)
    }
    reference_bytes, read_err := os.read_entire_file(out_path, context.allocator)
    if read_err != nil || len(reference_bytes) != len(input) * 4 { fmt.eprintln("the reference picture is missing or has the wrong size"); os.exit(1) }
    defer delete(reference_bytes)
    reference: []f32 = slice.reinterpret([]f32, reference_bytes)

    settings: ntsc.Settings = settingsOf(mode)
    storage: []f32 = make([]f32, ntsc.WorkspaceFloats(width, height))
    defer delete(storage)
    workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage, width, height)
    field: ntsc.Field = ntsc.FieldOf(settings.use_field, frame)
    for y in 0 ..< height { ntsc.FieldLoadRow(&workspace, field, y, input[y * width * 4:(y + 1) * width * 4]) }
    ntsc.EffectRun(&workspace, &settings, field, frame, {1, 1})
    ours: []f32 = make([]f32, len(input))
    defer delete(ours)
    for y in 0 ..< height { ntsc.FieldStoreRow(&workspace, y, ours[y * width * 4:(y + 1) * width * 4]) }

    worst: f64
    names: [3]string = {"red", "green", "blue"}
    for channel in 0 ..< 3 {
        mean, rms, peak: f64 = stats(ours, reference, channel, width * height)
        worst = max(worst, peak)
        if verbose {
            _, _, input_peak: f64 = stats(input, reference, channel, width * height)
            fmt.printfln("%-5s  ours vs reference: mean %.2e  rms %.2e  max %.2e    (input vs reference: max %.2e)", names[channel], mean, rms, peak, input_peak)
        }
    }
    ok: bool = worst <= TOLERANCE
    fmt.printfln("%s  %-80s %dx%d frame %d  largest difference %.2e", "ok  " if ok else "FAIL", mode, width, height, frame, worst)
    return ok
}

// The settings of a mode: the defaults, or everything random and the VHS block off and then the `+token` parts
settingsOf :: proc(mode: string) -> (settings: ntsc.Settings) {
    settings = ntsc.SettingsDefault()
    if mode == "novhs" { settings.vhs.enabled = false }
    if !strings.has_prefix(mode, "clean") { return }
    settings.composite_noise.enabled, settings.luma_noise.enabled, settings.chroma_noise.enabled = false, false, false
    settings.snow_intensity, settings.chroma_phase_noise = 0, 0
    settings.head_switching.enabled, settings.tracking_noise.enabled, settings.vhs.enabled = false, false, false
    tokens: []string = strings.split(mode, "+", context.temp_allocator)
    for token in tokens[1:] {
        if value, found := prefixed(token, "demod"); found { settings.chroma_demodulation = ntsc.ChromaDemodulation(value); continue }
        if value, found := prefixed(token, "field"); found { settings.use_field = ntsc.UseField(value); continue }
        if value, found := prefixed(token, "lpin"); found { settings.chroma_lowpass_in = ntsc.ChromaLowpass(value); continue }
        if value, found := prefixed(token, "lpout"); found { settings.chroma_lowpass_out = ntsc.ChromaLowpass(value); continue }
        if value, found := prefixed(token, "lumain"); found { settings.input_luma_filter = ntsc.LumaLowpass(value); continue }
        if value, found := prefixed(token, "tape"); found { settings.vhs.tape_speed = ntsc.TapeSpeed(value); continue }
        if value, found := prefixed(token, "kind"); found { settings.filter_type = ntsc.FilterType(value); continue }
        switch token {
        case "composite": settings.composite_noise.enabled = true
        case "luma": settings.luma_noise.enabled = true
        case "chroma": settings.chroma_noise.enabled = true
        case "snow": settings.snow_intensity = 0.00025
        case "snowy": settings.snow_intensity = 0.05
        case "phase": settings.chroma_phase_noise = 0.001
        case "head": settings.head_switching.enabled = true
        case "tracking": settings.tracking_noise.enabled = true
        case "vhs": settings.vhs.enabled = true
        case "noloss": settings.vhs.chroma_loss = 0
        case "noedge": settings.vhs.edge_wave = false
        case "nowave": settings.tracking_noise.wave_intensity = 0
        case "nosnowt": settings.tracking_noise.snow_intensity = 0
        case "nonoiset": settings.tracking_noise.noise_intensity = 0
        case "blend": settings.chroma_vert_blend = true
        case "delay": settings.chroma_delay_horizontal, settings.chroma_delay_vertical = 2.5, 2
        case "hscale": settings.scale.horizontal = 0.7
        case "vscale": settings.scale.vertical = 1.6
        case "phaseerr": settings.chroma_phase_error = 0.2
        case "sharp0": settings.composite_sharpening = 0
        case "smear0": settings.luma_smear = 0
        case "noring": settings.ringing.enabled = false
        case: fmt.eprintfln("unknown token %s", token); os.exit(2)
        }
    }
    return
}

// "demod3": the number after a prefix
prefixed :: proc(token, prefix: string) -> (value: int, found: bool) {
    if !strings.has_prefix(token, prefix) { return 0, false }
    number, ok := strconv.parse_int(token[len(prefix):])
    return number, ok
}

stats :: proc(a, b: []f32, channel, pixels: int) -> (mean, rms, peak: f64) {
    sum, square: f64
    for p in 0 ..< pixels {
        d: f64 = f64(a[p * 4 + channel] - b[p * 4 + channel])
        sum += abs(d)
        square += d * d
        peak = max(peak, abs(d))
    }
    return sum / f64(pixels), math.sqrt(square / f64(pixels)), peak
}
