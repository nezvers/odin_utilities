package ntsc

// Presets in the format of ntsc-rs, so a look made in the ntsc-rs app (or in NTSCRT) loads here and the other way round: one flat JSON object of setting ids and values,
// switches as true / false, choices and whole numbers as integers, plus `"version": 1`. A file that holds the object under `ntsc` / `settings` (NTSCRT looks) is read too.
// The ids of ntsc-rs are older than the names of the controls here in a few places (`composite_preemphasis` is the composite sharpening, `bandwidth_scale` the horizontal scale);
// `PresetId` is the table of those. Ids this plug-in does not know are ignored, controls the file does not name keep the value they have.
// Presets are a tool and test path, not the render path: the parser allocates from the allocator the caller gives (the temp allocator is the usual one).

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"

// The id of a control in the files of ntsc-rs
PresetId :: proc(control: Control) -> string {
    #partial switch control {
    case .COMPOSITE_SHARPENING: return "composite_preemphasis"
    case .SNOW: return "snow_intensity"
    case .HEAD_SWITCHING_MID_LINE: return "head_switching_start_mid_line"
    case .CHROMA_PHASE_NOISE: return "chroma_phase_noise_intensity"
    case .VHS: return "vhs_settings"
    case .VHS_SHARPEN: return "vhs_sharpen_enabled"
    case .VHS_SHARPEN_INTENSITY: return "vhs_sharpen"
    case .VHS_EDGE_WAVE: return "vhs_edge_wave_enabled"
    case .VHS_EDGE_WAVE_INTENSITY: return "vhs_edge_wave"
    case .CHROMA_VERT_BLEND: return "vhs_chroma_vert_blend"
    case .SCALE: return "scale_settings"
    case .SCALE_HORIZONTAL: return "bandwidth_scale"
    case .SCALE_VERTICAL: return "vertical_scale"
    }
    return string(CONTROLS[control].name)
}

// The id of a control in the `glitch` values of an NTSCRT look (the antenna socket and the sync circuits of the television); "" for the controls that have none there. Both models of the TV
// read the same knobs, the constants of either model are only in the files of this plug-in.
PresetGlitchId :: proc(control: Control) -> string {
    #partial switch control {
    case .RF: return "rf"
    case .RF_GHOST: return "ghost_level"
    case .RF_GHOST_DELAY: return "ghost_delay"
    case .RF_CRAWL: return "rf_crawl"
    case .RF_COLOR: return "rf_color"
    case .RF_SMEAR: return "rf_smear"
    case .RF_SOFT: return "rf_soft"
    case .RF_OFFSET: return "rf_offset"
    case .TV_ROLL: return "vertical_hold"
    case .TV_SLIDE: return "horizontal_hold"
    case .TV_AFC: return "afc_speed"
    case .TV_HUM: return "hum"
    case .VCR_DECK: return "vcr"
    case .VCR_SEED: return "tape_seed"
    case .VCR_SPEED: return "tape_speed"
    case .VCR_GENERATION: return "tape_generation"
    case .VCR_WEAR: return "tape_wear"
    case .VCR_FLAWS: return "tape_dropouts"
    case .VCR_SCRATCHES: return "tape_scratches"
    case .VCR_CREASES: return "tape_creases"
    case .VCR_EDGE_DAMAGE: return "tape_edge_damage"
    case .VCR_MOLD: return "tape_mold"
    case .VCR_STICKY: return "tape_sticky"
    case .VCR_VASELINE: return "tape_vaseline"
    case .VCR_HEAD_WEAR: return "head_wear"
    case .VCR_HEAD_DIRT: return "head_dirt"
    case .VCR_DIRT_BUILDUP: return "dirt_buildup"
    case .VCR_HEAD_MISMATCH: return "head_mismatch"
    case .VCR_HEAD_SWITCH: return "head_switch"
    case .VCR_BACK_TENSION: return "back_tension"
    case .VCR_FLUTTER: return "transport_flutter"
    case .VCR_TRACKING: return "tracking_offset"
    case .VCR_SEARCH: return "search_speed"
    case .VCR_COMPENSATION: return "dropout_compensation"
    }
    return ""
}

