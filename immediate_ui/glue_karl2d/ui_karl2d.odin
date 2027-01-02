package ui_karl2d

// Glue for Karl2D: the Painter of the default style drawn with Karl2D calls, and the input of a frame as ui.Input.
// A frame in a Karl2D program:
//
//     painter: ui_default.Painter
//     ui_karl2d.PainterInit(&painter)
//     style := ui_default.StyleMake()
//     ui.UiInit(&ctx, &storage, ui_default.Measure, &painter)
//
//     for karl2d.update() {
//         karl2d.clear(...)
//         ... the game ...
//         scale: f32 = ui_default.PainterScale(&painter)        // of the painter and of its theme (a skin may have one)
//         ui.UiBegin(&ctx, ui_karl2d.InputPoll(scale), karl2d.get_frame_time(), ui_karl2d.ScreenSize(scale), &style)
//         ... widgets ...
//         ui.UiEnd(&ctx)
//         ui.UiRender(&ctx)       // the style procs draw into the batch of Karl2D that is open: the one of the game
//         karl2d.present()
//     }
//
// Karl2D has no rounded rectangle: the painter does not set `fill_rounded`, so the default style fills the polygon of ui.RoundedPoints.

import "base:runtime"
import "core:math"
import "core:slice"
import "../../karl2d"
import ui ".."
import ui_default "../default_style"
import font "../../vector_font"
import font_karl2d "../../vector_font/glue_karl2d"
import icons "../../icon_font"

// The fonts of the default style as Karl2D fonts: Inter for text (the labels of controls in semibold), JetBrains Mono for numbers and code, Lucide for the icons.
// The files are part of the program that calls FontsLoad (about 1.5 MB); their licenses (SIL Open Font License, ISC, MIT) ask for their notices to go with the program:
// assets/fonts/inter/Inter-OFL.txt, assets/fonts/jetbrains_mono/OFL.txt, icon_font/lucide/LICENSE.
Fonts :: struct {
    faces: [ui_default.Face]karl2d.Font,
    icons: karl2d.Font,
    covers: [ui_default.Face]font.FontCover,    // the characters of each face, for the fallback font of a skin
}

INTER_REGULAR :: #load("../../assets/fonts/inter/Inter-Regular.ttf")
INTER_SEMIBOLD :: #load("../../assets/fonts/inter/Inter-SemiBold.ttf")
INTER_ITALIC :: #load("../../assets/fonts/inter/Inter-Italic.ttf")
JETBRAINS_MONO :: #load("../../assets/fonts/jetbrains_mono/JetBrainsMono-Regular.ttf")
JETBRAINS_MONO_BOLD :: #load("../../assets/fonts/jetbrains_mono/JetBrainsMono-Bold.ttf")
JETBRAINS_MONO_ITALIC :: #load("../../assets/fonts/jetbrains_mono/JetBrainsMono-Italic.ttf")
JETBRAINS_MONO_BOLD_ITALIC :: #load("../../assets/fonts/jetbrains_mono/JetBrainsMono-BoldItalic.ttf")
INTER_SEMIBOLD_ITALIC :: #load("../../assets/fonts/inter/Inter-SemiBoldItalic.ttf")

