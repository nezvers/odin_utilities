package ui_audio

import ui "../.."
// The pieces of a device chain and a track list of an audio program, composed from the widgets of the library (nothing new is drawn by the style: a panel, buttons, a switch, a dropdown,
// value bars and a swatch, so a changed theme changes them too):
//
//   UiPresetSelector   a dropdown of names with an arrow before and after (previous / next, wrapping)
//   UiDeviceCard       a card with a header (on / off switch, title, preset selector, fold, close) and a body of sections divided by rules
//   UiDeviceSection    one section of the body: a rule before it, a small title, the controls under it
//   UiTrackHeader      a row of a track list: colour strip, fold, name and kind, M / S / R, volume, pan and input
//
//   card: ui.DeviceCard = {title = "Nota EQ-8", on = &on, folded = &folded, presets = names[:], preset = &preset}
//   if ui.UiDeviceCard(&ctx, "eq", card) {                               // false while folded; the end of the block closes the card
//       if ui.UiDeviceSection(&ctx, "Low", "Low", rule = false) { ui.UiKnob(...) }
//       if ui.UiDeviceSection(&ctx, "High", "High") { ui.UiKnob(...) }
//   }
//
// Everything the person changes is written through the pointers of the spec (nil leaves that part out); the procs return true in the frame something changed.
//
// Limits: a card does not reorder itself by dragging (the program puts cards in a row or a `UiScroll` and uses the drag and drop of the library if it wants that); the header has no
// rename field; a track header has a fixed set of parts (a program that needs more composes its own row from the same widgets), no meter and no group indentation.

// A dropdown of presets with the arrows. `wrap`: the arrow past the last goes to the first.
UiPresetSelector :: proc(ctx: ^ui.Context, name: string, options: []string, selected: ^int, size: ui.Size = {}, wrap: bool = true, disabled: bool = false) -> (changed: bool) {
    if len(options) == 0 { return false }
    ui.ElementOpen(ctx, {id = ui.UiId(ctx, name), layout = {size = {size.width if size.width != {} else ui.Fit(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 2, align = {y = .CENTER}}})
    defer ui.ElementClose(ctx)
    step: int = 0
    if ui.UiButton(ctx, "##prev", disabled = disabled, icon = .CHEVRON_LEFT) { step = -1 }
    if ui.UiDropdown(ctx, "##list", options, selected, {ui.Grow(), {}}, disabled) { changed = true }
    if ui.UiButton(ctx, "##next", disabled = disabled, icon = .CHEVRON_RIGHT) { step = 1 }
    if step != 0 {
        moved: int = selected^ + step
        if wrap { moved = (moved + len(options)) % len(options) } else { moved = clamp(moved, 0, len(options) - 1) }
        if moved != selected^ {
            selected^ = moved
            changed = true
        }
    }
    return
}

DeviceCard :: struct {
    title: string,
    on: ^bool,                          // the switch in the header (nil: none)
    folded: ^bool,                      // the chevron that hides the body (nil: not foldable)
    close: ^bool,                       // the cross: set to true when it is pressed, the program removes the card (nil: none)
    presets: []string,                  // the preset selector (empty: none)
    preset: ^int,
    disabled: bool,
}

// The card. True when the body is shown (not folded): declare the sections inside of the block. The block closes the card.
@(deferred_in = UiDeviceCardEnd)
UiDeviceCard :: proc(ctx: ^ui.Context, name: string, card: DeviceCard, size: ui.Size = {}) -> bool {
    ui.ElementOpen(ctx, {
        id = ui.UiId(ctx, name),
        layout = {size = {size.width if size.width != {} else ui.Fit(), size.height if size.height != {} else ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(8), gap = 6},
        hit = {.BLOCKER},
        draw = {kind = .PANEL, name = ui.IdSplitName(name), font_size = ctx.style.metrics.font_size},
    })
    if header := ui.UiRow(ctx, {size = {ui.Grow(), ui.Fit()}, gap = 8, exact = true, align = {y = .CENTER}}); header {
        if card.on != nil { ui.UiSwitch(ctx, "##on", card.on, disabled = card.disabled) }
        ui.UiLabel(ctx, card.title)
        if len(card.presets) > 0 && card.preset != nil { UiPresetSelector(ctx, "##preset", card.presets, card.preset, {ui.Fixed(190), {}}, disabled = card.disabled) }
        ui.UiSpacer(ctx, {ui.Grow(), ui.Fixed(1)})
        if card.folded != nil {
            if ui.UiButton(ctx, "##fold", icon = .CHEVRON_RIGHT if card.folded^ else .CHEVRON_DOWN) { card.folded^ = !card.folded^ }
        }
        if card.close != nil {
            if ui.UiButton(ctx, "##close", icon = .CLOSE) { card.close^ = true }
        }
    }
    shown: bool = card.folded == nil || !card.folded^
    if shown {
        ui.UiSeparator(ctx)
        ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .LEFT_TO_RIGHT, gap = 10}})
    }
    return shown
}

