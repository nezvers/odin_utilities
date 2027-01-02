package ui_default

// A skin is a style (the `Theme`) and the fonts it is drawn in: one font file for each face of the painter (regular, strong, italic, mono, ...). A face with no file is the built in one (Inter and
// JetBrains Mono), so a skin may change only the strong face, or all of them. The fonts are named in the same `<name>.style` file as the colors, as lines `font_<face> = <file>`; a relative file is
// read from the folder of the style (the program decides: see SkinFontsRead in skin_files.odin).
//
//     fonts: ui_default.SkinFonts
//     ui_default.SkinFontSet(&fonts, .STRONG, "fonts/Lato-Bold.ttf")
//     store.save_fonts(&store, "my skin", &fonts)                    // the same file as the theme of that name; store.load_fonts(...) brings them back
//
// The style file can also hold the font files themselves, as lines `font_data <file> = <bytes> <base64>` (a file that several faces use is there once): such a style looks the same on any computer, without
// the files. `store.save_font_bytes` puts them in, `store.load_font_bytes` reads every face from the style, else from its file; `odin run immediate_ui/tool/styles -- --embed <file>` does it for a style
// that is there. A program without files (a web page) takes the text of a style from `#load`: ThemeParse, SkinFontsParse, SkinFontsDecode.
//
// `.FALLBACK` is no face to draw in but the font of the characters the other faces lack: `font_fallback = NotoSansThai.ttf` shows Thai in every text of the ui. Inter and JetBrains Mono have latin,
// greek and cyrillic letters. There is no built in fallback: a font for Chinese is ten times as big as this library. How the two fonts share a line: vector_font/fallback.odin.
//
// `.TITLE` is the font of the large texts: `font_title = Display.ttf` gives titles a look of their own while the small text stays easy to read (title_font.odin), `title_size = 24` in the same file
// says from which size on (`Theme.title_size`, else 20).
//
// A style may also say how big the whole ui is: `scale = 1.25` is a quarter bigger, text, controls and spacing together (`Theme.scale`, a field of the theme like its colors).
//
// `ui_kit.UseSkinFonts` draws in them for the demos, `glue_karl2d.FontsLoad` and `glue_raylib.FontsLoad` take the bytes.
//
// Limits: the names of widgets that are not made of parts are measured in the regular face, so a strong face that is much wider than the regular one overflows them (give such a control a size); two sizes of fonts at most, and only for the regular and the strong face (title_font.odin); one fallback font for all the faces (its letters are not bold in a strong text), no right to left text and no joined letters; the icons are always Lucide; a font in the style file makes it a third bigger than the font (whoever gets the style gets the font: its license has to allow that);
//     a file that cannot be read or is not a font leaves the built in face.

import "core:encoding/base64"
import "core:fmt"
import "core:strconv"
import "core:strings"

FONT_FILE_LENGTH :: 128

SkinFonts :: struct {
    files: [Face][FONT_FILE_LENGTH]u8,
    lengths: [Face]int,                 // 0: the built in font
}

// The bytes of the font files of a skin, a face with no bytes is the built in one (SkinFontsRead in skin_files.odin and SkinFontsDecode make them)
SkinFontBytes :: [Face][]u8

// The key of a face in the style file: "regular", "strong", "italic", "mono", "mono_strong", "strong_italic", "mono_italic", "mono_strong_italic", and "fallback" and "title"
FaceKey :: proc(face: Face) -> string {
    switch face {
    case .REGULAR: return "regular"
    case .STRONG: return "strong"
    case .ITALIC: return "italic"
    case .MONO: return "mono"
    case .MONO_STRONG: return "mono_strong"
    case .STRONG_ITALIC: return "strong_italic"
    case .MONO_ITALIC: return "mono_italic"
    case .MONO_STRONG_ITALIC: return "mono_strong_italic"
    case .FALLBACK: return "fallback"
    case .TITLE: return "title"
    }
    return ""
}

SkinFontFile :: proc(fonts: ^SkinFonts, face: Face) -> string {
    return string(fonts.files[face][:fonts.lengths[face]])
}

// Names the file of a face ("" goes back to the built in one). False when the name is too long.
SkinFontSet :: proc(fonts: ^SkinFonts, face: Face, file: string) -> bool {
    if len(file) > FONT_FILE_LENGTH { return false }
    fonts.lengths[face] = copy(fonts.files[face][:], file)
    return true
}

SkinFontsCount :: proc(fonts: ^SkinFonts) -> (count: int) {
    for face in Face {
        if fonts.lengths[face] > 0 { count += 1 }
    }
    return
}

// The lines of the fonts that have a file (nothing for the built in ones)
SkinFontsText :: proc(fonts: ^SkinFonts, out: []u8) -> string {
    length: int
    put :: proc(out: []u8, length: ^int, text: string) {
        length^ += copy(out[length^:], text)
    }
    for face in Face {
        if fonts.lengths[face] == 0 { continue }
        put(out, &length, "font_")
        put(out, &length, FaceKey(face))
        put(out, &length, " = ")
        put(out, &length, SkinFontFile(fonts, face))
        put(out, &length, "\n")
    }
    return string(out[:length])
}

