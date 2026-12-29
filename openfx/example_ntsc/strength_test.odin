#+build !js
package ntsc

// The strength of every control: each control is rendered at its smallest, its middle and its largest value and the picture is compared with the one of the default settings with the
// group of the control switched on (and what it needs, see `needs`), so a control is measured by what it changes in its section, as the mean difference of the colours (0 .. 1). The numbers are kept in `control_strength.txt` next to this file. The test fails when
//   - a control that had an effect does nothing now (a dead control), or one that did nothing starts to act (the baseline is stale),
//   - or the effect is more than 1.6 times larger or smaller than the baseline says.
// A change of one stage that weakens the controls of another is what this catches.
// After a deliberate change run `odin test openfx/example_ntsc -define:NTSC_STRENGTH_UPDATE=true` and read the diff of the file: it lists every control the change moved.
// The baseline is made by this code on this code: nothing from outside of the repository is needed.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

STRENGTH_UPDATE :: #config(NTSC_STRENGTH_UPDATE, false)
STRENGTH_RATIO :: 1.6
STRENGTH_FLOOR :: 2e-5          // a mean difference below this is "no effect" (rounding of the arithmetic, not a change of the picture)
STRENGTH_WIDTH, STRENGTH_HEIGHT :: 96, 64
STRENGTH_FRAME :: 4

// A picture with ramps, hard edges and saturated bars: every stage has something to act on
@(private="file")
strengthPicture :: proc(rgba: []f32) {
    for y in 0 ..< STRENGTH_HEIGHT { for x in 0 ..< STRENGTH_WIDTH {
        i: int = (y * STRENGTH_WIDTH + x) * 4
        r, g, b: f32 = f32(x) / STRENGTH_WIDTH, f32(y) / STRENGTH_HEIGHT, 0.5 + 0.5 * f32(((x + y) % 32)) / 32
        if (x / 12 + y / 12) & 1 == 1 { r, g, b = 1 - r, 1 - g, 0.2 }
        if y > STRENGTH_HEIGHT * 3 / 4 { r, g, b = f32((x / 8) & 1), f32((x / 16) & 1), f32((x / 32) & 1) }
        rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3] = r, g, b, 1
    } }
}

// The picture through the effect with these control values
@(private="file")
strengthRender :: proc(values: ControlValues, input, output, storage: []f32) {
    settings: Settings = SettingsFromValues(values)
    workspace: Workspace = WorkspaceMake(storage, STRENGTH_WIDTH, STRENGTH_HEIGHT, true)
    field: Field = FieldOf(settings.use_field, STRENGTH_FRAME)
    for y in 0 ..< STRENGTH_HEIGHT { FieldLoadRow(&workspace, field, y, input[y * STRENGTH_WIDTH * 4:(y + 1) * STRENGTH_WIDTH * 4]) }
    EffectRun(&workspace, &settings, field, STRENGTH_FRAME, {1, 1})
    copy(output, input)
    for y in 0 ..< STRENGTH_HEIGHT { FieldStoreRow(&workspace, y, output[y * STRENGTH_WIDTH * 4:(y + 1) * STRENGTH_WIDTH * 4]) }
}

@(private="file")
strengthDifference :: proc(a, b: []f32) -> f64 {
    sum: f64
    for i in 0 ..< len(a) { if i % 4 != 3 { sum += f64(abs(a[i] - b[i])) } }
    return sum / f64(len(a) / 4 * 3)
}

// The switch of the group of a control: the first control with that group name (when it is a switch). The control itself when it is that switch or has no group.
@(private="file")
groupSwitch :: proc(control: Control) -> (switch_control: Control, found: bool) {
    group: cstring = CONTROLS[control].group
    if group == nil || (cast([^]u8)group)[0] == 0 { return {}, false }
    for info, other in CONTROLS {
        if info.group == group { return other, info.kind == .BOOL && other != control }
    }
    return {}, false
}

