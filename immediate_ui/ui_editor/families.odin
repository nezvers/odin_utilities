package ui_editor

// The widget families of the library (`widgets/<name>`, package `ui_<name>`): what a layout may call of them, and sample values for their types. A call counts as one of a family when the
// file imports it, whatever name it gives it. A struct of a family in the state ("chart: []ui_chart.ChartSeries") is a real value of its type here, so the widget works on it as in the program.

import ui ".."
import ui_audio "../widgets/audio"
import ui_chart "../widgets/chart"
import ui_color "../widgets/color"
import ui_date "../widgets/date"
import ui_dock "../widgets/dock"
import ui_graph "../widgets/graph"
import ui_inspect "../widgets/inspect"
import ui_picker "../widgets/picker"
import ui_rich "../widgets/rich"
import ui_shortcut "../widgets/shortcut"
import ui_terminal "../widgets/terminal"
import ui_text "../widgets/text"
import ui_timeline "../widgets/timeline"
import ui_tree "../widgets/tree"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:odin/ast"
import "core:reflect"
import "core:strings"

// In the order the panel lists them; a family is written with the names a new import gets (`ui_chart.`), which become the ones of the file
FAMILY_PROCEDURES := [?]Procedure{
    {family = "audio", name = "UiKnob", named = true, template = "&%s, 0, 1", field = "f32", signature = type_of(ui_audio.UiKnob), defaults = {"0", "1", "0", "{}", "\"%.2f\"", "false"}, run = proc(call: ^Call) {
        value: f32 = f32(place(call, 2, "value", f64))
        call.results[0] = ui_audio.UiKnob(call.ctx, name(call), &value, real(call, 3, "minimum"), real(call, 4, "maximum", 1), real(call, 5, "default_value"), argument(call, 6, "size", ui.Size), argument(call, 7, "format", string, "%.2f"), argument(call, 8, "disabled", bool))
        placeSetReal(call, 2, "value", value)
    }},
    {family = "audio", name = "UiFader", named = true, template = "&%s, 0, 1", field = "f32", signature = type_of(ui_audio.UiFader), defaults = {"0", "1", "0", "{}", "\"%.2f\"", "false"}, run = proc(call: ^Call) {
        value: f32 = f32(place(call, 2, "value", f64))
        call.results[0] = ui_audio.UiFader(call.ctx, name(call), &value, real(call, 3, "minimum"), real(call, 4, "maximum", 1), real(call, 5, "default_value"), argument(call, 6, "size", ui.Size), argument(call, 7, "format", string, "%.2f"), argument(call, 8, "disabled", bool))
        placeSetReal(call, 2, "value", value)
    }},
    {family = "audio", name = "UiMixerFader", named = true, template = "&%s", field = "f32", signature = type_of(ui_audio.UiMixerFader), defaults = {"nil", "0", "{}", "false"}, run = proc(call: ^Call) {
        // the type of the levels is another name of [4]f32
        levels: ^ui_audio.MixerLevels = new(ui_audio.MixerLevels, context.temp_allocator)
        if !numbersInto(call, 3, "levels", levels[:]) { levels = held(call, 3, "levels", ui_audio.MixerLevels, true) }
        value: f32 = f32(place(call, 2, "value", f64))
        call.results[0] = ui_audio.UiMixerFader(call.ctx, name(call), &value, levels, real(call, 4, "default_db"), argument(call, 5, "size", ui.Size), argument(call, 6, "disabled", bool))
        placeSetReal(call, 2, "value", value)
    }},
    {family = "audio", name = "UiMeter", named = true, template = "%s", field = "f32", signature = type_of(ui_audio.UiMeter), defaults = {"-ui.INFINITE", "0", "1", "{}", "false"}, run = proc(call: ^Call) {
        ui_audio.UiMeter(call.ctx, name(call), real(call, 2, "level"), real(call, 3, "peak", -ui.INFINITE), real(call, 4, "minimum"), real(call, 5, "maximum", 1), argument(call, 6, "size", ui.Size), argument(call, 7, "horizontal", bool))
    }},
    {family = "audio", name = "UiValueBar", named = true, template = "&%s", field = "f32", signature = type_of(ui_audio.UiValueBar), defaults = {"{}", "{}", "false"}, run = proc(call: ^Call) {
        value: f32 = f32(place(call, 2, "value", f64))
        spec: ui_audio.ValueBarSpec
        lent: [dynamic]Lent = make([dynamic]Lent, context.temp_allocator)
        lend(call, 3, "spec", spec, &lent)
        call.results[0] = ui_audio.UiValueBar(call.ctx, name(call), &value, spec, argument(call, 4, "size", ui.Size), argument(call, 5, "disabled", bool))
        placeSetReal(call, 2, "value", value)
    }},
    {family = "audio", name = "UiRangeSlider", named = true, template = "&%s[0], &%s[1], 0, 1", field = "[2]f32", signature = type_of(ui_audio.UiRangeSlider), defaults = {"0", "1", "{}", "\"%.2f\"", "false"}, run = proc(call: ^Call) {
        low, high: f32 = f32(place(call, 2, "low", f64)), f32(place(call, 3, "high", f64))
        call.results[0] = ui_audio.UiRangeSlider(call.ctx, name(call), &low, &high, real(call, 4, "minimum"), real(call, 5, "maximum", 1), argument(call, 6, "size", ui.Size), argument(call, 7, "format", string, "%.2f"), argument(call, 8, "disabled", bool))
        placeSetReal(call, 2, "low", low)
        placeSetReal(call, 3, "high", high)
    }},
    {family = "audio", name = "UiXYPad", named = true, template = "&%s[0], &%s[1]", field = "[2]f32", signature = type_of(ui_audio.UiXYPad), defaults = {"{0.5, 0.5}", "nil", "{}", "false"}, run = proc(call: ^Call) {
        x, y: f32 = f32(place(call, 2, "x", f64)), f32(place(call, 3, "y", f64))
        ghost: ^[2]f32 = new([2]f32, context.temp_allocator)           // read when the frame is drawn
        if !numbersInto(call, 5, "ghost", ghost[:]) { ghost = nil }
        call.results[0] = ui_audio.UiXYPad(call.ctx, name(call), &x, &y, argument(call, 4, "default", ui.Vec2, ui.Vec2{0.5, 0.5}), ghost, argument(call, 6, "size", ui.Size), argument(call, 7, "disabled", bool))
        placeSetReal(call, 2, "x", x)
        placeSetReal(call, 3, "y", y)
    }},
    {family = "audio", name = "UiWheel", named = true, template = "&%s", field = "f32", signature = type_of(ui_audio.UiWheel), defaults = {"-1", "1", "0", "true", "{}", "false"}, run = proc(call: ^Call) {
        value: f32 = f32(place(call, 2, "value", f64))
        call.results[0] = ui_audio.UiWheel(call.ctx, name(call), &value, real(call, 3, "minimum", -1), real(call, 4, "maximum", 1), real(call, 5, "rest"), argument(call, 6, "spring", bool, true), argument(call, 7, "size", ui.Size), argument(call, 8, "disabled", bool))
        placeSetReal(call, 2, "value", value)
    }},
    {family = "audio", name = "UiPresetSelector", named = true, template = "%s_options, &%s", field = "int", more = {{"_options", "[]string"}}, signature = type_of(ui_audio.UiPresetSelector), defaults = {"{}", "true", "false"}, run = proc(call: ^Call) {
        selected: int = int(place(call, 3, "selected", f64))
        call.results[0] = ui_audio.UiPresetSelector(call.ctx, name(call), argumentTexts(call, 2, "options"), &selected, argument(call, 4, "size", ui.Size), argument(call, 5, "wrap", bool, true), argument(call, 6, "disabled", bool))
        placeSet(call, 3, "selected", f64(selected))
    }},
    {family = "audio", name = "UiScalePicker", named = true, template = "&%s, &%s_mask", field = "int", more = {{"_mask", "u16"}}, signature = type_of(ui_audio.UiScalePicker), defaults = {"{}", "false"}, run = proc(call: ^Call) {
        root: int = int(place(call, 2, "root", f64))
        mask: u16 = u16(place(call, 3, "mask", f64))
        call.results[0] = ui_audio.UiScalePicker(call.ctx, name(call), &root, &mask, argument(call, 4, "size", ui.Size), argument(call, 5, "disabled", bool))
        placeSet(call, 2, "root", f64(root))
        placeSet(call, 3, "mask", f64(mask))
    }},
    {
        family = "audio", name = "UiKeyboard", named = true, template = "48, 72", field = "int", result = true, results = "%s, %s_released", more = {{"_released", "int"}},
        signature = type_of(ui_audio.UiKeyboard), defaults = {"nil", "-1", "{}", "false", "nil"}, run = proc(call: ^Call) {
            first: int = clamp(whole(call, 2, "first"), 0, 127)
            last: int = clamp(whole(call, 3, "last"), first, 127)
            lit: [128]bool
            lit_path, has_lit := argumentPath(call, 4, "lit")
            if has_lit { for &key, i in lit { key, _ = call.interpreter.state[elementPath(lit_path, i)].(bool) } }
            velocity: f32
            has_velocity: bool = ArgumentFind(call.node.call, 8, "velocity") != nil
            if has_velocity { velocity = f32(place(call, 8, "velocity", f64)) }
            // the keys that are lit are read when the frame is drawn
            pressed, released := ui_audio.UiKeyboard(call.ctx, name(call), first, last, new_clone(lit, context.temp_allocator) if has_lit else nil, whole(call, 5, "root", -1), argument(call, 6, "size", ui.Size), argument(call, 7, "disabled", bool), &velocity if has_velocity else nil)
            call.results = {f64(pressed), f64(released)}
            if has_velocity { placeSetReal(call, 8, "velocity", velocity) }
        },
    },
    {family = "audio", name = "UiStepGrid", named = true, template = "%s[:], 4, 8", field = "[32]f32", signature = type_of(ui_audio.UiStepGrid), defaults = {"-1", "4", "1", "{}", "false", "nil"}, ignored = {"details"}, run = proc(call: ^Call) {
        rows, steps: int = max(whole(call, 3, "rows"), 0), max(whole(call, 4, "steps"), 0)
        path, _ := argumentPath(call, 2, "cells")
        list, _ := call.interpreter.state[path].(SampleList)
        if rows > 128 || steps > 1024 || list.count < rows * steps {
            // the widget would stop the program
            problemSay(call.interpreter, "UiStepGrid has fewer cells than rows * steps")
            return
        }
        cells: []f32 = make([]f32, list.count, context.temp_allocator)
        numbersInto(call, 2, "cells", cells)
        changed: bool = ui_audio.UiStepGrid(call.ctx, name(call), cells, rows, steps, whole(call, 5, "playhead", -1), whole(call, 6, "beat", 4), real(call, 7, "on_value", 1), argument(call, 8, "size", ui.Size), argument(call, 9, "disabled", bool))
        call.results[0] = changed
        if changed { numbersBack(call, 2, "cells", cells) }
    }},
    {family = "audio", name = "UiFreqGraph", named = true, template = "&%s, &%s_view", field = "ui_audio.FreqGraph", more = {{"_view", "ui_audio.FreqGraphView"}}, signature = type_of(ui_audio.UiFreqGraph), defaults = {"{}"}, run = proc(call: ^Call) {
        graph: ^ui_audio.FreqGraph = held(call, 2, "graph", ui_audio.FreqGraph)
        view: ^ui_audio.FreqGraphView = held(call, 3, "view", ui_audio.FreqGraphView)
        if graph != nil && view != nil { call.results[0] = ui_audio.UiFreqGraph(call.ctx, name(call), graph, view, argument(call, 4, "size", ui.Size)) }
    }},
    {family = "audio", name = "UiWaveform", named = true, template = "&%s, &%s_view", field = "ui_audio.Waveform", more = {{"_view", "ui_audio.WaveformView"}}, signature = type_of(ui_audio.UiWaveform), defaults = {"{}"}, run = proc(call: ^Call) {
        wave: ^ui_audio.Waveform = held(call, 2, "wave", ui_audio.Waveform)
        view: ^ui_audio.WaveformView = held(call, 3, "view", ui_audio.WaveformView)
        if wave != nil && view != nil { call.results[0] = ui_audio.UiWaveform(call.ctx, name(call), wave, view, argument(call, 4, "size", ui.Size)) }
    }},
    {family = "audio", name = "UiPianoRoll", named = true, template = "&%s, &%s_view", field = "ui_audio.PianoRoll", more = {{"_view", "ui_audio.PianoRollView"}}, signature = type_of(ui_audio.UiPianoRoll), defaults = {"{}"}, run = proc(call: ^Call) {
        roll: ^ui_audio.PianoRoll = held(call, 2, "roll", ui_audio.PianoRoll)
        view: ^ui_audio.PianoRollView = held(call, 3, "view", ui_audio.PianoRollView)
        if roll != nil && view != nil { call.results[0] = ui_audio.UiPianoRoll(call.ctx, name(call), roll, view, argument(call, 4, "size", ui.Size)) }
    }},
    {family = "audio", name = "UiModMatrix", named = true, template = "&%s", field = "ui_audio.ModMatrix", signature = type_of(ui_audio.UiModMatrix), defaults = {"{}", "false"}, run = proc(call: ^Call) {
        mm: ^ui_audio.ModMatrix = held(call, 2, "mm", ui_audio.ModMatrix)
        if mm != nil { call.results[0] = ui_audio.UiModMatrix(call.ctx, name(call), mm, argument(call, 3, "size", ui.Size), argument(call, 4, "disabled", bool)) }
    }},
    {family = "audio", name = "UiDeviceCard", container = true, named = true, template = "{title = \"Device\"}", signature = type_of(ui_audio.UiDeviceCard), defaults = {"{}"}, run = proc(call: ^Call) {
        card: ui_audio.DeviceCard
        lent: [dynamic]Lent = make([dynamic]Lent, context.temp_allocator)
        lend(call, 2, "card", card, &lent)
        // folded in the state: unfolded for what is shown in it, the value stays
        forced: bool = card.folded != nil && card.folded^ && forcedGives(call.interpreter, call.index)
        if forced { card.folded = new_clone(false, context.temp_allocator) }
        if ui_audio.UiDeviceCard(call.ctx, name(call), card, argument(call, 3, "size", ui.Size)) {
            if !forced { openedNote(call) }
            lendBack(call, lent[:])         // before the children: they read what the header changed
            inside(call)
        }
        lendBack(call, lent[:])
    }},
    {family = "audio", name = "UiDeviceSection", container = true, named = true, template = "\"Section\"", signature = type_of(ui_audio.UiDeviceSection), defaults = {"\"\"", "true", "{}"}, run = proc(call: ^Call) {
        if ui_audio.UiDeviceSection(call.ctx, name(call), argument(call, 2, "title", string), argument(call, 3, "rule", bool, true), argument(call, 4, "size", ui.Size)) { inside(call) }
    }},
    {
        family = "audio", name = "UiTrackHeader", named = true, template = "{name = \"Track\", kind = \"Audio\", mute = &%s_mute, solo = &%s_solo, volume = &%s}", field = "f32", more = {{"_mute", "bool"}, {"_solo", "bool"}},
        signature = type_of(ui_audio.UiTrackHeader), defaults = {"{}"}, run = proc(call: ^Call) {
            header: ui_audio.TrackHeader
            lent: [dynamic]Lent = make([dynamic]Lent, context.temp_allocator)
            lend(call, 2, "header", header, &lent)
            call.results[0] = ui_audio.UiTrackHeader(call.ctx, name(call), header, argument(call, 3, "size", ui.Size))
            lendBack(call, lent[:])
        },
    },
    {family = "chart", name = "UiChart", named = true, template = "&%s_view, %s", field = "[]ui_chart.ChartSeries", more = {{"_view", "ui_chart.ChartView"}}, signature = type_of(ui_chart.UiChart), defaults = {".LINE", "nil", "{}"}, run = proc(call: ^Call) {
        view: ^ui_chart.ChartView = held(call, 2, "view", ui_chart.ChartView)
        series: ^[]ui_chart.ChartSeries = held(call, 3, "series", []ui_chart.ChartSeries)
        if view == nil || series == nil { return }
        hit, picked := ui_chart.UiChart(call.ctx, name(call), view, series^, argument(call, 4, "kind", ui_chart.ChartKind), argumentTexts(call, 5, "x_labels"), argument(call, 6, "size", ui.Size))
        call.native = new_clone(hit, context.temp_allocator)^
        call.results[1] = picked
    }},
    {family = "color", name = "UiColorPicker", named = true, template = "&%s", field = "[3]f32", signature = type_of(ui_color.UiColorPicker), defaults = {"nil", "0"}, run = proc(call: ^Call) {
        color: [3]f32
        if !numbersInto(call, 2, "color", color[:]) { problemSay(call.interpreter, "UiColorPicker needs a [3]f32") }
        alpha: f32
        has_alpha: bool = ArgumentFind(call.node.call, 3, "alpha") != nil
        if has_alpha { alpha = f32(place(call, 3, "alpha", f64)) }
        changed: bool = ui_color.UiColorPicker(call.ctx, name(call), &color, &alpha if has_alpha else nil, real(call, 4, "size"))
        call.results[0] = changed
        if !changed { return }
        numbersBack(call, 2, "color", color[:])
        if has_alpha { placeSetReal(call, 3, "alpha", alpha) }
    }},
    {family = "date", name = "UiDateField", named = true, template = "&%s", field = "ui_date.Date", signature = type_of(ui_date.UiDateField), defaults = {"{}", "false"}, run = proc(call: ^Call) {
        date: ^ui_date.Date = held(call, 2, "date", ui_date.Date)
        if date != nil { call.results[0] = ui_date.UiDateField(call.ctx, name(call), date, argument(call, 3, "size", ui.Size), argument(call, 4, "disabled", bool)) }
    }},
    {family = "date", name = "UiTimeField", named = true, template = "&%s", field = "int", signature = type_of(ui_date.UiTimeField), defaults = {"30", "{}", "false"}, run = proc(call: ^Call) {
        minutes: int = int(place(call, 2, "minutes", f64))
        call.results[0] = ui_date.UiTimeField(call.ctx, name(call), &minutes, whole(call, 3, "step", 30), argument(call, 4, "size", ui.Size), argument(call, 5, "disabled", bool))
        placeSet(call, 2, "minutes", f64(minutes))
    }},
    {
        // what is in a panel is a proc of the program; the canvas shows which one it is
        family = "dock", name = "UiDock", named = true, template = "&%s, %s_content, size = {ui.Grow(), ui.Fixed(240)}", field = "ui_dock.Dock", more = {{"_content", "ui_dock.DockContentProc"}},
        signature = type_of(ui_dock.UiDock), defaults = {"nil", "{}"}, ignored = {"content", "user"}, run = proc(call: ^Call) {
            dock: ^ui_dock.Dock = held(call, 2, "dock", ui_dock.Dock)
            if dock != nil { ui_dock.UiDock(call.ctx, name(call), dock, sampleDockContent, nil, argument(call, 5, "size", ui.Size)) }
        },
    },
    {
        family = "graph", name = "UiGraphCanvas", named = true, template = "&%s, &%s_view, {ui.Grow(), ui.Fixed(240)}", field = "ui_graph.Graph", more = {{"_view", "ui_graph.GraphView"}},
        signature = type_of(ui_graph.UiGraphCanvas), defaults = {"{}", "nil", "nil"}, ignored = {"content", "user"}, run = proc(call: ^Call) {
            graph: ^ui_graph.Graph = held(call, 2, "graph", ui_graph.Graph)
            view: ^ui_graph.GraphView = held(call, 3, "view", ui_graph.GraphView)
            if graph != nil && view != nil { ui_graph.UiGraphCanvas(call.ctx, name(call), graph, view, argument(call, 4, "size", ui.Size)) }
        },
    },
    {family = "graph", name = "UiGraphMinimap", named = true, template = "&%s, &%s_view", field = "ui_graph.Graph", more = {{"_view", "ui_graph.GraphView"}}, signature = type_of(ui_graph.UiGraphMinimap), defaults = {"{}"}, run = proc(call: ^Call) {
        graph: ^ui_graph.Graph = held(call, 2, "graph", ui_graph.Graph)
        view: ^ui_graph.GraphView = held(call, 3, "view", ui_graph.GraphView)
        if graph != nil && view != nil { ui_graph.UiGraphMinimap(call.ctx, name(call), graph, view, argument(call, 4, "size", ui.Size)) }
    }},
    {family = "graph", name = "UiGraphHistory", named = true, template = "&%s, &%s_graph", field = "ui_graph.GraphHistory", more = {{"_graph", "ui_graph.Graph"}}, signature = type_of(ui_graph.UiGraphHistory), defaults = {"8", "{}"}, run = proc(call: ^Call) {
        history: ^ui_graph.GraphHistory = held(call, 2, "history", ui_graph.GraphHistory)
        graph: ^ui_graph.Graph = held(call, 3, "graph", ui_graph.Graph)
        if history != nil && graph != nil { call.results[0] = ui_graph.UiGraphHistory(call.ctx, name(call), history, graph, whole(call, 4, "visible_rows", 8), argument(call, 5, "size", ui.Size)) }
    }},
    {family = "inspect", name = "UiInspector", named = true, template = "{ui.Grow(), ui.Fixed(300)}", signature = type_of(ui_inspect.UiInspector), defaults = {"{}"}, run = proc(call: ^Call) {
        ui_inspect.UiInspector(call.ctx, name(call), argument(call, 2, "size", ui.Size))
    }},
    {
        family = "picker", name = "UiPicker", named = true, template = "&%s_open, %s, %s_query[:], &%s_query_length, %s_matches[:]", field = "[]ui_picker.PickerItem", result = true, results = "%s_chosen",
        more = {{"_open", "bool"}, {"_query", "[64]u8"}, {"_query_length", "int"}, {"_matches", "[32]int"}, {"_chosen", "int"}}, signature = type_of(ui_picker.UiPicker), defaults = {"{}", "0"}, run = proc(call: ^Call) {
            items: ^[]ui_picker.PickerItem = held(call, 3, "items", []ui_picker.PickerItem)
            text: ^SampleText = textHeld(call, 4, "query")
            matches, _ := argumentPath(call, 6, "matches")
            list, is_list := call.interpreter.state[matches].(SampleList)
            if !is_list { problemSay(call.interpreter, matches if matches != "" else "matches") }
            if items == nil || text == nil || !is_list { return }
            // where the button is that it opens under is known to the program only
            anchor: ui.Rect
            if expression := ArgumentFind(call.node.call, 7, "anchor"); expression != nil { if _, is_literal := expression.derived_expr.(^ast.Comp_Lit); is_literal { anchor = argument(call, 7, "anchor", ui.Rect) } }
            window: WindowShown = windowBegin(call)
            call.results[0] = f64(ui_picker.UiPicker(call.ctx, name(call), &window.open, items^, text.bytes[:], &text.length, make([]int, list.count, context.temp_allocator), anchor, real(call, 8, "width")))
            placeSet(call, 5, "query_length", f64(text.length))
            windowEnd(call, &window)
        },
    },
    {
        family = "picker", name = "UiConfirm", named = true, template = "&%s, \"Are you sure?\", {\"OK\", \"Cancel\"}", field = "bool", result = true, results = "%s_clicked", more = {{"_clicked", "int"}},
        signature = type_of(ui_picker.UiConfirm), defaults = {"380", "-1", ".NONE", "nil", "{}"}, run = proc(call: ^Call) {
            window: WindowShown = windowBegin(call)
            call.results[0] = f64(ui_picker.UiConfirm(call.ctx, name(call), &window.open, argument(call, 3, "message", string), argumentTexts(call, 4, "buttons"), real(call, 5, "width", 380), whole(call, 6, "danger", -1), argument(call, 7, "icon", ui.Icon), argumentIcons(call, 8, "icons"), argumentImage(call, 9, "image")))
            windowEnd(call, &window)
        },
    },
    {
        family = "picker", name = "UiAboutDialog", named = true, template = "&%s, {name = \"Program\", version = \"1.0\", description = \"What it does.\"}", field = "bool",
        signature = type_of(ui_picker.UiAboutDialog), defaults = {"380"}, run = proc(call: ^Call) {
            window: WindowShown = windowBegin(call)
            info: ui_picker.AboutInfo
            lent: [dynamic]Lent = make([dynamic]Lent, context.temp_allocator)
            lend(call, 3, "info", info, &lent)
            ui_picker.UiAboutDialog(call.ctx, name(call), &window.open, info, real(call, 4, "width", 380))
            windowEnd(call, &window)
        },
    },
    {
        family = "picker", name = "UiWelcome", named = true, template = "&%s, {headline = \"Program\", tagline = \"Pick up where you left off.\", actions = {\"New\", \"Open...\"}, recent = %s_recent_files}", field = "bool", result = true,
        results = "%s_action, %s_recent", more = {{"_recent_files", "[]string"}, {"_action", "int"}, {"_recent", "int"}}, signature = type_of(ui_picker.UiWelcome), defaults = {"460", "nil"}, run = proc(call: ^Call) {
            window: WindowShown = windowBegin(call)
            info: ui_picker.WelcomeInfo
            lent: [dynamic]Lent = make([dynamic]Lent, context.temp_allocator)
            lend(call, 3, "info", info, &lent)
            action, recent := ui_picker.UiWelcome(call.ctx, name(call), &window.open, info, real(call, 4, "width", 460), argumentIcons(call, 5, "icons"))
            call.results = {f64(action), f64(recent)}
            windowEnd(call, &window)
        },
    },
    {
        family = "picker", name = "UiProgressDialog", named = true, template = "&%s, \"Writing the file...\", %s_fraction", field = "bool", result = true, results = "%s_cancelled", more = {{"_fraction", "f32"}, {"_cancelled", "bool"}},
        signature = type_of(ui_picker.UiProgressDialog), defaults = {"\"Cancel\"", "380", ".NONE"}, run = proc(call: ^Call) {
            window: WindowShown = windowBegin(call)
            call.results[0] = ui_picker.UiProgressDialog(call.ctx, name(call), &window.open, argument(call, 3, "message", string), real(call, 4, "fraction"), argument(call, 5, "cancel_label", string, "Cancel"), real(call, 6, "width", 380), argument(call, 7, "cancel_icon", ui.Icon))
            windowEnd(call, &window)
        },
    },
    {
        family = "picker", name = "UiPreferences", container = true, named = true, template = "&%s, {\"General\", \"Audio\"}, &%s_page", field = "bool", more = {{"_page", "int"}},
        signature = type_of(ui_picker.UiPreferences), defaults = {"{}"}, run = proc(call: ^Call) {
            window: WindowShown = windowBegin(call)
            page: int = int(place(call, 4, "selected", f64))
            {
                // the end of it, at the end of this block, closes the window too
                if ui_picker.UiPreferences(call.ctx, name(call), &window.open, argumentTexts(call, 3, "categories"), &page, argument(call, 5, "size", ui.Size)) {
                    placeSet(call, 4, "selected", f64(page))            // before the children: the page is one of their conditions
                    if !window.forced { openedNote(call) }
                    inside(call)
                }
            }
            windowEnd(call, &window)
        },
    },
    {
        family = "picker", name = "UiWhatsNew", named = true, template = "&%s, %s_releases, 1", field = "bool", more = {{"_releases", "[]ui_picker.Release"}},
        signature = type_of(ui_picker.UiWhatsNew), defaults = {"0", "480", "360"}, run = proc(call: ^Call) {
            releases: ^[]ui_picker.Release = held(call, 3, "releases", []ui_picker.Release)
            if releases == nil { return }
            window: WindowShown = windowBegin(call)
            ui_picker.UiWhatsNew(call.ctx, name(call), &window.open, releases^, whole(call, 4, "unseen"), real(call, 5, "width", 480), real(call, 6, "height", 360))
            windowEnd(call, &window)
        },
    },
    {family = "rich", name = "UiMarkdown", named = true, name_at = 2, template = "\"# Title\\n\\nSome **bold** words\", \"markdown\"", signature = type_of(ui_rich.UiMarkdown), defaults = {"\"markdown\""}, run = proc(call: ^Call) {
        address, clicked := ui_rich.UiMarkdown(call.ctx, argument(call, 1, "source", string), argument(call, 2, "name", string, "markdown"))
        call.results = {address, clicked}
    }},
    {family = "rich", name = "UiRichText", named = true, template = "\"Some **bold** words\"", signature = type_of(ui_rich.UiRichText), defaults = {"1", "0"}, run = proc(call: ^Call) {
        address, clicked := ui_rich.UiRichText(call.ctx, name(call), argument(call, 2, "source", string), real(call, 3, "scale", 1), real(call, 4, "max_width"))
        call.results = {address, clicked}
    }},
    {
        // the keys are the program's: which one went down and what it is called are fields it fills, the canvas has names of its own
        family = "shortcut", name = "UiShortcutEditor", named = true, template = "%s[:], %s_pressed, %s_key_name, %s_filter[:], &%s_filter_length", field = "[]ui_shortcut.ShortcutCommand", result = true, results = "%s_changed, %s_listening",
        more = {{"_pressed", "ui.Chord"}, {"_key_name", "proc(key: u16) -> string"}, {"_filter", "[64]u8"}, {"_filter_length", "int"}, {"_changed", "int"}, {"_listening", "bool"}},
        signature = type_of(ui_shortcut.UiShortcutEditor), defaults = {"{}"}, ignored = {"pressed", "key_name"}, run = proc(call: ^Call) {
            commands: ^[]ui_shortcut.ShortcutCommand = held(call, 2, "commands", []ui_shortcut.ShortcutCommand)
            text: ^SampleText = textHeld(call, 5, "filter")
            if commands == nil || text == nil { return }
            changed, listening := ui_shortcut.UiShortcutEditor(call.ctx, name(call), commands^, {}, sampleKeyName, text.bytes[:], &text.length, argument(call, 7, "size", ui.Size))
            call.results = {f64(changed), listening}
            placeSet(call, 6, "filter_length", f64(text.length))
        },
    },
    {family = "terminal", name = "UiAnsiText", name_at = -1, template = "\"\\x1b[32mgreen\\x1b[0m and plain\"", signature = type_of(ui_terminal.UiAnsiText), defaults = {"nil", "{}"}, ignored = {"palette", "start"}, run = proc(call: ^Call) {
        ui_terminal.UiAnsiText(call.ctx, argument(call, 1, "text", string))
    }},
    {family = "terminal", name = "UiAnsiScreen", named = true, name_at = 3, template = "&%s, false, \"screen\"", field = "ui_terminal.AnsiScreen", signature = type_of(ui_terminal.UiAnsiScreen), defaults = {"true", "\"ansi screen\""}, run = proc(call: ^Call) {
        screen: ^ui_terminal.AnsiScreen = held(call, 1, "screen", ui_terminal.AnsiScreen)
        if screen != nil { ui_terminal.UiAnsiScreen(call.ctx, screen, argument(call, 2, "cursor", bool, true), argument(call, 3, "name", string, "ansi screen")) }
    }},
    {family = "text", name = "UiTextArea", named = true, template = "%s[:], &%s_length", field = "[1024]u8", more = {{"_length", "int"}}, signature = type_of(ui_text.UiTextArea), defaults = {"{}", "true", "false", "nil", "nil", "false"}, ignored = {"highlight", "highlight_user"}, run = proc(call: ^Call) {
        path, ok := argumentPath(call, 2, "buffer")
        text, is_text := call.interpreter.state[path].(^SampleText)
        if !ok || !is_text {
            problemSay(call.interpreter, path if path != "" else "buffer")
            return
        }
        call.results[0] = ui_text.UiTextArea(call.ctx, name(call), text.bytes[:], &text.length, argument(call, 4, "size", ui.Size), argument(call, 5, "wrap", bool, true), argument(call, 6, "disabled", bool), read_only = argument(call, 9, "read_only", bool))
        placeSet(call, 3, "length", f64(text.length))
    }},
    {family = "timeline", name = "UiTimeline", named = true, template = "&%s, &%s_view", field = "ui_timeline.Timeline", more = {{"_view", "ui_timeline.TimelineView"}}, signature = type_of(ui_timeline.UiTimeline), defaults = {"{}"}, run = proc(call: ^Call) {
        timeline: ^ui_timeline.Timeline = held(call, 2, "timeline", ui_timeline.Timeline)
        view: ^ui_timeline.TimelineView = held(call, 3, "view", ui_timeline.TimelineView)
        if timeline != nil && view != nil { call.results[0] = ui_timeline.UiTimeline(call.ctx, name(call), timeline, view, argument(call, 4, "size", ui.Size)) }
    }},
    {family = "tree", name = "UiTree", named = true, template = "&%s, &%s_view", field = "ui_tree.Tree", more = {{"_view", "ui_tree.TreeView"}}, signature = type_of(ui_tree.UiTree), defaults = {"{}", "0"}, run = proc(call: ^Call) {
        tree: ^ui_tree.Tree = held(call, 2, "tree", ui_tree.Tree)
        view: ^ui_tree.TreeView = held(call, 3, "view", ui_tree.TreeView)
        if tree != nil && view != nil { ui_tree.UiTree(call.ctx, name(call), tree, view, argument(call, 4, "size", ui.Size), real(call, 5, "row_height")) }
    }},
}