// The id of a CRT shader parameter of an NTSCRT look and the control it sets (the looks name the parameters of the RetroArch shader they use: glow_gauss and glow_lanczos share theirs, aperture has
// its own); `scale` brings the value to the control. Parameters this CRT has no control for (the sharpness and the glow size of aperture, the glow rolloff) are not read.
PresetShaderControl :: proc(id: string) -> (control: Control, scale: f64, ok: bool) {
    switch id {
    case "BLOOM_STRENGTH", "GLOW_HALATION": return .CRT_GLOW, 1, true
    case "BOOST", "BRIGHTNESS": return .CRT_BOOST, 1, true
    case "INPUT_GAMMA", "GAMMA_INPUT": return .CRT_INPUT_GAMMA, 1, true
    case "OUTPUT_GAMMA", "GAMMA_OUTPUT": return .CRT_OUTPUT_GAMMA, 1, true
    case "CURVATURE": return .CRT_CURVATURE, 1, true
    case "warpX": return .CRT_WARP_X, 1, true
    case "warpY": return .CRT_WARP_Y, 1, true
    case "cornersize": return .CRT_CORNER_SIZE, 1, true
    case "cornersmooth": return .CRT_CORNER_SMOOTH, 1, true
    case "shadowMask": return .CRT_MASK, 1, true
    case "maskDark": return .CRT_MASK_DARK, 1, true
    case "maskLight": return .CRT_MASK_LIGHT, 1, true
    case "noise_amt": return .CRT_NOISE, 0.02, true                      // NTSCRT's 1 is a fine dither: a fiftieth of the screen here
    case "SCANLINE_SIZE_MIN": return .CRT_SCAN_MIN, 1, true
    case "SCANLINE_SIZE_MAX": return .CRT_SCAN_MAX, 1, true
    case "SCANLINE_SHAPE": return .CRT_SCAN_SHAPE, 1, true
    case "MASK_SIZE": return .CRT_MASK_SIZE, 1, true
    }
    return
}

// NTSCRT gives the ghost delay in microseconds, this plug-in in samples of the colour clock rate (4 samples a subcarrier cycle)
PRESET_SAMPLES_PER_MICROSECOND :: NTSC_RATE / 1e6

presetNumber :: proc(value: json.Value) -> (number: f64, ok: bool) {
    #partial switch v in value {
    case json.Float: return f64(v), true
    case json.Integer: return f64(v), true
    case json.Boolean: return 1 if v else 0, true
    }
    return
}

// Before version 3 a look of NTSCRT had Wear, Oxide flaws, Scratches and Edge damage on straight lines above half; since then each slider follows a measured curve. An old setting becomes
// the position that damages the tape the same (`GlitchSettings::upgraded`: `amount_in_027`, then the inverse of the curve of 0.28, `knob_in_028`).
@(private="file")
presetTapeKnobBeforeCurves :: proc(control: Control, knob: f64) -> f64 {
    curve: [11]f64
    gain: f64
    #partial switch control {
    case .VCR_WEAR: curve, gain = {0, 0.259, 0.648, 0.955, 1.202, 1.391, 1.540, 1.640, 1.724, 1.785, 1.850}, 0.85
    case .VCR_FLAWS: curve, gain = {0, 0.195, 0.473, 0.754, 0.931, 1.120, 1.322, 1.607, 2.124, 2.480, 3.0}, 2
    case .VCR_SCRATCHES: curve, gain = {0, 0.759, 1.281, 1.822, 2.073, 2.289, 2.516, 2.777, 3.069, 3.430, 4.0}, 3
    case .VCR_EDGE_DAMAGE: curve, gain = {0, 0.703, 0.743, 0.800, 0.888, 0.934, 0.987, 1.056, 1.190, 1.329, 1.45}, 0.45
    case: return knob
    }
    k: f64 = clamp(knob, 0, 1)
    amount: f64 = min(k if k <= 0.5 else k + gain * (k - 0.5) / 0.5, curve[10])
    for i in 0 ..< 10 {
        if amount <= curve[i + 1] { return (f64(i) + (amount - curve[i]) / (curve[i + 1] - curve[i])) / 10 }
    }
    return 1
}

// Quality as the looks of NTSCRT before its version 0.19 (look version 1) stored it: the JPEG quality scale (2 + 93 u), as the slider value that gives the same quantiser today
// (`DigitalCodec::quality_from_jpeg_scale`). Without this a version 1 look is read as a far coarser picture than it was made for (the grey, blotchy webcam).
PresetQualityFromJpegScale :: proc(old: f64) -> f64 {
    q: f64 = 2 + 93 * clamp(old, 0, 1)
    scale: f64 = (5000 / q if q < 50 else 200 - 2 * q) / 100
    best: f64 = math.sqrt(f64(0.1))
    return clamp((5 - math.sqrt(scale)) / (5 - best), 0, 1)
}

// A look of NTSCRT can animate its settings: `timeline` (when enabled) holds keys, each with the values the sections have at its time `t` (0 .. 1 of the loop). The plug-in has no timeline, a host animates the
// controls: a look is read as it stands at the start of its loop, the values of the first key over those of the look.
presetStartOfTimeline :: proc(root: json.Object) {
    timeline, has := root["timeline"].(json.Object)
    if !has { return }
    if enabled, is_bool := timeline["enabled"].(json.Boolean); !is_bool || !bool(enabled) { return }
    keys, has_keys := timeline["keys"].(json.Array)
    if !has_keys || len(keys) == 0 { return }
    first: json.Object
    first_time: f64 = max(f64)
    for key in keys {
        object, is_object := key.(json.Object)
        if !is_object { continue }
        time, has_time := presetNumber(object["t"])
        if has_time && time < first_time { first, first_time = object, time }
    }
    if first == nil { return }
    sections: [4][2]string = {{"digital", "values"}, {"glitch", "values"}, {"ntsc", "settings"}, {"shader", "params"}}
    for pair in sections {
        over, has_over := first[pair[0]].(json.Object)
        stage, has_stage := root[pair[0]].(json.Object)
        if !has_over || !has_stage { continue }
        target, has_target := stage[pair[1]].(json.Object)
        if !has_target { continue }
        for name, value in over { target[name] = value }
    }
}