// Controls that act only when others are not zero (the snow of the whole picture has to exist for its anisotropy to show, a constant of the TV needs the knob it scales and its model)
@(private="file")
needs :: proc(control: Control, values: ^ControlValues) {
    #partial switch control {
    case .SNOW_ANISOTROPY: values[.SNOW] = 10
    case .VCR_DIRT_BUILDUP: values[.VCR_WEAR], values[.VCR_MOLD], values[.VCR_STICKY] = 1, 1, 1                    // the heads collect what a worn, shedding tape leaves
    case .VCR_COMPENSATION: values[.VCR_FLAWS] = 0.8
    case .VCR_SEED: values[.VCR_CREASES], values[.VCR_SCRATCHES], values[.VCR_MOLD] = 0.6, 0.6, 0.6
    // few macroblocks in a small picture: blocks of 4 make 96 of them, so that a loss or an error lands somewhere
    case .COMPRESSION_LOSS: values[.COMPRESSION_CONCEALMENT], values[.COMPRESSION_BLOCK] = 1, 0
    case .COMPRESSION_LOSS_PATTERN: values[.COMPRESSION_LOSS], values[.COMPRESSION_CONCEALMENT], values[.COMPRESSION_BLOCK] = 0.8, 1, 0
    case .COMPRESSION_CONCEALMENT: values[.COMPRESSION_LOSS], values[.COMPRESSION_BLOCK] = 0.8, 0
    case .COMPRESSION_BIT_ERRORS: values[.COMPRESSION_BLOCK] = 0
    case .CAMERA_LOW_LIGHT: values[.CAMERA_NOISE] = 0.5
    case .CAMERA_HALO: values[.CAMERA_SHARPEN] = 0.5
    case .CRT_GLOW_LATE: values[.CRT_GLOW], values[.CRT_MASK], values[.CRT_LINES] = 0.5, 1, 16
    case .CRT_LOOK: values[.CRT_BEAM] = 0
    case .CRT_LINES: values[.RESOLUTION], values[.RESOLUTION_WIDTH] = 1, 24
    case .CRT_SCAN_MIN, .CRT_SCAN_MAX, .CRT_SCAN_SHAPE, .CRT_ANTI_ALIAS, .CRT_BEAM: values[.CRT_LINES] = 16
    case .CRT_SCAN_PHASE: values[.CRT_LINES] = 8                                // four rows of the field a line: with two rows a line the profile is flat whatever its position
    case .CRT_MASK_DARK, .CRT_MASK_LIGHT, .CRT_MASK_SIZE: values[.CRT_MASK] = 1
    case .CRT_BLOOM ..= .CRT_TRIAD_BB: values[.CRT_MASK] = 4
    case .CRT_WARP_X, .CRT_WARP_Y, .CRT_CORNER_SIZE, .CRT_CORNER_SMOOTH: values[.CRT_CURVATURE] = 1
    case .RESOLUTION_METHOD, .RESOLUTION_ALIASING: values[.RESOLUTION_WIDTH] = 24
    case .TV_MODEL: values[.TV_ROLL], values[.TV_SLIDE], values[.TV_BEND] = 0.5, 0.5, 0.5
    case .TV_AFC: values[.TV_MODEL], values[.TV_SLIDE], values[.TV_BEND] = 1, 0.7, 0.5
    case .TV_BAR: values[.TV_ROLL] = 0.8
    case .TV_HUM_BARS, .TV_HUM_DRIFT, .TV_HUM_LEVEL, .TV_HUM_BEND: values[.TV_HUM] = 0.5
    case .TV_ROLL_LOCK, .TV_ROLL_MOST: values[.TV_ROLL] = 0.5
    case .TV_SLIDE_LOCK, .TV_SLIDE_MOST: values[.TV_SLIDE] = 0.5
    case .TV_SLIDE_SLANT: values[.TV_SLIDE] = 0.9
    case .TV_BEND_MOST, .TV_BEND_REACH: values[.TV_BEND] = 0.5
    case .TV_V_LOCK, .TV_V_BUILT_IN, .TV_V_MOST: values[.TV_MODEL], values[.TV_ROLL] = 1, 0.5
    case .TV_H_KNEE, .TV_H_MOST, .TV_KP, .TV_KI_RATIO: values[.TV_MODEL], values[.TV_SLIDE] = 1, 0.5
    case .TV_H_HUM: values[.TV_MODEL], values[.TV_HUM] = 1, 0.5
    case .TV_H_JUMP, .TV_HEAD_ROWS: values[.TV_MODEL], values[.TV_BEND] = 1, 0.5
    }
}