// ------------------------------------------------------------------------------------------------------------------------
// Sample values of the types of the families

// A value of a type of the library, on the heap with all it points to: a widget may keep a pointer into it until the frame is drawn
Native :: struct {
    value: any,
    arena: mem.Dynamic_Arena,
}

@(private)
NativeEntry :: struct {
    family: string,
    name: string,
    type: typeid,
    list: bool,                     // the field is a slice or an array of it
    fill: proc(value: rawptr),      // the value is zero before; what it allocates lives as long as it
}

@(private)
NATIVES := [?]NativeEntry{
    {"audio", "MixerLevels", ui_audio.MixerLevels, false, proc(value: rawptr) { (cast(^ui_audio.MixerLevels)value)^ = {-12, -14, -8, -10} }},
    {"audio", "FreqGraph", ui_audio.FreqGraph, false, proc(value: rawptr) {
        graph: ^ui_audio.FreqGraph = cast(^ui_audio.FreqGraph)value
        ui_audio.FreqGraphInit(graph, make([]ui_audio.FreqBand, 8))
        ui_audio.FreqGraphAdd(graph, .LOW_SHELF, 120, 4)
        ui_audio.FreqGraphAdd(graph, .BELL, 1200, -6, 1.4)
    }},
    {"audio", "FreqGraphView", ui_audio.FreqGraphView, false, nil},
    {"audio", "Waveform", ui_audio.Waveform, false, proc(value: rawptr) {
        samples: []f32 = make([]f32, 4800)
        for &sample, i in samples { sample = math.sin(f32(i) * 0.06) * (1 - f32(i) / f32(len(samples))) }
        ui_audio.WaveformInit(cast(^ui_audio.Waveform)value, samples, 48000, make([]ui_audio.WaveMarker, 8))
    }},
    {"audio", "WaveformView", ui_audio.WaveformView, false, nil},
    {"audio", "PianoRoll", ui_audio.PianoRoll, false, proc(value: rawptr) {
        roll: ^ui_audio.PianoRoll = cast(^ui_audio.PianoRoll)value
        ui_audio.PianoRollInit(roll, make([]ui_audio.PianoNote, 64))
        for pitch, i in ([]int{60, 64, 67, 72}) { ui_audio.PianoRollAdd(roll, f64(i), 1, pitch) }
    }},
    {"audio", "PianoRollView", ui_audio.PianoRollView, false, nil},
    {"audio", "ModMatrix", ui_audio.ModMatrix, false, proc(value: rawptr) {
        matrix_value: ^ui_audio.ModMatrix = cast(^ui_audio.ModMatrix)value
        matrix_value^ = {sources = make([]string, 2), targets = make([]string, 3), amounts = make([]f32, 6)}
        copy(matrix_value.sources, []string{"LFO", "Envelope"})
        copy(matrix_value.targets, []string{"Pitch", "Cutoff", "Level"})
        copy(matrix_value.amounts, []f32{0.3, 0, 0, 0, 0.8, -0.4})
    }},
    {"chart", "ChartSeries", []ui_chart.ChartSeries, true, proc(value: rawptr) {
        series: []ui_chart.ChartSeries = make([]ui_chart.ChartSeries, 2)
        for &one, s in series {
            one = {name = "Series 1" if s == 0 else "Series 2", points = make([]ui_chart.ChartPoint, 6)}
            for &point, i in one.points { point = {f32(i), f32(12 + (i * 7 + s * 5) % 11)} }
        }
        (cast(^[]ui_chart.ChartSeries)value)^ = series
    }},
    {"chart", "ChartView", ui_chart.ChartView, false, proc(value: rawptr) { ui_chart.ChartViewInit(cast(^ui_chart.ChartView)value) }},
    {"chart", "ChartHit", ui_chart.ChartHit, false, proc(value: rawptr) { (cast(^ui_chart.ChartHit)value).series = ui_chart.CHART_NONE }},
    {"date", "Date", ui_date.Date, false, proc(value: rawptr) { (cast(^ui_date.Date)value)^ = {2026, 1, 15} }},
    {"dock", "Dock", ui_dock.Dock, false, proc(value: rawptr) {
        dock: ^ui_dock.Dock = cast(^ui_dock.Dock)value
        ui_dock.DockInit(dock)
        view, _ := ui_dock.DockPanelAdd(dock, "View")
        tools, _ := ui_dock.DockPanelAdd(dock, "Tools")
        ui_dock.DockPanelAdd(dock, "Output")
        ui_dock.DockPanelDock(dock, tools, ui_dock.DockLeafOf(dock, view), .LEFT)
    }},
    {"graph", "Graph", ui_graph.Graph, false, proc(value: rawptr) { sampleGraph(cast(^ui_graph.Graph)value) }},
    {"graph", "GraphView", ui_graph.GraphView, false, nil},
    {"graph", "GraphHistory", ui_graph.GraphHistory, false, proc(value: rawptr) {
        // of a graph like the one of the sample beside it
        graph: ^ui_graph.Graph = new(ui_graph.Graph)
        sampleGraph(graph)
        ui_graph.GraphHistoryInit(cast(^ui_graph.GraphHistory)value, make([]ui_graph.GraphState, 2), graph)
    }},
    {"picker", "PickerItem", []ui_picker.PickerItem, true, proc(value: rawptr) {
        items: []ui_picker.PickerItem = make([]ui_picker.PickerItem, 5)
        copy(items, []ui_picker.PickerItem{{"Cutoff", "Filter"}, {"Resonance", "Filter"}, {"Attack", "Envelope"}, {"Release", "Envelope"}, {"Gain", "Output"}})
        (cast(^[]ui_picker.PickerItem)value)^ = items
    }},
    {"picker", "Release", []ui_picker.Release, true, proc(value: rawptr) {
        releases: []ui_picker.Release = make([]ui_picker.Release, 2)
        copy(releases, []ui_picker.Release{{"1.1", "2026-02-01", "- Something **new**\n- Something faster"}, {"1.0", "2026-01-15", "The first one."}})
        (cast(^[]ui_picker.Release)value)^ = releases
    }},
    {"shortcut", "ShortcutCommand", []ui_shortcut.ShortcutCommand, true, proc(value: rawptr) {
        commands: []ui_shortcut.ShortcutCommand = make([]ui_shortcut.ShortcutCommand, 4)
        for label, i in ([]string{"New", "Open", "Save", "Undo"}) {
            chord: ui.Chord = {{.CTRL}, u16(label[0]) if label != "Undo" else 'Z'}
            commands[i] = {label, chord, chord}
        }
        (cast(^[]ui_shortcut.ShortcutCommand)value)^ = commands
    }},
    {"terminal", "AnsiScreen", ui_terminal.AnsiScreen, false, proc(value: rawptr) {
        screen: ^ui_terminal.AnsiScreen = cast(^ui_terminal.AnsiScreen)value
        screen^ = ui_terminal.AnsiScreenMake(make([]ui_terminal.AnsiCell, 40 * 6), 40, 6)
        words: string = "$ build\r\n\x1b[32mdone\x1b[0m in 2 s\r\n$ "
        ui_terminal.AnsiScreenWrite(screen, transmute([]u8)words)
    }},
    {"timeline", "Timeline", ui_timeline.Timeline, false, proc(value: rawptr) {
        timeline: ^ui_timeline.Timeline = cast(^ui_timeline.Timeline)value
        for track_name, i in ([]string{"Drums", "Bass"}) {
            track, _ := ui_timeline.TimelineTrackAdd(timeline, track_name)
            ui_timeline.TimelineClipAdd(timeline, track, f64(i) * 2, 4, "Clip")
        }
    }},
    {"timeline", "TimelineView", ui_timeline.TimelineView, false, nil},
    {"tree", "Tree", ui_tree.Tree, false, proc(value: rawptr) {
        tree: ^ui_tree.Tree = cast(^ui_tree.Tree)value
        folder, _ := ui_tree.TreeAdd(tree, {}, "Folder", branch = true)
        ui_tree.TreeAdd(tree, folder, "First")
        ui_tree.TreeAdd(tree, folder, "Second")
        ui_tree.TreeAdd(tree, {}, "Third")
        ui_tree.TreeExpand(tree, folder)
    }},
    {"tree", "TreeView", ui_tree.TreeView, false, proc(value: rawptr) { ui_tree.TreeViewInit(cast(^ui_tree.TreeView)value) }},
}