// Put the settings of a preset into `values`; returns how many controls the file named. ok is false when the text is not JSON or holds no settings object.
PresetRead :: proc(text: string, values: ^ControlValues, allocator := context.temp_allocator) -> (named: int, ok: bool) {
    root, err := json.parse_string(text, allocator = allocator)
    if err != nil { return }
    object, is_object := root.(json.Object)
    if !is_object { return }
    presetStartOfTimeline(object)
    // the version of a look file: NTSCRT keeps old files readable by converting what changed meaning since (a file of ntsc-rs has no version that matters here)
    version: f64 = 2
    if number, has := presetNumber(root.(json.Object)["version"]); has && (root.(json.Object)["digital"] != nil || root.(json.Object)["glitch"] != nil) { version = number }
    // NTSCRT looks keep the settings of the NTSC stage one level down
    if stage, has_stage := object["ntsc"].(json.Object); has_stage {
        if settings, has_settings := stage["settings"].(json.Object); has_settings { object = settings }
    }
    // ... and the television knobs in `glitch` / `values`, which switch the TV section on when the look is enabled
    glitch: json.Object
    if section, has_section := root.(json.Object)["glitch"].(json.Object); has_section {
        glitch, _ = section["values"].(json.Object)
        if enabled, has := section["enabled"].(json.Boolean); has && bool(enabled) && len(glitch) > 0 {
            values[.TV] = 1
            named += 1
        }
    }
    // the NTSC stage of NTSCRT: its switch is ours
    if section, has_section := root.(json.Object)["ntsc"].(json.Object); has_section {
        if enabled, has := section["enabled"].(json.Boolean); has { values[.SIGNAL] = 1 if bool(enabled) else 0; named += 1 }
    }
    // the Downscale stage of NTSCRT
    if section, has_section := root.(json.Object)["downscale"].(json.Object); has_section {
        if enabled, has := section["enabled"].(json.Boolean); has { values[.RESOLUTION] = 1 if bool(enabled) else 0; named += 1 }
        if width, has := presetNumber(section["width"]); has { values[.RESOLUTION_WIDTH] = ControlClamp(.RESOLUTION_WIDTH, width); named += 1 }
        if name, has := section["method"].(json.String); has {
            for option, index in ([]string{"nearest", "nearest+", "bilinear", "bicubic", "lanczos", "area"}) {
                if option == string(name) { values[.RESOLUTION_METHOD] = f64(index); named += 1 }
            }
        }
    }
    // the camera half of the digital video stage
    if section, has_section := root.(json.Object)["digital"].(json.Object); has_section {
        if enabled, has := section["enabled"].(json.Boolean); has { values[.CAMERA] = 1 if bool(enabled) else 0; named += 1 }
        digital, _ := section["values"].(json.Object)
        // look version 1: Exposure and Black level became CCD response, the stronger of the two decides (`DigitalSettings::migrated`; Lens softness is gone)
        if version < 2 {
            if _, has_response := presetNumber(digital["ccd_response"]); !has_response {
                exposure, has_exposure := presetNumber(digital["exposure"])
                black, has_black := presetNumber(digital["black_level"])
                if has_exposure || has_black {
                    strength: f64 = min(1, max(0, exposure / 0.6, black / 0.08))
                    for info, which in CONTROLS {
                        if string(info.name) == "camera_response" { values[which] = ControlClamp(which, strength); named += 1 }
                    }
                }
            }
        }
        pairs: [14][2]string = {{"aliasing", "resolution_aliasing"}, {"sensor_noise", "camera_noise"}, {"low_light_noise", "camera_low_light"}, {"noise_reduction", "camera_reduction"}, {"smear", "camera_smear"},
                                {"ccd_response", "camera_response"}, {"white_balance", "camera_white_balance"}, {"tint", "camera_tint"}, {"saturation", "camera_saturation"},
                                {"sharpening", "camera_sharpen"}, {"sharpening_width", "camera_halo"}, {"frame_rate", "camera_frame_rate"}, {"fields", "camera_fields"}, {"sensor", "camera_sensor"}}
        for pair in pairs {
            number, is_number := presetNumber(digital[pair[0]])
            if !is_number { continue }
            for info, which in CONTROLS {
                if string(info.name) == pair[1] { values[which] = ControlClamp(which, number); named += 1 }
            }
        }
        // the Aliasing of the digital stage is part of it: with the stage off the engine draws none (a look keeps the value it had when the stage was switched off)
        if enabled, has := section["enabled"].(json.Boolean); has && !bool(enabled) { values[.RESOLUTION_ALIASING] = 0 }
    }
    // the compression half of the same section: the switch is the one of the camera
    if section, has_section := root.(json.Object)["digital"].(json.Object); has_section {
        if enabled, has := section["enabled"].(json.Boolean); has { values[.COMPRESSION] = 1 if bool(enabled) else 0 }
        digital, _ := section["values"].(json.Object)
        pairs: [18][2]string = {{"codec", "compression_codec"}, {"block_size", "compression_block"}, {"chroma", "compression_chroma"}, {"chroma_upsampling", "compression_upsampling"}, {"quality", "compression_quality"},
                                {"deblocking", "compression_deblocking"}, {"generations", "compression_generations"}, {"data_loss", "compression_loss"},
                                {"loss_pattern", "compression_loss_pattern"}, {"concealment", "compression_concealment"}, {"bit_errors", "compression_bit_errors"},
                                {"keyframe_interval", "compression_keyframes"}, {"datamosh", "compression_datamosh"}, {"mosh_motion", "compression_mosh_motion"}, {"mosh_speed", "compression_mosh_speed"},
                                {"bitrate_limit", "compression_bitrate"}, {"fixed_bitrate", "compression_fixed_bitrate"}, {"rate_buffer", "compression_buffer"}}
        for pair in pairs {
            number, is_number := presetNumber(digital[pair[0]])
            if !is_number { continue }
            if pair[0] == "quality" && version < 2 { number = PresetQualityFromJpegScale(number) }
            for info, which in CONTROLS {
                if string(info.name) == pair[1] { values[which] = ControlClamp(which, number); named += 1 }
            }
        }
    }
    // the CRT shader: the switch and the parameters of the preset it names
    if section, has_section := root.(json.Object)["shader"].(json.Object); has_section {
        if enabled, has := section["enabled"].(json.Boolean); has { values[.CRT] = 1 if bool(enabled) else 0; named += 1 }
        // the shader the look names, as the app draws it with its parameters (the Look control: it sets the gammas, boost, beam, glow and mask, so those parameters below do not count then)
        if name, has_name := section["preset"].(json.String); has_name {
            names: [3]string = {"glow_gauss", "glow_lanczos", "aperture"}
            for shader, index in names { if string(name) == shader { values[.CRT_LOOK] = f64(8 + index); named += 1 } }
        }
        if params, has := section["params"].(json.Object); has {
            for id, value in params {
                control, scale, known := PresetShaderControl(id)
                number, is_number := presetNumber(value)
                if !known || !is_number { continue }
                values[control] = ControlClamp(control, number * scale)
                named += 1
            }
            // aperture draws its mask by a strength: the grille at that strength
            if strength, has_strength := presetNumber(params["MASK_STRENGTH"]); has_strength {
                values[.CRT_MASK], values[.CRT_MASK_DARK], values[.CRT_MASK_LIGHT] = 1, ControlClamp(.CRT_MASK_DARK, 1 - strength), ControlClamp(.CRT_MASK_LIGHT, 1 + strength * 0.5)
                named += 1
            }
        }
    }
    if len(object) == 0 && len(glitch) == 0 && named == 0 { return }
    for _, control in CONTROLS {
        value, found := object[PresetId(control)]
        if !found { continue }
        number, is_number := presetNumber(value)
        if !is_number { continue }
        values[control] = ControlClamp(control, number)
        named += 1
    }
    // looks from before the transport was simulated: the old ids become the knobs that replaced them, unless the look has the new one
    legacy :: proc(glitch: json.Object, values: ^ControlValues, id: string, control: Control, scale, offset: f64) -> int {
        number, is_number := presetNumber(glitch[id])
        if !is_number || PresetGlitchId(control) in glitch { return 0 }
        values[control] = ControlClamp(control, number * scale + (offset if number > 1e-9 else 0))
        return 1
    }
    named += legacy(glitch, values, "head_clog", .VCR_HEAD_DIRT, 0.9, 0)
    named += legacy(glitch, values, "crinkle", .VCR_CREASES, 1, 0)
    named += legacy(glitch, values, "dropouts", .VCR_FLAWS, 1, 0)
    named += legacy(glitch, values, "tracking", .VCR_TRACKING, 0.4, 0.45)
    named += legacy(glitch, values, "timebase_jitter", .VCR_FLUTTER, 0.4, 0)
    for _, control in CONTROLS {
        id: string = PresetGlitchId(control)
        value, found := glitch[id]
        if len(id) == 0 || !found { continue }
        number, is_number := presetNumber(value)
        if !is_number { continue }
        if control == .RF_GHOST_DELAY { number *= PRESET_SAMPLES_PER_MICROSECOND }
        // before version 4 the knob was the tension itself; above half it now goes four times as far, so an older setting becomes the position that gives the same tension
        if version < 3 { number = presetTapeKnobBeforeCurves(control, number) }
        if control == .VCR_BACK_TENSION && version < 4 && abs(number) > 0.5 { number = (1 if number > 0 else -1) * (min(abs(number), 1) + 3) / 7 }
        values[control] = ControlClamp(control, number)
        named += 1
    }
    // NTSCRT numbers the frames of ntsc-rs from 1 (a still at time 0 is frame 1), and the carrier phase of a row follows the frame number. With interleaved fields the two fields are the frame numbers 2n and
    // 2n + 1, so one frame more turns the phase of every row by two samples at 180 degrees (a constant, the offset) and by two quarters at 90 and 270: the look holds that offset, which makes our frame 0
    // the picture of its frame 1. The other field modes count one frame, whose effect depends on the parity of the frame and cannot be put in the offset.
    if _, is_ntscrt := root.(json.Object)["ntsc"].(json.Object); is_ntscrt && (values[.USE_FIELD] == 4 || values[.USE_FIELD] == 5) {
        values[.PHASE_OFFSET] = f64((int(values[.PHASE_OFFSET]) + 2) & 3)
    }
    return named, true
}