UiDeviceCardEnd :: proc(ctx: ^ui.Context, name: string, card: DeviceCard, size: ui.Size = {}) {
    if card.folded == nil || !card.folded^ { ui.ElementClose(ctx) }
    ui.ElementClose(ctx)
}

// One section of the body of a card: a rule before it (not for the first), the title in small dim letters, then what the block declares one under the other
@(deferred_in = UiDeviceSectionEnd)
UiDeviceSection :: proc(ctx: ^ui.Context, name: string, title: string = "", rule: bool = true, size: ui.Size = {}) -> bool {
    if rule { ui.UiSeparator(ctx) }
    opened: bool = ui.ElementOpen(ctx, {id = ui.UiId(ctx, name), layout = {size = {size.width if size.width != {} else ui.Fit(), size.height if size.height != {} else ui.Fit()}, direction = .TOP_TO_BOTTOM, gap = 6, align = {x = .CENTER}}})
    if title != "" { ui.UiLabelDim(ctx, title) }
    return opened
}

UiDeviceSectionEnd :: proc(ctx: ^ui.Context, name: string, title: string = "", rule: bool = true, size: ui.Size = {}) {
    ui.ElementClose(ctx)
}

TrackHeader :: struct {
    name: string,
    kind: string,                       // "Instrument", "Audio" ..., shown dim under the name
    color: ui.Color,
    selected: bool,                     // the strip is drawn wider
    mute: ^bool,
    solo: ^bool,
    arm: ^bool,
    volume: ^f32,                       // dB, -60 .. +6 (nil: no bar)
    pan: ^f32,                          // -1 .. 1 (nil: no bar)
    inputs: []string,
    input: ^int,
    route: ^bool,                       // the "Route" button (compact header: beside the pan bar): set to true when it is pressed, the caller opens its popup (nil: no button)
    fold: ^bool,                        // a group: the chevron that folds its tracks (nil: none)
    compact: bool,                      // two rows (name and switches above, fader and pan below) for a header that is narrow and low: nothing is left out
}

