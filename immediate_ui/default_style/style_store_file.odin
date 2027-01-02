#+build !js
package ui_default

// A StyleStore of a folder: `<folder>/<name>.style`, one file for each style, in the text of ThemeText. The folder is made when the first style is saved. For the demos (odin_utilities/immediate_ui/styles)
// and for an application that keeps its styles next to itself; a web build has no files and keeps its own store.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

STYLE_EXTENSION :: ".style"
STYLE_FOLDER_LENGTH :: 256

FileStore :: struct {
    folder: [STYLE_FOLDER_LENGTH]u8,
    length: int,
}

// A store over the folder (it is copied: a literal or a temporary string will do). The `FileStore` has to live as long as it is used.
FileStyleStoreMake :: proc(file_store: ^FileStore, folder: string) -> StyleStore {
    file_store.length = copy(file_store.folder[:], folder)
    return {user = file_store, list = fileList, load = fileLoad, save = fileSave, delete = fileDelete, load_fonts = fileLoadFonts, save_fonts = fileSaveFonts,
        load_font_bytes = fileLoadFontBytes, save_font_bytes = fileSaveFontBytes}
}

@(private)
filePath :: proc(store: ^StyleStore, name: string) -> (path: string, ok: bool) {
    if !StyleNameValid(name) { return "", false }
    file_store: ^FileStore = cast(^FileStore)store.user
    return fmt.tprintf("%s/%s%s", string(file_store.folder[:file_store.length]), name, STYLE_EXTENSION), true
}

@(private)
fileList :: proc(store: ^StyleStore, names: ^StyleNames) {
    names.count = 0
    file_store: ^FileStore = cast(^FileStore)store.user
    entries, err := os.read_all_directory_by_path(string(file_store.folder[:file_store.length]), context.temp_allocator)
    if err != nil { return }
    found: [dynamic]string
    found.allocator = context.temp_allocator
    for entry in entries {
        if entry.type == .Directory || !strings.has_suffix(entry.name, STYLE_EXTENSION) { continue }
        name: string = entry.name[:len(entry.name) - len(STYLE_EXTENSION)]
        if StyleNameValid(name) { append(&found, name) }
    }
    slice.sort(found[:])
    for name in found { StyleNamesAdd(names, name) }
}

@(private)
fileLoad :: proc(store: ^StyleStore, name: string, theme: ^Theme) -> bool {
    path, ok := filePath(store, name)
    if !ok { return false }
    data, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil { return false }
    applied, _ := ThemeParse(string(data), theme)
    return applied > 0
}

@(private)
fileSave :: proc(store: ^StyleStore, name: string, theme: ^Theme) -> bool {
    path, ok := filePath(store, name)
    if !ok { return false }
    file_store: ^FileStore = cast(^FileStore)store.user
    os.make_directory_all(string(file_store.folder[:file_store.length]))
    buffer: [4096]u8
    text: string = ThemeText(theme, buffer[:])
    // the font lines of the file stay as they are (a theme saved alone does not take the fonts away)
    all: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_string(&all, text)
    if old, err := os.read_entire_file(path, context.temp_allocator); err == nil {
        rest: string = string(old)
        for line in nextLine(&rest) {
            if strings.has_prefix(trimSpace(line), "font_") { writeLine(&all, line) }
        }
    }
    return os.write_entire_file(path, all.buf[:]) == nil
}

@(private)
writeLine :: proc(builder: ^strings.Builder, line: string) {
    strings.write_string(builder, line)
    if !strings.has_suffix(line, "\n") { strings.write_byte(builder, '\n') }
}

FONT_LINES_SIZE :: len(Face) * (FONT_FILE_LENGTH + 40)

@(private)
fileLoadFonts :: proc(store: ^StyleStore, name: string, fonts: ^SkinFonts) -> bool {
    path, ok := filePath(store, name)
    if !ok { return false }
    data, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil { return false }
    fonts^ = {}
    SkinFontsParse(string(data), fonts)
    return true
}

// The colors of the file stay, the names of the fonts are replaced; font files in the style stay as long as a face names them
@(private)
fileSaveFonts :: proc(store: ^StyleStore, name: string, fonts: ^SkinFonts) -> bool {
    return fileFontsWrite(store, name, fonts, nil, true)
}

@(private)
fileLoadFontBytes :: proc(store: ^StyleStore, name: string, fonts: ^SkinFonts, bytes: ^SkinFontBytes, allocator := context.allocator) -> bool {
    path, ok := filePath(store, name)
    if !ok { return false }
    data, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil { return false }
    fonts^ = {}
    SkinFontsParse(string(data), fonts)
    SkinFontsDecode(string(data), fonts, bytes, allocator)
    file_store: ^FileStore = cast(^FileStore)store.user
    skinFontsReadMissing(fonts, string(file_store.folder[:file_store.length]), bytes, allocator)
    return true
}

@(private)
fileSaveFontBytes :: proc(store: ^StyleStore, name: string, bytes: ^SkinFontBytes) -> bool {
    fonts: SkinFonts
    return fileLoadFonts(store, name, &fonts) && fileFontsWrite(store, name, &fonts, bytes, false)
}

// The file again with its colors, the names of `fonts`, and the font files: the ones it has (`keep`), or `bytes`
@(private)
fileFontsWrite :: proc(store: ^StyleStore, name: string, fonts: ^SkinFonts, bytes: ^SkinFontBytes, keep: bool) -> bool {
    path, ok := filePath(store, name)
    if !ok { return false }
    old, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil { return false }
    colors, data: strings.Builder = strings.builder_make(context.temp_allocator), strings.builder_make(context.temp_allocator)
    rest: string = string(old)
    for line in nextLine(&rest) {
        trimmed: string = trimSpace(line)
        if !strings.has_prefix(trimmed, "font_") {
            writeLine(&colors, line)
            continue
        }
        if !keep { continue }
        file, _ := fontData(trimmed) or_continue
        for face in Face {
            if SkinFontFile(fonts, face) == file {
                writeLine(&data, line)
                break
            }
        }
    }
    font_lines: [FONT_LINES_SIZE]u8
    strings.write_string(&colors, SkinFontsText(fonts, font_lines[:]))
    strings.write_string(&colors, strings.to_string(data))
    if bytes != nil { strings.write_string(&colors, SkinFontsEncode(fonts, bytes, context.temp_allocator)) }
    return os.write_entire_file(path, colors.buf[:]) == nil
}

@(private)
fileDelete :: proc(store: ^StyleStore, name: string) -> bool {
    path, ok := filePath(store, name)
    if !ok { return false }
    return os.remove(path) == nil
}