// The preset of these values as text for ntsc-rs
PresetWrite :: proc(values: ControlValues, builder: ^strings.Builder) {
    strings.write_string(builder, "{\n")
    for info, control in CONTROLS {
        switch info.kind {
        case .BOOL: fmt.sbprintf(builder, "  \"%s\": %v,\n", PresetId(control), values[control] >= 0.5)
        case .INT, .CHOICE: fmt.sbprintf(builder, "  \"%s\": %d,\n", PresetId(control), int(values[control]))
        case .DOUBLE: fmt.sbprintf(builder, "  \"%s\": %v,\n", PresetId(control), values[control])
        }
    }
    strings.write_string(builder, "  \"version\": 1\n}\n")
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_a_look_with_a_tape_sets_the_deck_and_old_ids_become_the_knobs_that_replaced_them :: proc(t: ^testing.T) {
    deck: string = `{"version": 3, "glitch": {"enabled": true, "values": {"vcr": 1, "tape_wear": 0.5, "head_switch": 4, "tape_speed": 2, "crinkle": 0.5, "tracking": 0.5}}}`
    values: ControlValues = ControlDefaults()
    _, ok := PresetRead(deck, &values)
    testing.expect(t, ok)
    testing.expect_value(t, values[.VCR_DECK], 1)
    testing.expect_value(t, values[.VCR_WEAR], 0.5)
    testing.expect_value(t, values[.VCR_HEAD_SWITCH], 4)
    testing.expect_value(t, values[.VCR_SPEED], 2)
    testing.expect_value(t, values[.VCR_CREASES], 0.5)                          // the old crinkle
    testing.expect(t, abs(values[.VCR_TRACKING] - 0.65) < 1e-9, "the old tracking: 0.45 + 0.4 * 0.5")
}

@(test)
test_a_preset_written_here_reads_back_the_same :: proc(t: ^testing.T) {
    values: ControlValues = ControlDefaults()
    values[.RANDOM_SEED] = 7
    values[.VHS] = 0
    values[.CHROMA_DEMODULATION] = 4
    values[.LUMA_SMEAR] = 0.375
    values[.SCALE_HORIZONTAL] = 0.5
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    PresetWrite(values, &builder)
    read: ControlValues = ControlDefaults()
    named, ok := PresetRead(strings.to_string(builder), &read)
    testing.expect(t, ok)
    testing.expect_value(t, named, len(Control))
    testing.expect_value(t, read, values)
}

@(test)
test_a_preset_of_ntsc_rs_sets_the_controls_it_names_and_keeps_the_others :: proc(t: ^testing.T) {
    // the old ids, a number written as an integer, a switch, an id this plug-in does not have, and the file in the layout of NTSCRT
    flat: string = `{"version": 1, "composite_preemphasis": 1.5, "bandwidth_scale": 0.3, "vhs_settings": false, "random_seed": 12, "video_scanline_phase_shift": 2, "unknown_id": 7, "snow_intensity": 0.5}`
    values: ControlValues = ControlDefaults()
    named, ok := PresetRead(flat, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 6)                                           // "version" and the id this plug-in does not have are no controls here
    testing.expect_value(t, values[.COMPOSITE_SHARPENING], 1.5)
    testing.expect_value(t, values[.SCALE_HORIZONTAL], 0.3)
    testing.expect_value(t, values[.VHS], 0)
    testing.expect_value(t, values[.RANDOM_SEED], 12)
    testing.expect_value(t, values[.SNOW], 0.5)
    testing.expect_value(t, values[.LUMA_SMEAR], CONTROLS[.LUMA_SMEAR].default)    // not named: unchanged

    wrapped: string = `{"description": "x", "ntsc": {"enabled": true, "settings": {"random_seed": 3, "luma_smear": 2.5}}}`
    values = ControlDefaults()
    named, ok = PresetRead(wrapped, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 3)    // the ntsc switch of the wrapper counts
    testing.expect_value(t, values[.LUMA_SMEAR], 1)                              // held to the range of the control
    testing.expect_value(t, values[.RANDOM_SEED], 3)

    _, ok = PresetRead("not json", &values)
    testing.expect(t, !ok)
    _, ok = PresetRead("{}", &values)
    testing.expect(t, !ok)
}

@(test)
test_a_look_of_ntscrt_counts_its_frames_from_one_for_the_phase_of_the_carrier :: proc(t: ^testing.T) {
    values: ControlValues = ControlDefaults()
    PresetRead(`{"version": 2, "ntsc": {"enabled": true, "settings": {"use_field": 4, "video_scanline_phase_shift": 2, "video_scanline_phase_shift_offset": 3}}}`, &values)
    testing.expect_value(t, values[.PHASE_OFFSET], 1)                         // 3 + 2, modulo 4
    values = ControlDefaults()
    PresetRead(`{"video_scanline_phase_shift": 2, "video_scanline_phase_shift_offset": 3}`, &values)
    testing.expect_value(t, values[.PHASE_OFFSET], 3)                         // a file of ntsc-rs is read as it is
}

@(test)
test_a_look_that_names_a_shader_chooses_the_look_of_that_shader :: proc(t: ^testing.T) {
    values: ControlValues = ControlDefaults()
    PresetRead(`{"version": 2, "shader": {"enabled": true, "preset": "glow_lanczos", "params": {}}}`, &values)
    testing.expect_value(t, values[.CRT_LOOK], 9)
    testing.expect_value(t, values[.CRT], 1)
}

@(test)
test_a_look_with_a_timeline_is_read_as_it_stands_at_its_first_key :: proc(t: ^testing.T) {
    look: string = `{"version": 2, "ntsc": {"enabled": true, "settings": {"composite_noise_intensity": 0.2}}, "timeline": {"enabled": true, "keys": [{"t": 0.5, "ntsc": {"composite_noise_intensity": 0.9}}, {"t": 0, "ntsc": {"composite_noise_intensity": 0.7}}]}}`
    values: ControlValues = ControlDefaults()
    _, ok := PresetRead(look, &values)
    testing.expect(t, ok)
    testing.expect_value(t, values[.COMPOSITE_NOISE_INTENSITY], 0.7)
    off: string = `{"version": 2, "ntsc": {"enabled": true, "settings": {"composite_noise_intensity": 0.2}}, "timeline": {"enabled": false, "keys": [{"t": 0, "ntsc": {"composite_noise_intensity": 0.7}}]}}`
    values = ControlDefaults()
    PresetRead(off, &values)
    testing.expect_value(t, values[.COMPOSITE_NOISE_INTENSITY], 0.2)
}

@(test)
test_the_glitch_values_of_an_ntscrt_look_set_the_tv_knobs_of_both_models :: proc(t: ^testing.T) {
    look: string = `{"version": 1, "ntsc": {"enabled": true, "settings": {"random_seed": 4}}, "glitch": {"enabled": true, "values": {"vertical_hold": 0.6, "horizontal_hold": -0.4, "afc_speed": 0.8, "hum": 0.3, "rf": 1, "ghost_delay": 2.0, "rf_color": 2}}}`
    values: ControlValues = ControlDefaults()
    named, ok := PresetRead(look, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 10)
    testing.expect_value(t, values[.RANDOM_SEED], 4)
    testing.expect_value(t, values[.TV], 1)
    testing.expect_value(t, values[.TV_ROLL], 0.6)
    testing.expect_value(t, values[.TV_SLIDE], -0.4)
    testing.expect_value(t, values[.TV_AFC], 0.8)
    testing.expect_value(t, values[.TV_HUM], 0.3)
    testing.expect_value(t, values[.RF], 1)
    testing.expect_value(t, values[.RF_COLOR], 2)
    testing.expect_value(t, values[.RF_GHOST_DELAY], ControlClamp(.RF_GHOST_DELAY, 2.0 * PRESET_SAMPLES_PER_MICROSECOND))
    testing.expect_value(t, values[.TV_MODEL], CONTROLS[.TV_MODEL].default)     // the model and the constants are not in an NTSCRT look: the approximation stays
    // the downscale stage of the same look
    chunky: string = `{"downscale": {"enabled": true, "method": "nearest", "preset": "Custom", "width": 160}}`
    values = ControlDefaults()
    named, ok = PresetRead(chunky, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 3)
    testing.expect_value(t, values[.RESOLUTION], 1)
    testing.expect_value(t, values[.RESOLUTION_WIDTH], 160)
    testing.expect_value(t, values[.RESOLUTION_METHOD], 0)
    values = ControlDefaults()
    // the camera half of the digital video stage
    camera: string = `{"digital": {"enabled": true, "values": {"sensor_noise": 0.6, "saturation": 1.4, "sharpening": 0.3, "frame_rate": 24, "datamosh": 1, "aliasing": 0.8}}}`
    values = ControlDefaults()
    named, ok = PresetRead(camera, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 7)                                           // the switch and six knobs (frame rate, datamosh and aliasing too)
    testing.expect_value(t, values[.CAMERA], 1)
    testing.expect_value(t, values[.CAMERA_FRAME_RATE], 24)
    testing.expect_value(t, values[.CAMERA_NOISE], 0.6)
    testing.expect_value(t, values[.CAMERA_SATURATION], 1.4)
    testing.expect_value(t, values[.CAMERA_SHARPEN], 0.3)
    testing.expect_value(t, values[.RESOLUTION_ALIASING], 0.8)
    values = ControlDefaults()
    off: string = `{"digital": {"enabled": false, "values": {"aliasing": 0.8}}}`      // the stage is off: the engine draws no aliasing
    _, ok = PresetRead(off, &values)
    testing.expect(t, ok)
    testing.expect_value(t, values[.RESOLUTION_ALIASING], 0)
    values = ControlDefaults()
    // the compression half of the same section
    codec: string = `{"digital": {"enabled": true, "values": {"block_size": 2, "chroma": 3, "quality": 0.3, "generations": 4, "concealment": 3, "keyframe_interval": 2}}}`
    values = ControlDefaults()
    named, ok = PresetRead(codec, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 7)                                           // the camera switch and six knobs (the keyframe interval too)
    testing.expect_value(t, values[.COMPRESSION], 1)
    testing.expect_value(t, values[.COMPRESSION_BLOCK], 2)
    testing.expect_value(t, values[.COMPRESSION_CHROMA], 3)
    testing.expect_value(t, values[.COMPRESSION_QUALITY], 0.3)
    testing.expect_value(t, values[.COMPRESSION_GENERATIONS], 4)
    testing.expect_value(t, values[.COMPRESSION_CONCEALMENT], 3)
    testing.expect_value(t, values[.COMPRESSION_KEYFRAMES], 2)
    values = ControlDefaults()
    // the CRT shader of the same look
    crt: string = `{"shader": {"enabled": true, "preset": "glow_gauss", "params": {"BLOOM_STRENGTH": 0.2, "warpX": 0.05, "CURVATURE": 1, "noise_amt": 1, "shadowMask": 1, "UNKNOWN": 3}}}`
    values = ControlDefaults()
    named, ok = PresetRead(crt, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 7)
    testing.expect_value(t, values[.CRT], 1)
    testing.expect_value(t, values[.CRT_GLOW], 0.2)
    testing.expect_value(t, values[.CRT_WARP_X], 0.05)
    testing.expect_value(t, values[.CRT_CURVATURE], 1)
    testing.expect_value(t, values[.CRT_NOISE], 0.02)
    testing.expect_value(t, values[.CRT_MASK], 1)
    values = ControlDefaults()
    // a look of this plug-in with the simulation chosen and a constant tuned reads back whole
    values[.TV_MODEL], values[.TV_ROLL_LOCK], values[.TV_KP] = 1, 0.2, 0.08
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    PresetWrite(values, &builder)
    read: ControlValues = ControlDefaults()
    _, ok = PresetRead(strings.to_string(builder), &read)
    testing.expect(t, ok)
    testing.expect_value(t, read, values)
}

@(test)
test_every_id_of_a_preset_is_unique :: proc(t: ^testing.T) {
    seen: map[string]Control
    seen.allocator = context.temp_allocator
    for _, control in CONTROLS {
        id: string = PresetId(control)
        previous, taken := seen[id]
        testing.expectf(t, !taken, "%s is the id of %v and of %v", id, previous, control)
        seen[id] = control
    }
}

// The looks in `presets/` (CRT settings fitted to NTSCRT's CRT shaders, see CRT_REFERENCE.md) are presets of this plug-in: each must read and switch the CRT on
@(test)
test_the_crt_looks_are_presets_that_switch_the_crt_on :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    looks: [7]string = {#load("presets/crt_easymode.json"), #load("presets/crt_glow_gauss.json"), #load("presets/crt_glow_lanczos.json"), #load("presets/crt_sim.json"), #load("presets/crt_aperture.json"), #load("presets/crt_royale.json"), #load("presets/crt_hyllian.json")}
    for text in looks {
        values: ControlValues = ControlDefaults()
        named, ok := PresetRead(text, &values)
        testing.expect(t, ok && named >= 10, "a look reads and names its controls")
        testing.expect(t, values[.CRT] == 1 && (values[.CRT_LINES] == 240 || values[.CRT_LINES] == 1024) && values[.CRT_BEAM] == 1, "a look switches the CRT on with 240 lines (1024: none) and the two-line beam")
    }
    // the Look control of the CRT section is the same numbers as the files
    for text, index in looks {
        values: ControlValues = ControlDefaults()
        PresetRead(text, &values)
        from_file: Crt = SettingsFromValues(values).crt
        chosen: ControlValues = ControlDefaults()
        chosen[.CRT], chosen[.CRT_LOOK] = 1, f64(index + 1)
        from_look: Crt = SettingsFromValues(chosen).crt
        same: bool = from_file.input_gamma == from_look.input_gamma && from_file.output_gamma == from_look.output_gamma && from_file.boost == from_look.boost && from_file.beam == from_look.beam
        same = same && from_file.scan_min == from_look.scan_min && from_file.scan_max == from_look.scan_max && from_file.scan_shape == from_look.scan_shape && from_file.scan_phase == from_look.scan_phase
        same = same && from_file.glow == from_look.glow && from_file.glow_radius == from_look.glow_radius && from_file.mask == from_look.mask && (from_file.mask == .COUPLED || (from_file.mask_dark == from_look.mask_dark && from_file.mask_light == from_look.mask_light))
        same = same && (from_file.mask != .COUPLED || from_file.triad == from_look.triad)
        same = same && (from_file.mask == .COUPLED || from_file.tint == from_look.tint || from_look.tint == [9]f32{1, 0, 0, 0, 1, 0, 0, 0, 1} && from_file.tint == [9]f32{1, 0, 0, 0, 1, 0, 0, 0, 1})
        same = same && from_file.glow_late == from_look.glow_late && from_file.lut == from_look.lut
        same = same && (from_look.lines == 0 || from_file.lines >= 1024)
        testing.expectf(t, same, "the look %d is the file's numbers", index + 1)
    }
}

@(test)
test_a_look_of_version_1_has_its_quality_on_the_jpeg_scale_and_its_exposure_becomes_the_ccd_response :: proc(t: ^testing.T) {
    // the numbers are the ones `DigitalCodec::quality_from_jpeg_scale` gives (0.1859 -> 0.724: JPEG quality 19, scale 2.59) and `DigitalSettings::migrated` (exposure 0.3 / 0.6 = 0.5)
    old: string = `{"version": 1, "digital": {"enabled": true, "values": {"quality": 0.18591515344074017, "exposure": 0.3}}}`
    values: ControlValues = ControlDefaults()
    _, ok := PresetRead(old, &values)
    testing.expect(t, ok)
    testing.expectf(t, abs(values[.COMPRESSION_QUALITY] - 0.7239) < 0.001, "quality of a version 1 look: %v", values[.COMPRESSION_QUALITY])
    testing.expectf(t, abs(values[.CAMERA_RESPONSE] - 0.5) < 1e-9, "exposure became the response: %v", values[.CAMERA_RESPONSE])
    current: string = `{"version": 2, "digital": {"enabled": true, "values": {"quality": 0.18591515344074017}}}`
    values = ControlDefaults()
    PresetRead(current, &values)
    testing.expectf(t, abs(values[.COMPRESSION_QUALITY] - 0.18591515344074017) < 1e-9, "a version 2 look keeps its quality: %v", values[.COMPRESSION_QUALITY])
    testing.expect_value(t, PresetQualityFromJpegScale(1), 1)
    testing.expect_value(t, PresetQualityFromJpegScale(0), 0)
}

@(test)
test_the_tape_knobs_of_an_old_look_move_onto_the_curves :: proc(t: ^testing.T) {
    values: ControlValues = ControlDefaults()
    PresetRead(`{"version": 2, "glitch": {"enabled": true, "values": {"vcr": 1, "tape_wear": 0.5757, "tape_scratches": 0.3, "head_wear": 0.3}}}`, &values)
    // 0.5757 was an amount of 0.704, which the curve of today has at 0.22; head wear has no curve
    testing.expectf(t, abs(values[.VCR_WEAR] - 0.2144) < 0.005, "wear: %v", values[.VCR_WEAR])
    testing.expectf(t, abs(values[.VCR_SCRATCHES] - 0.3 / 0.759 * 0.1) < 0.001, "scratches: %v", values[.VCR_SCRATCHES])
    testing.expect_value(t, values[.VCR_HEAD_WEAR], 0.3)
    values = ControlDefaults()
    PresetRead(`{"version": 3, "glitch": {"enabled": true, "values": {"vcr": 1, "tape_wear": 0.5757}}}`, &values)
    testing.expect_value(t, values[.VCR_WEAR], 0.5757)
}

