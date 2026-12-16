@tool
class_name NtscScreen
extends ColorRect
## The effect as a canvas shader. Two uses:
## - over a game (2D or 3D, UI included when this is on top of it): put it last, in a CanvasLayer, covering the screen; it reads what is behind it.
## - on a picture of its own (`source`): a video, a SubViewport texture, a television inside the world (render this in a SubViewport and give that to a material).
## Works with the Compatibility renderer too, where the compositor does not.
## The colour part of the camera is drawn here (exposure, white balance, saturation: `ntsc_camera_screen.gdshaderinc`) and a fast approximation of the block codec (`ntsc_codec_screen.gdshaderinc`: block means, the first cosines, quantised with the look's steps); the rest of the camera and the exact codec need compute passes: use the compositor or `process_image` for them.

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
		source = value
		_rebuild()
## How the block codec is drawn. Fast: one pass, block means and the first cosines (any picture, the screen too). Accurate: the codec's own transform for every pixel, in passes of their own the size of the capture picture, the camera first; it needs a `source` texture with mipmaps, blocks of up to 16 and a look without rate control, else the fast one is drawn.
@export_enum("Fast", "Accurate") var codec_tier: int = 0:
	set(value):
		codec_tier = value
		_rebuild()

const CORE := "res://addons/ntsc/shaders/ntsc_core.gdshaderinc"
const CAMERA := "res://addons/ntsc/shaders/ntsc_camera_screen.gdshaderinc"
const CODEC := "res://addons/ntsc/shaders/ntsc_codec_screen.gdshaderinc"

const CODEC_PASSES := "res://addons/ntsc/shaders/ntsc_codec_passes.gdshaderinc"
const PASS_NAMES: Array[String] = ["FEED", "ROWS", "DOWN", "UP", "COLUMNS"]
const RATE_EVERY := 8
const RATE_NAMES: Array[String] = ["GRAD0", "GRAD1", "SAMPLES", "BITS", "FIT"]
const RATE_SIZES: Array[Vector2i] = [Vector2i(2, 2), Vector2i(2, 2), Vector2i(128, 128), Vector2i(16, 8), Vector2i(2, 2)]

var _camera := false
var _codec := false
var _passes: Array[SubViewport] = []      # the accurate codec: five viewports the size of the capture picture, each nested in the one that reads it (the engine draws the inner ones first)
var _pass_rects: Array[ColorRect] = []
var _pass_names: Array[String] = []
var _pass_materials: Array[ShaderMaterial] = []
var _pass_codings: Array[int] = []
var _pass_age := 0                         # frames since the passes were made (the first ones have no frame before to keep)
var _cdata: ImageTexture                   # the data of the look as floats, for the lost blocks and the bit errors
var _tables: ImageTexture                  # the transform and the quantiser steps of the accurate codec

var _table: ImageTexture
var _table_rows := 0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rebuild()


