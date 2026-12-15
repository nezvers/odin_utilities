extends Node
## What the effect costs on the GPU (needs a window and Forward+ or Mobile), from odin_utilities:
## `odin run godot_extension/tool/window_test -- godot_extension/godot_ntsc/godot_project bench_gpu.tscn --viewport 480x270 [-- picture.png]`
## The picture is drawn into a SubViewport of the measured size, so it does not depend on the display. Every number is the median of many frames.
## "compositor" and "screen": the render time of the viewport with that front end minus without it, so the two compare. "stamps": only the two passes of the compositor, from its own time stamps.
## The GPU clock is printed next to each result: a light load lets the GPU run slowly, which makes the milliseconds larger.

const SIZES := [Vector2i(1920, 1080), Vector2i(3840, 2160)]
const STAGES := ["use_signal", "use_tape", "use_resolution", "use_crt", "use_glow", "use_tv", "use_compression", "use_camera"]
## what a set adds to the controls (the codec works on the small picture of the downscale when there is one, else on at most 1280 across)
const CODEC := {"compression": 1, "compression_quality": 0.25, "compression_loss": 0.15}
const SETS := [
	["signal", ["use_signal"]],
	["tape", ["use_tape"]],
	["resolution", ["use_resolution"]],
	["crt", ["use_crt"]],
	["crt + glow", ["use_crt", "use_glow"]],
	["signal + tape", ["use_signal", "use_tape"]],
	["tv", ["use_tv"]],
	["compression at 1280", ["use_compression"], CODEC],
	["compression at 320", ["use_compression", "use_resolution"], {"compression": 1, "compression_quality": 0.25, "compression_loss": 0.15, "resolution_width": 320}],
	["fixed rate at 1280", ["use_compression"], {"compression": 1, "compression_quality": 0.25, "compression_loss": 0.15, "compression_fixed_bitrate": 0.5}],
	["bit limit at 1280", ["use_compression"], {"compression": 1, "compression_quality": 0.9, "compression_loss": 0.15, "compression_bitrate": 0.4}],
	["no limit at 1280", ["use_compression"], {"compression": 1, "compression_quality": 0.9, "compression_loss": 0.15}],
	["block colours 1280", ["use_compression"], {"compression": 1, "compression_codec": 1}],
	# keyframes and datamosh: the vectors and the carried error are worked out for every new source frame, here every measured one
	["datamosh at 1280", ["use_compression"], {"compression": 1, "compression_quality": 0.25, "compression_loss": 0.15, "compression_keyframes": 2.0, "compression_datamosh": 0.5}],
	["buffer at 1280", ["use_compression"], {"compression": 1, "compression_quality": 0.9, "compression_loss": 0.15, "compression_bitrate": 0.4, "compression_keyframes": 2.0}],
	["camera at 1280", ["use_camera"], {"camera": 1, "camera_reduction": 0.5, "camera_sharpen": 0.8, "camera_response": 0.6, "camera_noise": 0.3}],
	["camera at 320", ["use_camera", "use_resolution"], {"camera": 1, "camera_reduction": 0.5, "camera_sharpen": 0.8, "camera_response": 0.6, "camera_noise": 0.3, "resolution_width": 320, "resolution_aliasing": 0.8}],
	["everything", ["use_signal", "use_tape", "use_resolution", "use_crt", "use_glow", "use_tv"]],
]
const LOOKS := ["clean_crt", "crt_aperture_mask", "mild_vhs", "medium_vhs", "dirty_vcr", "cheap_camcorder", "webcam_glitchy_dataloss", "glitchy_block_video"]
const WARM_UP := 40
const FRAMES := 160

var _look := NtscLook.new()
var _passes := {}
var _effect := NtscCompositorEffect.new()
var _screen := NtscScreen.new()
var _viewport := SubViewport.new()


func _ready() -> void:
	if not preload("res://test_display.gd").allowed():
		get_tree().quit(1)
		return
	if RenderingServer.get_rendering_device() == null:
		print("no rendering device: use the Forward+ or Mobile renderer")
		get_tree().quit(1)
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	# `all_blocks`: the rate finding counts every macroblock, not every second one (what a big picture does by itself)
	if OS.get_cmdline_user_args().has("all_blocks"):
		_effect.count_stride = 1
	_build_viewport()
	_run()


func _build_viewport() -> void:
	var picture: Image
	var arguments := OS.get_cmdline_user_args()
	if arguments.size() > 0 and arguments[0] != "all_blocks":
		picture = Image.load_from_file(arguments[0])
	else:
		var noise := FastNoiseLite.new()
		noise.frequency = 0.02
		picture = noise.get_image(960, 540)
	picture.convert(Image.FORMAT_RGBA8)
	_viewport.own_world_3d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_viewport)
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 3.0
	camera.position = Vector3(0, 0, 2)
	_viewport.add_child(camera)
	var quad := MeshInstance3D.new()
	var mesh := QuadMesh.new()
	mesh.size = Vector2(3.0 * 16.0 / 9.0, 3.0)
	quad.mesh = mesh
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_texture = ImageTexture.create_from_image(picture)
	quad.material_override = material
	_viewport.add_child(quad)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	var compositor := Compositor.new()
	compositor.compositor_effects = [_effect]
	world.compositor = compositor
	_viewport.add_child(world)
	var layer := CanvasLayer.new()
	_viewport.add_child(layer)
	layer.add_child(_screen)
	_effect.look = _look
	_screen.look = _look
	RenderingServer.viewport_set_measure_render_time(_viewport.get_viewport_rid(), true)


