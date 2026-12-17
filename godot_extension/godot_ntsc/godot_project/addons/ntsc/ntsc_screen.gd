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
const GRAIN := "res://addons/ntsc/shaders/ntsc_camera_grain.gdshaderinc"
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

# A datamosh hold (NtscLook.hold_datamosh) on a `source` picture: two slots take turns, each a viewport the size of the source that holds the decoder's picture (alpha: the luma of the
# source of that step) with the viewport of the block vectors nested in it. Only while the look is held; the screen then reads the slot instead of `source`.
var _hold_slots: Array[Dictionary] = []
var _hold_frame := -1                      # the source frame the last step was made for
var _hold_turn := 0
var _hold_id := -1                         # NtscLook.hold_count() the slots started from
var _hold_serial := -1                     # the serial of the screen picture the hold started from
var _hold_base_texture: ImageTexture
var _sensor := 0                           # a one chip sensor read through the screen shader: 1 the webcam's mosaic (NTSC_CAM_MOSAIC), 2 the camcorder's lines (NTSC_CAM_LINES)
var _weave := false                       # an interlaced camera: the odd lines are those of the frame before (NTSC_CAM_WEAVE)
var _weave_slots: Array[SubViewport] = []  # copies of the source, one for each of the last two frames
var _weave_turn := 0
var _weave_frame := -1
var _weave_prev: Texture2D
var _slow := false                        # a camera slower than the source: it keeps its picture until it takes the next one
var _slow_viewport: SubViewport
var _slow_frame := -1
var _alias := false                       # a sensor that takes points of a picture it is shrunk from (NTSC_CAM_ALIAS)
var _reduce := false                      # the camera's noise reduction is on (NTSC_CAM_REDUCE)
var _grain_viewport: SubViewport          # the grain of a one chip sensor drawn once a frame at the capture size, read by every fetch (NTSC_CAM_GRAIN_TEXTURE)
var _grain_seed := -1
var _shown: Texture2D                      # what the shader reads as the source: the slot while held, else `source`


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rebuild()


func _sensor_defines(weave := false) -> String:
	if _sensor == 0 and not weave and not _alias:
		return ""
	var text := "#define NTSC_RAW_PLAIN(at) %s\n" % ("ntsc_cam_alias_with(at, %s)" % ("true" if _sensor == 0 else "false") if _alias else "textureLod(source_texture, at, 0.0).rgb")
	if _alias:
		text += "#define NTSC_CAM_ALIAS\n"
	if _sensor == 1:
		text += "#define NTSC_CAM_MOSAIC\n"
	elif _sensor == 2:
		text += "#define NTSC_CAM_LINES\n"
	if weave:
		text += "#define NTSC_CAM_WEAVE\nuniform sampler2D prev_texture : filter_nearest;\n"
	return text


