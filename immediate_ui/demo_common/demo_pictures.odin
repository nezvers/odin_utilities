#+private file
package demo_common

// Pictures of the program in the windows of immediate_ui/widgets/picker/dialogs.odin (`ui.Image`, immediate_ui/image.odin): a question with a preview of the file, an about window with a logo and a
// welcome screen with a banner; then the corners a picture can have, and a large one that is shown small, as it is and smoothed. The pictures are made in memory, so the demo needs no file.

import "core:math"
import ui ".."
import ui_picker "../widgets/picker"
import kit "../../demo_kit"

@(private="package")
demo_pictures: kit.Demo = {
    name = "pictures in dialogs",
    init = init,
    finit = finit,
    draw = draw,
    script = script,
}

// A landscape and, in the corner under it, a logo
WIDTH :: 440
HEIGHT :: 200
LOGO :: 64
LARGE :: 512                // the side of the badge, which is shown at 200 pixels and less

State :: struct {
    app: UiDemo,
    texture: kit.Texture,
    picture: ui.Image,
    logo: ui.Image,
    replace: bool,
    about: bool,
    welcome: bool,
    answer: int,
    corners: bool,          // the page with the corners
    small: bool,            // the page with the badge
    badge: kit.Texture,
    badge_smooth: kit.Texture,      // with smaller copies, when the framework gave it
}

state: State
target: ui.Vec2

init :: proc(ctx: ^kit.Context) {
    state = {answer = -1}
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}
    pixels: []u8 = make([]u8, WIDTH * (HEIGHT + LOGO) * 4, context.temp_allocator)
    for y in 0 ..< HEIGHT + LOGO {
        for x in 0 ..< WIDTH {
            color: [4]u8 = landscape(f32(x), f32(y)) if y < HEIGHT else logo(f32(x), f32(y - HEIGHT))
            copy(pixels[(y * WIDTH + x) * 4:], color[:])
        }
    }
    state.texture = kit.TextureFromPixels(ctx, WIDTH, HEIGHT + LOGO, pixels)
    state.picture = {texture = u32(state.texture), source = {0, 0, WIDTH, HEIGHT}, name = "Hills in the evening"}
    state.logo = {texture = u32(state.texture), source = {0, HEIGHT, LOGO, LOGO}, name = "The logo of Nota"}
    large: []u8 = make([]u8, LARGE * LARGE * 4, context.temp_allocator)
    for y in 0 ..< LARGE {
        for x in 0 ..< LARGE {
            color: [4]u8 = badge(f32(x), f32(y))
            copy(large[(y * LARGE + x) * 4:], color[:])
        }
    }
    state.badge = kit.TextureFromPixels(ctx, LARGE, LARGE, large)
    if smooth_picture.load != nil {
        if native: rawptr = smooth_picture.load(large, LARGE, LARGE); native != nil { state.badge_smooth = kit.TextureWrap(ctx, native) }
    }
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, state.texture)
    kit.TextureUnload(ctx, state.badge)
    if state.badge_smooth != kit.TEXTURE_NONE {
        kit.TextureUnload(ctx, state.badge_smooth)
        smooth_picture.unload()
    }
}

// An evening sky, a sun and two rows of hills
landscape :: proc(x: f32, y: f32) -> [4]u8 {
    hill :: proc(x: f32, top: f32, height: f32, width: f32, shift: f32) -> f32 {
        place: f32 = (x + shift) / width
        place -= f32(int(place))
        return top + height * (2 * place - 1) * (2 * place - 1)
    }
    if y > hill(x, 145, 40, 260, 60) { return {38, 62, 84, 255} }
    if y > hill(x, 105, 60, 330, 210) { return {72, 84, 122, 255} }
    sun: ui.Vec2 = {x - 300, y - 75}
    if sun.x * sun.x + sun.y * sun.y < 26 * 26 { return {255, 226, 160, 255} }
    down: f32 = y / 165
    return {u8(92 + 150 * down), u8(96 + 56 * down), u8(160 - 30 * down), 255}
}

// A disc with three bars, nothing around it
logo :: proc(x: f32, y: f32) -> [4]u8 {
    from: ui.Vec2 = {x - 31.5, y - 31.5}
    if x >= LOGO || from.x * from.x + from.y * from.y > 31 * 31 { return {} }
    heights: [3]f32 = {12, 20, 8}
    for height, i in heights {
        if abs(x - 31.5 - f32(i - 1) * 14) < 4 && abs(from.y) < height { return {255, 255, 255, 255} }
    }
    return {86, 120, 220, 255}
}

