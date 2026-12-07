@tool
class_name NtscCompositorEffect
extends CompositorEffect
## The effect in the compositor of a 3D camera (Forward+ and Mobile renderers): add it to the Compositor of a WorldEnvironment or a Camera3D.
## It treats the 3D picture only, so the 2D UI on top stays clean. It runs before tonemapping: with another tonemapper than Linear the tonemapper acts on the effect's result.
##
## Two compute passes: the 3D picture is encoded once into a texture of its own, then the effect (built with only the stages the look has on) reads that and writes the 3D picture.
## Encoding at every sample of the effect instead costs about half as much again.

@export var look: NtscLook

## Milliseconds the GPU needed for the effect in the last frame it was measured.
var gpu_milliseconds: float = 0.0
var failed: bool = false

const CORE := "res://addons/ntsc/shaders/ntsc_core.gdshaderinc"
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
	for rid in [_sampler, _nearest, _parameters, _table]:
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


func _variant(defines: PackedStringArray) -> Array:
	var key := ",".join(defines)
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
layout(set = 0, binding = 3, std140) uniform Parameters { vec4 p[23]; };
layout(push_constant, std430) uniform Push { vec2 size; vec2 unused; } push;
// the colour buffer of the 3D renderer is linear light, the effect works on the encoded picture: the first pass made it
vec3 ntsc_decode(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}
#define NTSC_FETCH(at) textureLod(source_texture, at, 0.0).rgb
"""
	code += (load(CORE) as ShaderInclude).code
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
	vec3 c = clamp(texelFetch(source_texture, pixel, 0).rgb, vec3(0.0), vec3(1.0));
	c = mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c));
	imageStore(target_image, pixel, vec4(c, 1.0));
}
""")
	return _encode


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
		format.width = 3
		format.height = rows
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		_table = _device.texture_create(format, RDTextureView.new(), [table_bytes])
		_table_rows = rows
	else:
		_device.texture_update(_table, 0, table_bytes)


func _dispatch(pipeline: Array, uniforms: Array[RDUniform], size: Vector2i) -> void:
	var push := PackedFloat32Array([size.x, size.y, 0.0, 0.0]).to_byte_array()
	var list := _device.compute_list_begin()
	_device.compute_list_bind_compute_pipeline(list, pipeline[1])
	_device.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(pipeline[0], 0, uniforms), 0)
	_device.compute_list_set_push_constant(list, push, push.size())
	_device.compute_list_dispatch(list, (size.x + 7) / 8, (size.y + 7) / 8, 1)
	_device.compute_list_end()


func _read_timestamps() -> void:
	var before := -1
	var after := -1
	for k in _device.get_captured_timestamps_count():
		var stamp := _device.get_captured_timestamp_name(k)
		if stamp == STAMP_BEFORE:
			before = k
		elif stamp == STAMP_AFTER:
			after = k
	if before >= 0 and after >= 0:
		gpu_milliseconds = (_device.get_captured_timestamp_gpu_time(after) - _device.get_captured_timestamp_gpu_time(before)) / 1000000.0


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
	var pipeline := _variant(defines)
	var encode := _encode_pipeline()
	var data := look.gpu_data(size, look.current_frame())
	if pipeline.is_empty() or encode.is_empty() or data.is_empty():
		return
	_read_timestamps()
	_prepare(look.tape_rows, data[1], (data[0] as PackedFloat32Array).to_byte_array())
	buffers.create_texture(&"ntsc", &"encoded", RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT,
		RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT, RenderingDevice.TEXTURE_SAMPLES_1, size, 1, 1, true, false)
	_device.capture_timestamp(STAMP_BEFORE)
	for view in buffers.get_view_count():
		var color := buffers.get_color_layer(view)
		var encoded := buffers.get_texture_slice(&"ntsc", &"encoded", 0, 0, 1, 1)
		var parameters := RDUniform.new()
		parameters.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
		parameters.binding = 3
		parameters.add_id(_parameters)
		_dispatch(encode, [_sampled(0, _nearest, color), _image(1, encoded)], size)
		_dispatch(pipeline, [_sampled(0, _sampler, encoded), _image(1, color), _sampled(2, _nearest, _table), parameters], size)
	_device.capture_timestamp(STAMP_AFTER)
