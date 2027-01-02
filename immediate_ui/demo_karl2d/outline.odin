package demo_karl2d

// The painter of the demo "outline text": the text of the ui from the outlines of its fonts through immediate_ui/glue_karl2d, as a program without the demo kit does it.

import ui_default "../default_style"
import ui_karl2d "../glue_karl2d"
import font_karl2d "../../vector_font/glue_karl2d"
import demo_common "../demo_common"

@(private="file")
system: ^font_karl2d.TextSystem        // 500 KB: it holds a parsed font per face

outline_text :: proc() -> demo_common.OutlineText {
	return {
		begin = proc(painter: ^ui_default.Painter, fallback: []u8, title: []u8) -> bool {
			system = new(font_karl2d.TextSystem)
			if !font_karl2d.TextSystemInit(system, ui_karl2d.INTER_REGULAR, .SLUG) { free(system); return false }
			ui_karl2d.PainterInit(painter)
			ui_karl2d.PainterUseVectorText(painter, system)
			if ui_karl2d.PainterUseVectorFonts(painter, system, fallback, title) { return true }
			font_karl2d.TextSystemDestroy(system)
			free(system)
			return false
		},
		end = proc() {
			font_karl2d.TextSystemDestroy(system)
			free(system)
			system = nil
		},
	}
}
