package font_raylib

// Everything a program needs to draw text with the font library in one value: the face, an atlas, a renderer and their memory, made once (the allocator is yours) and used by a user
// interface that places text by a box: the size is the height of the line (what a measured text is high), the position is the top left corner of the box.
//
//     system: font_raylib.TextSystem
//     font_raylib.TextSystemInit(&system, #load("Roboto.ttf"), .SLUG)          // after InitWindow
//     font_raylib.TextSystemDraw(&system, "Hello", {20, 20}, 20, rl.WHITE)      // a line 20 pixels high with its top left corner at (20, 20)
//     size := font_raylib.TextSystemMeasure(&system, "Hello", 20)

import "base:runtime"
import rl "vendor:raylib"
import font ".."

TEXT_SYSTEM_ATLAS_ROWS :: 16
TEXT_SYSTEM_VERTICES :: 6 * 2048

TextSystem :: struct {
    face: font.Font,
    atlas: font.Atlas,
    renderer: Renderer,
    allocator: runtime.Allocator,
    texels: []f32,
    slots: []i32,
    vertices: []font.TextVertex,
    faces: [font.ATLAS_FACES - 1]font.Font,     // the faces after the regular one (TextSystemAddFace): bold, italic, bold italic, and the ones a program adds
    face_slots: [font.ATLAS_FACES - 1][]i32,
}

// `bytes` is the font file (it has to live as long as the system); the atlas is `rows` rows of 4096 texels (16 bytes each).
TextSystemInit :: proc(system: ^TextSystem, bytes: []u8, method: font.Method, rows: int = TEXT_SYSTEM_ATLAS_ROWS, allocator := context.allocator) -> bool {
    system^ = {allocator = allocator}
    if !font.FontInit(&system.face, bytes) { return false }
    system.texels = make([]f32, 4 * font.ATLAS_WIDTH * rows, allocator)
    system.slots = make([]i32, font.FontSlotCount(&system.face), allocator)
    system.vertices = make([]font.TextVertex, TEXT_SYSTEM_VERTICES, allocator)
    font.AtlasInit(&system.atlas, &system.face, method, system.texels, system.slots)
    return RendererInit(&system.renderer, &system.atlas, system.vertices)
}

// Adds a face: `index` 1 bold, 2 italic, 3 bold italic of the family, 4 and above any other font (another weight, a code face, an icon font). `bytes` is the font file (it has to live as long
// as the system). A rich text with [b] or [i] then uses the real face instead of striking or slanting the regular one; plain text picks a face with `TextOptions.face`. A text in another
// face is measured and placed with the numbers of that face (TextSystemMeasure and TextSystemDraw look at `options.face`).
TextSystemAddFace :: proc(system: ^TextSystem, index: int, bytes: []u8) -> bool {
    if index < 1 || index >= font.ATLAS_FACES { return false }
    face: ^font.Font = &system.faces[index - 1]
    if !font.FontInit(face, bytes) { return false }
    system.face_slots[index - 1] = make([]i32, font.FontSlotCount(face), system.allocator)
    return font.AtlasAddFace(&system.atlas, index, face, system.face_slots[index - 1])
}

// Takes a face away (a program that changes its fonts while it runs): another font can have the place. Text that is collected but not drawn yet keeps its glyphs.
TextSystemRemoveFace :: proc(system: ^TextSystem, index: int) {
    if index < 1 || index >= font.ATLAS_FACES { return }
    font.AtlasRemoveFace(&system.atlas, index)
    delete(system.face_slots[index - 1], system.allocator)
    system.face_slots[index - 1] = nil
}

// Loads an atlas that was baked ahead (font.AtlasWrite, `odin run vector_font/tool/bake`) so that the glyphs in it are not baked at run time. Call it before the first text; false when the bytes are not an
// atlas of this font and method.
TextSystemUsePrebaked :: proc(system: ^TextSystem, bytes: []u8) -> bool {
    return font.AtlasRead(&system.atlas, bytes)
}

TextSystemDestroy :: proc(system: ^TextSystem) {
    RendererDestroy(&system.renderer)
    delete(system.texels, system.allocator)
    delete(system.slots, system.allocator)
    delete(system.vertices, system.allocator)
    for slots in system.face_slots { delete(slots, system.allocator) }
    system^ = {}
}

// The size of the text in pixels, for a line `line_height` pixels high
TextSystemMeasure :: proc(system: ^TextSystem, text: string, line_height: f32, options: font.TextOptions = {}) -> [2]f32 {
    face: ^font.Font = font.AtlasFace(&system.atlas, int(options.face))
    ppem, _ := font.TextBox(face, line_height)
    return font.TextMeasure(face, text, ppem, options)
}

// Draws the text in a box whose top left corner is `position` (pixels, y down)
TextSystemDraw :: proc(system: ^TextSystem, text: string, position: [2]f32, line_height: f32, color: rl.Color, options: font.TextOptions = {}) {
    ppem, baseline := font.TextBox(font.AtlasFace(&system.atlas, int(options.face)), line_height)
    options := options
    options.snap_to_pixels = true
    DrawText(&system.renderer, text, {position.x, position.y + baseline}, ppem, color, options)
}
