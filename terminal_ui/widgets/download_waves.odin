package widgets

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import tui ".."

// A download drawn as water filling `area`, from cli-kit (see progress_art.odin): the level is the progress, a stream pours in while it loads,
// bubbles rise, the percent rides one line above the surface, and the surface settles once it is done. Braille dots in two blues: the waterline
// light, the water under it darker (a character has one color).
DownloadWavesOptions :: struct {
    after: f64,                                          // 0..1 for the moment after it reached 100%: the water calms down
    style: tui.Style,                                    // patched over theme.text: the percent
    name: string,                                        // what it lists itself as; "" is "Download"
}

// Bigger areas are drawn this big, at their top left.
DOWNLOAD_WAVES_COLUMNS_MAX :: 240
DOWNLOAD_WAVES_ROWS_MAX :: 80

// The seven bubbles: how fast each rises, where in its trip it starts, how far across it sits, how big it is.
@(private = "file")
WAVES_SPEED := [7]f64{16, 21, 14, 23, 18, 20, 15}
@(private = "file")
WAVES_START := [7]f64{0.1, 0.55, 0.8, 0.3, 0.65, 0.2, 0.9}
@(private = "file")
WAVES_PLACE := [7]f64{0.12, 0.31, 0.47, 0.58, 0.72, 0.86, 0.95}
@(private = "file")
WAVES_SIZE := [7]f64{1.6, 2.1, 1.4, 2.2, 1.8, 1.5, 2}

@(private = "file")
Waves :: struct {
    level: f64,
    calm: f64,
    seconds: f64,
    stream: f64,                                         // the column of dots where the stream falls
}

@(private = "file")
WavesSurface :: proc(waves: ^Waves, x: f64) -> f64 {
    d: f64 = abs(x - waves.stream)
    t: f64 = waves.seconds
    return waves.level + waves.calm * (1.5 * math.sin(x * 0.16 + t * 2.6) + math.sin(x * 0.07 - t * 1.7) + 2.4 * math.exp(-d / 9) * math.sin(t * 10 - d * 0.7))
}

// The water at the progress `ratio` (0..1) over all of `area`; `elapsed` moves the waves (30 ticks a second).
//
//   DownloadWaves(ui, area, f64(received) / f64(size), time.tick_since(start))
DownloadWaves :: proc(ui: ^Ui, area: tui.Rect, ratio: f64, elapsed: time.Duration, options: DownloadWavesOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    p: f64 = ArtClamp(ratio)
    UiAccess(ui, {role = .GAUGE, name = options.name if options.name != "" else "Download", value = f32(p), rect = area})
    width: int = min(area.width, DOWNLOAD_WAVES_COLUMNS_MAX)
    height: int = min(area.height, DOWNLOAD_WAVES_ROWS_MAX)
    tick: int = ArtTick(time.duration_seconds(elapsed))
    after: f64 = ArtClamp(options.after)

    top_cells: [DOWNLOAD_WAVES_COLUMNS_MAX * DOWNLOAD_WAVES_ROWS_MAX]u8
    body_cells: [DOWNLOAD_WAVES_COLUMNS_MAX * DOWNLOAD_WAVES_ROWS_MAX]u8
    top, body: ArtDots
    ArtDotsInit(&top, top_cells[:], width, height)
    ArtDotsInit(&body, body_cells[:], width, height)
    dots_wide: int = width * 2
    dots_high: int = height * 4
    waves: Waves = {
        level = f64(dots_high) - p * f64(dots_high - 7),
        calm = 1 if p < 1 else 1 - ArtEase(after),
        seconds = f64(tick) / 30,
        stream = f64(ArtRound(f64(dots_wide) * 0.14)),
    }

    bubbles: [7][3]f64
    bubble_count: int = 0
    for k in 0 ..< 7 {
        y: f64 = f64(dots_high + 4) - math.mod(waves.seconds * WAVES_SPEED[k] + WAVES_START[k] * f64(dots_high), f64(dots_high + 8))
        x: f64 = 5 + WAVES_PLACE[k] * f64(dots_wide - 10) + 1.5 * math.sin(waves.seconds * 3 + f64(k))
        if y > WavesSurface(&waves, x) + 5 {
            bubbles[bubble_count] = {x, y, WAVES_SIZE[k]}
            bubble_count += 1
        }
    }
    for x in 0 ..< dots_wide {
        surface: int = ArtRound(WavesSurface(&waves, f64(x)))
        ArtDotSet(&top, f64(x), f64(surface))
        ArtDotSet(&top, f64(x), f64(surface + 1))
        // the water is every other dot, left open where a bubble is
        for y in max(0, surface + 3) ..< dots_high {
            if (x + y) % 2 != 0 {
                continue
            }
            inside: bool = false
            for bubble in bubbles[:bubble_count] {
                dx: f64 = f64(x) - bubble[0]
                dy: f64 = f64(y) - bubble[1]
                inside = inside || dx * dx + dy * dy <= bubble[2] * bubble[2] + 1
            }
            if !inside {
                ArtDotSet(&body, f64(x), f64(y))
            }
        }
    }
    for bubble in bubbles[:bubble_count] {
        n: int = int(math.ceil(bubble[2] * 8))
        for index in 0 ..< n {
            angle: f64 = f64(index) / f64(n) * math.TAU
            ArtDotSet(&top, bubble[0] + bubble[2] * math.cos(angle), bubble[1] + bubble[2] * math.sin(angle))
        }
    }
    if p < 1 {
        stream_bottom: f64 = WavesSurface(&waves, waves.stream)
        for y := 0; f64(y) < stream_bottom; y += 1 {
            ArtDotSet(&top, waves.stream + (1 if (y + tick) % 7 == 0 else 0), f64(y))
            ArtDotSet(&top, waves.stream + 1, f64(y))
        }
    }

    label_buffer: [8]byte
    label: string = fmt.bprintf(label_buffer[:], "%d%%", ArtFloor(p * 100 + 1e-9))
    label_row: int = max(0, ArtFloor((waves.level - 3) / 4) - 1)
    label_column: int = max(0, min(width - len(label), ArtRound(f64(width) * 0.65) - 1))
    base: tui.Style = StylePatch(ui.theme.text, options.style)
    for row in 0 ..< height {
        for column in 0 ..< width {
            if row == label_row && column >= label_column && column < label_column + len(label) {
                tui.TuiPut(ui.t, area.x + column, area.y + row, rune(label[column - label_column]), base)
                continue
            }
            line: u8 = ArtDotsAt(&top, column, row)
            dots: u8 = line | ArtDotsAt(&body, column, row)
            if dots != 0 {
                tui.TuiPut(ui.t, area.x + column, area.y + row, ArtBraille(dots), ArtStyle(base, .WATERLINE if line != 0 else .WATER))
            }
        }
    }
    if p < 1 || after < 1 {
        ui.animating = true
    }
}