## [median, 90th percentile]
func _middle(values: Array[float]) -> Array:
	values.sort()
	return [values[values.size() / 2], values[values.size() * 9 / 10]]


func _clock() -> String:
	var output: Array = []
	if OS.execute("nvidia-smi", ["--query-gpu=clocks.gr", "--format=csv,noheader"], output) != 0:
		return "?"
	return str(output[0]).strip_edges()


## [viewport median, viewport 90th, effect median, effect 90th, clock]
func _sample(compositing: bool, screening: bool) -> Array:
	_effect.enabled = compositing
	_screen.visible = screening
	for k in WARM_UP:
		await RenderingServer.frame_post_draw
	var whole: Array[float] = []
	var own: Array[float] = []
	_passes = {}
	for k in FRAMES:
		if not _look.animate:
			_look.frame += 1
		await RenderingServer.frame_post_draw
		whole.append(RenderingServer.viewport_get_measured_render_time_gpu(_viewport.get_viewport_rid()))
		own.append(_effect.gpu_milliseconds)
		for name in _effect.pass_milliseconds:
			_passes[name] = _passes.get(name, 0.0) + _effect.pass_milliseconds[name] / FRAMES
	return _middle(whole) + _middle(own) + [_clock()]


func _measure(title: String) -> void:
	var off := await _sample(false, false)
	_effect.profile = title in ["buffer at 1280", "datamosh at 1280", "bit limit at 1280"]
	var composited := await _sample(true, false)
	if _effect.profile:
		var line := "   passes:"
		for name in _passes:
			line += "  %s %.2f" % [name, _passes[name]]
		print(line)
	_effect.profile = false
	var screened := await _sample(false, true)
	print("%-18s | compositor %5.2f ms (stamps %5.2f, 90%% %5.2f) %9s | screen %5.2f ms %9s" % [
		title, composited[0] - off[0], composited[2], composited[3], composited[4], screened[0] - off[0], screened[4]])


## the cost of the CRT's scanlines worked out once against for every pixel
func _compare_scanlines(look_name: String) -> void:
	_look.look_path = "res://looks/%s.json" % look_name
	var off := await _sample(false, false)
	var once := await _sample(true, false)
	_effect.share_scanlines = false
	var each := await _sample(true, false)
	_effect.share_scanlines = true
	print("%-24s | lines once %5.2f ms | for every pixel %5.2f ms" % [look_name, once[0] - off[0], each[0] - off[0]])


func _run() -> void:
	print("GPU: ", RenderingServer.get_video_adapter_name())
	_look.animate = true
	for size in SIZES:
		_viewport.size = size
		_screen.size = Vector2(size)
		print("--- %d x %d: single stages (the controls of dirty_vcr)" % [size.x, size.y])
		_look.look_path = "res://looks/dirty_vcr.json"
		for entry in SETS:
			var overrides := {"resolution": 1, "crt_glow": 0.3, "tv": 1, "tv_hum": 0.3, "tv_slide": 0.2}
			if entry.size() > 2:
				overrides.merge(entry[2], true)
			_look.overrides = overrides
			for stage in STAGES:
				_look.set(stage, entry[1].has(stage))
			_look.animate = not overrides.has("compression_keyframes")
			await _measure(entry[0])
		_look.animate = true
		print("--- %d x %d: the looks" % [size.x, size.y])
		_look.overrides = {}
		for stage in STAGES:
			_look.set(stage, true)
		for look_name in LOOKS:
			_look.look_path = "res://looks/%s.json" % look_name
			await _measure(look_name)
		print("--- %d x %d: the looks made of the camera and the codec, shrunk sharply" % [size.x, size.y])
		_look.sharp_capture = true
		for look_name in ["cheap_camcorder", "webcam_glitchy_dataloss", "glitchy_block_video"]:
			_look.look_path = "res://looks/%s.json" % look_name
			await _measure(look_name)
		_look.sharp_capture = false
		print("--- %d x %d: the scanlines of the CRT" % [size.x, size.y])
		for look_name in ["crt_aperture_mask", "mild_vhs", "medium_vhs", "dirty_vcr"]:
			await _compare_scanlines(look_name)
		_look.look_path = "res://looks/dirty_vcr.json"
		var start := Time.get_ticks_usec()
		for k in 100:
			_look.gpu_data(size, k)
		print("CPU for the shader data, a frame (dirty_vcr, tape on): %.2f ms" % ((Time.get_ticks_usec() - start) / 100000.0))
		_look.use_tape = false
		start = Time.get_ticks_usec()
		for k in 100:
			_look.gpu_data(size, k)
		print("CPU for the shader data, a frame (tape off): %.3f ms" % ((Time.get_ticks_usec() - start) / 100000.0))
		_look.use_tape = true
	get_tree().quit(1 if _effect.failed else 0)