## A new shader with only the stages of the look in it.
func _rebuild() -> void:
	_drop_pass()
	_grain_free()
	if look == null or look.processor() == null:
		material = null
		return
	var code := "shader_type canvas_item;\nrender_mode unshaded;\n"
	var defines := look.stage_defines()
	_camera = defines.has("NTSC_CAMERA")
	# the codec of the screen shader is the block one with a plain quantiser: the block colours and the rate control are not drawn
	_codec = false
	var reduce_capture := look.capture_data(Vector2i(640, 480), 0) if _camera else PackedFloat32Array()
	_reduce = reduce_capture.size() > 10 and reduce_capture[10] > 0.0
	_sensor = int(reduce_capture[20]) if reduce_capture.size() > 20 and int(reduce_capture[20]) <= 2 else 0
	_weave = source != null and reduce_capture.size() > 21 and reduce_capture[21] > 1.5
	_alias = reduce_capture.size() > 5 and reduce_capture[3] > 0.0
	_slow = source != null and reduce_capture.size() > 19 and reduce_capture[19] > 0.5
	if defines.has("NTSC_COMPRESSION"):
		var sample := look.compression_data(Vector2i(640, 480), 0)
		# the block codec without a rate control: with one the steps are searched for (compositor only)
		var block := sample.size() > 68 and sample[0] < 0.5
		var rated := sample.size() > 68 and (sample[60] > 0.0 or sample[61] > 0.0)
		_codec = block and not rated
		if block and codec_tier == 1 and source != null and sample[1] <= 16.0 and sample[4] <= 4.0 and sample[64] == 0.0 and sample[67] <= 0.0 and (sample[9] <= 0.0 or sample[8] < 3.5) and is_inside_tree():
			_make_pass(defines.has("NTSC_CAMERA"), look.capture_data(Vector2i(640, 480), 0)[16] > 0.0, sample[5] > 0.5, sample[7] > 0.0, int(sample[4]), sample[15] > 0.0, int(sample[8]) if sample[9] > 0.0 else -1, rated, sample[60] > 0.0)
			_camera = false
			_codec = false
			_weave = false
	if _codec:
		_reduce = false   # the fast codec reads the camera at every tap
		_sensor = 0
		_weave = false
		_alias = false
	# sharpening reads a blurred picture from the mip levels
	var sharp := false
	if _camera and not _codec:
		var look_capture := look.capture_data(Vector2i(640, 480), 0)
		sharp = look_capture.size() > 17 and look_capture[16] > 0.0
	for define in defines:
		code += "#define %s\n" % define
	code += "uniform vec4 p[26];\nuniform sampler2D tape_table : filter_nearest;\n"
	if source == null:
		code += "uniform sampler2D source_texture : hint_screen_texture, filter_linear%s;\n" % ("_mipmap" if _codec or sharp or _alias or _sensor != 0 else "")
	else:
		# the picture of the accurate codec is in hard pixels of the capture picture
		code += "uniform sampler2D source_texture : filter_%s;\n" % ("nearest" if not _passes.is_empty() else "linear_mipmap" if _codec or sharp or _alias or _sensor != 0 else "linear")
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
		if _reduce:
			code += "#define NTSC_CAM_REDUCE\n"
		code += _sensor_defines(_weave)
		if _sensor != 0 and is_inside_tree():
			code += "#define NTSC_CAM_GRAIN_TEXTURE\n"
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
		made.set_shader_parameter("source_texture", _shown if _shown != null else source)
		if _weave and _weave_prev != null:
			made.set_shader_parameter("prev_texture", _weave_prev)
	_table_rows = 0
	_update()


func _process(_delta: float) -> void:
	_slow_step()
	_weave_step()
	_hold_step()
	_update()


const HOLD_VECTORS := """shader_type canvas_item;
render_mode unshaded, blend_disabled;
uniform sampler2D source_texture : filter_nearest;
uniform sampler2D prev : filter_nearest;
float luma(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }
// the difference of a block of this source and the block of the one before moved by v, every second sample of every second row (mosh.odin, MOSH_SEARCH)
float cost(ivec2 block, ivec2 v, float bias, float limit) {
	if (abs(v.x) > 16 || abs(v.y) > 16) {
		return 1e30;
	}
	ivec2 size = textureSize(source_texture, 0);
	float sum = 0.0;
	for (int y = block.y; y < min(block.y + 16, size.y); y += 2) {
		for (int x = block.x; x < min(block.x + 16, size.x); x += 2) {
			sum += abs(luma(texelFetch(source_texture, ivec2(x, y), 0).rgb) - texelFetch(prev, clamp(ivec2(x, y) + v, ivec2(0), size - 1), 0).a);
		}
		if (sum + bias >= limit) {
			break;
		}
	}
	return sum + bias;
}
void fragment() {
	ivec2 block = ivec2(floor(UV * vec2(textureSize(source_texture, 0)) / 16.0)) * 16;
	ivec2 best = ivec2(0);
	float best_cost = cost(block, best, -12.0, 1e30);
	const ivec2 ways[4] = ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
	for (int step_size = 8; step_size >= 1; step_size /= 2) {
		bool moved = true;
		for (int guard = 0; moved && guard < 8; guard++) {
			moved = false;
			for (int k = 0; k < 4; k++) {
				ivec2 v = best + ways[k] * step_size;
				float c = cost(block, v, 0.0, best_cost);
				if (c < best_cost) {
					best_cost = c;
					best = v;
					moved = true;
				}
			}
		}
	}
	COLOR = vec4(vec2(best), 0.0, 1.0);
}
"""