// Loads the fonts of the style (after karl2d.init). The fonts make their glyphs at the sizes they are drawn in. False when one could not be loaded (it is then the default font).
// `skin`: the font files of a skin (ui_default.SkinFontsRead): a face that has bytes is drawn in that font, a font that does not load is the built in one.
FontsLoad :: proc(fonts: ^Fonts, skin: ^ui_default.SkinFontBytes = nil) -> bool {
    all: bool = true
    load :: proc(bytes: []u8, all: ^bool) -> karl2d.Font {
        loaded, ok := karl2d.load_dynamic_font_from_bytes(bytes)
        if !ok {
            all^ = false
            return karl2d.FONT_DEFAULT
        }
        return loaded
    }
    sources: [ui_default.Face][]u8 = #partial {
        .REGULAR = INTER_REGULAR, .STRONG = INTER_SEMIBOLD, .ITALIC = INTER_ITALIC, .MONO = JETBRAINS_MONO, .MONO_STRONG = JETBRAINS_MONO_BOLD,
        .STRONG_ITALIC = INTER_SEMIBOLD_ITALIC, .MONO_ITALIC = JETBRAINS_MONO_ITALIC, .MONO_STRONG_ITALIC = JETBRAINS_MONO_BOLD_ITALIC,
    }
    for face in ui_default.Face {
        fonts.covers[face] = {}
        if skin != nil && len(skin[face]) > 0 {
            own, ok := karl2d.load_dynamic_font_from_bytes(skin[face])
            if ok {
                fonts.faces[face] = own
                fonts.covers[face], _ = font.FontCoverMake(skin[face])
                continue
            }
        }
        fonts.faces[face] = karl2d.FONT_DEFAULT
        if face == .FALLBACK || face == .TITLE { continue }         // there is no built in one
        fonts.faces[face] = load(sources[face], &all)
        fonts.covers[face], _ = font.FontCoverMake(sources[face])
    }
    fonts.icons = load(icons.LUCIDE_FONT, &all)
    return all
}

FontsUnload :: proc(fonts: ^Fonts) {
    for face in fonts.faces {
        if face != karl2d.FONT_DEFAULT { karl2d.destroy_font(face) }
    }
    if fonts.icons != karl2d.FONT_DEFAULT { karl2d.destroy_font(fonts.icons) }
    fonts^ = {}
}

// The painter draws its text in the faces of `fonts` and gets the icons. `fonts` has to live as long as the painter.
PainterUseFonts :: proc(painter: ^ui_default.Painter, fonts: ^Fonts) {
    painter.fonts = fonts
    for face in ui_default.Face { painter.glue_fonts[face] = 1 }
    painter.glue_icon_font = 1
    painter.glue_ready = true
    painter.draw_icon = proc(painter: ^ui_default.Painter, icon: icons.Icon, rect: ui.Rect, color: ui.Color) {
        ui_default.PainterFlush(painter)
        text, length := icons.IconText(icon)
        box: ui.Rect = ui_default.PaintRect(painter, rect)
        karl2d.draw_text(icons.IconString(&text, length), {offCenter(box.x), offCenter(box.y)}, min(box.z, box.w), color, (cast(^Fonts)painter.fonts).icons)
    }
}

// The same for a painter that draws its text from outlines (PainterUseVectorText): the faces are added to the text system (their bytes are the ones of this package) and
// the painter picks them. Call it after PainterUseVectorText. False when the system has no room for the faces.
// `fallback`: a font file for the characters those faces lack (another script); it has to live as long as the system. `title`: the same for the font of the large texts (title_font.odin).
PainterUseVectorFonts :: proc(painter: ^ui_default.Painter, system: ^font_karl2d.TextSystem, fallback: []u8 = nil, title: []u8 = nil) -> bool {
    FIRST_FACE :: font.ATLAS_FACES - 8          // the last eight faces of an atlas: the first ones are the family of the font the system was made with
    sources: [8][]u8 = {INTER_SEMIBOLD, INTER_ITALIC, INTER_SEMIBOLD_ITALIC, JETBRAINS_MONO, JETBRAINS_MONO_BOLD, JETBRAINS_MONO_ITALIC, JETBRAINS_MONO_BOLD_ITALIC, icons.LUCIDE_FONT}
    for bytes, i in sources {
        if !font_karl2d.TextSystemAddFace(system, FIRST_FACE + i, bytes) { return false }
    }
    painter.vector_faces = #partial {.REGULAR = 0, .STRONG = FIRST_FACE, .ITALIC = FIRST_FACE + 1, .STRONG_ITALIC = FIRST_FACE + 2, .MONO = FIRST_FACE + 3, .MONO_STRONG = FIRST_FACE + 4, .MONO_ITALIC = FIRST_FACE + 5, .MONO_STRONG_ITALIC = FIRST_FACE + 6}
    painter.vector_icon_face = FIRST_FACE + 7
    if len(fallback) > 0 {
        if !font_karl2d.TextSystemAddFace(system, FIRST_FACE - 1, fallback) { return false }
        painter.vector_faces[.FALLBACK] = FIRST_FACE - 1
    }
    if len(title) > 0 {
        if !font_karl2d.TextSystemAddFace(system, FIRST_FACE - 2, title) { return false }
        painter.vector_faces[.TITLE] = FIRST_FACE - 2
    }
    painter.glue_fonts[.MONO] = 1
    painter.draw_icon = proc(painter: ^ui_default.Painter, icon: icons.Icon, rect: ui.Rect, color: ui.Color) {
        text, length := icons.IconText(icon)
        box: ui.Rect = ui_default.PaintRect(painter, rect)
        font_karl2d.TextSystemDraw(cast(^font_karl2d.TextSystem)painter.vector_text, icons.IconString(&text, length), {box.x, box.y}, min(box.z, box.w), color, {face = painter.vector_icon_face})
    }
    return true
}