// The entry of a type as the source writes it ("ui_date.Date"), nil when it is none of a family
@(private)
nativeEntry :: proc(document: ^Document, type: ^ast.Expr, list: bool = false) -> ^NativeEntry {
    selector, is_selector := type.derived_expr.(^ast.Selector_Expr)
    if !is_selector { return nil }
    for &entry in NATIVES {
        if entry.list != list || entry.name != selector.field.name { continue }
        if alias, imported := familyAlias(document, entry.family); imported && alias == lastName(selector.expr) { return &entry }
    }
    return nil
}

// Gives a place of the state a sample of a type of the library, unless it has one
@(private)
nativeSample :: proc(interpreter: ^Interpreter, path: string, entry: ^NativeEntry) {
    if before, is_native := interpreter.state[path].(^Native); is_native && before.value.id == entry.type { return }
    native: ^Native = new(Native)
    mem.dynamic_arena_init(&native.arena)
    {
        context.allocator = mem.dynamic_arena_allocator(&native.arena)
        info: ^runtime.Type_Info = type_info_of(entry.type)
        data, error := mem.alloc(info.size, info.align)
        assert(error == nil, "no memory for a sample value")
        native.value = {data, entry.type}
        if entry.fill != nil { entry.fill(data) }
    }
    StateSet(interpreter, path, native)
}

