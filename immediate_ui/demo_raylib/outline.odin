package demo_raylib

// The painter of the demo "outline text": the text of the ui from the outlines of its fonts through immediate_ui/glue_raylib, as a program without the demo kit does it.

import ui_default "../default_style"
import ui_raylib "../glue_raylib"
import font_raylib "../../vector_font/glue_raylib"
import demo_common "../demo_common"

@(private="file")
system: ^font_raylib.TextSystem        // 500 KB: it holds a parsed font per face

outline_text :: proc() -> demo_common.OutlineText {
	return {
		begin = proc(painter: ^ui_default.Painter, fallback: []u8, title: []u8) -> bool {
			system = new(font_raylib.TextSystem)
			if !font_raylib.TextSystemInit(system, ui_raylib.INTER_REGULAR, .SLUG) { free(system); return false }
			ui_raylib.PainterInit(painter)
			ui_raylib.PainterUseVectorText(painter, system)
			if ui_raylib.PainterUseVectorFonts(painter, system, fallback, title) { return true }
			font_raylib.TextSystemDestroy(system)
			free(system)
			return false
		},
		end = proc() {
			font_raylib.TextSystemDestroy(system)
			free(system)
			system = nil
		},
	}
}
