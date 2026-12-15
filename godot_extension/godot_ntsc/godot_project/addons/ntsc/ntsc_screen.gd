@tool
class_name NtscScreen
extends ColorRect
## The effect as a canvas shader. Two uses:
## - over a game (2D or 3D, UI included when this is on top of it): put it last, in a CanvasLayer, covering the screen; it reads what is behind it.
## - on a picture of its own (`source`): a video, a SubViewport texture, a television inside the world (render this in a SubViewport and give that to a material).
## Works with the Compatibility renderer too, where the compositor does not.
## The colour part of the camera is drawn here (exposure, white balance, saturation: `ntsc_camera_screen.gdshaderinc`); the rest of the camera and the compression need compute passes: use the compositor or `process_image` for them.

@export var look: NtscLook:
	set(value):
		if look != null and look.changed.is_connected(_rebuild):
			look.changed.disconnect(_rebuild)
		look = value
		if look != null:
			look.changed.connect(_rebuild)
		_rebuild()
## The picture to treat. Nothing: whatever is behind this node.
@export var source: Texture2D:
	set(value):
		var kind_changed := (source == null) != (value == null)
		source = value
		if kind_changed:
			_rebuild()
		elif material != null:
			material.set_shader_parameter("source_texture", source)

const CORE := "res://addons/ntsc/shaders/ntsc_core.gdshaderinc"
const CAMERA := "res://addons/ntsc/shaders/ntsc_camera_screen.gdshaderinc"

var _camera := false

var _table: ImageTexture
var _table_rows := 0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rebuild()


## A new shader with only the stages of the look in it.
func _rebuild() -> void:
	if look == null or look.processor() == null:
		material = null
		return
	var code := "shader_type canvas_item;\nrender_mode unshaded;\n"
	var defines := look.stage_defines()
	_camera = defines.has("NTSC_CAMERA")
	for define in defines:
		code += "#define %s\n" % define
	code += "uniform vec4 p[26];\nuniform sampler2D tape_table : filter_nearest;\n"
	if source == null:
		code += "uniform sampler2D source_texture : hint_screen_texture, filter_linear;\n"
	else:
		code += "uniform sampler2D source_texture : filter_linear;\n"
	code += "#define NTSC_RAW(at) textureLod(source_texture, at, 0.0).rgb\n"
	if _camera:
		# the meter of the camera looks at the whole picture, from every fetch (a shader has no globals)
		code += "uniform vec4 cam[6];\n"
		code += "#include \"%s\"\n" % CAMERA
		code += "#define NTSC_FETCH(at) ntsc_cam_apply(NTSC_RAW(at))\n"
	else:
		code += "#define NTSC_FETCH(at) NTSC_RAW(at)\n"
	code += "#include \"%s\"\n" % CORE
	if source == null:
		# SCREEN_UV is where this pixel is in what is behind; the size of that picture follows from the pixel size
		code += "void fragment() { %sCOLOR = vec4(ntsc_effect(SCREEN_UV, 1.0 / SCREEN_PIXEL_SIZE), 1.0); }\n" % ("" if _camera else "")
	else:
		code += "uniform vec2 target_size;\nvoid fragment() { %sCOLOR = vec4(ntsc_effect(UV, target_size), 1.0); }\n" % ("" if _camera else "")
	var shader := Shader.new()
	shader.code = code
	var made := ShaderMaterial.new()
	made.shader = shader
	material = made
	if source != null:
		made.set_shader_parameter("source_texture", source)
	_table_rows = 0
	_update()


func _process(_delta: float) -> void:
	_update()


func _update() -> void:
	if material == null or look == null or not is_inside_tree():
		return
	var target := Vector2i(size) if source != null else Vector2i(get_viewport().get_visible_rect().size)
	if target.x <= 0 or target.y <= 0:
		return
	var data := look.gpu_data(target, look.current_frame())
	if data.is_empty():
		return
	var image := Image.create_from_data(4, look.tape_rows, false, Image.FORMAT_RGBAF, data[1])
	if _table == null or _table_rows != look.tape_rows:
		_table = ImageTexture.create_from_image(image)
		_table_rows = look.tape_rows
	else:
		_table.update(image)
	var parameters: PackedFloat32Array = data[0]
	var vectors: Array[Vector4] = []
	for k in 26:
		vectors.append(Vector4(parameters[k * 4], parameters[k * 4 + 1], parameters[k * 4 + 2], parameters[k * 4 + 3]))
	material.set_shader_parameter("p", vectors)
	if _camera:
		var capture := look.capture_data(target, look.current_frame())
		var numbers: Array[Vector4] = []
		for k in 6:
			numbers.append(Vector4(capture[k * 4], capture[k * 4 + 1], capture[k * 4 + 2], capture[k * 4 + 3]) if capture.size() >= 24 else Vector4())
		material.set_shader_parameter("cam", numbers)
	material.set_shader_parameter("tape_table", _table)
	if source != null:
		material.set_shader_parameter("target_size", Vector2(target))
