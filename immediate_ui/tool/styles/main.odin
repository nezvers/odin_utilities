package main

// Writes the styles that come with the library into odin_utilities/immediate_ui/styles: `odin run immediate_ui/tool/styles`. `dark.style` and `light.style` are the two default themes as text (the files the demos and
// a `StyleStore` loads), nothing else in the folder is touched. Run it again after a field is added to Theme, then commit the files.
//
//   odin run immediate_ui/tool/styles -- --embed <file.style>       puts the font files the style names into it: it looks the same on any computer without them
//   odin run immediate_ui/tool/styles -- --take-out <file.style>    takes them out again, the style names them only

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import ui_default "../../default_style"

FOLDER :: #directory + "../../styles"

main :: proc() {
    if len(os.args) > 1 {
        if len(os.args) != 3 || (os.args[1] != "--embed" && os.args[1] != "--take-out") || !strings.has_suffix(os.args[2], ui_default.STYLE_EXTENSION) {
            fmt.eprintln("styles [--embed <file.style> | --take-out <file.style>]")
            os.exit(2)
        }
        if !fonts_in_style(os.args[2], os.args[1] == "--embed") { os.exit(1) }
        return
    }
    file_store: ui_default.FileStore
    store: ui_default.StyleStore = ui_default.FileStyleStoreMake(&file_store, FOLDER)
    dark, light: ui_default.Theme = ui_default.THEME_DARK, ui_default.THEME_LIGHT
    ok: bool = store.save(&store, "dark", &dark) && store.save(&store, "light", &light)
    if !ok {
        fmt.eprintln("could not write the styles to", FOLDER)
        os.exit(1)
    }
    fmt.println("wrote dark.style and light.style to", FOLDER)
}

// Puts the font files of a style into it or takes them out. A font that cannot be read is an error, and the style stays as it was.
fonts_in_style :: proc(path: string, embed: bool) -> bool {
    file_store: ui_default.FileStore
    store: ui_default.StyleStore = ui_default.FileStyleStoreMake(&file_store, filepath.dir(path))
    name: string = strings.trim_suffix(filepath.base(path), ui_default.STYLE_EXTENSION)
    fonts: ui_default.SkinFonts
    bytes: ui_default.SkinFontBytes
    defer ui_default.SkinFontBytesFree(&bytes)
    if !store.load_font_bytes(&store, name, &fonts, &bytes) {
        fmt.eprintln("cannot read", path)
        return false
    }
    if ui_default.SkinFontsCount(&fonts) == 0 {
        fmt.eprintln(path, "names no font (a line such as `font_regular = Lato.ttf`)")
        return false
    }
    // the fonts are taken out only when their files are there: the style may hold the last copy
    if !embed { ui_default.SkinFontsRead(&fonts, filepath.dir(path), &bytes) }
    total: int
    for face in ui_default.Face {
        file: string = ui_default.SkinFontFile(&fonts, face)
        if file == "" { continue }
        if bytes[face] == nil {
            fmt.eprintfln("cannot read the font %s of the face %s%s", file, ui_default.FaceKey(face), "" if embed else ": it would be lost")
            return false
        }
        total += 1
    }
    if !store.save_font_bytes(&store, name, &bytes if embed else nil) {
        fmt.eprintln("cannot write", path)
        return false
    }
    fmt.printfln("%s: the fonts of %d faces are %s", path, total, "in the style" if embed else "read from their files")
    return true
}