// Draws the text of the ui from the outlines of a font with the font library (sharp at any size and scale) instead of Karl2D's own font: the size of a text stays the height of its line, so the
// layout does not change. The system (font_karl2d.TextSystem) has to live as long as the painter and be made after karl2d.init.
PainterUseVectorText :: proc(painter: ^ui_default.Painter, system: ^font_karl2d.TextSystem) {
    painter.vector_text = system
    // the text of a run of labels is one batch: it is collected here and drawn when a shape comes, a clip changes or UiRender ends
    system.renderer.deferred = true
    painter.flush = proc(painter: ^ui_default.Painter) {
        if painter.vector_text != nil { font_karl2d.RendererFlush(&(cast(^font_karl2d.TextSystem)painter.vector_text).renderer) }
    }
    painter.draw_text = vectorTitled
    painter.measure_text = vectorMeasureTitled
}

// The same for the text from outlines
@(private)
vectorTitled :: proc(painter: ^ui_default.Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
    title, ordinary := vectorTitleCovers(painter)
    if !ui_default.TitleDraw(painter, title, ordinary, text, position, size, color, vectorText, vectorMeasure) { vectorText(painter, text, position, size, color) }
}

@(private)
vectorMeasureTitled :: proc(painter: ^ui_default.Painter, text: string, size: f32) -> ui.Vec2 {
    title, ordinary := vectorTitleCovers(painter)
    measured, large := ui_default.TitleMeasure(painter, title, ordinary, text, size, vectorMeasure)
    return measured if large else vectorMeasure(painter, text, size)
}

// A text in the face the painter is set to, the characters it lacks in the fallback font of the skin
@(private)
vectorText :: proc(painter: ^ui_default.Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
    scale: f32 = ui_default.PainterScale(painter)
    system: ^font_karl2d.TextSystem = cast(^font_karl2d.TextSystem)painter.vector_text
    at: ui.Vec2 = ui_default.PaintPoint(painter, position)
    if first, second := vectorCovers(painter, system); font.FallbackNeeded(first, second, text) {
        rest: string = text
        for run in font.FallbackNext(first, second, size * scale, &rest) {
            face: u8 = painter.vector_faces[.FALLBACK if run.second else painter.face]
            font_karl2d.TextSystemDraw(system, run.text, {at.x, at.y + run.drop}, run.size, color, {face = face})
            at.x += font_karl2d.TextSystemMeasure(system, run.text, run.size, {face = face}).x
        }
        return
    }
    font_karl2d.TextSystemDraw(system, text, at, size * scale, color, {face = painter.vector_faces[painter.face]})
}

@(private)
vectorMeasure :: proc(painter: ^ui_default.Painter, text: string, size: f32) -> ui.Vec2 {
    scale: f32 = ui_default.PainterScale(painter)
    system: ^font_karl2d.TextSystem = cast(^font_karl2d.TextSystem)painter.vector_text
    if first, second := vectorCovers(painter, system); font.FallbackNeeded(first, second, text) {
        width: f32
        rest: string = text
        for run in font.FallbackNext(first, second, size * scale, &rest) {
            width += font_karl2d.TextSystemMeasure(system, run.text, run.size, {face = painter.vector_faces[.FALLBACK if run.second else painter.face]}).x
        }
        return {width / scale, size}
    }
    return font_karl2d.TextSystemMeasure(system, text, size * scale, {face = painter.vector_faces[painter.face]}) / scale
}