@(test)
test_every_control_acts_as_strongly_as_the_baseline_says :: proc(t: ^testing.T) {
    storage: []f32 = make([]f32, WorkspaceFloats(STRENGTH_WIDTH, STRENGTH_HEIGHT, false, false, true))
    defer delete(storage)
    input: []f32 = make([]f32, STRENGTH_WIDTH * STRENGTH_HEIGHT * 4)
    defer delete(input)
    base, other: []f32 = make([]f32, len(input)), make([]f32, len(input))
    defer { delete(base); delete(other) }
    strengthPicture(input)

    defaults: ControlValues = ControlDefaults()

    lines: strings.Builder
    strings.builder_init(&lines, context.temp_allocator)
    for info, control in CONTROLS {
        // the middle is there for controls that turn back to nothing at their maximum (a phase error of 1 is a whole turn)
        // the reference is the default picture with the section of the control switched on (and what the control needs), so a control inside of a section is measured by what it changes
        // in that section and not by what the whole section does
        reference: ControlValues = defaults
        if switch_control, found := groupSwitch(control); found { reference[switch_control] = 1 }
        needs(control, &reference)
        strengthRender(reference, input, base, storage)
        results: [3]f64
        for point, k in ([3]f64{0, 0.5, 1}) {
            values: ControlValues = reference
            values[control] = ControlClamp(control, info.min + (info.max - info.min) * point)
            strengthRender(values, input, other, storage)
            results[k] = strengthDifference(base, other)
        }
        fmt.sbprintfln(&lines, "%s %.6f %.6f %.6f", info.name, results[0], results[1], results[2])
    }
    text: string = strings.to_string(lines)

    path: string = fmt.tprintf("%scontrol_strength.txt", #directory)
    when STRENGTH_UPDATE {
        testing.expect(t, os.write_entire_file(path, transmute([]u8)text) == nil, "the baseline was written")
        return
    }
    stored, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil && !os.exists(#directory) {
        fmt.println("SKIPPED: the baseline is a file of the checkout")      // a phone runs the tests without the sources
        return
    }
    testing.expectf(t, err == nil, "the baseline %s is missing: run the test with -define:NTSC_STRENGTH_UPDATE=true", path)
    if err != nil { return }
    old_lines: []string = strings.split_lines(strings.trim_space(string(stored)), context.temp_allocator)
    new_lines: []string = strings.split_lines(strings.trim_space(text), context.temp_allocator)
    testing.expect_value(t, len(new_lines), len(old_lines))
    for line, row in new_lines {
        if row >= len(old_lines) { break }
        now: []string = strings.split(line, " ", context.temp_allocator)
        before: []string = strings.split(old_lines[row], " ", context.temp_allocator)
        testing.expectf(t, now[0] == before[0], "the control %s is where %s was: the table of controls changed", now[0], before[0])
        for column in 1 ..< 4 {
            a, _ := strconv.parse_f64(now[column])
            b, _ := strconv.parse_f64(before[column])
            what: string = "at its minimum" if column == 1 else "in the middle" if column == 2 else "at its maximum"
            testing.expectf(t, a == a, "%s %s: the picture has numbers that are not numbers", now[0], what)
            if a < STRENGTH_FLOOR && b < STRENGTH_FLOOR { continue }
            testing.expectf(t, a >= STRENGTH_FLOOR && b >= STRENGTH_FLOOR, "%s %s: %.6f now, %.6f in the baseline (a control went dead or woke up)", now[0], what, a, b)
            if a >= STRENGTH_FLOOR && b >= STRENGTH_FLOOR {
                testing.expectf(t, a / b < STRENGTH_RATIO && b / a < STRENGTH_RATIO, "%s %s: %.6f now, %.6f in the baseline (more than %vx)", now[0], what, a, b, STRENGTH_RATIO)
            }
        }
    }
}