// The font lines of a style text into `fonts` (a face the text does not name is left as it is). The number of lines that named a font.
SkinFontsParse :: proc(text: string, fonts: ^SkinFonts) -> (applied: int) {
    rest: string = text
    for whole in nextLine(&rest) {
        line: string = trimSpace(whole)
        if len(line) < 6 || line[:5] != "font_" { continue }
        equals: int = -1
        for i in 0 ..< len(line) {
            if line[i] == '=' {
                equals = i
                break
            }
        }
        if equals < 0 { continue }
        key: string = trimSpace(line[5:equals])
        value: string = trimSpace(line[equals + 1:])
        for face in Face {
            if FaceKey(face) == key && SkinFontSet(fonts, face, value) {
                applied += 1
                break
            }
        }
    }
    return
}

// The next line of a text with its line break, for a loop
@(private)
nextLine :: proc(rest: ^string) -> (line: string, ok: bool) {
    if len(rest) == 0 { return "", false }
    newline: int = strings.index_byte(rest^, '\n')
    end: int = len(rest) if newline < 0 else newline + 1
    line, rest^ = rest[:end], rest[end:]
    return line, true
}

@(private)
trimSpace :: proc(text: string) -> string {
    start, end: int = 0, len(text)
    for start < end && (text[start] == ' ' || text[start] == '\t' || text[start] == '\r') { start += 1 }
    for end > start && (text[end - 1] == ' ' || text[end - 1] == '\t' || text[end - 1] == '\r' || text[end - 1] == '\n') { end -= 1 }
    return text[start:end]
}

// The lines of a style text that are not font lines (a store that rewrites the fonts keeps the colors, and the other way round)
SkinTextWithoutFonts :: proc(text: string, out: []u8) -> string {
    length: int
    rest: string = text
    for whole in nextLine(&rest) {
        if strings.has_prefix(trimSpace(whole), "font_") { continue }
        length += copy(out[length:], whole)
        if whole[len(whole) - 1] != '\n' && length < len(out) {
            out[length] = '\n'
            length += 1
        }
    }
    return string(out[:length])
}

// The lines that hold the font files: `bytes` of every face that names a file, a file once however many faces use it. Made with `allocator`.
SkinFontsEncode :: proc(fonts: ^SkinFonts, bytes: ^SkinFontBytes, allocator := context.allocator) -> string {
    builder: strings.Builder = strings.builder_make(allocator)
    for face in Face {
        file: string = SkinFontFile(fonts, face)
        if file == "" || len(bytes[face]) == 0 { continue }
        written: bool
        for other in Face {
            if other == face { break }
            if len(bytes[other]) > 0 && SkinFontFile(fonts, other) == file { written = true }
        }
        if written { continue }
        fmt.sbprintf(&builder, "font_data %s = %d ", file, len(bytes[face]))
        base64.encode_into(strings.to_writer(&builder), bytes[face])
        strings.write_byte(&builder, '\n')
    }
    return strings.to_string(builder)
}

// The bytes of every face whose file is in the text of a style. The other faces have none: the built in font, or the file (`store.load_font_bytes` reads it). What `bytes` held is freed; data that is
// damaged counts as not there. The bytes are made with `allocator`; `SkinFontBytesFree` gives them back.
SkinFontsDecode :: proc(text: string, fonts: ^SkinFonts, bytes: ^SkinFontBytes, allocator := context.allocator) -> (read: int) {
    SkinFontBytesFree(bytes, allocator)
    rest: string = text
    for whole in nextLine(&rest) {
        file, value := fontData(trimSpace(whole)) or_continue
        space: int = strings.index_byte(value, ' ')
        if space < 0 { continue }
        size := strconv.parse_int(value[:space], 10) or_continue
        for face in Face {
            // each face has bytes of its own: they are freed face by face
            if SkinFontFile(fonts, face) != file || bytes[face] != nil { continue }
            data, error := base64.decode(trimSpace(value[space:]), allocator = allocator)
            if error != nil || len(data) != size || size == 0 {
                delete(data, allocator)
                break
            }
            bytes[face] = data
            read += 1
        }
    }
    return
}

SkinFontBytesFree :: proc(bytes: ^SkinFontBytes, allocator := context.allocator) {
    for face in Face {
        if bytes[face] != nil { delete(bytes[face], allocator) }
        bytes[face] = nil
    }
}

// The file and the value of a `font_data <file> = <value>` line. The last " = " counts: a file name may hold one, the value does not.
@(private)
fontData :: proc(line: string) -> (file: string, value: string, ok: bool) {
    FONT_DATA :: "font_data "
    if !strings.has_prefix(line, FONT_DATA) { return }
    equals: int = strings.last_index(line, " = ")
    if equals < len(FONT_DATA) { return }
    return trimSpace(line[len(FONT_DATA):equals]), trimSpace(line[equals + 3:]), true
}