@(private)
nativeFree :: proc(native: ^Native) {
    mem.dynamic_arena_destroy(&native.arena)
    free(native)
}

// A value of the library in the state, nil when that place has none of this type
StateNative :: proc(interpreter: ^Interpreter, path: string, $T: typeid) -> ^T {
    native, _ := interpreter.state[path].(^Native)
    return cast(^T)native.value.data if native != nil && native.value.id == T else nil
}

// A place of the state, also one inside of a value of the library ("due.year")
@(private)
stateValue :: proc(interpreter: ^Interpreter, path: string) -> Value {
    if value, found := interpreter.state[path]; found { return value }
    for i := len(path) - 1; i > 0; i -= 1 {
        if path[i] != '.' { continue }
        native, is_native := interpreter.state[path[:i]].(^Native)
        if !is_native { continue }
        at: any = native.value
        rest: string = path[i + 1:]
        for field in strings.split_iterator(&rest, ".") {
            if !reflect.is_struct(type_info_of(at.id)) { return nil }
            at = reflect.struct_field_value_by_name(at, field, true)
            if at.data == nil { return nil }
        }
        return nativeValue(at)
    }
    return nil
}

@(private)
sampleGraph :: proc(graph: ^ui_graph.Graph) {
    ui_graph.GraphInit(graph)
    source, _ := ui_graph.GraphNodeAdd(graph, "Source", {20, 30})
    effect, _ := ui_graph.GraphNodeAdd(graph, "Effect", {220, 90})
    output, _ := ui_graph.GraphNodeAdd(graph, "Output", {420, 30})
    from, _ := ui_graph.GraphPortAdd(graph, source, "out", .OUTPUT, 1)
    into, _ := ui_graph.GraphPortAdd(graph, effect, "in", .INPUT, 1)
    out, _ := ui_graph.GraphPortAdd(graph, effect, "out", .OUTPUT, 1)
    last, _ := ui_graph.GraphPortAdd(graph, output, "in", .INPUT, 1)
    ui_graph.GraphConnect(graph, from, into)
    ui_graph.GraphConnect(graph, out, last)
}