## A new shader with only the stages of the look in it.
func _rebuild() -> void:
	_drop_pass()
	if look == null or look.processor() == null:
		material = null
		return
	var code := "shader_type canvas_item;\nrender_mode unshaded;\n"
	var defines := look.stage_defines()
	_camera = defines.has("NTSC_CAMERA")
	# the codec of the screen shader is the block one with a plain quantiser: the block colours and the rate control are not drawn
	_codec = false
	if defines.has("NTSC_COMPRESSION"):
		var sample := look.compression_data(Vector2i(640, 480), 0)
		# the block codec without a rate control: with one the steps are searched for (compositor only)
		var block := sample.size() > 68 and sample[0] < 0.5
		var rated := sample.size() > 68 and (sample[60] > 0.0 or sample[61] > 0.0)
		_codec = block and not rated
		if block and codec_tier == 1 and source != null and sample[1] <= 16.0 and sample[4] <= 4.0 and sample[64] <= 0.0 and sample[67] <= 0.0 and (sample[9] <= 0.0 or sample[8] < 2.5) and is_inside_tree():
			_make_pass(defines.has("NTSC_CAMERA"), look.capture_data(Vector2i(640, 480), 0)[16] > 0.0, sample[5] > 0.5, sample[7] > 0.0, int(sample[4]), sample[15] > 0.0, int(sample[8]) if sample[9] > 0.0 else -1, rated, sample[60] > 0.0)
			_camera = false
			_codec = false
	# sharpening reads a blurred picture from the mip levels
	var sharp := false
	if _camera and not _codec:
		var look_capture := look.capture_data(Vector2i(640, 480), 0)
		sharp = look_capture.size() > 17 and look_capture[16] > 0.0
	for define in defines:
		code += "#define %s\n" % define
	code += "uniform vec4 p[26];\nuniform sampler2D tape_table : filter_nearest;\n"
	if source == null:
		code += "uniform sampler2D source_texture : hint_screen_texture, filter_linear%s;\n" % ("_mipmap" if _codec or sharp else "")
	else:
		# the picture of the accurate codec is in hard pixels of the capture picture
		code += "uniform sampler2D source_texture : filter_%s;\n" % ("nearest" if not _passes.is_empty() else "linear_mipmap" if _codec or sharp else "linear")
	if _passes.is_empty():
		code += "#define NTSC_RAW(at) textureLod(source_texture, at, 0.0).rgb\n"
	else:
		# the picture of the accurate codec is the middle of a larger texture
		code += "uniform vec4 crop;\n#define NTSC_RAW(at) textureLod(source_texture, (at) * crop.xy + crop.zw, 0.0).rgb\n"
	if _camera:
		# the meter of the camera looks at the whole picture, from every fetch (a shader has no globals)
		code += "uniform vec4 cam[6];\n"
		if sharp:
			code += "#define NTSC_CAM_SHARPEN\n"
		code += "#include \"%s\"\n" % CAMERA
		if _codec:
			code += "#define NTSC_CODEC_CAMERA\n"
	if _codec:
		code += "uniform vec4 cdc[4];\n#include \"%s\"\n" % CODEC
		code += "#define NTSC_FETCH(at) ntsc_codec_fetch(at)\n"
	elif _camera:
		code += "#define NTSC_FETCH(at) ntsc_cam_apply_at(NTSC_RAW(at), at)\n"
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
	if _codec:
		var codec := look.compression_data(target, look.current_frame())
		var capture := look.capture_data(target, look.current_frame())
		var area := int(codec[1] * codec[1]) if codec.size() > 68 else 0
		if area > 0 and codec.size() >= 68 + 3 * area and capture.size() > 1:
			# the quantiser steps as the codec rounds them (without a rate control to scale them)
			var step := func(table: int, k: int) -> float: return maxf(1.0, floorf(codec[68 + table * area + k] + 0.5))
			var plan: Array[Vector4] = [
				Vector4(codec[1], codec[2], codec[3], 0.0),
				Vector4(capture[0], capture[1], codec[16], codec[17]),
				Vector4(step.call(1, 0), step.call(1, 1), step.call(1, int(codec[1])), step.call(1, int(codec[1]) + 1)),
				Vector4(step.call(2, 0), 0.0, 0.0, 0.0)]
			material.set_shader_parameter("cdc", plan)
	if _camera:
		var capture := look.capture_data(target, look.current_frame())
		var numbers: Array[Vector4] = []
		for k in 6:
			numbers.append(Vector4(capture[k * 4], capture[k * 4 + 1], capture[k * 4 + 2], capture[k * 4 + 3]) if capture.size() >= 24 else Vector4())
		material.set_shader_parameter("cam", numbers)
	material.set_shader_parameter("tape_table", _table)
	if not _passes.is_empty():
		_update_pass(target)
	if source != null:
		material.set_shader_parameter("target_size", Vector2(target))


func _drop_pass() -> void:
	if not _passes.is_empty():
		_passes[_passes.size() - 1].queue_free()
		_passes.clear()
		_pass_rects.clear()
		_pass_names.clear()
		_pass_materials.clear()
		_pass_codings.clear()
		_pass_age = 0