@(private)
vectorTitleCovers :: proc(painter: ^ui_default.Painter) -> (title: font.FontCover, ordinary: font.FontCover) {
    if painter.vector_faces[.TITLE] == 0 { return }
    system: ^font_karl2d.TextSystem = cast(^font_karl2d.TextSystem)painter.vector_text
    return font.FontCoverOf(font.AtlasFace(&system.atlas, int(painter.vector_faces[.TITLE]))), font.FontCoverOf(font.AtlasFace(&system.atlas, int(painter.vector_faces[painter.face])))
}

// What the face the painter is set to has characters for, and the fallback font (an empty cover without one)
@(private)
vectorCovers :: proc(painter: ^ui_default.Painter, system: ^font_karl2d.TextSystem) -> (first: font.FontCover, second: font.FontCover) {
    if painter.vector_faces[.FALLBACK] == 0 { return }
    first = font.FontCoverOf(font.AtlasFace(&system.atlas, int(painter.vector_faces[painter.face])))
    return first, font.FontCoverOf(font.AtlasFace(&system.atlas, int(painter.vector_faces[.FALLBACK])))
}

// An edge that lies on the center of a pixel (a centered icon, a line at y = 10.5) is a tie every graphics driver breaks its own way: it stood one pixel further on Linux than on Windows. It is
// moved off the center by a part of a pixel nobody sees, to the side Direct3D takes (demo_kit/glue_karl2d does the same for the demos, where the stored pictures check it).
@(private)
offCenter :: proc(edge: f32) -> f32 {
    TIE :: 1.0 / 64
    past: f32 = edge - math.floor(edge) - 0.5
    if abs(past) > TIE { return edge }
    return edge - past + (TIE * 2 if past > 0 else -TIE * 2)
}

// Fills a painter with Karl2D draw procs. `font` is the font of the text (the default font of Karl2D when left as it is).
PainterInit :: proc(painter: ^ui_default.Painter, font: ^karl2d.Font = nil) {
    painter^ = {
        user = font,
        theme = ui_default.THEME_DARK,
        fill_rect = proc(painter: ^ui_default.Painter, rect: ui.Rect, color: ui.Color) {
            ui_default.PainterFlush(painter)
            box: ui.Rect = ui_default.PaintRect(painter, rect)
            left, top: f32 = offCenter(box.x), offCenter(box.y)
            karl2d.draw_rect({left, top, offCenter(box.x + box.z) - left, offCenter(box.y + box.w) - top}, color)
        },
        fill_polygon = proc(painter: ^ui_default.Painter, points: []ui.Vec2, color: ui.Color) {
            ui_default.PainterFlush(painter)
            // the polygon is convex: a fan from its first point
            first: ui.Vec2 = ui_default.PaintPoint(painter, points[0])
            for i in 1 ..< len(points) - 1 {
                karl2d.draw_triangle({first, ui_default.PaintPoint(painter, points[i]), ui_default.PaintPoint(painter, points[i + 1])}, color)
            }
        },
        fill_mesh = fillMesh,
        mesh = {vertices = meshStorage[:]},
        draw_text = textTitled,
        measure_text = measureTitled,
        draw_texture = proc(painter: ^ui_default.Painter, texture: u32, source: ui.Rect, destination: ui.Rect, tint: ui.Color) {
            if texture == 0 || int(texture) > texture_count || textures[texture - 1] == {} { return }
            ui_default.PainterFlush(painter)
            picture: karl2d.Texture = textures[texture - 1]
            from: ui.Rect = source
            if from.z <= 0 || from.w <= 0 {
                size: karl2d.Vec2 = karl2d.get_texture_size(picture)
                from = {0, 0, size.x, size.y}
            }
            karl2d.draw_texture_fit(picture, transmute(karl2d.Rect)from, transmute(karl2d.Rect)ui_default.PaintRect(painter, destination), {}, 0, tint)
        },
        texture_size = proc(painter: ^ui_default.Painter, texture: u32) -> ui.Vec2 {
            if texture == 0 || int(texture) > texture_count || textures[texture - 1] == {} { return {} }
            return karl2d.get_texture_size(textures[texture - 1])
        },
        clip = proc(painter: ^ui_default.Painter, rect: ui.Rect, begin: bool) {
            ui_default.PainterFlush(painter)
            if begin {
                karl2d.set_scissor_rect(transmute(karl2d.Rect)ui_default.PaintRect(painter, rect))
            } else {
                karl2d.set_scissor_rect(nil)
            }
        },
        group_begin = proc(painter: ^ui_default.Painter, rect: ui.Rect) -> bool { return karl2d.begin_opacity_group(transmute(karl2d.Rect)ui_default.PaintRect(painter, rect)) },
        group_end = proc(painter: ^ui_default.Painter, opacity: f32) { karl2d.end_opacity_group(opacity) },
    }
}