# mode 0: the picture is the source, 1: the picture of the screen the hold began from, 2: the picture before moved by the vector of its block
const HOLD_STEP := """shader_type canvas_item;
render_mode unshaded, blend_disabled;
uniform sampler2D source_texture : filter_nearest;
uniform sampler2D prev : filter_nearest;
uniform sampler2D vectors : filter_nearest;
uniform sampler2D base : filter_linear;
uniform int mode;
void fragment() {
	ivec2 size = textureSize(source_texture, 0);
	ivec2 pixel = ivec2(floor(UV * vec2(size)));
	vec3 now = texelFetch(source_texture, pixel, 0).rgb;
	vec3 rgb = now;
	if (mode == 1) {
		rgb = texture(base, UV).rgb;
	} else if (mode == 2) {
		ivec2 v = ivec2(texelFetch(vectors, pixel / 16, 0).xy);
		rgb = texelFetch(prev, clamp(pixel + v, ivec2(0), size - 1), 0).rgb;
	}
	COLOR = vec4(rgb, dot(now, vec3(0.299, 0.587, 0.114)));
}
"""


## A SubViewport that holds a copy of `source` each time it is told to draw once.
func _copy_viewport(size: Vector2i) -> SubViewport:
	var viewport := SubViewport.new()
	viewport.disable_3d = true
	viewport.transparent_bg = true
	viewport.use_hdr_2d = true
	viewport.size = size
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var copy := TextureRect.new()
	copy.texture = source
	copy.size = Vector2(size)
	copy.stretch_mode = TextureRect.STRETCH_SCALE
	copy.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	viewport.add_child(copy)
	add_child(viewport)
	return viewport


func _slow_free() -> void:
	if _slow_viewport != null:
		_slow_viewport.queue_free()
		_slow_viewport = null
		_slow_frame = -1
		if _shown != null and not look.is_datamosh_held():
			_shown = null
			_rebuild()


## A camera slower than the source takes one picture and keeps it until the source frame it holds changes ([7] of the capture data).
func _slow_step() -> void:
	if not _slow or source == null or look == null or not is_inside_tree() or look.is_datamosh_held():
		if _slow_viewport != null:
			_slow_free()
		return
	var size := Vector2i(source.get_size())
	if size.x <= 0 or size.y <= 0:
		return
	if _slow_viewport != null and _slow_viewport.size != size:
		_slow_free()
	var fresh := _slow_viewport == null
	if fresh:
		_slow_viewport = _copy_viewport(size)
	var capture := look.capture_data(size, look.current_frame())
	var held := int(capture[7]) if capture.size() > 7 else 0
	if held != _slow_frame or fresh:
		_slow_frame = held
		_slow_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	var shown := _slow_viewport.get_texture()
	if _shown != shown:
		_shown = shown
		if _passes.is_empty():
			material.set_shader_parameter("source_texture", shown)
		elif not _pass_materials.is_empty():
			_pass_materials[0].set_shader_parameter("source_texture", shown)


func _weave_free() -> void:
	for slot in _weave_slots:
		slot.queue_free()
	_weave_slots.clear()
	_weave_frame = -1
	_weave_prev = null