@(private)
sampleDockContent :: proc(ctx: ^ui.Context, dock: ^ui_dock.Dock, panel: int, user: rawptr) { ui.UiLabel(ctx, ui_dock.DockPanelName(dock, panel)) }

// What the sample shortcuts call their keys: the number of a key is its letter
@(private)
sampleKeyName :: proc(key: u16) -> string { return fmt.tprintf("%c", rune(key)) if key > ' ' && key < 127 else fmt.tprintf("Key %d", key) }

// ------------------------------------------------------------------------------------------------------------------------
// Windows: what is there only while a switch of the state is on, over everything else

@(private)
WindowShown :: struct {
    open: bool,
    forced: bool,                   // it is closed, and shown because it is selected, or something in it
    before: bool,
    first: int,                     // its first element
}

// The family of the windows that the program opens
@(private)
WINDOW_FAMILY :: "picker"

@(private)
isWindow :: proc(node: ^Node) -> bool {
    entry: ^Procedure = ProcedureOf(node)
    return entry != nil && entry.family == WINDOW_FAMILY
}

@(private)
windowBegin :: proc(call: ^Call) -> (window: WindowShown) {
    window.open = place(call, 2, "open", bool)
    if !window.open { window.forced = forcedGives(call.interpreter, call.index, itself = true) }
    window.open ||= window.forced
    window.before = window.open
    window.first = call.ctx.element_count
    return
}