// Where the soft edged shapes of every painter are built (one frame at a time: a shape is drawn as soon as it is built, so one storage serves all painters)
MESH_VERTICES :: 24576
@(private)
meshStorage: [MESH_VERTICES]ui.AaVertex

// The triangles of a smooth shape, each corner with the alpha of the color times its coverage: Karl2D puts them in the batch that is open, with the rectangles and the text
@(private)
fillMesh :: proc(painter: ^ui_default.Painter, triangles: []ui.AaVertex, color: ui.Color) {
    ui_default.PainterFlush(painter)
    CHUNK :: 768
    converted: [CHUNK]karl2d.Colored_Vertex
    offset: int = 0
    for offset < len(triangles) {
        count: int = min(CHUNK, len(triangles) - offset)
        for i in 0 ..< count {
            vertex: ui.AaVertex = triangles[offset + i]
            converted[i] = {ui_default.PaintPoint(painter, vertex.position), {color.r, color.g, color.b, u8(f32(color.a) * vertex.coverage + 0.5)}}
        }
        karl2d.draw_colored_triangles(converted[:count])
        offset += count
    }
}

// The font of the face the painter is set to: of its set of fonts (PainterUseFonts), else the one font it was made with, else the font of Karl2D
@(private)
fontOf :: proc(painter: ^ui_default.Painter) -> karl2d.Font {
    if painter.fonts != nil { return (cast(^Fonts)painter.fonts).faces[painter.face] }
    if painter.user == nil { return karl2d.FONT_DEFAULT }
    return (cast(^karl2d.Font)painter.user)^
}

// The draw and measure procs of the painter: a large text goes to the title font of the skin, every other one is drawn as it is
@(private)
textTitled :: proc(painter: ^ui_default.Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
    title, ordinary := titleCovers(painter)
    if !ui_default.TitleDraw(painter, title, ordinary, text, position, size, color, textFaced, measureFaced) { textFaced(painter, text, position, size, color) }
}

@(private)
measureTitled :: proc(painter: ^ui_default.Painter, text: string, size: f32) -> ui.Vec2 {
    title, ordinary := titleCovers(painter)
    measured, large := ui_default.TitleMeasure(painter, title, ordinary, text, size, measureFaced)
    return measured if large else measureFaced(painter, text, size)
}

// A text in the face the painter is set to, the characters it lacks in the fallback font of the skin
@(private)
textFaced :: proc(painter: ^ui_default.Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
    scale: f32 = ui_default.PainterScale(painter)
    point: ui.Vec2 = ui_default.PaintPoint(painter, position)
    if first, second := coversOf(painter); font.FallbackNeeded(first, second, text) {
        rest: string = text
        for run in font.FallbackNext(first, second, size * scale, &rest) {
            face: karl2d.Font = (cast(^Fonts)painter.fonts).faces[.FALLBACK if run.second else painter.face]
            karl2d.draw_text(run.text, {offCenter(point.x), offCenter(point.y + run.drop)}, run.size, color, face)
            point.x += karl2d.measure_text(run.text, run.size, face).x
        }
        return
    }
    karl2d.draw_text(text, {offCenter(point.x), offCenter(point.y)}, size * scale, color, fontOf(painter))
}

