package demo_raylib

// The texture of the demo "pictures in dialogs" that is shown much smaller than it is, made by immediate_ui/glue_raylib.

import ui_raylib "../glue_raylib"
import demo_common "../demo_common"
import rl "vendor:raylib"

@(private="file")
texture: rl.Texture2D

smooth_picture :: proc() -> demo_common.SmoothPicture {
	return {
		load = proc(rgba: []u8, width: int, height: int) -> rawptr {
			texture = ui_raylib.TextureSmooth(rgba, width, height)
			return &texture if texture.id != 0 else nil
		},
		unload = proc() { rl.UnloadTexture(texture) },
	}
}
