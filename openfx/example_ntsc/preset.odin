package ntsc

// Presets in the format of ntsc-rs, so a look made in the ntsc-rs app (or in NTSCRT) loads here and the other way round: one flat JSON object of setting ids and values,
// switches as true / false, choices and whole numbers as integers, plus `"version": 1`. A file that holds the object under `ntsc` / `settings` (NTSCRT looks) is read too.
// The ids of ntsc-rs are older than the names of the controls here in a few places (`composite_preemphasis` is the composite sharpening, `bandwidth_scale` the horizontal scale);
// `PresetId` is the table of those. Ids this plug-in does not know are ignored, controls the file does not name keep the value they have.
// Presets are a tool and test path, not the render path: the parser allocates from the allocator the caller gives (the temp allocator is the usual one).

import "core:encoding/json"
import "core:fmt"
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
    }
    return ""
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

// Put the settings of a preset into `values`; returns how many controls the file named. ok is false when the text is not JSON or holds no settings object.
PresetRead :: proc(text: string, values: ^ControlValues, allocator := context.temp_allocator) -> (named: int, ok: bool) {
    root, err := json.parse_string(text, allocator = allocator)
    if err != nil { return }
    object, is_object := root.(json.Object)
    if !is_object { return }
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
    if len(object) == 0 && len(glitch) == 0 && named == 0 { return }
    for _, control in CONTROLS {
        value, found := object[PresetId(control)]
        if !found { continue }
        number, is_number := presetNumber(value)
        if !is_number { continue }
        values[control] = ControlClamp(control, number)
        named += 1
    }
    for _, control in CONTROLS {
        id: string = PresetGlitchId(control)
        value, found := glitch[id]
        if len(id) == 0 || !found { continue }
        number, is_number := presetNumber(value)
        if !is_number { continue }
        if control == .RF_GHOST_DELAY { number *= PRESET_SAMPLES_PER_MICROSECOND }
        values[control] = ControlClamp(control, number)
        named += 1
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
    flat: string = `{"version": 1, "composite_preemphasis": 1.5, "bandwidth_scale": 0.3, "vhs_settings": false, "random_seed": 12, "video_scanline_phase_shift": 2, "snow_intensity": 0.5}`
    values: ControlValues = ControlDefaults()
    named, ok := PresetRead(flat, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 5)                                           // "version" and the scanline shift are no controls here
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
    testing.expect_value(t, named, 2)
    testing.expect_value(t, values[.LUMA_SMEAR], 1)                              // held to the range of the control
    testing.expect_value(t, values[.RANDOM_SEED], 3)

    _, ok = PresetRead("not json", &values)
    testing.expect(t, !ok)
    _, ok = PresetRead("{}", &values)
    testing.expect(t, !ok)
}

@(test)
test_the_glitch_values_of_an_ntscrt_look_set_the_tv_knobs_of_both_models :: proc(t: ^testing.T) {
    look: string = `{"version": 1, "ntsc": {"enabled": true, "settings": {"random_seed": 4}}, "glitch": {"enabled": true, "values": {"vertical_hold": 0.6, "horizontal_hold": -0.4, "afc_speed": 0.8, "hum": 0.3, "rf": 1, "ghost_delay": 2.0, "rf_color": 2}}}`
    values: ControlValues = ControlDefaults()
    named, ok := PresetRead(look, &values)
    testing.expect(t, ok)
    testing.expect_value(t, named, 9)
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