// A row of the track list. `size.height` 0 is two controls high.
UiTrackHeader :: proc(ctx: ^ui.Context, name: string, header: TrackHeader, size: ui.Size = {}) -> (changed: bool) {
    metrics: ^ui.Metrics = &ctx.style.metrics
    height: ui.SizingAxis = size.height if size.height != {} else ui.Fixed(metrics.control_height * 2)
    ui.ElementOpen(ctx, {
        id = ui.UiId(ctx, name),
        layout = {size = {size.width if size.width != {} else ui.Grow(), height}, direction = .LEFT_TO_RIGHT, padding = ui.PaddingXY(6, 4), gap = 8, align = {y = .CENTER}},
        hit = {.BLOCKER},
        draw = {kind = .PANEL, name = ui.IdSplitName(name), font_size = metrics.font_size},
    })
    defer ui.ElementClose(ctx)
    // the strip has the same room selected or not, so the rows stay in their columns
    ui.ElementOpen(ctx, {layout = {size = {ui.Fixed(8), ui.Grow()}}})
    ui.ElementOpen(ctx, {layout = {size = {ui.Fixed(8 if header.selected else 5), ui.Grow()}}, draw = {kind = .SWATCH, color = header.color}})
    ui.ElementClose(ctx)
    ui.ElementClose(ctx)
    if header.fold != nil {
        if ui.UiButton(ctx, "##fold", icon = .CHEVRON_RIGHT if header.fold^ else .CHEVRON_DOWN) {
            header.fold^ = !header.fold^
            changed = true
        }
    }
    if header.compact {
        uiTrackHeaderCompact(ctx, header, &changed)
        return
    }
    if column := ui.UiColumn(ctx, {size = {ui.Fixed(120), ui.Fit()}, gap = 0, exact = true}); column {
        ui.UiLabel(ctx, header.name)
        if header.kind != "" { ui.UiLabelDim(ctx, header.kind) }
    }
    ui.UiSpacer(ctx, {ui.Grow(), ui.Fixed(1)})
    // the three buttons keep their columns when one is left out
    button: ui.SizingAxis = ui.Fixed(metrics.control_height * 1.5)
    if header.mute != nil { changed = ui.UiToggle(ctx, "M##m", header.mute, {button, {}}) || changed } else { ui.UiSpacer(ctx, {button, ui.Fixed(1)}) }
    if header.solo != nil { changed = ui.UiToggle(ctx, "S##s", header.solo, {button, {}}) || changed } else { ui.UiSpacer(ctx, {button, ui.Fixed(1)}) }
    if header.arm != nil { changed = ui.UiToggle(ctx, "R##r", header.arm, {button, {}}) || changed } else { ui.UiSpacer(ctx, {button, ui.Fixed(1)}) }
    if header.volume != nil {
        changed = UiValueBar(ctx, "##volume", header.volume, {minimum = -60, maximum = 6, default_value = 0, format = "%+.1f dB", snap = 0.1}, {ui.Fixed(96), {}}) || changed
    }
    if header.pan != nil { changed = UiValueBar(ctx, "##pan", header.pan, ValueBarPan(), {ui.Fixed(72), {}}) || changed }
    if len(header.inputs) > 0 && header.input != nil { changed = ui.UiDropdown(ctx, "##input", header.inputs, header.input, {ui.Fixed(110), {}}) || changed }
    return
}

// The compact body of a track header: the first row has the name, the kind (dim) and the switches, the second the fader (grows) and the pan. The rows are as high as half of the header, controls included
@(private = "file")
uiTrackHeaderCompact :: proc(ctx: ^ui.Context, header: TrackHeader, changed: ^bool) {
    metrics: ^ui.Metrics = &ctx.style.metrics
    row: ui.SizingAxis = ui.Fixed(f32(int(metrics.control_height * 0.6)))
    if column := ui.UiColumn(ctx, {size = {ui.Grow(), ui.Grow()}, gap = 2, exact = true, align = {y = .CENTER}}); column {
        if top := ui.UiRow(ctx, {size = {ui.Grow(), row}, gap = 6, align = {y = .CENTER}, exact = true}); top {
            ui.UiLabel(ctx, header.name, .TRUNCATE)
            if header.kind != "" { ui.UiLabelDim(ctx, header.kind) }
            ui.UiSpacer(ctx, {ui.Grow(), ui.Fixed(1)})
            button: ui.SizingAxis = ui.Fixed(metrics.control_height * 0.8)
            if header.mute != nil { changed^ = ui.UiToggle(ctx, "M##m", header.mute, {button, row}) || changed^ }
            if header.solo != nil { changed^ = ui.UiToggle(ctx, "S##s", header.solo, {button, row}) || changed^ }
            if header.arm != nil { changed^ = ui.UiToggle(ctx, "R##r", header.arm, {button, row}) || changed^ }
        }
        if bottom := ui.UiRow(ctx, {size = {ui.Grow(), row}, gap = 6, align = {y = .CENTER}, exact = true}); bottom {
            if header.volume != nil { changed^ = UiValueBar(ctx, "##volume", header.volume, {minimum = -60, maximum = 6, default_value = 0, format = "%+.1f dB", snap = 0.1}, {ui.Grow(), row}) || changed^ }
            if header.pan != nil { changed^ = UiValueBar(ctx, "##pan", header.pan, ValueBarPan(), {ui.Fixed(60), row}) || changed^ }
            if header.route != nil && ui.UiButton(ctx, "Route##route", size = {ui.Fixed(metrics.control_height * 1.8), row}) { header.route^ = true }
        }
    }
}
