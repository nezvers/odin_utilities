@tool
class_name NtscCompositorEffect
extends CompositorEffect
## The effect in the compositor of a 3D camera (Forward+ and Mobile renderers): add it to the Compositor of a WorldEnvironment or a Camera3D.
## It treats the 3D picture only, so the 2D UI on top stays clean. It runs before tonemapping: with another tonemapper than Linear the tonemapper acts on the effect's result.
##
## Two compute passes: the 3D picture is encoded once into a texture of its own, then the effect (built with only the stages the look has on) reads that and writes the 3D picture.
## Encoding at every sample of the effect instead costs about half as much again.
## On the Mobile renderer the colour buffer cannot be written by compute: the result goes into a texture of its own and a triangle over the screen draws it there.
## With the CRT and the signal or the tape, a pass between them works out every scanline once (the CRT would do that work twice for every pixel).
## With a camera or compression on, their passes run between the two (ntsc_camera.gdshaderinc, ntsc_codec.gdshaderinc), on the small capture picture when the look downscales.

@export var look: NtscLook

# Mobile: the colour buffer takes no compute writes, the result goes there by a draw. [shader, framebuffer format -> pipeline]
var _copy_shader: RID
var _copies := {}

## Milliseconds the GPU needed for the effect in the last frame it was measured.
var gpu_milliseconds: float = 0.0
var failed: bool = false
## On, every compute pass gets a time stamp and `pass_milliseconds` holds what each kind of pass took in the last frame (the stamps make the passes wait for each other: for finding where the time goes, not for the total).
var profile: bool = false
var pass_milliseconds := {}
var _names := {}
## Off, the CRT works out its scanlines for every pixel again: only to compare the two.
var share_scanlines: bool = true
## The rate finding counts one macroblock in this many (a checkerboard) and scales what it found: 0 chooses (2 from 2500 macroblocks up: a 1280 wide capture has 3600), 1 counts them all, as the exact effect does
var count_stride: int = 0

const CORE := "res://addons/ntsc/shaders/ntsc_core.gdshaderinc"
const CODEC := "res://addons/ntsc/shaders/ntsc_codec.gdshaderinc"
const CAMERA := "res://addons/ntsc/shaders/ntsc_camera.gdshaderinc"
const METER_WORDS := 272        # of the meter buffer before its two numbers a column
const STAMP_BEFORE := "ntsc_before"
const STAMP_AFTER := "ntsc_after"

var _device: RenderingDevice
var _sampler: RID
var _nearest: RID
var _parameters: RID
var _table: RID
var _table_rows := 0
var _variants := {}             # defines -> [shader, pipeline]
var _encode: Array = []         # [shader, pipeline]
var _codec_data: RID
var _codec_bytes := 0
var _rate: RID
const RATE_WORDS := 226          # of the codec's rate control: the detail, the 224 bins, what the steps are multiplied by
const WALK_WORDS := 3            # after them, kept from frame to frame: the debt of the bitrate limit's buffer, the debt before this frame, whether it is sent
var _capture_data: RID
var _meter: RID
var _meter_bytes := 0
var _fields := {}                # view -> which of its two history textures holds the newest sensed picture of an interlaced camera
var _held := {}                  # view -> [source frame, texture] of the capture picture a slow camera holds
var _walked := -1                # the source frame the walk of the buffer is at
var _walked_to := -1             # the source frame being drawn
var _base := RID()               # the picture a hold from the screen starts from (NtscLook.hold_base), at the size of the capture picture
var _base_serial := -1
var _seeded := {}               # view -> the serial of the base it has started from
var _mosh := {}                  # view -> [source frame, which textures hold the decoder's error and the source of that frame]


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	_device = RenderingServer.get_rendering_device()


func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE or _device == null:
		return
	for entry in _variants.values():
		if not entry.is_empty():
			_device.free_rid(entry[0])
	if not _encode.is_empty():
		_device.free_rid(_encode[0])
	if _copy_shader.is_valid():
		_device.free_rid(_copy_shader)   # its pipelines go with it
	for rid in [_base, _sampler, _nearest, _parameters, _table, _codec_data, _rate, _capture_data, _meter]:
		if rid.is_valid():
			_device.free_rid(rid)


func _compile(code: String) -> Array:
	var source := RDShaderSource.new()
	source.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	source.source_compute = code
	var spirv := _device.shader_compile_spirv_from_source(source)
	if spirv.compile_error_compute != "":
		push_error("NtscCompositorEffect: " + spirv.compile_error_compute)
		failed = true
		return []
	var shader := _device.shader_create_from_spirv(spirv)
	return [shader, _device.compute_pipeline_create(shader)]