@(private)
measureFaced :: proc(painter: ^ui_default.Painter, text: string, size: f32) -> ui.Vec2 {
    scale: f32 = ui_default.PainterScale(painter)
    if first, second := coversOf(painter); font.FallbackNeeded(first, second, text) {
        width: f32
        rest: string = text
        for run in font.FallbackNext(first, second, size * scale, &rest) {
            width += karl2d.measure_text(run.text, run.size, (cast(^Fonts)painter.fonts).faces[.FALLBACK if run.second else painter.face]).x
        }
        return {width / scale, size}
    }
    return karl2d.measure_text(text, size * scale, fontOf(painter)) / scale
}

// What the title font of the skin has characters for (an empty cover without one), and the face the painter is set to
@(private)
titleCovers :: proc(painter: ^ui_default.Painter) -> (title: font.FontCover, ordinary: font.FontCover) {
    if painter.fonts == nil { return }
    fonts: ^Fonts = cast(^Fonts)painter.fonts
    return fonts.covers[.TITLE], fonts.covers[painter.face]
}

// What the face the painter is set to has characters for, and the fallback font (an empty cover without one)
@(private)
coversOf :: proc(painter: ^ui_default.Painter) -> (first: font.FontCover, second: font.FontCover) {
    if painter.fonts == nil { return }
    fonts: ^Fonts = cast(^Fonts)painter.fonts
    return fonts.covers[painter.face], fonts.covers[.FALLBACK]
}

// The size of the window in logical units: pass the UI scale of the painter (`ui_default.PainterScale(&painter)`)
ScreenSize :: proc(scale: f32 = 1) -> ui.Vec2 {
    return {f32(karl2d.get_screen_width()), f32(karl2d.get_screen_height())} / scale
}

// What Karl2D knows of this frame (call it after karl2d.update), for ui.UiBegin. The pointer is given in logical units: pass the UI scale of the painter.
InputPoll :: proc(scale: f32 = 1) -> ui.Input {
    input: ui.Input = {
        mouse_position = karl2d.get_mouse_position() / scale,
        mouse_down = karl2d.mouse_button_is_held(.Left),
        mouse_pressed = karl2d.mouse_button_went_down(.Left),
        mouse_released = karl2d.mouse_button_went_up(.Left),
        middle_down = karl2d.mouse_button_is_held(.Middle),
        middle_pressed = karl2d.mouse_button_went_down(.Middle),
        right_pressed = karl2d.mouse_button_went_down(.Right),
        touch = len(karl2d.get_touches()) > 0,      // a finger (Karl2D also makes it the left button): the ui has no hover, scrolls by dragging and opens the context menu by a long press (ui touch.odin)
    }
    if touches := karl2d.get_touches(); len(touches) > 1 { input.touch_count, input.touch_second = len(touches), touches[1].position / scale }
    ctrl: bool = karl2d.key_is_held(.Left_Control) || karl2d.key_is_held(.Right_Control) || karl2d.key_is_held(.Left_Super) || karl2d.key_is_held(.Right_Super)
    if karl2d.key_is_held(.Left_Shift) || karl2d.key_is_held(.Right_Shift) { input.modifiers += {.SHIFT} }
    if ctrl { input.modifiers += {.CTRL} }
    if karl2d.key_is_held(.Left_Alt) || karl2d.key_is_held(.Right_Alt) { input.modifiers += {.ALT} }
    for event in karl2d.get_events() {
        #partial switch e in event {
        case karl2d.Event_Mouse_Wheel:
            input.wheel.y += e.delta
        case karl2d.Event_Typed_Rune:
            // printable characters only: a control character (backspace, enter) arrives as a key
            if e.typed >= 32 && e.typed != 127 && !ctrl {
                encoded, width := encodeRune(e.typed)
                if int(input.text_count) + width <= ui.INPUT_TEXT_CAPACITY {
                    for i in 0 ..< width {
                        input.text[input.text_count] = encoded[i]
                        input.text_count += 1
                    }
                }
            }
        }
    }
    keys: [ui.Key]karl2d.Keyboard_Key = {
        .BACKSPACE = .Backspace, .DELETE = .Delete, .LEFT = .Left, .RIGHT = .Right, .HOME = .Home, .END = .End,
        .ENTER = .Enter, .ESCAPE = .Escape, .TAB = .Tab,
    }
    for key in ui.Key {
        if karl2d.key_went_down(keys[key], allow_repeat = true) { input.keys += {key} }
    }
    input.actions = ui.KeyMapActions(KeyMapOf(), inputProbe, nil, input.modifiers)
    return input
}