## Keeps the last two source pictures for the fields: a copy is drawn once for every new frame, the shader reads the one drawn before.
func _weave_step() -> void:
	if not _weave or source == null or look == null or not is_inside_tree():
		if not _weave_slots.is_empty():
			_weave_free()
		return
	var size := Vector2i(source.get_size())
	if size.x <= 0 or size.y <= 0:
		return
	if not _weave_slots.is_empty() and _weave_slots[0].size != size:
		_weave_free()
	var fresh := _weave_slots.is_empty()
	if fresh:
		for k in 2:
			_weave_slots.append(_copy_viewport(size))
	var frame := look.current_frame()
	if frame == _weave_frame and not fresh:
		return
	_weave_frame = frame
	var now := _weave_slots[_weave_turn]
	now.render_target_update_mode = SubViewport.UPDATE_ONCE
	if fresh:
		# no frame before yet: the first picture stands in for it
		_weave_slots[1 - _weave_turn].render_target_update_mode = SubViewport.UPDATE_ONCE
	_weave_prev = _weave_slots[1 - _weave_turn].get_texture()
	_weave_turn = 1 - _weave_turn
	if material != null:
		material.set_shader_parameter("prev_texture", _weave_prev)


func _hold_free() -> void:
	for slot in _hold_slots:
		(slot.viewport as SubViewport).queue_free()
	_hold_slots.clear()
	_hold_frame = -1
	_hold_id = -1
	_hold_serial = -1
	if _shown != null:
		_shown = null
		_rebuild()


func _hold_slot(size: Vector2i) -> Dictionary:
	var viewport := SubViewport.new()
	viewport.disable_3d = true
	viewport.transparent_bg = true
	viewport.use_hdr_2d = true
	viewport.size = size
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var rect := ColorRect.new()
	rect.size = Vector2(size)
	var step := ShaderMaterial.new()
	step.shader = Shader.new()
	step.shader.code = HOLD_STEP
	rect.material = step
	viewport.add_child(rect)
	var vectors := SubViewport.new()
	vectors.disable_3d = true
	vectors.transparent_bg = false
	vectors.use_hdr_2d = true
	vectors.size = (size + Vector2i(15, 15)) / 16
	vectors.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var vector_rect := ColorRect.new()
	vector_rect.size = Vector2(vectors.size)
	var search := ShaderMaterial.new()
	search.shader = Shader.new()
	search.shader.code = HOLD_VECTORS
	vector_rect.material = search
	vectors.add_child(vector_rect)
	viewport.add_child(vectors)      # the inner one is drawn first
	add_child(viewport)
	return {"viewport": viewport, "vectors": vectors, "step": step, "search": search}


## One step of the held decoder for each new source frame.
func _hold_step() -> void:
	if source == null or look == null or not is_inside_tree() or not look.is_datamosh_held():
		if not _hold_slots.is_empty():
			_hold_free()
		return
	var size := Vector2i(source.get_size())
	if size.x <= 0 or size.y <= 0:
		return
	if not _hold_slots.is_empty() and (_hold_slots[0].viewport as SubViewport).size != size:
		_hold_free()
	if _hold_slots.is_empty():
		_hold_slots = [_hold_slot(size), _hold_slot(size)]
	var frame := look.current_frame()
	if frame == _hold_frame:
		return
	# a new hold, a jump back or a long jump: the picture starts again from the source (or from the picture of the screen)
	var base := look.hold_base()
	var mode := 2
	if _hold_frame < 0 or frame < _hold_frame or frame - _hold_frame > 96 or _hold_id != look.hold_count():
		mode = 1 if not base.is_empty() else 0
		_hold_id = look.hold_count()
	elif not base.is_empty() and _hold_serial != base[0]:
		mode = 1
	if mode == 1:
		_hold_serial = base[0]
		if _hold_base_texture == null or _hold_base_texture.get_size() != Vector2((base[1] as Image).get_size()):
			_hold_base_texture = ImageTexture.create_from_image(base[1])
		else:
			_hold_base_texture.update(base[1])
	_hold_frame = frame
	var now: Dictionary = _hold_slots[_hold_turn]
	var before: Dictionary = _hold_slots[1 - _hold_turn]
	(now.search as ShaderMaterial).set_shader_parameter("source_texture", source)
	(now.search as ShaderMaterial).set_shader_parameter("prev", (before.viewport as SubViewport).get_texture())
	var step: ShaderMaterial = now.step
	step.set_shader_parameter("source_texture", source)
	step.set_shader_parameter("prev", (before.viewport as SubViewport).get_texture())
	step.set_shader_parameter("vectors", (now.vectors as SubViewport).get_texture())
	step.set_shader_parameter("base", _hold_base_texture)
	step.set_shader_parameter("mode", mode)
	(now.vectors as SubViewport).render_target_update_mode = SubViewport.UPDATE_ONCE if mode == 2 else SubViewport.UPDATE_DISABLED
	(now.viewport as SubViewport).render_target_update_mode = SubViewport.UPDATE_ONCE
	_hold_turn = 1 - _hold_turn
	var shown := (now.viewport as SubViewport).get_texture()
	if _shown != shown:
		_shown = shown
		if _passes.is_empty():
			material.set_shader_parameter("source_texture", shown)
		elif not _pass_materials.is_empty():
			_pass_materials[0].set_shader_parameter("source_texture", shown)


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
		_grain_step(capture)
	material.set_shader_parameter("tape_table", _table)
	if not _passes.is_empty():
		_update_pass(target)
	if source != null:
		material.set_shader_parameter("target_size", Vector2(target))