// The dimmed screen behind a window is nobody's: what is under it is picked with the pointer as without the window. Nor is what the library leaves for a closed one.
@(private)
windowEnd :: proc(call: ^Call, window: ^WindowShown) {
    interpreter: ^Interpreter = call.interpreter
    elementsNote(interpreter, call.ctx, {interpreter.now, call.index})
    end: int = window.first + 1 if window.before else call.ctx.element_count
    for i in window.first ..< min(end, len(interpreter.element_nodes)) { interpreter.element_nodes[i], interpreter.element_owners[i] = {nil, NODE_NONE}, NODE_NONE }
    if window.open != window.before && !window.forced { placeSet(call, 2, "open", window.open) }
}

// ------------------------------------------------------------------------------------------------------------------------
// Arguments

// The bytes of a text field of the state. nil and a problem when the argument is none.
@(private)
textHeld :: proc(call: ^Call, position: int, name: string) -> ^SampleText {
    path, _ := argumentPath(call, position, name)
    text, is_text := call.interpreter.state[path].(^SampleText)
    if !is_text { problemSay(call.interpreter, path if path != "" else name) }
    return text
}

@(private)
real :: proc(call: ^Call, position: int, name: string, default: f32 = 0) -> f32 { return f32(argument(call, position, name, f64, f64(default))) }