// The hotkeys of the ui as data, in the numbers of Karl2D (a key is `u16(karl2d.Keyboard_Key)`, a pad button `u16(karl2d.Gamepad_Button)`): Godot's default input map from the keyboard and
// the first gamepad (d-pad, A accepts, B cancels, the shoulders are next and previous) and the shortcuts of the editors. A program changes the table with `ui.KeyMapSet(ui_karl2d.KeyMapOf(), ...)`.
KeyMapDefault :: proc() -> ui.KeyMap {
    k :: proc(key: karl2d.Keyboard_Key) -> u16 { return u16(key) }
    p :: proc(button: karl2d.Gamepad_Button) -> u16 { return u16(button) }
    return ui.KeyMapFromCodes(
        {
            enter = k(.Enter), space = k(.Space), escape = k(.Escape), tab = k(.Tab),
            up = k(.Up), down = k(.Down), left = k(.Left), right = k(.Right), page_up = k(.Page_Up), page_down = k(.Page_Down), home = k(.Home), end = k(.End),
            f2 = k(.F2), c = k(.C), x = k(.X), v = k(.V), a = k(.A), d = k(.D), z = k(.Z), y = k(.Y), i = k(.I), r = k(.R),
            backspace = k(.Backspace), delete = k(.Delete),
        },
        {
            present = true, up = p(.Left_Face_Up), down = p(.Left_Face_Down), left = p(.Left_Face_Left), right = p(.Left_Face_Right),
            accept = p(.Right_Face_Down), cancel = p(.Right_Face_Right), previous = p(.Left_Shoulder), next = p(.Right_Shoulder),
        },
    )
}

@(private)
keymap: ui.KeyMap
@(private)
keymap_ready: bool

// The table every call of InputPoll goes through; the default one until a program changes it
KeyMapOf :: proc() -> ^ui.KeyMap {
    if !keymap_ready {
        keymap, keymap_ready = KeyMapDefault(), true
    }
    return &keymap
}

// What went down in this frame, for the table. The arrows, the page keys and the deleting keys repeat while held, like in a text editor.
@(private)
inputProbe :: proc(user: rawptr, device: ui.InputDevice, code: u16) -> bool {
    switch device {
    case .KEYBOARD:
        key: karl2d.Keyboard_Key = karl2d.Keyboard_Key(code)
        #partial switch key {
        case .Up, .Down, .Left, .Right, .Page_Up, .Page_Down, .Backspace, .Delete: return karl2d.key_went_down(key, allow_repeat = true)
        }
        return karl2d.key_went_down(key)
    case .MOUSE:
        return karl2d.mouse_button_went_down(karl2d.Mouse_Button(code))
    case .GAMEPAD:
        return karl2d.is_gamepad_active(0) && karl2d.gamepad_button_went_down(0, karl2d.Gamepad_Button(code))
    case .NONE:
    }
    return false
}

// Pictures of the program's own for `ui.Glyph.texture` (a button of a pad) and `ui.Image.texture` (a preview, a logo): register a Karl2D texture and put the number it gives in there. The textures stay the program's.
TEXTURE_SLOTS :: 32