@(test)
DownloadWavesTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 43, 21)
    defer UiRigDestroy(rig)
    Lit :: proc(rig: ^UiRig, row: int) -> int {
        count: int = 0
        for column in 0 ..< 43 {
            character: rune = UiRigCell(rig, column, row).character
            if character >= 0x2800 && character <= 0x28FF {
                count += 1
            }
        }
        return count
    }

    // empty: the water is at the bottom, the stream pours from the top; full and settled: water fills up to the top, no stream
    UiRigBegin(rig)
    DownloadWaves(&rig.ui, {0, 0, 43, 21}, 0, time.Second, {name = "Model"})
    UiRigEnd(rig)
    testing.expect(t, Lit(rig, 0) > 0 && Lit(rig, 0) <= 2)             // only the stream at the top
    testing.expect(t, Lit(rig, 20) > 0)
    testing.expect(t, rig.ui.animating)
    node, ok := UiAccessFind(&rig.ui, .GAUGE, "Model")
    testing.expect(t, ok && node.value == 0)
    testing.expect(t, TextShown(&ScriptContext{ui = &rig.ui}, 0, "0%"))

    UiRigBegin(rig)
    DownloadWaves(&rig.ui, {0, 0, 43, 21}, 1, time.Second, {after = 1})
    UiRigEnd(rig)
    testing.expect(t, !rig.ui.animating)
    testing.expect(t, Lit(rig, 10) >= 38)
    testing.expect(t, TextShown(&ScriptContext{ui = &rig.ui}, 0, "100%"))
    // the waterline is the light blue, the water under it the darker one
    testing.expect_value(t, UiRigCell(rig, 0, 2).style.fg, tui.TuiColorIndexed(153))
    testing.expect_value(t, UiRigCell(rig, 0, 15).style.fg, tui.TuiColorIndexed(68))

    // tiny areas do not fail
    UiRigBegin(rig)
    DownloadWaves(&rig.ui, {0, 0, 1, 1}, 0.5, 0)
    DownloadWaves(&rig.ui, {0, 0, 0, 5}, 0.5, 0)
    UiRigEnd(rig)
}