@(private)
whole :: proc(call: ^Call, position: int, name: string, default: int = 0) -> int { return int(argument(call, position, name, f64, f64(default))) }

// Only a number that changed is written: the state keeps more digits than the widget
@(private)
placeSetReal :: proc(call: ^Call, position: int, name: string, value: f32) {
    path, ok := argumentPath(call, position, name)
    if !ok { return }
    if before, is_number := call.interpreter.state[path].(f64); !is_number || f32(before) != value { StateSet(call.interpreter, path, f64(value)) }
}

// The value of the library an argument points at. nil and a problem when it is none, only nil when it may be left out.
@(private)
held :: proc(call: ^Call, position: int, name: string, $T: typeid, optional: bool = false) -> ^T {
    if optional && ArgumentFind(call.node.call, position, name) == nil { return nil }
    path, _ := argumentPath(call, position, name)
    value: ^T = StateNative(call.interpreter, path, T)
    if value == nil { problemSay(call.interpreter, path if path != "" else name) }
    return value
}

// A list of numbers of the state ("color", "steps[:]"). False when the argument is not there or is none.
@(private)
numbersInto :: proc(call: ^Call, position: int, name: string, numbers: []f32) -> bool {
    path, ok := argumentPath(call, position, name)
    if !ok { return false }
    if _, is_list := call.interpreter.state[path].(SampleList); !is_list { return false }
    for &number, i in numbers {
        value, _ := call.interpreter.state[elementPath(path, i)].(f64)
        number = f32(value)
    }
    return true
}

