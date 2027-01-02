package demo_karl2d

// The texture of the demo "pictures in dialogs" that is shown much smaller than it is, made by immediate_ui/glue_karl2d.

import ui_karl2d "../glue_karl2d"
import demo_common "../demo_common"
import karl2d "../../karl2d"

@(private="file")
texture: karl2d.Texture

smooth_picture :: proc() -> demo_common.SmoothPicture {
	return {
		load = proc(rgba: []u8, width: int, height: int) -> rawptr {
			texture = ui_karl2d.TextureSmooth(rgba, width, height)
			return &texture if texture != karl2d.TEXTURE_NONE else nil
		},
		unload = proc() { karl2d.destroy_texture(texture) },
	}
}
