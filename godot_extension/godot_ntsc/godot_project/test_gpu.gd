extends Node3D
## Needs a window (a rendering device), from odin_utilities: `odin run godot_extension/tool/window_test -- godot_extension/godot_ntsc/godot_project test_gpu.tscn -- <out folder> [picture.png]`
## (`--renderer mobile` or `--renderer gl_compatibility` before the `--` tests those; with Compatibility the compositor is left out)
## Draws a still through the compositor and through the screen shader, compares both with the exact CPU picture and with the untouched one, and saves them.

const LOOKS := ["clean_crt", "crt_aperture_mask", "mild_vhs", "medium_vhs", "dirty_vcr", "cheap_camcorder", "webcam_glitchy_dataloss", "glitchy_block_video"]
const SIZE := Vector2i(640, 480)

var _failures := 0
var _look := NtscLook.new()
var _effect := NtscCompositorEffect.new()
var _screen := NtscScreen.new()
var _out := "user://"
var _compositing := RenderingServer.get_rendering_device() != null


func check(ok: bool, what: String) -> void:
	if not ok:
		_failures += 1
		print("FAIL: ", what)


func _test_picture() -> Image:
	var image := Image.create(SIZE.x, SIZE.y, false, Image.FORMAT_RGBA8)
	var bars := [Color(0.75, 0.75, 0.75), Color(0.75, 0.75, 0), Color(0, 0.75, 0.75), Color(0, 0.75, 0), Color(0.75, 0, 0.75), Color(0.75, 0, 0), Color(0, 0, 0.75)]
	for y in SIZE.y:
		for x in SIZE.x:
			var color: Color = bars[x * bars.size() / SIZE.x]
			if y > SIZE.y * 2 / 3:
				color = Color(float(x) / SIZE.x, float(x) / SIZE.x, float(x) / SIZE.x)
			elif y > SIZE.y / 2:
				color = Color.WHITE if (x / 8 + y / 8) % 2 == 0 else Color(0.1, 0.1, 0.1)
			image.set_pixel(x, y, color)
	return image


func _ready() -> void:
	if not preload("res://test_display.gd").allowed():
		get_tree().quit(1)
		return
	var arguments := OS.get_cmdline_user_args()
	if arguments.size() > 0:
		_out = arguments[0].path_join("")
		DirAccess.make_dir_recursive_absolute(_out)
	var picture := _test_picture()
	if arguments.size() > 1:
		picture = Image.load_from_file(arguments[1])
		picture.convert(Image.FORMAT_RGBA8)
		picture.resize(SIZE.x, SIZE.y, Image.INTERPOLATE_LANCZOS)
	get_window().size = SIZE

	# an unshaded quad that fills an orthographic camera: the 3D picture is the still, pixel for pixel
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 3.0
	camera.position = Vector3(0, 0, 2)
	add_child(camera)
	var quad := MeshInstance3D.new()
	var mesh := QuadMesh.new()
	mesh.size = Vector2(4, 3)
	quad.mesh = mesh
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_texture = ImageTexture.create_from_image(picture)
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	quad.material_override = material
	add_child(quad)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	var compositor := Compositor.new()
	compositor.compositor_effects = [_effect]
	world.compositor = compositor
	add_child(world)
	var layer := CanvasLayer.new()
	add_child(layer)
	_screen.position = Vector2.ZERO
	_screen.size = Vector2(SIZE)
	layer.add_child(_screen)

	_look.animate = false
	_look.frame = 20
	_effect.look = _look
	_screen.look = _look
	_run(picture)


func _grab() -> Image:
	for k in 4:
		await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	image.convert(Image.FORMAT_RGBA8)
	return image


# The picture through the compositor, else through the screen shader
func _draw_either() -> Image:
	_effect.enabled = _compositing
	_screen.visible = not _compositing
	return await _grab()


func _difference(a: Image, b: Image) -> float:
	var x := a.get_data()
	var y := b.get_data()
	if x.size() != y.size():
		return 999.0
	var sum := 0.0
	var count := 0
	for k in range(0, x.size(), 4):
		sum += absi(x[k] - y[k]) + absi(x[k + 1] - y[k + 1]) + absi(x[k + 2] - y[k + 2])
		count += 3
	return sum / count


# The mean colour (blue and red less the brightness) of every column, and how far two pictures are apart in it
func _colour_columns(image: Image) -> PackedFloat32Array:
	var data := image.get_data()
	var wide := image.get_width()
	var columns := PackedFloat32Array()
	columns.resize(wide * 2)
	for y in image.get_height():
		for x in wide:
			var k := (y * wide + x) * 4
			var light := 0.299 * data[k] + 0.587 * data[k + 1] + 0.114 * data[k + 2]
			columns[x * 2] += (data[k + 2] - light) / image.get_height()
			columns[x * 2 + 1] += (data[k] - light) / image.get_height()
	return columns


