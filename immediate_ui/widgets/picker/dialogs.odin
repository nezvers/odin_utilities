package ui_picker

import ui "../.."
import ui_rich "../rich"
// The windows almost every program has, made of the widgets of the library: a question with buttons (save changes? delete?), an about window, a welcome screen with recent files, a progress
// window, and the preferences window with a list of categories and a page for the one that is chosen. All are modals (`UiModal`): nothing under them reacts, Escape closes them. What a window
// says is the program's (names, texts, the page of a category).
//
//     UiConfirm(&ctx, "Save changes?", &open, "The project has changes that are not saved.", {"Save", "Don't save", "Cancel"}) -> the index of the button, -1 for none yet
//     UiAboutDialog(&ctx, "About", &open, {name = "Nota", version = "0.60", description = "A DAW.", credits = "Made with Odin."})
//     action, recent := UiWelcome(&ctx, "Welcome", &open, {headline = "Nota", actions = {"New project", "Open..."}, recent = files[:]})
//     cancelled := UiProgressDialog(&ctx, "Exporting", &open, "Writing the file...", fraction)
//     if UiPreferences(&ctx, "Preferences", &open, {"General", "Audio", "Shortcuts"}, &page) { switch page { case 0: ... } }        // the page is what you declare inside
//
//     UiWhatsNew(&ctx, "What is new", &open, releases[:], unseen = WhatsNewUnseen(releases[:], last_seen_version))
//
//     UiConfirm(&ctx, "Replace it?", &open, "The file is there already.", {"Replace", "Cancel"}, image = preview)         // a picture of the program (`ui.Image`), also in AboutInfo and WelcomeInfo
//
// Limits: one row of buttons (they do not wrap), texts wrap by words in a fixed width, one icon or one picture in a confirm, in the about window and (only a picture) on the welcome screen (a program that wants more uses `UiModal` itself), the Close buttons have no icon, the
//     welcome screen shows at most WELCOME_RECENT (8) recent entries, preferences has no search and no "apply" (the program applies what the controls change at once), the progress dialog
//     has one bar and one message, the what is new window shows releases newest first as markdown (no images, no "do not show again": the program keeps what version was seen).

WELCOME_RECENT :: 8

// How much room a picture gets: beside a message a part of the width of the window, so the words keep the bigger one; a logo; a banner
CONFIRM_IMAGE_PART :: 0.4
CONFIRM_IMAGE_HEIGHT :: 240
ABOUT_IMAGE :: 72
WELCOME_IMAGE_HEIGHT :: 160

// A preview and a banner are as round as the controls of the window when the program did not say how round they are. Not a logo: that has a shape of its own.
@(private)
imageCornered :: proc(image: ui.Image) -> ui.Image {
    cornered: ui.Image = image
    if cornered.corners == .AUTO { cornered.corners = .THEME }
    return cornered
}

// The window with a question: a title (the name of the window, the text before "##"), a message and a row of buttons on the right. The index of the button that was clicked, -1 for none; the
// window closes with a click. `danger`: the index of a button that is drawn as the destructive one (-1 for none). `icon`: a picture beside the message (a warning, a question). `icons`: the
// pictures on the buttons, in their order (NONE for one without); a shorter list leaves the last buttons without.
// `image`: a picture of the program beside the message, in place of the icon (a preview of what the question is about); one that is not there (texture 0) leaves the icon.
UiConfirm :: proc(ctx: ^ui.Context, name: string, open: ^bool, message: string, buttons: []string, width: f32 = 380, danger: int = -1, icon: ui.Icon = .NONE, icons: []ui.Icon = nil, image: ui.Image = {}) -> (clicked: int) {
    clicked = -1
    if ui.UiModal(ctx, name, open, {ui.Fixed(width), {}}) {
        ui.UiTitle(ctx, ui.IdSplitName(name))
        if image.texture != 0 {
            if ui.UiRow(ctx, {gap = 12, size = {ui.Grow(), ui.Fit()}}) {
                ui.UiImage(ctx, imageCornered(image), {width * CONFIRM_IMAGE_PART, CONFIRM_IMAGE_HEIGHT})
                ui.UiLabel(ctx, message, .WORDS)
            }
        } else if icon != .NONE {
            // the icon beside the message; the message gets the width that is left
            if ui.UiRow(ctx, {gap = 12, size = {ui.Grow(), ui.Fit()}}) {
                ui.UiIcon(ctx, icon, 28)
                ui.UiLabel(ctx, message, .WORDS)
            }
        } else {
            ui.UiLabel(ctx, message, .WORDS)
        }
        if ui.UiRow(ctx, {gap = 8, size = {ui.Grow(), {}}}) {
            ui.UiSpacer(ctx)
            for label, i in buttons {
                picture: ui.Icon = icons[i] if i < len(icons) else .NONE
                if i == danger {
                    if ui.UiTagged(ctx, "danger") {
                        if ui.UiButton(ctx, label, icon = picture) { clicked = i }
                    }
                } else if i < len(buttons) - 1 || len(buttons) == 1 {
                    if ui.UiButton(ctx, label, icon = picture) { clicked = i }
                } else if ui.UiTagged(ctx, "outline") {
                    if ui.UiButton(ctx, label, icon = picture) { clicked = i }
                }
            }
        }
        if clicked >= 0 { open^ = false }
    }
    return
}

