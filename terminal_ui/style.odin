package tui

// What one cell of the screen looks like: colors, attributes, and the character in it.

ColorKind :: enum u8 {
    DEFAULT,                                             // what the terminal uses without being told (its own theme)
    INDEXED,                                             // 0..15 the terminal's theme colors, 16..255 the fixed palette (`r` holds the index)
    RGB,
}

Color :: struct {
    kind: ColorKind,
    r, g, b: u8,
}

COLOR_DEFAULT :: Color{}
COLOR_BLACK :: Color{kind = .INDEXED, r = 0}
COLOR_RED :: Color{kind = .INDEXED, r = 1}
COLOR_GREEN :: Color{kind = .INDEXED, r = 2}
COLOR_YELLOW :: Color{kind = .INDEXED, r = 3}
COLOR_BLUE :: Color{kind = .INDEXED, r = 4}
COLOR_MAGENTA :: Color{kind = .INDEXED, r = 5}
COLOR_CYAN :: Color{kind = .INDEXED, r = 6}
COLOR_WHITE :: Color{kind = .INDEXED, r = 7}
COLOR_GRAY :: Color{kind = .INDEXED, r = 8}
COLOR_BRIGHT_RED :: Color{kind = .INDEXED, r = 9}
COLOR_BRIGHT_GREEN :: Color{kind = .INDEXED, r = 10}
COLOR_BRIGHT_YELLOW :: Color{kind = .INDEXED, r = 11}
COLOR_BRIGHT_BLUE :: Color{kind = .INDEXED, r = 12}
COLOR_BRIGHT_MAGENTA :: Color{kind = .INDEXED, r = 13}
COLOR_BRIGHT_CYAN :: Color{kind = .INDEXED, r = 14}
COLOR_BRIGHT_WHITE :: Color{kind = .INDEXED, r = 15}

TuiColorIndexed :: proc(index: u8) -> Color {
    return {kind = .INDEXED, r = index}
}

TuiColorRgb :: proc(r, g, b: u8) -> Color {
    return {kind = .RGB, r = r, g = g, b = b}
}

Attr :: enum u8 {
    BOLD,
    DIM,
    ITALIC,
    UNDERLINE,
    BLINK,
    REVERSE,
    STRIKE,
}

Attrs :: bit_set[Attr;u8]

Style :: struct {
    fg: Color,
    bg: Color,
    attrs: Attrs,
}

// Which part of a character a cell is: a wide character (Chinese, emoji) takes two cells, the head holds it, the tail only keeps the place.
CellPart :: enum u8 {
    NARROW,
    HEAD,
    TAIL,
}

// The zero value is an empty cell (a space in the default colors), so storage that was just allocated is a valid blank screen.
Cell :: struct {
    character: rune,                                     // the first character of what the cell shows
    style: Style,
    part: CellPart,
    cluster: u16,                                        // 0, or the entry of the Tui's cluster table that holds all characters of a multi character cluster (see cluster.odin)
    link: u16,                                           // 0, or the entry of the Tui's link table with the url this cell links to (see link.odin)
}

// A value no drawing makes: a terminal screen that is filled with it differs from every frame, so the first one is drawn whole.
CELL_UNKNOWN :: Cell{character = 0x110000}

TuiCharacter :: proc(cell: Cell) -> rune {
    return ' ' if cell.character == 0 else cell.character
}