@(private)
numbersBack :: proc(call: ^Call, position: int, name: string, numbers: []f32) {
    path, ok := argumentPath(call, position, name)
    if !ok { return }
    for number, i in numbers { StateSet(call.interpreter, elementPath(path, i), f64(number)) }
}

// A place of the state that a struct of arguments points at, for the time of the call: `on = &s.on`
@(private)
Lent :: struct {
    path: string,
    value: any,
}

// Fills a struct of arguments ({title = "EQ", on = &s.on}): texts and numbers of the state, pointers into it, and what a literal can say
@(private)
lend :: proc(call: ^Call, position: int, name: string, target: any, lent: ^[dynamic]Lent) {
    expression: ^ast.Expr = ArgumentFind(call.node.call, position, name)
    if expression == nil { return }
    literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
    if !is_literal {
        problemSay(call.interpreter, SpanText(call.interpreter.now, spanOf(expression.expr_base)))
        return
    }
    interpreter: ^Interpreter = call.interpreter
    for element in literal.elems {
        ok: bool
        pair, is_pair := element.derived_expr.(^ast.Field_Value)
        if is_pair {
            field: any = reflect.struct_field_value_by_name(target, lastName(pair.field), true)
            path, is_place := statePath(interpreter, pair.value)
            switch &value in field {
            case string: value, ok = evaluate(interpreter, pair.value).(string)
            case bool: value, ok = evaluate(interpreter, pair.value).(bool)
            case f32:
                number: f64
                number, ok = evaluate(interpreter, pair.value).(f64)
                value = f32(number)
            case ui.Image: value, ok = imageOf(call, pair.value)
            case []string:
                value = textsOf(call, pair.value, lastName(pair.field))
                ok = true
            case ^bool:
                truth: bool
                truth, ok = interpreter.state[path].(bool)
                if ok && is_place { value = new_clone(truth, context.temp_allocator); append(lent, Lent{path, value^}) }
            case ^f32:
                number: f64
                number, ok = interpreter.state[path].(f64)
                if ok && is_place { value = new_clone(f32(number), context.temp_allocator); append(lent, Lent{path, value^}) }
            case ^int:
                number: f64
                number, ok = interpreter.state[path].(f64)
                if ok && is_place { value = new_clone(int(number), context.temp_allocator); append(lent, Lent{path, value^}) }
            case: ok = field.data != nil && LiteralInto(field, pair.value)
            }
        }
        if !ok { problemSay(interpreter, SpanText(interpreter.now, spanOf(element.expr_base))) }
    }
}

@(private)
lendBack :: proc(call: ^Call, lent: []Lent) {
    for one in lent { StateSet(call.interpreter, one.path, nativeValue(one.value)) }
}

// ------------------------------------------------------------------------------------------------------------------------
// The source

@(private)
FAMILY_FOLDER :: "widgets/"

// The name a file has for a family it imports
@(private)
familyAlias :: proc(document: ^Document, family: string) -> (alias: string, imported: bool) {
    for statement in document.file.decls {
        declaration, is_import := statement.derived_stmt.(^ast.Import_Decl)
        if is_import && importIs(declaration, FAMILY_FOLDER, family) { return importName(declaration), true }
    }
    return
}

@(private)
importIs :: proc(declaration: ^ast.Import_Decl, folder: string, name: string) -> bool {
    path: string = strings.trim(declaration.relpath.text, "\"`")
    if !strings.has_suffix(path, name) { return false }
    path = path[:len(path) - len(name)]
    if !strings.has_suffix(path, folder) { return false }
    path = path[:len(path) - len(folder)]
    return path == "" || path[len(path) - 1] == '/' || path[len(path) - 1] == ':'
}

// Adds the import of a family when the file has none, beside the one of the library
FamilyImport :: proc(document: ^Document, history: ^History, family: string) -> StructureError {
    if family == "" { return .NONE }
    _, change, needed, found := libraryImport(document, libraryName(document), FAMILY_FOLDER, family, strings.concatenate({"ui_", family}, context.temp_allocator))
    if !found { return .NOT_POSSIBLE }
    if !needed { return .NONE }
    return .NONE if ChangesApply(document, history, {change}) else .SOURCE
}

// The imports that statements from another file need: they are known by the name a new import gets
@(private)
familiesOfText :: proc(document: ^Document, history: ^History, text: string) -> StructureError {
    seen: string
    for entry in FAMILY_PROCEDURES {
        if entry.family == seen { continue }
        seen = entry.family
        if !strings.contains(text, strings.concatenate({"ui_", entry.family, "."}, context.temp_allocator)) { continue }
        if error := FamilyImport(document, history, entry.family); error != .NONE { return error }
    }
    return .NONE
}

// A text of the table with the names this file has for the packages
@(private)
familyText :: proc(document: ^Document, text: string, family: string) -> string {
    if family == "" { return text }
    alias, _ := familyAlias(document, family)
    result, _ := strings.replace_all(text, strings.concatenate({"ui_", family, "."}, context.temp_allocator), strings.concatenate({alias, "."}, context.temp_allocator), context.temp_allocator)
    return result
}