## `lines`: "" the effect in one, "make" the pass that works out the scanlines, "read" the effect that reads them
func _variant(defines: PackedStringArray, lines := "") -> Array:
	var key := ",".join(defines) + lines
	if _variants.has(key):
		return _variants[key]
	var code := "#version 450\n"
	for define in defines:
		code += "#define %s\n" % define
	code += """
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0) uniform sampler2D source_texture;
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D target_image;
layout(set = 0, binding = 2) uniform sampler2D tape_table;
layout(set = 0, binding = 3, std140) uniform Parameters { vec4 p[26]; };
layout(push_constant, std430) uniform Push { vec2 size; vec2 unused; } push;
// the colour buffer of the 3D renderer is linear light, the effect works on the encoded picture: the first pass made it
vec3 ntsc_decode(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}
#define NTSC_FETCH(at) textureLod(source_texture, at, 0.0).rgb
"""
	if lines == "read":
		code += "#define NTSC_LINES\nlayout(set = 0, binding = 4) uniform sampler2D ntsc_lines;\n"
	code += (load(CORE) as ShaderInclude).code
	if lines == "make":
		# push.size: the width of the picture and the scanlines with one above and one below
		code += """
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	float offset = p[3].z > 0.5 ? p[8].z : 0.0;
	vec2 uv = vec2((float(pixel.x) + 0.5) / push.size.x, (float(pixel.y) - 0.5 + offset) / max(p[4].w, 1.0));
	imageStore(target_image, pixel, vec4(ntsc_source(uv, 1.0 / push.size.x), 1.0));
}
"""
	else:
		code += """
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	vec2 uv = (vec2(pixel) + 0.5) / push.size;
	imageStore(target_image, pixel, vec4(ntsc_decode(ntsc_effect(uv, push.size)), 1.0));
}
"""
	_variants[key] = _compile(code)
	return _variants[key]


func _encode_pipeline() -> Array:
	if _encode.is_empty():
		_encode = _compile("""#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0) uniform sampler2D source_texture;
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D target_image;
layout(push_constant, std430) uniform Push { vec2 size; vec2 unused; } push;
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	// push.unused.x: what the numbers of the colour buffer stand for (Mobile stores half the light)
	vec3 c = clamp(texelFetch(source_texture, pixel, 0).rgb * push.unused.x, vec3(0.0), vec3(1.0));
	c = mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c));
	imageStore(target_image, pixel, vec4(c, 1.0));
}
""")
	return _encode


## Draws `result` (linear light) into the colour buffer, divided by what its numbers stand for.
func _draw_into(color: RID, result: RID, multiplier: float) -> void:
	if not _copy_shader.is_valid():
		var source := RDShaderSource.new()
		source.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		source.source_vertex = """#version 450
void main() {
	gl_Position = vec4(vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0, 0.0, 1.0);
}
"""
		source.source_fragment = """#version 450
layout(set = 0, binding = 0) uniform sampler2D result_texture;
layout(push_constant, std430) uniform Push { vec4 scale; } push;
layout(location = 0) out vec4 color;
void main() {
	color = vec4(texelFetch(result_texture, ivec2(gl_FragCoord.xy), 0).rgb * push.scale.x, 1.0);
}
"""
		var spirv := _device.shader_compile_spirv_from_source(source)
		if spirv.compile_error_vertex != "" or spirv.compile_error_fragment != "":
			push_error("NtscCompositorEffect: " + spirv.compile_error_vertex + spirv.compile_error_fragment)
			failed = true
			return
		_copy_shader = _device.shader_create_from_spirv(spirv)
	var framebuffer := FramebufferCacheRD.get_cache_multipass([color], [], 1)
	var format := _device.framebuffer_get_format(framebuffer)
	if not _copies.has(format):
		var blend := RDPipelineColorBlendState.new()
		blend.attachments = [RDPipelineColorBlendStateAttachment.new()]
		_copies[format] = _device.render_pipeline_create(_copy_shader, format, RenderingDevice.INVALID_FORMAT_ID, RenderingDevice.RENDER_PRIMITIVE_TRIANGLES,
			RDPipelineRasterizationState.new(), RDPipelineMultisampleState.new(), RDPipelineDepthStencilState.new(), blend)
	var push := PackedFloat32Array([1.0 / multiplier, 0.0, 0.0, 0.0]).to_byte_array()
	var list := _device.draw_list_begin(framebuffer)
	_device.draw_list_bind_render_pipeline(list, _copies[format])
	_device.draw_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(_copy_shader, 0, [_sampled(0, _nearest, result)]), 0)
	_device.draw_list_set_push_constant(list, push, push.size())
	_device.draw_list_draw(list, false, 1, 3)
	_device.draw_list_end()