func _grain_free() -> void:
	if _grain_viewport != null:
		_grain_viewport.queue_free()
		_grain_viewport = null
		_grain_seed = -1


## The grain of the sensor at every capture pixel, drawn again when the frame's seed changes. The shader of the screen reads it with `texelFetch` at the pixel it would have hashed.
func _grain_step(capture: PackedFloat32Array) -> void:
	if _sensor == 0 or capture.size() < 24 or capture[0] < 1.0 or capture[1] < 1.0:
		return
	var size := Vector2i(int(capture[0]), int(capture[1]))
	if _grain_viewport != null and _grain_viewport.size != size:
		_grain_free()
	if _grain_viewport == null:
		var viewport := SubViewport.new()
		viewport.disable_3d = true
		viewport.transparent_bg = true
		viewport.use_hdr_2d = true
		viewport.size = size
		viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		var shader := Shader.new()
		shader.code = "shader_type canvas_item;\nrender_mode unshaded, blend_disabled;\n#define %s\nuniform vec4 cam[6];\n#include \"%s\"\nvoid fragment() { COLOR = vec4(ntsc_cam_sensor_grain_compute(ivec2(FRAGCOORD.xy)), 1.0); }\n" % ["NTSC_CAM_MOSAIC" if _sensor == 1 else "NTSC_CAM_LINES", GRAIN]
		var rect := ColorRect.new()
		rect.size = Vector2(size)
		var made := ShaderMaterial.new()
		made.shader = shader
		rect.material = made
		viewport.add_child(rect)
		add_child(viewport)
		_grain_viewport = viewport
		_grain_seed = -1
		material.set_shader_parameter("grain_texture", viewport.get_texture())
	var numbers: Array[Vector4] = []
	for k in 6:
		numbers.append(Vector4(capture[k * 4], capture[k * 4 + 1], capture[k * 4 + 2], capture[k * 4 + 3]))
	((_grain_viewport.get_child(0) as ColorRect).material as ShaderMaterial).set_shader_parameter("cam", numbers)
	var seed_now := int(capture[18])
	if seed_now != _grain_seed:
		_grain_seed = seed_now
		_grain_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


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
		if drops and (loss == 0 or loss == 3):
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
				code += "uniform vec4 cam[6];\n#define NTSC_CODEC_CAMERA\n%s%s%s#include \"%s\"\n" % [("#define NTSC_CAM_SHARPEN\n" if sharp else ""), ("#define NTSC_CAM_REDUCE\n" if _reduce else ""), _sensor_defines(), CAMERA]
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
			made.set_shader_parameter("source_texture", _shown if _shown != null else source)
			if not numbers.is_empty():
				made.set_shader_parameter("cam", numbers)
	_pass_age += 1
	material.set_shader_parameter("source_texture", _passes[_passes.size() - 1].get_texture())
	# the picture is the middle of the last texture
	var whole := Vector2(small) + border * 2.0
	material.set_shader_parameter("crop", Vector4(small.x / whole.x, small.y / whole.y, border.x / whole.x, border.y / whole.y))
