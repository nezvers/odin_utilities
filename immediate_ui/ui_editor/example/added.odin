package ui_editor_example

// One of every widget of the families, as the editor adds it (families_test.odin writes and compares this file).

import ui "../.."
import ui_audio "../../widgets/audio"
import ui_chart "../../widgets/chart"
import ui_color "../../widgets/color"
import ui_date "../../widgets/date"
import ui_rich "../../widgets/rich"
import ui_terminal "../../widgets/terminal"
import ui_text "../../widgets/text"
import ui_timeline "../../widgets/timeline"
import ui_tree "../../widgets/tree"

AddedState :: struct {
    knob: f32,
    fader: f32,
    mixerfader: f32,
    meter: f32,
    valuebar: f32,
    rangeslider: [2]f32,
    xypad: [2]f32,
    wheel: f32,
    presetselector: int,
    presetselector_options: []string,
    scalepicker: int,
    scalepicker_mask: u16,
    keyboard: int,
    keyboard_released: int,
    stepgrid: [32]f32,
    freqgraph: ui_audio.FreqGraph,
    freqgraph_view: ui_audio.FreqGraphView,
    waveform: ui_audio.Waveform,
    waveform_view: ui_audio.WaveformView,
    pianoroll: ui_audio.PianoRoll,
    pianoroll_view: ui_audio.PianoRollView,
    modmatrix: ui_audio.ModMatrix,
    trackheader: f32,
    trackheader_mute: bool,
    trackheader_solo: bool,
    chart: []ui_chart.ChartSeries,
    chart_view: ui_chart.ChartView,
    colorpicker: [3]f32,
    datefield: ui_date.Date,
    timefield: int,
    ansiscreen: ui_terminal.AnsiScreen,
    textarea: [1024]u8,
    textarea_length: int,
    timeline: ui_timeline.Timeline,
    timeline_view: ui_timeline.TimelineView,
    tree: ui_tree.Tree,
    tree_view: ui_tree.TreeView,
}

//ui:layout
AddedLayout :: proc(ctx: ^ui.Context, s: ^AddedState) {
    if ui.UiContainer(ctx, "all") {
        ui_audio.UiKnob(ctx, "knob", &s.knob, 0, 1)
        ui_audio.UiFader(ctx, "fader", &s.fader, 0, 1)
        ui_audio.UiMixerFader(ctx, "mixerfader", &s.mixerfader)
        ui_audio.UiMeter(ctx, "meter", s.meter)
        ui_audio.UiValueBar(ctx, "valuebar", &s.valuebar)
        ui_audio.UiRangeSlider(ctx, "rangeslider", &s.rangeslider[0], &s.rangeslider[1], 0, 1)
        ui_audio.UiXYPad(ctx, "xypad", &s.xypad[0], &s.xypad[1])
        ui_audio.UiWheel(ctx, "wheel", &s.wheel)
        ui_audio.UiPresetSelector(ctx, "presetselector", s.presetselector_options, &s.presetselector)
        ui_audio.UiScalePicker(ctx, "scalepicker", &s.scalepicker, &s.scalepicker_mask)
        s.keyboard, s.keyboard_released = ui_audio.UiKeyboard(ctx, "keyboard", 48, 72)
        ui_audio.UiStepGrid(ctx, "stepgrid", s.stepgrid[:], 4, 8)
        ui_audio.UiFreqGraph(ctx, "freqgraph", &s.freqgraph, &s.freqgraph_view)
        ui_audio.UiWaveform(ctx, "waveform", &s.waveform, &s.waveform_view)
        ui_audio.UiPianoRoll(ctx, "pianoroll", &s.pianoroll, &s.pianoroll_view)
        ui_audio.UiModMatrix(ctx, "modmatrix", &s.modmatrix)
        if ui_audio.UiDeviceCard(ctx, "devicecard", {title = "Device"}) {}
        if ui_audio.UiDeviceSection(ctx, "devicesection", "Section") {}
        ui_audio.UiTrackHeader(ctx, "trackheader", {name = "Track", kind = "Audio", mute = &s.trackheader_mute, solo = &s.trackheader_solo, volume = &s.trackheader})
        ui_chart.UiChart(ctx, "chart", &s.chart_view, s.chart)
        ui_color.UiColorPicker(ctx, "colorpicker", &s.colorpicker)
        ui_date.UiDateField(ctx, "datefield", &s.datefield)
        ui_date.UiTimeField(ctx, "timefield", &s.timefield)
        ui_rich.UiMarkdown(ctx, "# Title\n\nSome **bold** words", "markdown")
        ui_rich.UiRichText(ctx, "richtext", "Some **bold** words")
        ui_terminal.UiAnsiText(ctx, "\x1b[32mgreen\x1b[0m and plain")
        ui_terminal.UiAnsiScreen(ctx, &s.ansiscreen, false, "screen")
        ui_text.UiTextArea(ctx, "textarea", s.textarea[:], &s.textarea_length)
        ui_timeline.UiTimeline(ctx, "timeline", &s.timeline, &s.timeline_view)
        ui_tree.UiTree(ctx, "tree", &s.tree, &s.tree_view)
    }
}