func _colour_difference(a: Image, b: Image) -> float:
	var x := _colour_columns(a)
	var y := _colour_columns(b)
	var sum := 0.0
	for k in x.size():
		sum += absf(x[k] - y[k])
	return sum / x.size()


func _run(picture: Image) -> void:
	_effect.enabled = false
	_screen.visible = false
	var plain := await _grab()
	plain.save_png(_out + "plain.png")
	check(_difference(plain, picture) < 6.0, "the scene shows the still (difference %.1f)" % _difference(plain, picture))

	for look_name in LOOKS:
		_look.look_path = "res://looks/%s.json" % look_name
		var exact := _look.process_image(plain, _look.frame)
		exact.save_png(_out + look_name + "_cpu.png")
		_effect.enabled = _compositing
		_screen.visible = false
		var composited := await _grab()
		for k in 12:
			await RenderingServer.frame_post_draw
		var milliseconds := _effect.gpu_milliseconds
		composited.save_png(_out + look_name + "_compositor.png")
		_effect.enabled = false
		_screen.visible = true
		var shaded := await _grab()
		shaded.save_png(_out + look_name + "_screen.png")
		_screen.visible = false
		var untouched := _difference(plain, exact)
		print("%-18s stages %-40s | to the CPU picture: compositor %5.1f screen %5.1f untouched %5.1f | compositor GPU %.3f ms" % [
			look_name, " ".join(_look.stage_defines()).replace("NTSC_", "").to_lower(), _difference(composited, exact), _difference(shaded, exact), untouched, milliseconds])
		for stage in ["rf", "camera", "compression"]:
			if _look.processor().has_stage(stage) and not _compositing:
				print("    (not drawn by the screen shader: %s)" % stage)
		if _compositing:
			check(_difference(composited, plain) > 1.0, look_name + ": the compositor changes the picture")
		# the screen shader has no camera and no codec: for the looks made of them it is not compared
		var passes_only: bool = _look.processor().has_stage("camera") or _look.processor().has_stage("compression")
		if not passes_only:
			check(_difference(shaded, plain) > 1.0, look_name + ": the screen shader changes the picture")
		if _compositing and not passes_only:
			check(_difference(composited, shaded) < 8.0, "%s: both front ends agree (%.1f)" % [look_name, _difference(composited, shaded)])
		check(not _effect.failed, look_name + ": the compute shader compiles")

	# the television, the ghost and the codec alone against the exact picture: the same arithmetic, so close
	var only := {"ntsc_signal": 0, "use_field": 3}
	var parts := [
		["tv", {"tv": 1, "tv_roll": 0.8, "tv_slide": 0.3, "tv_bend": 0.5, "tv_hum": 0.4}, 3.0, false],
		["tv_torn", {"tv": 1, "tv_slide": -0.9, "tv_tear": 1.0}, 8.0, false],
		["tv_circuits", {"tv": 1, "tv_model": 1, "tv_slide": 0.5, "tv_bend": 0.8, "tv_hum": 0.5}, 4.0, false],
		["blocks", {"compression": 1, "compression_quality": 0.3, "compression_chroma": 2}, 1.5, true],
		["blocks_4_dv_blocky", {"compression": 1, "compression_quality": 0.4, "compression_block": 0, "compression_chroma": 3, "compression_upsampling": 1}, 1.5, true],
		["blocks_16_deblocked", {"compression": 1, "compression_quality": 0.2, "compression_block": 2, "compression_deblocking": 1.0}, 1.5, true],
		["generations", {"compression": 1, "compression_quality": 0.5, "compression_generations": 4}, 2.0, true],
		["lost_gray", {"compression": 1, "compression_loss": 0.6, "compression_concealment": 1}, 1.5, true],
		["lost_stretched", {"compression": 1, "compression_loss": 0.6, "compression_loss_pattern": 2, "compression_concealment": 3}, 3.0, true],
		["block_colours", {"compression": 1, "compression_codec": 1, "compression_quality": 0.5}, 2.0, true],
		["downscaled", {"compression": 1, "compression_quality": 0.2, "resolution": 1, "resolution_width": 320}, 4.0, true],
		# a fine codec keeps what the shrink made: the case that tells the two ways of shrinking apart
		["downscaled_fine", {"compression": 1, "compression_quality": 0.9, "resolution": 1, "resolution_width": 320}, 6.0, true],
		["downscaled_sharp", {"compression": 1, "compression_quality": 0.9, "resolution": 1, "resolution_width": 320}, 1.5, true],
		["fixed_bitrate", {"compression": 1, "compression_quality": 0.5, "compression_fixed_bitrate": 1.0, "compression_deblocking": 0.6}, 2.0, true],
		["bitrate_limit", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.5}, 2.0, true],
		# at 0.4 the test chart needs steps between the finest and the coarsest (the search), at 0.85 even the coarsest does not fit
		["bitrate_middle", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.4}, 2.0, true],
		["bitrate_starved", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.85, "compression_deblocking": 1.0}, 2.0, true],
		["both_limits", {"compression": 1, "compression_quality": 0.8, "compression_fixed_bitrate": 0.5, "compression_bitrate": 0.4, "compression_block": 2}, 2.0, true],
		["colours_fixed_bitrate", {"compression": 1, "compression_codec": 1, "compression_quality": 0.6, "compression_fixed_bitrate": 1.0}, 2.5, true],
	]
	_look.look_path = ""
	for part in parts:
		var wanted: Dictionary = only.duplicate()
		wanted.merge(part[1])
		_look.overrides = wanted
		_look.sharp_capture = part[0] == "downscaled_sharp"
		var exact := _look.process_image(plain, _look.frame)
		exact.save_png(_out + part[0] + "_cpu.png")
		var untouched := _difference(plain, exact)
		_effect.enabled = _compositing
		_screen.visible = false
		var composited := await _grab()
		composited.save_png(_out + part[0] + "_compositor.png")
		_effect.enabled = false
		_screen.visible = true
		var shaded := await _grab()
		_screen.visible = false
		var against := _difference(composited, exact)
		print("%-20s to the CPU picture: compositor %5.2f screen %5.2f untouched %5.2f" % [part[0], against, _difference(shaded, exact), untouched])
		if _compositing:
			check(against < part[2], "%s: the compositor is the exact picture (%.2f)" % [part[0], against])
		if not part[3]:
			check(_difference(shaded, exact) < part[2], "%s: the screen shader too" % part[0])
	_look.sharp_capture = false
	# the camera, without its grain (that only matches in strength): at the picture's own size and on the capture picture
	var camera_parts := [
		["camera_exposure", {"camera": 1, "camera_response": 0.8, "camera_white_balance": 0.4, "camera_tint": -0.3, "camera_saturation": 1.4}, 1.5],
		["camera_detail", {"camera": 1, "camera_reduction": 0.7, "camera_sharpen": 1.0, "camera_halo": 1.5}, 1.5],
		["camera_smear", {"camera": 1, "camera_smear": 1.0}, 1.5],
		["camera_points", {"camera": 1, "camera_response": 0.5, "camera_sharpen": 0.5, "resolution": 1, "resolution_width": 320, "resolution_aliasing": 1.0}, 2.5],
		["camera_codec", {"camera": 1, "camera_response": 0.7, "camera_sharpen": 0.9, "compression": 1, "compression_quality": 0.4, "resolution": 1, "resolution_width": 320, "resolution_aliasing": 0.5}, 6.0],
	]
	for part in camera_parts:
		var wanted: Dictionary = only.duplicate()
		wanted.merge({"camera_noise": 0, "camera_low_light": 0, "camera_reduction": 0, "camera_sharpen": 0, "camera_smear": 0, "camera_response": 0, "camera_fields": 0, "camera_frame_rate": 0})
		wanted.merge(part[1], true)
		_look.overrides = wanted
		var exact := _look.process_image(plain, _look.frame)
		exact.save_png(_out + part[0] + "_cpu.png")
		_effect.enabled = _compositing
		_screen.visible = not _compositing
		var composited := await _grab()
		composited.save_png(_out + part[0] + "_compositor.png")
		var against := _difference(composited, exact)
		print("%-20s to the CPU picture: compositor %5.2f untouched %5.2f" % [part[0], against, _difference(plain, exact)])
		if _compositing:
			check(against < part[2], "%s: the compositor is the exact picture (%.2f)" % [part[0], against])
	# grain: the same strength as the exact effect's
	var grain := only.duplicate()
	grain.merge({"camera": 1, "camera_noise": 0.8, "camera_low_light": 0.5, "camera_reduction": 0, "camera_sharpen": 0, "camera_response": 0, "camera_fields": 0, "camera_frame_rate": 0})
	_look.overrides = grain
	var grainy := _look.process_image(plain, _look.frame)
	var grained := await _grab()
	print("%-20s distance from the clean picture: exact %5.2f, compositor %5.2f" % ["camera_grain", _difference(grainy, plain), _difference(grained, plain)])
	if _compositing:
		check(absf(_difference(grained, plain) / _difference(grainy, plain) - 1.0) < 0.15, "the grain is as strong")
	_effect.enabled = false
	_screen.visible = false

	_look.overrides = {"rf": 1, "rf_ghost": 0.6, "rf_ghost_delay": 30, "composite_noise": 0, "luma_noise": 0, "chroma_noise": 0, "use_field": 3}
	var ghosted := _look.process_image(plain, _look.frame)
	_effect.enabled = _compositing
	_screen.visible = not _compositing
	var with_ghost := await _grab()
	ghosted.save_png(_out + "ghost_cpu.png")
	with_ghost.save_png(_out + "ghost_gpu.png")
	_look.overrides = {"composite_noise": 0, "luma_noise": 0, "chroma_noise": 0, "use_field": 3}
	var clean := _look.process_image(plain, _look.frame)
	var without_ghost := await _grab()
	print("%-20s to the CPU picture: %5.2f, without the ghost drawn %5.2f; signal alone %5.2f" % ["ghost", _difference(with_ghost, ghosted), _difference(without_ghost, ghosted), _difference(without_ghost, clean)])
	if _compositing:
		# without the colour that leaks from I into Q (the chain turns the hue) the chart was 5.7
		check(_difference(without_ghost, clean) < 5.0, "the filters of the signal, hue included")
	# the deck alone: its grain and damage as strong as the exact effect's (the pattern is another)
	_look.look_path = "res://looks/dirty_vcr.json"
	_look.overrides = {"ntsc_signal": 0, "tv": 0, "crt": 0}
	var deck := _look.process_image(plain, _look.frame)
	var drawn := await _grab()
	print("%-20s distance from the clean picture: exact %5.2f, shaders %5.2f" % ["tape", _difference(deck, plain), _difference(drawn, plain)])
	check(absf(_difference(drawn, plain) / _difference(deck, plain) - 1.0) < 0.12, "the grain of the tape is as strong")
	check(_difference(with_ghost, ghosted) < _difference(without_ghost, ghosted) * 0.7, "the ghost brings the picture closer")
	# what the signal does from row to row, on the chart: colour moved down and blended with the row above, and the comb filters
	_look.look_path = ""
	for part in [["colour_down", {"chroma_delay_vertical": 8, "chroma_vert_blend": 1}], ["one_line_comb", {"chroma_demodulation": 2}], ["two_line_comb", {"chroma_demodulation": 3}]]:
		var still := {"use_field": 3, "composite_noise": 0, "luma_noise": 0, "chroma_noise": 0, "chroma_phase_noise": 0, "snow": 0, "head_switching": 0, "tracking_noise": 0, "vhs": 0}
		_look.overrides = still.duplicate()
		var usual := _look.process_image(plain, _look.frame)
		var usual_drawn := await _draw_either()
		var moved := still.duplicate()
		moved.merge(part[1], true)
		_look.overrides = moved
		var exact := _look.process_image(plain, _look.frame)
		var drawn_rows := await _draw_either()
		exact.save_png(_out + part[0] + "_cpu.png")
		drawn_rows.save_png(_out + part[0] + "_gpu.png")
		var with_it := _difference(drawn_rows, exact)
		var without_it := _difference(usual_drawn, exact)
		print("%-20s to the CPU picture: %5.2f, without it drawn %5.2f; the exact pictures differ by %5.2f" % [part[0], with_it, without_it, _difference(usual, exact)])
		check(with_it < without_it, "%s: drawing it brings the picture closer" % part[0])
	# the colour a third copy on a slow tape loses, without the signal: the columns' colour against the exact one (the deck's noise averages out down a column)
	_look.look_path = ""
	_look.overrides = {"ntsc_signal": 0, "use_field": 3, "vcr_deck": 1, "vcr_generation": 3, "vcr_speed": 2}
	var copied := _look.process_image(plain, _look.frame)
	_effect.enabled = _compositing
	_screen.visible = not _compositing
	var copy_drawn := await _grab()
	copied.save_png(_out + "copy_cpu.png")
	copy_drawn.save_png(_out + "copy_gpu.png")
	var blurred := _colour_difference(copy_drawn, copied)
	var sharp := _colour_difference(plain, copied)
	print("%-20s colour of the columns to the CPU picture: %5.2f, of the clean one %5.2f" % ["copy_colour", blurred, sharp])
	check(blurred < sharp * 0.5, "the deck's colour blur is drawn (%.2f against %.2f)" % [blurred, sharp])
	_effect.enabled = false
	_screen.visible = false
	_look.overrides = {}

	# the tube alone: the beam, the mask and the glow are as bright as the exact ones and fall in the same places
	_look.use_signal = false
	_look.use_tape = false
	_look.use_resolution = false
	for part in [["clean_crt", 4.0], ["crt_aperture_mask", 5.0]]:
		_look.look_path = "res://looks/%s.json" % part[0]
		_look.overrides = {"ntsc_signal": 0, "tv": 0}
		var exact := _look.process_image(plain, _look.frame)
		_effect.enabled = _compositing
		_screen.visible = not _compositing
		var drawn_tube := await _grab()
		exact.save_png(_out + "tube_" + part[0] + "_cpu.png")
		drawn_tube.save_png(_out + "tube_" + part[0] + "_gpu.png")
		print("%-20s tube alone to the CPU picture: %5.2f" % [part[0], _difference(drawn_tube, exact)])
		check(_difference(drawn_tube, exact) < part[1], "%s: the tube is close to the exact one (%.2f)" % [part[0], _difference(drawn_tube, exact)])
	_look.use_signal = true
	_look.use_tape = true
	_look.use_resolution = true
	_effect.enabled = false
	_screen.visible = false
	_look.overrides = {}

	# the scanlines worked out once give the picture of working them out for every pixel: to the last level on a flat tube, nearly on a curved one (a pixel row reads between two columns).
	# Without the glow: made once, it takes the light around from the finished scanlines, for every pixel from the source (the signal would run four times more)
	if _compositing:
		for part in [["flat", "dirty_vcr", {}, 0.05], ["one_line_beam", "crt_aperture_mask", {}, 0.05], ["small_picture", "medium_vhs", {}, 0.05], ["curved", "dirty_vcr", {"crt_curvature": 1}, 4.0]]:
			_look.look_path = "res://looks/%s.json" % part[1]
			_look.overrides = part[2]
			_look.use_glow = false
			_effect.enabled = true
			var once := await _grab()
			_effect.share_scanlines = false
			var each := await _grab()
			_effect.share_scanlines = true
			once.save_png(_out + "lines_" + part[0] + ".png")
			each.save_png(_out + "lines_" + part[0] + "_each.png")
			print("%-20s scanlines once against for every pixel: %.3f (%s)" % [part[0], _difference(once, each), " ".join(_look.stage_defines()).replace("NTSC_", "").to_lower()])
			check(_difference(once, each) < part[3], "%s: the scanlines made once are the same picture" % part[0])
			check(_difference(once, plain) > 3.0, "%s: and the effect is there" % part[0])
		_look.use_glow = true
		_effect.enabled = false
		_look.overrides = {}

	# a picture of its own instead of what is behind: the same result
	_look.look_path = "res://looks/mild_vhs.json"
	_screen.visible = true
	var behind := await _grab()
	_screen.source = ImageTexture.create_from_image(plain)
	var own := await _grab()
	own.save_png(_out + "source.png")
	check(_difference(own, behind) < 3.0, "a source texture gives the picture of the screen mode (%.1f)" % _difference(own, behind))
	_screen.source = null

	# every set of stages has to compile and bind, in both front ends (a missing one is an error in the log)
	_look.look_path = "res://looks/dirty_vcr.json"
	_look.overrides = {"resolution": 1, "crt_glow": 0.3, "tv": 1, "tv_hum": 0.3, "compression": 1, "camera": 1}
	for bits in 256:
		_look.use_signal = bits & 1 != 0
		_look.use_tape = bits & 2 != 0
		_look.use_resolution = bits & 4 != 0
		_look.use_crt = bits & 8 != 0
		_look.use_glow = bits & 16 != 0
		_look.use_tv = bits & 32 != 0
		_look.use_compression = bits & 64 != 0
		_look.use_camera = bits & 128 != 0
		_screen.visible = true
		_effect.enabled = false
		await RenderingServer.frame_post_draw
		_screen.visible = false
		_effect.enabled = _compositing
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		check(not _effect.failed, "stages %d compile" % bits)
	_look.overrides = {}

	# every stage off: nothing runs and nothing changes
	_look.use_signal = false
	_look.use_tape = false
	_look.use_resolution = false
	_look.use_crt = false
	_look.use_tv = false
	_look.use_compression = false
	_look.use_camera = false
	check(_look.stage_defines().is_empty(), "no stages left")
	_effect.enabled = _compositing
	_screen.visible = true
	check(_difference(await _grab(), plain) < 0.5, "with every stage off the picture is untouched")

	print("PASS" if _failures == 0 else "FAILED %d" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)