## The passes of the accurate codec: nested SubViewports, each with a rect whose shader is one of the passes of `ntsc_codec_passes.gdshaderinc`; the last one holds the picture.
func _make_pass(with_camera: bool, sharp: bool, smooth: bool, deblock: bool, codings: int, errors: bool, loss: int, rated: bool, squeeze: bool) -> void:
	var inner: SubViewport = null
	var names: Array[String] = PASS_NAMES.duplicate()
	if errors:
		names.append("ERRORS")
	if smooth:
		names.append("UPSAMPLE")
	if deblock:
		names.append("DEBLOCK 0")
		names.append("DEBLOCK 1")
	# every generation is the same chain again on the picture the one before made
	var chain := names.duplicate()
	var coding_of: Array[int] = []
	coding_of.resize(chain.size())
	coding_of.fill(0)
	for coding in range(1, codings):
		names.append_array(chain)
		for _i in chain.size():
			coding_of.append(coding)
	if rated:
		# the steps are searched for once, from the transform of the first coding before it is quantised; every coding and the deblocking use them
		var at := 2
		for k in RATE_NAMES.size():
			if k < 2 and not squeeze:
				continue
			names.insert(at, RATE_NAMES[k])
			coding_of.insert(at, 0)
			at += 1
	var feed_view: SubViewport = null
	var rows_view: SubViewport = null
	var fit_view: SubViewport = null
	var grad_view: SubViewport = null
	for index in names.size():
		var name := names[index]
		var coding := coding_of[index]
		var rate_pass := RATE_NAMES.has(name)
		var rate_size: Vector2i = RATE_SIZES[RATE_NAMES.find(name)] if rate_pass else Vector2i(64, 64)
		var uses_rate := rated and (name == "DOWN" or name.begins_with("DEBLOCK"))
		var drops := loss >= 0 and coding == 0 and name == "COLUMNS"
		var viewport := SubViewport.new()
		viewport.disable_3d = true
		viewport.transparent_bg = false
		viewport.use_hdr_2d = true
		viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		if drops and loss == 0:
			# a lost block is not written: the texture keeps the picture of the frame before
			viewport.render_target_clear_mode = SubViewport.CLEAR_MODE_NEVER
		viewport.size = rate_size
		var rect := ColorRect.new()
		rect.size = Vector2(rate_size)
		viewport.add_child(rect)
		if inner != null:
			# the last made is the outermost: it holds the one before, which the engine draws first
			viewport.add_child(inner)
		# alpha is data in the rate passes: it must not blend
		var code := "shader_type canvas_item;\nrender_mode unshaded, blend_disabled;\n#define NTSC_PASS_%s\n" % name.get_slice(" ", 0)
		if name.contains(" "):
			code += "#define NTSC_AXIS %s\n" % name.get_slice(" ", 1)
		if name == "COLUMNS" and (smooth or deblock or coding < codings - 1):
			code += "#define NTSC_UNCLAMPED\n"
		if drops:
			code += "#define NTSC_LOSS\n"
		if name == "FEED" and inner != null:
			code += "#define NTSC_FEED_PREV\n"
		if uses_rate:
			code += "#define NTSC_RATE\n"
		code += "uniform vec4 cdc[3];\nuniform sampler2D tables : filter_nearest;\nuniform sampler2D cdata : filter_nearest;\n"
		if inner == null:
			code += "uniform sampler2D source_texture : filter_linear_mipmap;\n#define NTSC_RAW(at) textureLod(source_texture, at, 0.0).rgb\n"
			if with_camera:
				code += "uniform vec4 cam[6];\n#define NTSC_CODEC_CAMERA\n%s#include \"%s\"\n" % [("#define NTSC_CAM_SHARPEN\n" if sharp else ""), CAMERA]
		else:
			code += "uniform sampler2D prev : filter_nearest;\n"
		if name == "SAMPLES" or name == "GRAD0":
			code += "uniform sampler2D feed : filter_nearest;\n"
		if name == "BITS" and squeeze:
			code += "#define NTSC_SQUEEZE\nuniform sampler2D grad : filter_nearest;\n"
		if name == "GRAD0" or name == "GRAD1":
			code += "uniform vec2 grid;\n"
		if uses_rate:
			code += "uniform sampler2D rate : filter_nearest;\n"
		if rate_pass:
			code += "#include \"%s\"\nvoid fragment() { COLOR = ntsc_pass(floor(UV * %s)); }\n" % [CODEC_PASSES, "grid" if name.begins_with("GRAD") else "vec2(%d, %d)" % [rate_size.x, rate_size.y]]
		else:
			code += "#include \"%s\"\nvoid fragment() { vec4 made = ntsc_pass(floor(UV * (cdc[1].xy + 2.0 * cdc[2].yz)) - cdc[2].yz); if (made.a < 0.5) { discard; } COLOR = made; }\n" % CODEC_PASSES
		var shader := Shader.new()
		shader.code = code
		var made := ShaderMaterial.new()
		made.shader = shader
		if inner != null:
			# the quantiser reads the transform, not the rate control that was drawn after it
			made.set_shader_parameter("prev", (rows_view if (name == "DOWN" and rated and coding == 0) or name == "SAMPLES" else inner).get_texture())
		if name == "SAMPLES" or name == "GRAD0":
			made.set_shader_parameter("feed", feed_view.get_texture())
		if name == "BITS" and squeeze:
			made.set_shader_parameter("grad", grad_view.get_texture())
		if name == "GRAD1":
			grad_view = viewport
		if uses_rate:
			made.set_shader_parameter("rate", fit_view.get_texture())
		if name == "FEED" and inner == null:
			feed_view = viewport
		elif name == "ROWS" and coding == 0:
			rows_view = viewport
		elif name == "FIT":
			fit_view = viewport
		rect.material = made
		_pass_names.append(name)
		_passes.append(viewport)
		_pass_rects.append(rect)
		_pass_materials.append(made)
		_pass_codings.append(coding)
		inner = viewport
	add_child(inner)