@(private)
textures: [TEXTURE_SLOTS]karl2d.Texture
@(private)
texture_count: int

// A texture for a picture that is shown much smaller than it is (immediate_ui/image_smooth.odin): with smaller copies of itself, blended, its edges clamped. `rgba` is 4 bytes per pixel, top row first.
// The copies are made with `allocator` and given back before it returns. The texture is the program's: unload it after TextureUnregister. TEXTURE_NONE when it cannot be made.
TextureSmooth :: proc(rgba: []u8, width: int, height: int, allocator: runtime.Allocator = context.temp_allocator) -> karl2d.Texture {
    buffer: []u8 = make([]u8, ui.ImageMipmapBytes(width, height), allocator)
    defer delete(buffer, allocator)
    count: int = ui.ImageMipmaps(rgba, width, height, buffer)
    if count == 0 || count > ui.IMAGE_MIPMAPS { return karl2d.TEXTURE_NONE }
    images: [ui.IMAGE_MIPMAPS]karl2d.Image
    at: int = 0
    for level in 0 ..< count {
        size: [2]int = ui.ImageMipmapSize(width, height, level)
        images[level] = {pixels = slice.reinterpret([]karl2d.Color, buffer[at:at + size.x * size.y * 4]), width = size.x, height = size.y}
        at += size.x * size.y * 4
    }
    texture, ok := karl2d.load_texture_from_mipmap_images(images[:count])
    if !ok { return karl2d.TEXTURE_NONE }
    karl2d.set_texture_filter(texture, .Linear)
    karl2d.set_texture_wrap(texture, .Clamp)
    return texture
}

// The number of a texture for `ui.Glyph.texture` and `ui.Image.texture` (0 when all TEXTURE_SLOTS are taken). The same texture gets the same number.
TextureRegister :: proc(texture: karl2d.Texture) -> u32 {
    for i in 0 ..< texture_count {
        if textures[i] == texture { return u32(i + 1) }
    }
    for i in 0 ..< texture_count {
        if textures[i] == {} { textures[i] = texture; return u32(i + 1) }
    }
    if texture_count >= TEXTURE_SLOTS { return 0 }
    textures[texture_count] = texture
    texture_count += 1
    return u32(texture_count)
}

// Gives the number of a texture back before the program unloads it (previews that come and go): the next texture may get it. Nothing is unloaded here.
TextureUnregister :: proc(number: u32) {
    if number > 0 && int(number) <= texture_count { textures[number - 1] = {} }
}

@(private)
encodeRune :: proc(character: rune) -> (bytes: [4]u8, width: int) {
    value: u32 = u32(character)
    switch {
    case value < 0x80:
        return {u8(value), 0, 0, 0}, 1
    case value < 0x800:
        return {u8(0xC0 | value >> 6), u8(0x80 | value & 0x3F), 0, 0}, 2
    case value < 0x10000:
        return {u8(0xE0 | value >> 12), u8(0x80 | (value >> 6) & 0x3F), u8(0x80 | value & 0x3F), 0}, 3
    }
    return {u8(0xF0 | value >> 18), u8(0x80 | (value >> 12) & 0x3F), u8(0x80 | (value >> 6) & 0x3F), u8(0x80 | value & 0x3F)}, 4
}

// Sets the mouse cursor to what the ui says the pointer is over (call after UiEnd)
ApplyCursor :: proc(ctx: ^ui.Context) {
    cursor: karl2d.Standard_Cursor
    switch ui.UiCursor(ctx) {
    case .ARROW: cursor = .Default
    case .TEXT: cursor = .Text
    case .HAND: cursor = .Hand
    case .RESIZE_HORIZONTAL: cursor = .Resize_EW
    case .RESIZE_VERTICAL: cursor = .Resize_NS
    case .RESIZE_DIAGONAL_NWSE: cursor = .Resize_NWSE
    case .RESIZE_DIAGONAL_NESW: cursor = .Resize_NESW
    case .NOT_ALLOWED: cursor = .Not_Allowed
    }
    karl2d.set_cursor(cursor)
}