func _sampled(binding: int, sampler: RID, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	uniform.binding = binding
	uniform.add_id(sampler)
	uniform.add_id(texture)
	return uniform


func _image(binding: int, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uniform.binding = binding
	uniform.add_id(texture)
	return uniform


func _prepare(rows: int, table_bytes: PackedByteArray, parameter_bytes: PackedByteArray) -> void:
	if not _sampler.is_valid():
		var state := RDSamplerState.new()
		state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		_sampler = _device.sampler_create(state)
		_nearest = _device.sampler_create(RDSamplerState.new())
		_parameters = _device.uniform_buffer_create(parameter_bytes.size(), parameter_bytes)
	else:
		_device.buffer_update(_parameters, 0, parameter_bytes.size(), parameter_bytes)
	if _table_rows != rows:
		if _table.is_valid():
			_device.free_rid(_table)
		var format := RDTextureFormat.new()
		format.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
		format.width = 4
		format.height = rows
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		_table = _device.texture_create(format, RDTextureView.new(), [table_bytes])
		_table_rows = rows
	else:
		_device.texture_update(_table, 0, table_bytes)


## `groups`: how many to dispatch (default: groups of 8 x 8 pixels covering the picture); `extra`: the two numbers after the size.
func _dispatch(pipeline: Array, uniforms: Array[RDUniform], size: Vector2i, groups := Vector2i.ZERO, extra := Vector2.ZERO) -> void:
	var push := PackedFloat32Array([size.x, size.y, extra.x, extra.y]).to_byte_array()
	var list := _device.compute_list_begin()
	_device.compute_list_bind_compute_pipeline(list, pipeline[1])
	_device.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(pipeline[0], 0, uniforms), 0)
	_device.compute_list_set_push_constant(list, push, push.size())
	if groups == Vector2i.ZERO:
		groups = Vector2i((size.x + 7) / 8, (size.y + 7) / 8)
	_device.compute_list_dispatch(list, groups.x, groups.y, 1)
	_device.compute_list_end()
	if profile:
		_device.capture_timestamp("pass " + _names.get(pipeline[1], "main"))


## a shader of one of the includes of passes, built the first time
func _pass_pipeline(include: String, kind: String) -> Array:
	var key := include + " " + kind
	if not _variants.has(key):
		_variants[key] = _compile("#version 450\n#define %s\n" % kind + (load(include) as ShaderInclude).code)
		if not _variants[key].is_empty():
			_names[_variants[key][1]] = kind.replace("\n#define ", "+")
	return _variants[key]


func _storage(binding: int, buffer: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	uniform.binding = binding
	uniform.add_id(buffer)
	return uniform


func _upload_capture(data: PackedFloat32Array, width: int) -> void:
	var bytes := data.to_byte_array()
	if not _capture_data.is_valid():
		_capture_data = _device.storage_buffer_create(bytes.size(), bytes)
	else:
		_device.buffer_update(_capture_data, 0, bytes.size(), bytes)
	var wanted := (METER_WORDS + 2 * width) * 4
	if wanted > _meter_bytes:
		if _meter.is_valid():
			_device.free_rid(_meter)
		_meter = _device.storage_buffer_create(wanted)
		_meter_bytes = wanted


## The capture picture: an average of what each of its pixels covers, or with `sharp_capture` the Lanczos filter of the exact effect (down the columns, then along the rows).
func _shrink(buffers: RenderSceneBuffersRD, encoded: RID, shrunk: RID, size: Vector2i, small: Vector2i) -> bool:
	var data := _storage(2, _capture_data)
	if not look.sharp_capture or small == size:
		var average := _pass_pipeline(CAMERA, "CAPTURE_SHRINK")
		if average.is_empty():
			return false
		_dispatch(average, [_sampled(0, _sampler, encoded), _image(1, shrunk), data], small)
		return true
	var down := _pass_pipeline(CAMERA, "CAPTURE_ROWS")
	var along := _pass_pipeline(CAMERA, "CAPTURE_COLUMNS")
	if down.is_empty() or along.is_empty():
		return false
	var rows := buffers.get_texture_slice(&"ntsc", &"rows", 0, 0, 1, 1)
	_dispatch(down, [_sampled(0, _nearest, encoded), _image(1, rows), data], Vector2i(size.x, small.y), Vector2i((size.x + 63) / 64, small.y))
	_dispatch(along, [_sampled(0, _nearest, rows), _image(1, shrunk), data, _sampled(4, _nearest, encoded)], small, Vector2i(small.x, (small.y + 63) / 64))
	return true


## What the sensor of the camera reads, and the fields an interlaced camera makes of two frames of it: `history` is the texture for this frame's and the one of the frame before
## (the same twice on the first one). Returns the picture the rest of the camera works on.
func _run_sensor(data: PackedFloat32Array, input: RID, pool: Array[RID], history: Array[RID], size: Vector2i) -> RID:
	if history.is_empty() and data[20] < 0.5:
		return input
	var sense := _pass_pipeline(CAMERA, "CAMERA_SENSOR")
	if sense.is_empty():
		return input
	var sensed: RID = pool[1] if history.is_empty() else history[0]
	_dispatch(sense, [_sampled(0, _nearest, input), _image(1, sensed), _storage(2, _capture_data)], size)
	if history.is_empty():
		return sensed
	var weave := _pass_pipeline(CAMERA, "CAMERA_WEAVE")
	if weave.is_empty():
		return sensed
	_dispatch(weave, [_sampled(0, _nearest, sensed), _image(1, pool[1]), _storage(2, _capture_data), _sampled(5, _nearest, history[1])], size)
	return pool[1]


## The camera's passes on `input`, between the two textures of `pool`. Returns the texture that holds the picture after it.
func _run_camera(data: PackedFloat32Array, input: RID, pool: Array[RID], size: Vector2i) -> RID:
	var meter := _pass_pipeline(CAMERA, "CAMERA_METER")
	var solve := _pass_pipeline(CAMERA, "CAMERA_SOLVE")
	var kinds := ["CAMERA_PIXELS"]
	if data[10] > 0.0:
		kinds.append("CAMERA_REDUCE")
	if data[16] > 0.0:
		kinds.append("CAMERA_BLUR")
	kinds.append("CAMERA_FINISH")
	if meter.is_empty() or solve.is_empty():
		return input
	_device.buffer_clear(_meter, 0, _meter_bytes)
	_dispatch(meter, [_sampled(0, _nearest, input), _storage(2, _capture_data), _storage(3, _meter)], size)
	_dispatch(solve, [_storage(2, _capture_data), _storage(3, _meter)], size, Vector2i.ONE)
	var current := input
	var next := 0
	for kind: String in kinds:
		var pipeline := _pass_pipeline(CAMERA, kind)
		if pipeline.is_empty():
			return input
		var uniforms: Array[RDUniform] = [_sampled(0, _nearest, current), _image(1, pool[next]), _storage(2, _capture_data)]
		if kind == "CAMERA_PIXELS":
			uniforms.append(_storage(3, _meter))
		_dispatch(pipeline, uniforms, size)
		current = pool[next]
		next = 1 - next
	return current


func _upload_codec(data: PackedFloat32Array) -> void:
	var bytes := data.to_byte_array()
	if bytes.size() > _codec_bytes:
		if _codec_data.is_valid():
			_device.free_rid(_codec_data)
		_codec_data = _device.storage_buffer_create(bytes.size(), bytes)
		_codec_bytes = bytes.size()
	else:
		_device.buffer_update(_codec_data, 0, bytes.size(), bytes)


## How much the steps of the codec are multiplied by for this picture: 1, or what a fixed bitrate and the bitrate limit make of it (left in the rate buffer).
func _find_coarseness(data: PackedFloat32Array, input: RID, size: Vector2i, period: Vector2i) -> void:
	_clear_rate()
	if data[60] <= 0.0 and data[61] <= 0.0:
		return
	var source := _sampled(0, _nearest, input)
	var buffer := _storage(2, _codec_data)
	var rate := _storage(3, _rate)
	var solve := _pass_pipeline(CODEC, "CODEC_SOLVE")
	var detail := _pass_pipeline(CODEC, "CODEC_DETAIL") if data[60] > 0.0 else []
	var count := _pass_pipeline(CODEC, "CODEC_BLOCKS\n#define CODEC_COUNT" + _shared(data) + _stride_define(data, size, period)) if data[61] > 0.0 else []
	if solve.is_empty():
		return
	if not detail.is_empty():
		_dispatch(detail, [source, buffer, rate], size)
	if not count.is_empty():
		_dispatch(count, [source, buffer, rate], size, _count_groups(data, size, period))
	_dispatch(solve, [source, buffer, rate], size, Vector2i.ONE)


## the rate buffer, made or with the counts of the last picture cleared (the walk of the buffer stays)
func _clear_rate() -> void:
	var words := PackedByteArray()
	words.resize((RATE_WORDS + WALK_WORDS) * 4)
	words.encode_float((RATE_WORDS - 1) * 4, 1.0)
	if not _rate.is_valid():
		_rate = _device.storage_buffer_create(words.size(), words)
	else:
		_device.buffer_update(_rate, 0, RATE_WORDS * 4, words)


## the groups that count the blocks, on the grid of the first coding
## The shared memory a macroblock of the DCT codec needs, as defines for its shader
func _shared(data: PackedFloat32Array) -> String:
	var n := int(data[1])
	return "\n#define CODEC_SHARED %d\n#define CODEC_BASIS %d" % [(int(data[2] * data[3]) + 2) * n * n, n * n]


## The share of the macroblocks the counting passes look at
func _stride(data: PackedFloat32Array, size: Vector2i, period: Vector2i) -> int:
	if count_stride > 0:
		return count_stride
	var groups := _count_groups(data, size, period)
	return 2 if groups.x * groups.y >= 2500 else 1


func _stride_define(data: PackedFloat32Array, size: Vector2i, period: Vector2i) -> String:
	return "\n#define CODEC_STRIDE %d" % _stride(data, size, period)


func _count_groups(data: PackedFloat32Array, size: Vector2i, period: Vector2i) -> Vector2i:
	var offset := Vector2i(int(data[16]), int(data[17]))
	var first := Vector2i(offset.x - period.x if offset.x > 0 else 0, offset.y - period.y if offset.y > 0 else 0)
	return (size - first + period - Vector2i.ONE) / period


## The buffer of the bitrate limit, a step for each new source frame: whether the frame is sent. Returns the picture the decoder has: `input`, or the last one sent.
## `walk`: this view counts the frame (the others follow what was found).
func _run_buffer(data: PackedFloat32Array, input: RID, sent: RID, size: Vector2i, walk: bool) -> RID:
	var period := Vector2i(int(data[1] * data[2]), int(data[1] * data[3]))
	var key := _walked < 0 or _walked_to < _walked or _walked_to - _walked > mini(int(data[65]), 96) or int(data[65]) == 0
	var keep := _pass_pipeline(CODEC, "CODEC_KEEP")
	var count := _pass_pipeline(CODEC, "CODEC_BLOCKS\n#define CODEC_COUNT" + _shared(data) + _stride_define(data, size, period) + ("" if key else "\n#define CODEC_DIFF"))
	var solve := _pass_pipeline(CODEC, "CODEC_WALK")
	if keep.is_empty() or count.is_empty() or solve.is_empty():
		return input
	_clear_rate()
	var source := _sampled(0, _nearest, input)
	var buffer := _storage(2, _codec_data)
	var rate := _storage(3, _rate)
	if walk:
		var counting: Array[RDUniform] = [source, buffer, rate]
		if not key:
			counting.append(_sampled(4, _nearest, sent))
		_dispatch(count, counting, size, _count_groups(data, size, period))
		_dispatch(solve, [source, buffer, rate], size, Vector2i.ONE, Vector2(0.0, 1.0 if key else 0.0))
	_dispatch(keep, [source, _image(1, sent), buffer, rate], size)
	return sent


## The error the decoder carries from frame to frame (keyframes, datamosh, added motion, lost blocks), a step for each new source frame. Returns [the error, the source of the last step].
func _run_mosh(data: PackedFloat32Array, input: RID, buffers: RenderSceneBuffersRD, view: int, at_frame: int, size: Vector2i) -> Array[RID]:
	var errors := _slices(buffers, &"mosh_a", &"mosh_b")
	var kept := _slices(buffers, &"kept_a", &"kept_b")
	var state: Array = _mosh.get(view, [])
	if not state.is_empty() and state[0] == at_frame:
		return [errors[state[1]], kept[state[1]]]
	var search := _pass_pipeline(CODEC, "MOSH_SEARCH")
	var carry := _pass_pipeline(CODEC, "MOSH_CARRY")
	if search.is_empty() or carry.is_empty():
		return []
	# no frame before, or one that says nothing about this one; a keyframe that arrived in between; keyframes thrown away in between
	var mode := 0
	if not state.is_empty() and at_frame > state[0] and at_frame - state[0] <= 96:
		var interval := absi(int(data[64]))
		mode = 3 if at_frame - state[0] > int(data[65]) else 2 if data[64] < 0.0 or at_frame / interval != state[0] / interval else 1
	var base := look.hold_base() if data[64] < 0.0 else []
	var starting: bool = not base.is_empty() and _seeded.get(view, -1) != base[0] and _base_texture(base, size)
	if starting:
		mode = 4
		_seeded[view] = base[0]
	var now: int = 0 if state.is_empty() else 1 - state[1]
	var before := _sampled(4, _nearest, kept[1 - now])
	var vectors := buffers.get_texture_slice(&"ntsc", &"vectors", 0, 0, 1, 1)
	if mode == 1 or mode == 2:
		_dispatch(search, [_sampled(0, _nearest, input), _image(1, vectors), _storage(2, _codec_data), before], size, (size + Vector2i(15, 15)) / 16)
	_dispatch(carry, [_sampled(0, _nearest, input), _image(1, errors[now]), _storage(2, _codec_data), before,
		_sampled(5, _nearest, errors[1 - now]), _sampled(6, _nearest, vectors), _image(7, kept[now]), _sampled(9, _nearest, _base if mode == 4 else kept[1 - now])],
		size, Vector2i.ZERO, Vector2(0.0, mode))
	_mosh[view] = [at_frame, now]
	return [errors[now], kept[now]]


## Makes `_base` of a base of the look at `size`; false when the texture could not be made.
func _base_texture(base: Array, size: Vector2i) -> bool:
	if _base.is_valid():
		_device.free_rid(_base)
		_base = RID()
	var image: Image = base[1].duplicate()
	image.resize(size.x, size.y, Image.INTERPOLATE_BILINEAR)
	image.convert(Image.FORMAT_RGBA8)
	var format := RDTextureFormat.new()
	format.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	format.width = size.x
	format.height = size.y
	format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	_base = _device.texture_create(format, RDTextureView.new(), [image.get_data()])
	return _base.is_valid()


## The passes of the codec on `input`, between the two textures of `pool`. Returns the texture that holds the picture after it.
## `previous`: the textures still hold the frame before, which a lost block may then keep showing.
## `carried`: what _run_mosh returned, empty when every frame is coded alone.
func _run_codec(data: PackedFloat32Array, input: RID, pool: Array[RID], size: Vector2i, previous: bool, carried: Array[RID] = []) -> RID:
	var colors := data[0] > 0.5
	var blocks := _pass_pipeline(CODEC, "CODEC_COLORS" if colors else "CODEC_BLOCKS" + _shared(data))
	var upsample := _pass_pipeline(CODEC, "CODEC_UPSAMPLE") if data[5] > 0.5 else []
	var deblock := _pass_pipeline(CODEC, "CODEC_DEBLOCK") if data[7] > 0.0 else []
	var errors := _pass_pipeline(CODEC, "CODEC_ERRORS") if data[15] > 0.0 else []
	var add := _pass_pipeline(CODEC, "CODEC_MOSH") if not carried.is_empty() else []
	if blocks.is_empty():
		return input
	var buffer := _storage(2, _codec_data)
	var current := input
	var next := 0
	var period := Vector2i(int(data[1] * data[2]), int(data[1] * data[3]))
	_find_coarseness(data, input, size, period)   # makes the rate buffer
	var rate := _storage(3, _rate)
	for coding in int(data[4]):
		var offset := Vector2i(int(data[16 + 2 * coding]), int(data[17 + 2 * coding]))
		var first := Vector2i(offset.x - period.x if offset.x > 0 else 0, offset.y - period.y if offset.y > 0 else 0)
		# a group codes a macroblock, of the block colours 2 x 2 blocks
		var group := period * 2 if colors else period
		var passes := [[blocks, (size - first + group - Vector2i.ONE) / group, 1 if previous else 0]]
		# what the decoder carries from the frames before is in the decoded blocks, and what goes wrong happens to them before the display filters
		if coding == 0 and not carried.is_empty():
			passes.append([add, Vector2i.ZERO, 0])
		if coding == 0 and not errors.is_empty():
			passes.append([errors, Vector2i.ZERO, 0])
		if not upsample.is_empty():
			passes.append([upsample, Vector2i.ZERO, 0])
		if not deblock.is_empty():
			passes.append([deblock, Vector2i.ZERO, 0])
			passes.append([deblock, Vector2i.ZERO, 1])
		for entry in passes:
			var uniforms: Array[RDUniform] = [_sampled(0, _nearest, current), _image(1, pool[next]), buffer]
			if entry[0] == add:
				uniforms.append(_sampled(5, _nearest, carried[0]))
				uniforms.append(_sampled(8, _nearest, carried[1]))
			elif entry[0] != upsample and entry[0] != errors:
				uniforms.append(rate)
			_dispatch(entry[0], uniforms, size, entry[1], Vector2(coding, entry[2]))
			current = pool[next]
			next = 1 - next
	return current


func _read_timestamps() -> void:
	var before := -1
	var after := -1
	if profile:
		pass_milliseconds = {}
		var last := 0
		for k in _device.get_captured_timestamps_count():
			var name := _device.get_captured_timestamp_name(k)
			var at := _device.get_captured_timestamp_gpu_time(k)
			if name == STAMP_BEFORE:
				last = at
			elif name.begins_with("pass "):
				pass_milliseconds[name.substr(5)] = pass_milliseconds.get(name.substr(5), 0.0) + (at - last) / 1000000.0
				last = at
	for k in _device.get_captured_timestamps_count():
		var stamp := _device.get_captured_timestamp_name(k)
		if stamp == STAMP_BEFORE:
			before = k
		elif stamp == STAMP_AFTER:
			after = k
	if before >= 0 and after >= 0:
		gpu_milliseconds = (_device.get_captured_timestamp_gpu_time(after) - _device.get_captured_timestamp_gpu_time(before)) / 1000000.0


func _slices(buffers: RenderSceneBuffersRD, first: StringName, second: StringName) -> Array[RID]:
	var pool: Array[RID] = [buffers.get_texture_slice(&"ntsc", first, 0, 0, 1, 1), buffers.get_texture_slice(&"ntsc", second, 0, 0, 1, 1)]
	return pool


func _render_callback(_type: int, render_data: RenderData) -> void:
	if _device == null or look == null:
		return
	var buffers := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if buffers == null:
		return
	var size := buffers.get_internal_size()
	if size.x <= 0 or size.y <= 0:
		return
	var defines := look.stage_defines()
	if defines.is_empty():
		return
	var once := share_scanlines and defines.has("NTSC_CRT") and (defines.has("NTSC_SIGNAL") or defines.has("NTSC_TAPE"))
	var pipeline := _variant(defines, "read" if once else "")
	var make_lines := _variant(defines, "make") if once else []
	var encode := _encode_pipeline()
	var at_frame := look.current_frame()
	var data := look.gpu_data(size, at_frame)
	var codec := look.compression_data(size, at_frame) if defines.has("NTSC_COMPRESSION") else PackedFloat32Array()
	if pipeline.is_empty() or encode.is_empty() or data.is_empty() or (once and make_lines.is_empty()):
		return
	# what the colour buffer can do: written by compute (Forward+) or only drawn into, and holding half the light in 10 bits (Mobile)
	var buffer_format := _device.texture_get_format(buffers.get_color_layer(0))
	var drawn := buffer_format.usage_bits & RenderingDevice.TEXTURE_USAGE_STORAGE_BIT == 0
	var multiplier := 2.0 if buffer_format.format == RenderingDevice.DATA_FORMAT_A2B10G10R10_UNORM_PACK32 else 1.0
	_read_timestamps()
	_prepare(look.tape_rows, data[1], (data[0] as PackedFloat32Array).to_byte_array())
	var capture := look.capture_data(size, at_frame) if defines.has("NTSC_CAMERA") or defines.has("NTSC_COMPRESSION") else PackedFloat32Array()
	var sizes := {&"encoded": size}
	if drawn:
		sizes[&"result"] = size
	var small := size
	var holding := false
	# the scanlines of the CRT, at the width of the picture
	var lines := Vector2i(size.x, int((data[0] as PackedFloat32Array)[19]) + 2)
	if once:
		sizes[&"scanlines"] = lines
	if not capture.is_empty():
		small = Vector2i(int(capture[0]), int(capture[1]))
		_upload_capture(capture, small.x)
		# a camera slower than the source takes a new picture less often: its capture picture is kept until then
		holding = look.animate and capture[19] > 0.5
		if small != size or holding:
			sizes[&"shrunk"] = small
		if look.sharp_capture and small != size:
			sizes[&"rows"] = Vector2i(size.x, small.y)
		if capture[2] > 0.5:
			sizes[&"camera_a"] = small
			sizes[&"camera_b"] = small
			if capture[21] > 1.5:
				sizes[&"field_a"] = small
				sizes[&"field_b"] = small
	if not codec.is_empty():
		_upload_codec(codec)
		sizes[&"coded_a"] = small
		sizes[&"coded_b"] = small
		if codec[67] > 0.0:
			sizes[&"sent"] = small
		if codec[64] != 0.0:
			for texture_name: StringName in [&"mosh_a", &"mosh_b", &"kept_a", &"kept_b"]:
				sizes[texture_name] = small
			sizes[&"vectors"] = (small + Vector2i(15, 15)) / 16
	for texture_name: StringName in sizes:
		if buffers.has_texture(&"ntsc", texture_name):
			var made := buffers.get_texture_format(&"ntsc", texture_name)
			if Vector2i(made.width, made.height) != sizes[texture_name]:
				buffers.clear_context(&"ntsc")
	var previous := buffers.has_texture(&"ntsc", &"coded_a")
	if not buffers.has_texture(&"ntsc", &"field_a"):
		_fields.clear()
	if not sizes.has(&"mosh_a") or not buffers.has_texture(&"ntsc", &"mosh_a"):
		_mosh.clear()
	if not sizes.has(&"sent") or not buffers.has_texture(&"ntsc", &"sent"):
		_walked = -1
	_walked_to = at_frame
	for texture_name: StringName in sizes:
		buffers.create_texture(&"ntsc", texture_name, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT,
			RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT, RenderingDevice.TEXTURE_SAMPLES_1, sizes[texture_name], 1, 1, true, false)
	_device.capture_timestamp(STAMP_BEFORE)
	for view in buffers.get_view_count():
		var color := buffers.get_color_layer(view)
		var encoded := buffers.get_texture_slice(&"ntsc", &"encoded", 0, 0, 1, 1)
		var parameters := RDUniform.new()
		parameters.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
		parameters.binding = 3
		parameters.add_id(_parameters)
		_dispatch(encode, [_sampled(0, _nearest, color), _image(1, encoded)], size, Vector2i.ZERO, Vector2(multiplier, 0.0))
		var result := encoded
		var taken := true           # a camera slower than the source shows the same picture for a while
		if not capture.is_empty():
			if sizes.has(&"shrunk"):
				var shrunk := buffers.get_texture_slice(&"ntsc", &"shrunk", 0, 0, 1, 1)
				var held := [int(capture[7]), shrunk]
				taken = not holding or _held.get(view, []) != held
				if taken:
					if _shrink(buffers, encoded, shrunk, size, small):
						_held[view] = held
				result = shrunk
			# a starved stream stutters: the camera and the codec go on with the last source that was sent
			if sizes.has(&"sent"):
				var sent := buffers.get_texture_slice(&"ntsc", &"sent", 0, 0, 1, 1)
				result = sent if _walked == at_frame else _run_buffer(codec, result, sent, small, view == 0)
			if capture[2] > 0.5:
				var pool := _slices(buffers, &"camera_a", &"camera_b")
				var history: Array[RID] = []
				if sizes.has(&"field_a"):
					var textures := _slices(buffers, &"field_a", &"field_b")
					var before: int = _fields.get(view, -1)
					var now: int = before if before >= 0 and not taken else (0 if before < 0 else 1 - before)
					_fields[view] = now
					history = [textures[now], textures[now if before < 0 else 1 - now]]
				result = _run_camera(capture, _run_sensor(capture, result, pool, history, small), pool, small)
		if not codec.is_empty():
			var carried: Array[RID] = []
			if sizes.has(&"mosh_a"):
				carried = _run_mosh(codec, result, buffers, view, at_frame, small)
			result = _run_codec(codec, result, _slices(buffers, &"coded_a", &"coded_b"), small, previous, carried)
		# a small picture is drawn with hard pixels, as the exact effect expands it
		var uniforms: Array[RDUniform] = [_sampled(0, _sampler if small == size else _nearest, result), _sampled(2, _nearest, _table), parameters]
		if once:
			var scanlines := buffers.get_texture_slice(&"ntsc", &"scanlines", 0, 0, 1, 1)
			_dispatch(make_lines, uniforms + ([_image(1, scanlines)] as Array[RDUniform]), lines)
			uniforms.append(_sampled(4, _sampler, scanlines))
		var target := buffers.get_texture_slice(&"ntsc", &"result", 0, 0, 1, 1) if drawn else color
		uniforms.append(_image(1, target))
		_dispatch(pipeline, uniforms, size)
		if drawn:
			_draw_into(color, target, multiplier)
	if sizes.has(&"sent"):
		_walked = at_frame
	_device.capture_timestamp(STAMP_AFTER)