AboutInfo :: struct {
    name: string,
    version: string,
    description: string,
    credits: string,                // the people and libraries, wrapped
    copyright: string,
    icon: ui.Icon,                     // the picture of the program, left of its name
    image: ui.Image,                   // the same as a picture of the program's own (a logo), in place of the icon
}

UiAboutDialog :: proc(ctx: ^ui.Context, name: string, open: ^bool, info: AboutInfo, width: f32 = 380) {
    if ui.UiModal(ctx, name, open, {ui.Fixed(width), {}}) {
        if info.icon != .NONE || info.image.texture != 0 {
            if ui.UiRow(ctx, {gap = 10, size = {ui.Grow(), ui.Fit()}, align = {y = .CENTER}}) {
                if info.image.texture != 0 { ui.UiImage(ctx, info.image, {ABOUT_IMAGE, ABOUT_IMAGE}) } else { ui.UiIcon(ctx, info.icon, 36) }
                ui.UiTitle(ctx, info.name, 1.6)
            }
        } else {
            ui.UiTitle(ctx, info.name, 1.6)
        }
        if info.version != "" { ui.UiLabelDim(ctx, ui.UiFormat(ctx, "Version %s", info.version)) }
        if info.description != "" { ui.UiLabel(ctx, info.description, .WORDS) }
        if info.credits != "" {
            ui.UiSeparator(ctx)
            ui.UiLabelDim(ctx, info.credits, .WORDS)
        }
        if info.copyright != "" { ui.UiLabelDim(ctx, info.copyright, .WORDS, 0.85) }
        if ui.UiRow(ctx, {size = {ui.Grow(), {}}}) {
            ui.UiSpacer(ctx)
            if ui.UiButton(ctx, "Close") { open^ = false }
        }
    }
}

WelcomeInfo :: struct {
    headline: string,
    tagline: string,
    actions: []string,              // the big buttons (New, Open, ...)
    recent: []string,               // names of the recent files, the newest first
    image: ui.Image,                // a banner over the headline
}

// The welcome screen: the headline, the actions as buttons and the recent files as a list. Returns the action that was clicked and the recent file that was clicked (-1 for none); the window
// closes on either. `icons`: the pictures on the action buttons, in their order, as in UiConfirm.
UiWelcome :: proc(ctx: ^ui.Context, name: string, open: ^bool, info: WelcomeInfo, width: f32 = 460, icons: []ui.Icon = nil) -> (action: int, recent: int) {
    action, recent = -1, -1
    if ui.UiModal(ctx, name, open, {ui.Fixed(width), {}}) {
        if info.image.texture != 0 { ui.UiImage(ctx, imageCornered(info.image), {width - ctx.style.metrics.padding.x * 2, WELCOME_IMAGE_HEIGHT}) }
        ui.UiTitle(ctx, info.headline, 1.8)
        if info.tagline != "" { ui.UiLabelDim(ctx, info.tagline, .WORDS) }
        if ui.UiRow(ctx, {gap = 8}) {
            for label, i in info.actions {
                if ui.UiButton(ctx, label, icon = icons[i] if i < len(icons) else .NONE) { action = i }
            }
        }
        if len(info.recent) > 0 {
            ui.UiSeparator(ctx)
            ui.UiLabelDim(ctx, "Recent")
            for file, i in info.recent {
                if i >= WELCOME_RECENT { break }
                if ui.UiSelectable(ctx, ui.UiFormat(ctx, "%s##recent%d", file, i), false) { recent = i }
            }
        }
        if ui.UiRow(ctx, {size = {ui.Grow(), {}}}) {
            ui.UiSpacer(ctx)
            if ui.UiButton(ctx, "Close") { open^ = false }
        }
        if action >= 0 || recent >= 0 { open^ = false }
    }
    return
}

// A window that shows how far a job is: `fraction` 0 .. 1 of the bar, a message above it and a Cancel button (`cancel_label` "" has none). True in the frame Cancel was clicked: the program
// stops the job and closes the window (`open` is not changed, the job decides).
UiProgressDialog :: proc(ctx: ^ui.Context, name: string, open: ^bool, message: string, fraction: f32, cancel_label: string = "Cancel", width: f32 = 380, cancel_icon: ui.Icon = .NONE) -> (cancelled: bool) {
    if ui.UiModal(ctx, name, open, {ui.Fixed(width), {}}) {
        ui.UiTitle(ctx, ui.IdSplitName(name))
        ui.UiLabel(ctx, message, .WORDS)
        ui.UiProgress(ctx, "##bar", clamp(fraction, 0, 1), 0, 1, {ui.Grow(), {}}, "%.0f")
        if ui.UiRow(ctx, {size = {ui.Grow(), {}}}) {
            ui.UiSpacer(ctx)
            if cancel_label != "" && ui.UiButton(ctx, cancel_label, icon = cancel_icon) { cancelled = true }
        }
    }
    return
}