func _update_pass(target: Vector2i) -> void:
	var frame := look.current_frame()
	var codec := look.compression_data(target, frame)
	var capture := look.capture_data(target, frame)
	var n := int(codec[1]) if codec.size() > 68 else 0
	if n <= 0 or capture.size() < 2:
		return
	var small := Vector2i(int(capture[0]), int(capture[1]))
	var area := n * n
	var values := PackedFloat32Array()
	values.resize(16 * 48)
	for plane in 3:
		for v in n:
			for u in n:
				values[(plane * 16 + v) * 16 + u] = codec[68 + plane * area + v * n + u]
	var image := Image.create_from_data(16, 48, false, Image.FORMAT_RF, values.to_byte_array())
	if _tables == null:
		_tables = ImageTexture.create_from_image(image)
	else:
		_tables.update(image)
	# the border holds the blocks that start before the picture or end after it
	var border := Vector2(n * codec[2], n * codec[3])
	var cwidth := 2048
	var crows := (codec.size() + cwidth - 1) / cwidth
	var cfloats := codec.duplicate()
	cfloats.resize(crows * cwidth)
	var cimage := Image.create_from_data(cwidth, crows, false, Image.FORMAT_RF, cfloats.to_byte_array())
	if _cdata == null or _cdata.get_height() != crows:
		_cdata = ImageTexture.create_from_image(cimage)
	else:
		_cdata.update(cimage)
	var plan: Array[Vector4] = [Vector4(n, codec[2], codec[3], codec[6]), Vector4(small.x, small.y, codec[16], codec[17]), Vector4(codec[7], border.x, border.y, 1.0 if _pass_age < 2 else 0.0)]
	var numbers: Array[Vector4] = []
	if capture.size() >= 24:
		for k in 6:
			numbers.append(Vector4(capture[k * 4], capture[k * 4 + 1], capture[k * 4 + 2], capture[k * 4 + 3]))
	for k in _passes.size():
		var full := small + Vector2i(border) * 2
		var name := _pass_names[k]
		if name == "GRAD0" or name == "GRAD1":
			# tiles of 8 x 8 pixels, then of 8 x 8 tiles
			var tiles := (small + Vector2i(7, 7)) / 8
			if name == "GRAD1":
				tiles = (tiles + Vector2i(7, 7)) / 8
			if _passes[k].size != tiles:
				_passes[k].size = tiles
				_pass_rects[k].size = Vector2(tiles)
		elif not RATE_NAMES.has(name) and _passes[k].size != full:
			_passes[k].size = full
			_pass_rects[k].size = Vector2(full)
		if name == "SAMPLES" or name == "BITS" or name == "FIT":
			# the search is the dearest part and the factor moves slowly: every RATE_EVERY frames (and on the first ones)
			_passes[k].render_target_update_mode = SubViewport.UPDATE_ONCE if _pass_age < 3 or _pass_age % RATE_EVERY == 0 else SubViewport.UPDATE_DISABLED
		var made := _pass_materials[k]
		var own: Array[Vector4] = plan.duplicate()
		var coding := _pass_codings[k]
		own[1] = Vector4(small.x, small.y, codec[16 + 2 * coding], codec[17 + 2 * coding])
		made.set_shader_parameter("cdc", own)
		made.set_shader_parameter("tables", _tables)
		made.set_shader_parameter("cdata", _cdata)
		if name == "GRAD0" or name == "GRAD1":
			made.set_shader_parameter("grid", Vector2(_passes[k].size))
		if k == 0:
			made.set_shader_parameter("source_texture", source)
			if not numbers.is_empty():
				made.set_shader_parameter("cam", numbers)
	_pass_age += 1
	material.set_shader_parameter("source_texture", _passes[_passes.size() - 1].get_texture())
	# the picture is the middle of the last texture
	var whole := Vector2(small) + border * 2.0
	material.set_shader_parameter("crop", Vector4(small.x / whole.x, small.y / whole.y, border.x / whole.x, border.y / whole.y))
