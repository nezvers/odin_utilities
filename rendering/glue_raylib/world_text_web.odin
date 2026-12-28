#+build js
package render_raylib

// No labels in the world on the web (no instanced programs there, as no overlays): the load fails and the caller keeps the screen labels.

import rl "vendor:raylib"
import rp "../projected"

WorldText :: struct {
    atlas:  rp.TextAtlas,
    glyphs: []rp.TextGlyph,
}

WorldTextLoad :: proc(t: ^WorldText, font_data: []u8, glyphs: []rp.TextGlyph) -> bool { return false }
WorldTextUnload :: proc(t: ^WorldText) {}
WorldTextDraw :: proc(t: ^WorldText, glyphs: []rp.TextGlyph, view_proj, view: rl.Matrix, width, height: int) {}