// The preferences window: a list of categories on the left, the page of the chosen one on the right and a Close button under both. Everything declared between the call and the end of its block is
// the page: `if UiPreferences(&ctx, "Preferences", &open, names, &page, {Fixed(640), Fixed(420)}) { ... }`. Escape or Close closes it.
@(deferred_in = UiPreferencesEnd)
UiPreferences :: proc(ctx: ^ui.Context, name: string, open: ^bool, categories: []string, selected: ^int, size: ui.Size = {}) -> bool {
    if !open^ || ctx.cancel_pending {
        ui.modalOpen(ctx, name, open, size)                // closes itself on Escape and leaves one element for the end to close
        ui.ElementOpen(ctx, {})
        ui.ElementOpen(ctx, {})
        return false
    }
    selected^ = clamp(selected^, 0, max(len(categories) - 1, 0))
    ui.modalOpen(ctx, name, open, ui.widgetSizeOr(size, ui.Fixed(ctx.style.metrics.control_width * 4.4), ui.Fixed(ctx.style.metrics.control_height * 11)))
    ui.UiTitle(ctx, ui.IdSplitName(name))
    ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .LEFT_TO_RIGHT, gap = ctx.style.metrics.gap}})
    if ui.UiScroll(ctx, "##categories", {ui.Fixed(ctx.style.metrics.control_width * 1.1), ui.Grow()}, {padding = ui.PaddingAll(4), gap = 2}) {
        for label, i in categories {
            if ui.UiSelectable(ctx, ui.UiFormat(ctx, "%s##cat%d", label, i), selected^ == i) { selected^ = i }
        }
    }
    // the page: its own scroll, so a long page does not push the Close button out
    ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, gap = ctx.style.metrics.gap, padding = ui.PaddingAll(4)}})
    return true
}

UiPreferencesEnd :: proc(ctx: ^ui.Context, name: string, open: ^bool, categories: []string, selected: ^int, size: ui.Size = {}) {
    if !open^ {
        ui.ElementClose(ctx)
        ui.ElementClose(ctx)
        ui.UiModalEnd(ctx, name, open, size)
        return
    }
    ui.ElementClose(ctx)                   // the page
    ui.ElementClose(ctx)                   // the row of list and page
    if ui.UiRow(ctx, {size = {ui.Grow(), {}}}) {
        ui.UiSpacer(ctx)
        if ui.UiButton(ctx, "Close") { open^ = false }
    }
    ui.UiModalEnd(ctx, name, open, size)
}

Release :: struct {
    version: string,
    date: string,
    notes: string,                  // markdown (UiMarkdown), alive until UiRender
}

// How many releases (the list is newest first) come before the one with `seen`: those are what a person has not read. All of them when `seen` is not in the list.
WhatsNewUnseen :: proc(releases: []Release, seen: string) -> int {
    for release, i in releases {
        if release.version == seen { return i }
    }
    return len(releases)
}

// The window of the changes of a program: every release with its version and date, then its notes as markdown; the first `unseen` ones carry a "New" mark. Closes with the button.
UiWhatsNew :: proc(ctx: ^ui.Context, name: string, open: ^bool, releases: []Release, unseen: int = 0, width: f32 = 480, height: f32 = 360) {
    if ui.UiModal(ctx, name, open, {ui.Fixed(width), ui.Fixed(height)}) {
        ui.UiTitle(ctx, ui.IdSplitName(name))
        if ui.UiScroll(ctx, "##releases", {ui.Grow(), ui.Grow()}, {gap = 8, padding = ui.PaddingAll(2)}) {
            for release, i in releases {
                if ui.UiRow(ctx, {gap = 8, size = {ui.Grow(), ui.Fit()}, align = {y = .CENTER}}) {
                    ui.UiTitle(ctx, ui.UiFormat(ctx, "Version %s", release.version), 1.1)
                    if i < unseen { ui.UiChip(ctx, ui.UiFormat(ctx, "New##new%d", i), true) }
                    ui.UiSpacer(ctx)
                    ui.UiLabelDim(ctx, release.date)
                }
                ui_rich.UiMarkdown(ctx, release.notes, ui.UiFormat(ctx, "notes%d", i))
                if i < len(releases) - 1 { ui.UiSeparator(ctx) }
            }
        }
        if ui.UiRow(ctx, {size = {ui.Grow(), {}}}) {
            ui.UiSpacer(ctx)
            if ui.UiButton(ctx, "Close") { open^ = false }
        }
    }
}