// Thin light rings and lines on a disc, black and transparent around it as in most files
badge :: proc(x: f32, y: f32) -> [4]u8 {
    from: ui.Vec2 = {x, y} - (LARGE - 1) * 0.5
    away: f32 = math.sqrt(from.x * from.x + from.y * from.y)
    if away > 250 { return {} }
    ring: bool = int(away) % 50 >= 46
    line: bool = min(abs(from.x), abs(from.y), abs(from.x - from.y) * 0.707, abs(from.x + from.y) * 0.707) < 2
    return {255, 236, 190, 255} if ring || line else {196, 74, 62, 255}
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if state.small {
        if ui.UiPanel(c, "small", {size = {ui.Fit(), ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(12), gap = 10}) {
            for texture, i in ([2]kit.Texture{state.badge, state.badge_smooth if state.badge_smooth != kit.TEXTURE_NONE else state.badge}) {
                ui.UiLabel(c, "512 pixels wide, as it is" if i == 0 else "with smaller copies of itself")
                if ui.UiRow(c, {gap = 10, align = {y = .CENTER}}) {
                    for side in ([]f32{200, 96, 64, 48, 32, 20}) { ui.UiImage(c, {texture = u32(texture), size = LARGE, name = "A badge"}, {side, side}) }
                }
            }
        }
        ui_demo_end(&state.app)
        return
    }
    if state.corners {
        if ui.UiPanel(c, "corners", {size = {ui.Fit(), ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(12), gap = 10}) {
            picture: ui.Image = state.picture
            if ui.UiRow(c, {gap = 10}) {
                for corners in ui.ImageCorners {
                    if corners == .AUTO { continue }
                    picture.corners, picture.radius = corners, 24
                    ui.UiImage(c, picture, {0, 90})
                }
            }
            if ui.UiRow(c, {gap = 10, align = {y = .CENTER}}) {
                // the face of a person: a square part of the picture
                for side in ([]f32{96, 48, 24}) { ui.UiImage(c, {texture = state.picture.texture, source = {250, 25, 100, 100}, size = {100, 100}, corners = .ROUND, name = "The sun"}, {side, side}) }
                ui.UiLabel(c, "as round as possible")
            }
        }
        ui_demo_end(&state.app)
        return
    }
    if ui.UiPanel(c, "pictures", {size = {ui.Fixed(420), ui.Fixed(190)}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(10), gap = 8}) {
        if ui.UiRow(c, {gap = 8}) {
            if ui.UiButton(c, "Replace?") { state.replace = true }
            if ui.UiButton(c, "About") { state.about = true }
            if ui.UiButton(c, "Welcome") { state.welcome = true }
        }
        ui.UiLabelf(c, "answer %d", state.answer)
        ui.UiImage(c, state.picture, {0, 90})
    }
    if answer := ui_picker.UiConfirm(c, "Replace the picture?", &state.replace, "There is already a file named evening.png in this folder. Its picture is lost when it is replaced.", {"Replace", "Cancel"}, danger = 0, image = state.picture); answer >= 0 { state.answer = answer }
    ui_picker.UiAboutDialog(c, "About", &state.about, {name = "Nota", version = "0.60.1", description = "A small DAW made with the ui library.", copyright = "2026", image = state.logo})
    ui_picker.UiWelcome(c, "Welcome", &state.welcome, {headline = "Nota", tagline = "Pick up where you left off.", actions = {"New project", "Open..."}, recent = {"Night drive.nota", "Sketch 4.nota"}, image = state.picture})
    ui_demo_end(&state.app)
}

// The middle of a widget is where the script clicks next
find :: proc(window: string, name: string) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, ui.UiIdPath(window, name))
    if found { target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
    return found
}

// The size a picture was drawn in, the last one of the frame (the one of the window that is open), and if it is between the edges of the screen
shown :: proc() -> ui.Vec2 {
    size: ui.Vec2
    for command in ui.UiCommands(&state.app.ctx) {
        if command.kind == .DRAW && command.info.kind == .IMAGE { size = {command.info.rect.z, command.info.rect.w} }
    }
    return size
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown() == {198, 90} && find("pictures", "Replace?") }, "the picture is as high as it may be, in its own shape"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.MoveTo({900, 20}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.replace && shown() == {152, 69} }, "the preview is beside the question"),
    kit.Capture("pictures_confirm"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return find("Replace the picture?", "Cancel") }, "the second button"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.answer == 1 && !state.replace && find("pictures", "About") }, "the question is answered"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.MoveTo({900, 20}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.about && shown() == {64, 64} }, "the logo is beside the name"),
    kit.Capture("pictures_about"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.about && find("pictures", "Welcome") }, "Escape closes it"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.MoveTo({900, 20}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.welcome && shown() == {352, 160} }, "the banner is over the headline"),
    kit.Capture("pictures_welcome"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.corners = true
        return !state.welcome
    }, "Escape closes the welcome screen"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown() == {24, 24} }, "the smallest round picture is the last one"),
    kit.Capture("pictures_corners"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.small = true
        return (state.badge_smooth != kit.TEXTURE_NONE) == (smooth_picture.load != nil)
    }, "the framework made the smaller copies"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shown() == {20, 20} }, "the smallest badge is the last one"),
    kit.Capture("pictures_small"),
    kit.Wait(2),
}
