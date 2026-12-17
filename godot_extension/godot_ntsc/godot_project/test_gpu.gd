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
var _quad := MeshInstance3D.new()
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
	# `stride` counts every second macroblock of the rate finding (what a big picture does by itself): the limits of the bitrate cases hold with it too
	if arguments.has("stride"):
		_effect.count_stride = 2
	if arguments.size() > 1 and arguments[1] != "quick" and arguments[1] != "stride" and arguments[1] != "grain_probe":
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
	var quad := _quad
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


# How far apart blue less brightness is, pixel by pixel
func _colour_noise(a: Image, b: Image) -> float:
	var x := a.get_data()
	var y := b.get_data()
	var sum := 0.0
	for k in range(0, x.size(), 4):
		var one := x[k + 2] - (0.299 * x[k] + 0.587 * x[k + 1] + 0.114 * x[k + 2])
		var two := y[k + 2] - (0.299 * y[k] + 0.587 * y[k + 1] + 0.114 * y[k + 2])
		sum += absf(one - two)
	return sum / (x.size() / 4)


# The picture moves right by `speed` pixels a frame through the compositor; the frame after a few of them
func _moving(speed: int) -> Image:
	_effect.enabled = true
	_screen.visible = false
	for k in 8:
		_quad.position.x = (k - 8) * speed * 3.0 / SIZE.y
		await RenderingServer.frame_post_draw
	_quad.position.x = 0.0
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	image.convert(Image.FORMAT_RGBA8)
	return image


# Source frame `frame` drawn by the compositor
func _at(frame: int) -> Image:
	_look.frame = frame
	return await _grab()


# The same source frame through the exact effect, which keeps the pictures it is given: how far the compositor's picture is from it
func _against_exact(source: Image, frame: int, drawn: Image) -> float:
	return _difference(drawn, _look.process_image(source, frame))


# A hold on a screen shader over a picture of its own (the Compatibility renderer has no compositor): the held picture is dragged by the motion of the source, as in the exact effect
func _screen_hold(plain: Image, turned: Image, codec: Dictionary) -> void:
	_effect.enabled = false
	_screen.visible = false
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	var texture := ImageTexture.create_from_image(plain)
	var shown := NtscScreen.new()
	shown.size = Vector2(SIZE)
	shown.source = texture
	shown.look = _look
	layer.add_child(shown)
	_look.overrides = codec.merged({"compression_keyframes": 0.0}, true)
	_look.forget_frames()
	_look.frame = 29
	await _grab()
	_look.hold_datamosh(30)
	_look.frame = 30
	var shot := await _grab()
	texture.update(turned)
	var dragged: Image
	for frame in [31, 32, 33]:
		_look.frame = frame
		dragged = await _grab()
	_look.process_image(plain, 29)
	_look.process_image(plain, 30)
	_look.process_image(turned, 31)
	_look.process_image(turned, 32)
	var exact := _against_exact(turned, 33, dragged)
	var to_shot := _difference(dragged, shot)
	var to_turned := _difference(dragged, turned)
	dragged.save_png(_out + "hold_screen.png")
	print("%-20s from the exact effect %5.2f, to the held picture %5.2f, to the source %5.2f" % ["hold_screen", exact, to_shot, to_turned])
	check(to_shot < to_turned * 0.5, "the screen shader keeps the held picture (%.2f against %.2f)" % [to_shot, to_turned])
	check(exact < 4.0, "the screen shader hold: the exact effect (%.2f)" % exact)
	# what a held frame costs: a new source frame every frame (the search runs each time), against the same picture not held
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var costs := []
	for held in [true, false]:
		if not held:
			_look.clear_datamosh()
		for k in 5:
			_look.frame += 1
			await RenderingServer.frame_post_draw
		var started := Time.get_ticks_usec()
		for k in 40:
			_look.frame += 1
			await RenderingServer.frame_post_draw
		costs.append((Time.get_ticks_usec() - started) / 40000.0)
	print("TIMING screen hold: %.2f ms a frame held, %.2f ms not held (%d x %d)" % [costs[0], costs[1], SIZE.x, SIZE.y])
	_look.clear_datamosh()
	shown.queue_free()
	layer.queue_free()
	_effect.enabled = _compositing
	_screen.visible = not _compositing
	await _grab()


# The fields of an interlaced camera in the screen shader: a picture whose edge moves 8 pixels a frame, the odd lines are the frame before
func _screen_fields(only: Dictionary) -> void:
	_effect.enabled = false
	_screen.visible = false
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	var edge := Image.create(SIZE.x, SIZE.y, false, Image.FORMAT_RGBA8)
	var texture := ImageTexture.create_from_image(edge)
	var shown := NtscScreen.new()
	shown.size = Vector2(SIZE)
	shown.source = texture
	shown.look = _look
	layer.add_child(shown)
	var wanted := only.duplicate()
	wanted.merge({"camera": 1, "camera_noise": 0, "camera_reduction": 0, "camera_sharpen": 0, "camera_smear": 0, "camera_response": 0, "camera_low_light": 0, "camera_frame_rate": 0, "camera_fields": 2})
	for fields in [2, 3]:
		wanted["camera_fields"] = fields
		_look.overrides = wanted.duplicate()
		var drawn: Image
		for k in 8:
			edge.fill(Color(0.15, 0.15, 0.15))
			edge.fill_rect(Rect2i(100 + k * 8, 0, SIZE.x, SIZE.y), Color(0.85, 0.85, 0.85))
			texture.update(edge)
			_look.frame = 40 + k
			drawn = await _grab()
		drawn.save_png(_out + ("fields_screen_%d.png" % fields))
		var shift := _edge(drawn, 100) - _edge(drawn, 101)
		print("%-20s moving 8 pixels a frame: the even lines are %d pixels ahead of the odd ones" % ["screen_fields_%d" % fields, shift])
		if fields == 2:
			check(absi(shift - 8) <= 1, "screen woven: the odd lines are a frame old")
		else:
			check(absi(shift) <= 4, "screen blended: the lines are mixed")
	shown.queue_free()
	layer.queue_free()
	_effect.enabled = _compositing
	_screen.visible = not _compositing
	await _grab()


# A camera slower than the source in the screen shader: the source changes every frame, the picture only when the camera takes a new one
func _screen_slow(only: Dictionary) -> void:
	_effect.enabled = false
	_screen.visible = false
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	var flat := Image.create(SIZE.x, SIZE.y, false, Image.FORMAT_RGBA8)
	var texture := ImageTexture.create_from_image(flat)
	var shown := NtscScreen.new()
	shown.size = Vector2(SIZE)
	shown.source = texture
	shown.look = _look
	layer.add_child(shown)
	var wanted := only.duplicate()
	wanted.merge({"camera": 1, "camera_noise": 0, "camera_reduction": 0, "camera_sharpen": 0, "camera_smear": 0, "camera_response": 0, "camera_low_light": 0, "camera_fields": 0, "camera_frame_rate": 10})
	_look.overrides = wanted
	var seen := []
	for k in 12:
		flat.fill(Color(0.1 + 0.06 * k, 0.1 + 0.06 * k, 0.1 + 0.06 * k))
		texture.update(flat)
		_look.frame = 40 + k
		var drawn := await _grab()
		var level := snappedf(drawn.get_pixel(50, 50).r, 0.01)
		if not seen.has(level):
			seen.append(level)
	print("%-20s 12 source frames at ten pictures a second of thirty: %d different pictures" % ["screen_slow", seen.size()])
	check(seen.size() >= 3 and seen.size() <= 6, "screen slow camera: pictures change only when the camera takes one (%d of 12)" % seen.size())
	shown.queue_free()
	layer.queue_free()
	_effect.enabled = _compositing
	_screen.visible = not _compositing
	await _grab()


# What the codec carries from frame to frame (keyframes a second apart, 30 frames): a thrown away keyframe, added motion, lost blocks
func _carried_errors() -> void:
	var held := _look.frame
	_effect.enabled = true
	_screen.visible = false
	var codec := {"ntsc_signal": 0, "use_field": 3, "compression": 1, "compression_quality": 0.95, "compression_keyframes": 1.0}
	var material: StandardMaterial3D = _quad.material_override
	var first := material.albedo_texture
	var other := first.get_image()
	if other.is_compressed():
		other.decompress()
	other.flip_y()
	var flipped := ImageTexture.create_from_image(other)
	# the two pictures as the effect gets them
	_effect.enabled = false
	_look.overrides = {}
	var plain := await _grab()
	material.albedo_texture = flipped
	var turned := await _grab()
	material.albedo_texture = first
	_effect.enabled = true
	# the picture changes on a keyframe: thrown away, the old one stays, moved by what the new one suggests; received, the new one is there
	for dropped in [1, 0]:
		_look.overrides = codec.merged({"compression_datamosh": dropped})
		material.albedo_texture = first
		_look.forget_frames()
		_look.process_image(plain, 28)
		await _at(28)
		var before := await _at(29)
		_look.process_image(plain, 29)
		material.albedo_texture = flipped
		var after := await _at(30)
		var exact := _against_exact(turned, 30, after)
		if dropped == 0:
			check(exact < 1.0, "a keyframe that arrives: the exact effect (%.2f)" % exact)
		else:
			# the exact effect's motion search also starts from the block to the left, so a block may get another vector
			check(exact < 2.0, "a thrown away keyframe: the exact effect (%.2f)" % exact)
		print("%-20s from the exact effect %5.2f" % ["keyframe" if dropped == 0 else "datamosh", exact])
		_look.overrides = codec
		var right := await _at(0)
		var to_old := _difference(after, before)
		var to_new := _difference(after, right)
		after.save_png(_out + "datamosh_%d.png" % dropped)
		print("%-20s to the old picture %5.2f, to the new one %5.2f" % ["datamosh" if dropped == 1 else "keyframe", to_old, to_new])
		if dropped == 1:
			check(to_old < to_new * 0.5, "a thrown away keyframe leaves the old picture")
		else:
			check(to_new < 1.0, "a keyframe that arrives shows the new picture")
	material.albedo_texture = first
	# a hold from code: no keyframes at all, the picture of frame 30 stays while the source changes, until a whole picture arrives at frame 34
	_look.overrides = codec.merged({"compression_keyframes": 0.0}, true)
	_look.forget_frames()
	_look.process_image(plain, 29)
	await _at(29)
	_look.hold_datamosh(30, 4)
	_look.process_image(plain, 30)
	var base := await _at(30)
	material.albedo_texture = flipped
	var smeared: Image
	var worst_held := 0.0
	for frame in [31, 32, 33]:
		smeared = await _at(frame)
		worst_held = maxf(worst_held, _against_exact(turned, frame, smeared))
	var whole := await _at(34)
	var to_base := _difference(smeared, base)
	var to_turned := _difference(smeared, turned)
	var released := _against_exact(turned, 34, whole)
	smeared.save_png(_out + "hold.png")
	print("%-20s from the exact effect %5.2f, to the held picture %5.2f, to the source %5.2f, released from the exact effect %5.2f" % ["hold", worst_held, to_base, to_turned, released])
	check(worst_held < 2.0, "a hold: the exact effect (%.2f)" % worst_held)
	check(to_base < to_turned * 0.5, "a hold keeps the picture of its first frame")
	check(released < 1.0, "a whole picture ends the hold (%.2f)" % released)
	_look.clear_datamosh()
	# a hold from the screen: the picture the viewport showed is the smear buffer
	material.albedo_texture = first
	_look.forget_frames()
	await _at(29)
	_look.hold_datamosh_from_screen(null, 0)
	var shot := await _at(30)
	material.albedo_texture = flipped
	var dragged: Image
	for frame in [31, 32, 33]:
		dragged = await _at(frame)
	var to_shot := _difference(dragged, shot)
	var to_flipped := _difference(dragged, turned)
	print("%-20s to the screen picture %5.2f, to the source %5.2f" % ["hold_from_screen", to_shot, to_flipped])
	check(to_shot < to_flipped * 0.5, "a hold from the screen keeps the picture that was shown (%.2f against %.2f)" % [to_shot, to_flipped])
	_look.process_image(plain, 29)
	_look.process_image(plain, 30)
	_look.process_image(turned, 31)
	_look.process_image(turned, 32)
	var exact_dragged := _against_exact(turned, 33, dragged)
	print("%-20s from the exact effect %5.2f" % ["hold_from_screen", exact_dragged])
	check(exact_dragged < 2.0, "a hold from the screen: the exact effect (%.2f)" % exact_dragged)
	_look.clear_datamosh()
	await _screen_hold(plain, turned, codec)
	_look.clear_datamosh()
	material.albedo_texture = first
	# added motion: a pan of 8 pixels a frame (half of a fortieth of the width) that nothing corrects until the next keyframe
	_look.overrides = codec.merged({"compression_mosh_motion": 1, "compression_mosh_speed": 0.5})
	_look.forget_frames()
	var still := await _at(30)
	_look.process_image(plain, 30)
	var panned: Image
	var worst := 0.0
	for frame in [31, 32, 33, 34]:
		panned = await _at(frame)
		worst = maxf(worst, _against_exact(plain, frame, panned))
	print("%-20s from the exact effect %5.2f" % ["added_pan", worst])
	check(worst < 2.0, "added motion: the exact effect (%.2f)" % worst)
	panned.save_png(_out + "added_pan.png")
	var moved := _edge(panned, SIZE.y / 4) - _edge(still, SIZE.y / 4)
	var repaired := _difference(await _at(60), still)
	print("%-20s moved %d pixels after 4 frames, %5.2f from the still picture after the keyframe" % ["added_pan", moved, repaired])
	check(moved == 32, "added motion moves the picture: %d" % moved)
	check(repaired < 0.5, "the next keyframe repairs it")
	# a block lost in one frame stays wrong in the next ones, until a keyframe: with the pictures changing, the old one is left there
	var rest: Array[float] = []
	for keyframes in [1.0, 0.0]:
		_look.overrides = codec.merged({"compression_keyframes": keyframes, "compression_loss": 0.6}, true)
		material.albedo_texture = first
		_look.forget_frames()
		_look.process_image(plain, 30)
		await _at(30)
		material.albedo_texture = flipped
		var worst_lost := 0.0
		var shown: Image
		for frame in [31, 32, 33, 34]:
			shown = await _at(frame)
			worst_lost = maxf(worst_lost, _against_exact(turned, frame, shown))
		if keyframes > 0.0:
			print("%-20s from the exact effect %5.2f" % ["lost_carried", worst_lost])
			check(worst_lost < 1.0, "carried lost blocks: the exact effect (%.2f)" % worst_lost)
		_look.overrides = codec.merged({"compression_keyframes": 0.0}, true)
		rest.append(_difference(shown, await _at(34)))
		shown.save_png(_out + "lost_%d.png" % int(keyframes))
	print("%-20s from the clean picture four frames after a change: carried %5.2f, every frame alone %5.2f" % ["lost_carried", rest[0], rest[1]])
	check(rest[0] > rest[1] * 1.3, "lost blocks are carried to the next frames")
	# the buffer of a tight bitrate limit: after a keyframe that borrowed from it, a picture that changed does not fit and the old one stays until the debt is paid
	_look.overrides = codec.merged({"compression_bitrate": 0.95, "compression_buffer": 0.2}, true)
	material.albedo_texture = first
	_look.forget_frames()
	_look.process_image(plain, 60)
	var keyframe := await _at(60)
	material.albedo_texture = flipped
	var shown := await _at(61)
	shown.save_png(_out + "starved.png")
	var stuck := _difference(shown, keyframe)
	var apart := _against_exact(turned, 61, shown)
	var most := apart
	var total := apart
	for frame in range(62, 90):
		shown = await _at(frame)
		apart = _against_exact(turned, frame, shown)
		most = maxf(most, apart)
		total += apart
	print("%-20s from the exact effect: mean %5.2f, worst frame %5.2f" % ["starved", total / 29, most])
	check(most < 2.0, "the buffer: the exact effect (%.2f)" % most)
	var caught_up := _difference(shown, keyframe)
	print("%-20s from the keyframe's picture: the next frame %5.2f, a second later %5.2f" % ["starved", stuck, caught_up])
	check(stuck < caught_up * 0.5, "a starved stream freezes, then goes on")
	material.albedo_texture = first
	_look.overrides = {}
	_look.frame = held


# Where the first colour bar ends on a row
func _edge(image: Image, y: int) -> int:
	var first := image.get_pixel(20, y)
	for x in range(20, SIZE.x):
		var here := image.get_pixel(x, y)
		if absf(here.b - first.b) > 0.3:
			return x
	return -1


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


# `grain_probe`: only the frame time of the screen shader with the camera's grain, one part switched on or off at a time (where the camcorder's grain time goes, 2026-12-17)
func _grain_probe() -> void:
	_effect.enabled = false
	_screen.visible = true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var base := {"ntsc_signal": 0, "use_field": 3, "camera": 1, "camera_response": 0, "camera_sharpen": 0, "camera_smear": 0, "camera_reduction": 0, "camera_fields": 0, "camera_frame_rate": 0}
	var cases := [
		["no sensor, no grain", {"camera_sensor": 0, "camera_noise": 0.0, "camera_low_light": 0.0}],
		["no sensor, grain", {"camera_sensor": 0, "camera_noise": 0.8, "camera_low_light": 0.0}],
		["mosaic, no grain", {"camera_sensor": 1, "camera_noise": 0.0, "camera_low_light": 0.0}],
		["mosaic, grain", {"camera_sensor": 1, "camera_noise": 0.8, "camera_low_light": 0.0}],
		["lines, no grain", {"camera_sensor": 2, "camera_noise": 0.0, "camera_low_light": 0.0}],
		["lines, grain", {"camera_sensor": 2, "camera_noise": 0.8, "camera_low_light": 0.0}],
		["lines, grain, low light", {"camera_sensor": 2, "camera_noise": 0.8, "camera_low_light": 0.5}],
		["lines, no grain, low light", {"camera_sensor": 2, "camera_noise": 0.0, "camera_low_light": 0.5}],
		["lines, grain 0.1", {"camera_sensor": 2, "camera_noise": 0.1, "camera_low_light": 0.0}],
	]
	for item in cases:
		var wanted := base.duplicate()
		wanted.merge(item[1], true)
		_look.overrides = wanted
		for k in 8:
			await RenderingServer.frame_post_draw
		var started := Time.get_ticks_usec()
		for k in 60:
			await RenderingServer.frame_post_draw
		print("PROBE %-28s %.2f ms a frame" % [item[0], (Time.get_ticks_usec() - started) / 60000.0])


func _run(picture: Image) -> void:
	_effect.enabled = false
	_screen.visible = false
	var plain := await _grab()
	plain.save_png(_out + "plain.png")
	check(_difference(plain, picture) < 6.0, "the scene shows the still (difference %.1f)" % _difference(plain, picture))
	if OS.get_cmdline_user_args().has("grain_probe"):
		await _grain_probe()
		get_tree().quit()
		return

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
		["camera_blocks", {"camera": 1, "camera_response": 0.6, "camera_sharpen": 0.9, "camera_halo": 1.5, "compression": 1, "compression_quality": 0.3, "compression_chroma": 2}, 1.5, true],
		["blocks_4_dv_blocky", {"compression": 1, "compression_quality": 0.4, "compression_block": 0, "compression_chroma": 3, "compression_upsampling": 1}, 1.5, true],
		["deblocked_8", {"compression": 1, "compression_quality": 0.2, "compression_block": 1, "compression_deblocking": 1.0}, 1.5, true],
		["blocks_16_deblocked", {"compression": 1, "compression_quality": 0.2, "compression_block": 2, "compression_deblocking": 1.0}, 1.5, true],
		["generations_2", {"compression": 1, "compression_quality": 0.5, "compression_generations": 2}, 2.0, true],
		["generations", {"compression": 1, "compression_quality": 0.5, "compression_generations": 4}, 2.0, true],
		["lost_last", {"compression": 1, "compression_loss": 0.6, "compression_concealment": 0}, 1.5, true],
		["lost_gray", {"compression": 1, "compression_loss": 0.6, "compression_concealment": 1}, 1.5, true],
		["lost_stretched", {"compression": 1, "compression_loss": 0.6, "compression_loss_pattern": 2, "compression_concealment": 3}, 3.0, true],
		["block_colours", {"compression": 1, "compression_codec": 1, "compression_quality": 0.5}, 2.0, true],
		["downscaled", {"compression": 1, "compression_quality": 0.2, "resolution": 1, "resolution_width": 320}, 4.0, true],
		# a fine codec keeps what the shrink made: the case that tells the two ways of shrinking apart
		["downscaled_fine", {"compression": 1, "compression_quality": 0.9, "resolution": 1, "resolution_width": 320}, 6.0, true],
		["downscaled_sharp", {"compression": 1, "compression_quality": 0.9, "resolution": 1, "resolution_width": 320}, 1.5, true],
		["fixed_bitrate", {"compression": 1, "compression_quality": 0.5, "compression_fixed_bitrate": 1.0, "compression_deblocking": 0.6}, 2.0, true],
		["fixed_plain", {"compression": 1, "compression_quality": 0.5, "compression_fixed_bitrate": 1.0}, 2.0, true],
		["bitrate_limit", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.5}, 2.0, true],
		# at 0.4 the test chart needs steps between the finest and the coarsest (the search), at 0.85 even the coarsest does not fit
		["bitrate_45", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.45}, 2.0, true],
		["bitrate_35", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.35}, 2.0, true],
		["bitrate_middle", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.4}, 2.0, true],
		["bitrate_starved", {"compression": 1, "compression_quality": 0.9, "compression_bitrate": 0.85, "compression_deblocking": 1.0}, 2.0, true],
		["both_limits", {"compression": 1, "compression_quality": 0.8, "compression_fixed_bitrate": 0.5, "compression_bitrate": 0.4, "compression_block": 2}, 2.0, true],
		["bit_errors", {"compression": 1, "compression_quality": 0.6, "compression_bit_errors": 1.0}, 1.5, true],
		["bit_errors_with_loss", {"compression": 1, "compression_bit_errors": 0.7, "compression_loss": 0.4, "compression_concealment": 1, "compression_chroma": 2}, 2.0, true],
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
		shaded.save_png(_out + part[0] + "_screen.png")
		if not _compositing and ["blocks", "camera_blocks", "blocks_4_dv_blocky", "deblocked_8", "generations_2", "lost_last", "lost_gray", "lost_stretched", "bit_errors", "bit_errors_with_loss", "blocks_16_deblocked", "downscaled_fine", "downscaled", "fixed_bitrate", "fixed_plain", "bitrate_45", "bitrate_35", "bitrate_middle", "bitrate_starved", "both_limits"].has(part[0]):
			# the accurate codec: a source texture, the pass of its own
			var copy := Image.new()
			copy.copy_from(plain)
			copy.generate_mipmaps()
			_screen.source = ImageTexture.create_from_image(copy)
			_screen.codec_tier = 1
			for k in 3:
				await RenderingServer.frame_post_draw
			var accurate := await _grab()
			accurate.save_png(_out + part[0] + "_accurate.png")
			if part[0] == "blocks" or part[0] == "bitrate_middle":
				# what a frame costs with each tier, the window's own frame time (the swap off so that it is not the display's)
				DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
				var times := []
				for tier in 2:
					_screen.codec_tier = tier
					_screen.source = _screen.source if tier == 1 else ImageTexture.create_from_image(copy)
					for k in 5:
						await RenderingServer.frame_post_draw
					var started := Time.get_ticks_usec()
					for k in 40:
						await RenderingServer.frame_post_draw
					times.append((Time.get_ticks_usec() - started) / 40000.0)
				print("TIMING screen codec (%s): fast %.2f ms a frame, accurate %.2f ms a frame (%d x %d)" % [part[0], times[0], times[1], SIZE.x, SIZE.y])
				_screen.codec_tier = 1
			_screen.codec_tier = 0
			_screen.source = null
			var drawn_exact := _difference(accurate, exact)
			print("%-20s accurate codec: %5.2f (fast %5.2f, none %5.2f)" % [part[0], drawn_exact, _difference(shaded, exact), untouched])
			# the steps of a rate control are found from samples of the coefficients: near them, and with a picture this sensitive near is not exact (the limit 0.5 sits on the edge of the coarsest and is left out)
			if part[0] == "downscaled_fine" or part[0].begins_with("bitrate") or part[0].begins_with("fixed") or part[0] == "both_limits":
				check(drawn_exact < untouched, "%s: the accurate codec of the screen shader is nearer than none (%.2f)" % [part[0], drawn_exact])
			else:
				check(drawn_exact < 3.0, "%s: the accurate codec of the screen shader (%.2f)" % [part[0], drawn_exact])
		_screen.visible = false
		var against := _difference(composited, exact)
		print("%-20s to the CPU picture: compositor %5.2f screen %5.2f untouched %5.2f" % [part[0], against, _difference(shaded, exact), untouched])
		if _compositing:
			check(against < part[2], "%s: the compositor is the exact picture (%.2f)" % [part[0], against])
		elif ["blocks", "blocks_4_dv_blocky", "generations", "downscaled", "downscaled_fine"].has(part[0]):
			# the fast codec of the screen shader: nearer to the exact picture than the one without it (it does not go further: the ringing, the generations and the rate control are not drawn)
			var drawn := _difference(shaded, exact)
			check(drawn < untouched * 0.9, "%s: the screen shader's fast codec (%.2f, without it %.2f)" % [part[0], drawn, untouched])
		elif part[0] == "camera_exposure":
			check(against < _difference(plain, exact) * 0.5, "%s: the screen shader draws the colour part of the camera (%.2f)" % [part[0], against])
		if not part[3]:
			check(_difference(shaded, exact) < part[2], "%s: the screen shader too" % part[0])
	_look.sharp_capture = false
	if _compositing:
		await _carried_errors()
	else:
		var still := _test_picture()
		var flipped_still := _test_picture()
		flipped_still.flip_y()
		await _screen_hold(still, flipped_still, {"ntsc_signal": 0, "use_field": 3, "compression": 1, "compression_quality": 0.95, "compression_keyframes": 1.0})
	# the camera, without its grain (that only matches in strength): at the picture's own size and on the capture picture
	var camera_parts := [
		["camera_exposure", {"camera": 1, "camera_response": 0.8, "camera_white_balance": 0.4, "camera_tint": -0.3, "camera_saturation": 1.4}, 1.5],
		["camera_sharpen", {"camera": 1, "camera_sharpen": 1.0, "camera_halo": 1.5}, 1.5],
		["camera_reduction", {"camera": 1, "camera_reduction": 1.0}, 1.5],
		["camera_detail", {"camera": 1, "camera_reduction": 0.7, "camera_sharpen": 1.0, "camera_halo": 1.5}, 1.5],
		["camera_smear", {"camera": 1, "camera_smear": 1.0}, 1.5],
		["camera_alias", {"camera": 1, "resolution": 1, "resolution_width": 320, "resolution_aliasing": 0.5}, 2.5],
		["camera_alias_full", {"camera": 1, "resolution": 1, "resolution_width": 320, "resolution_aliasing": 1.0}, 2.5],
		["camera_points", {"camera": 1, "camera_response": 0.5, "camera_sharpen": 0.5, "resolution": 1, "resolution_width": 320, "resolution_aliasing": 1.0}, 2.5],
		["camera_mosaic", {"camera": 1, "camera_sensor": 1}, 1.5],
		["camera_camcorder", {"camera": 1, "camera_sensor": 2, "camera_sharpen": 0.5, "resolution": 1, "resolution_width": 320, "resolution_aliasing": 1.0}, 1.5],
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
		if not _compositing and ["camera_exposure", "camera_smear", "camera_reduction", "camera_mosaic", "camera_camcorder"].has(part[0]):
			# what the screen shader costs a frame with the camera (smear reads whole columns)
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
			for k in 5:
				await RenderingServer.frame_post_draw
			var started := Time.get_ticks_usec()
			for k in 40:
				await RenderingServer.frame_post_draw
			print("TIMING screen camera (%s): %.2f ms a frame (%d x %d)" % [part[0], (Time.get_ticks_usec() - started) / 40000.0, SIZE.x, SIZE.y])
		if _compositing:
			check(against < part[2], "%s: the compositor is the exact picture (%.2f)" % [part[0], against])
		elif part[0] == "camera_smear":
			check(against < _difference(plain, exact) * 0.7, "%s: the screen shader smears (%.2f, without it %.2f)" % [part[0], against, _difference(plain, exact)])
		elif part[0] == "camera_mosaic":
			check(against < _difference(plain, exact) * 0.7, "%s: the screen shader draws the mosaic (%.2f, without it %.2f)" % [part[0], against, _difference(plain, exact)])
		elif part[0] == "camera_camcorder":
			check(against < _difference(plain, exact) * 0.5, "%s: the screen shader reads the camcorder's lines (%.2f, without it %.2f)" % [part[0], against, _difference(plain, exact)])
		elif part[0] == "camera_alias_full":
			check(against < _difference(plain, exact) * 0.3, "%s: the screen shader takes points (%.2f, without it %.2f)" % [part[0], against, _difference(plain, exact)])
		elif part[0] == "camera_reduction":
			check(against < _difference(plain, exact) * 0.7, "%s: the screen shader reduces (%.2f, without it %.2f)" % [part[0], against, _difference(plain, exact)])
		elif part[0] == "camera_sharpen":
			check(against < _difference(plain, exact) * 0.7, "%s: the screen shader sharpens (%.2f, without it %.2f)" % [part[0], against, _difference(plain, exact)])
	# grain: the same strength as the exact effect's
	var grain := only.duplicate()
	grain.merge({"camera": 1, "camera_noise": 0.8, "camera_low_light": 0.5, "camera_reduction": 0, "camera_sharpen": 0, "camera_response": 0, "camera_fields": 0, "camera_frame_rate": 0})
	_look.overrides = grain
	var grainy := _look.process_image(plain, _look.frame)
	var grained := await _grab()
	print("%-20s distance from the clean picture: exact %5.2f, compositor %5.2f" % ["camera_grain", _difference(grainy, plain), _difference(grained, plain)])
	if _compositing:
		check(absf(_difference(grained, plain) / _difference(grainy, plain) - 1.0) < 0.15, "the grain is as strong")
	else:
		check(absf(_difference(grained, plain) / _difference(grainy, plain) - 1.0) < 0.3, "the grain of the screen shader is as strong")
	# noise reduction takes the grain down by about as much as the exact one does
	var reduced := grain.duplicate()
	reduced["camera_reduction"] = 1.0
	_look.overrides = reduced
	var grainy_reduced := _look.process_image(plain, _look.frame)
	var grained_reduced := await _grab()
	var exact_left := _difference(grainy_reduced, plain) / _difference(grainy, plain)
	var drawn_left := _difference(grained_reduced, plain) / _difference(grained, plain)
	print("%-20s grain left: exact %5.2f, drawn %5.2f" % ["camera_reduction", exact_left, drawn_left])
	if not _compositing:
		check(drawn_left < 0.9 and absf(drawn_left - exact_left) < 0.3, "the screen shader reduces the grain (%.2f left, exact %.2f)" % [drawn_left, exact_left])
	# the grain of the one chip sensors: the same strength too, and the colour in it (it comes through the colour filters)
	for sensor in [1, 2]:
		var one_chip := grain.duplicate()
		one_chip["camera_sensor"] = sensor
		one_chip["camera_noise"] = 0.0
		_look.overrides = one_chip.duplicate()
		var quiet := await _grab()
		one_chip["camera_noise"] = 0.8
		_look.overrides = one_chip
		var noisy_cpu := _look.process_image(plain, _look.frame)
		var noisy := await _grab()
		var quiet_cpu := plain
		var wanted_still := one_chip.duplicate()
		wanted_still["camera_noise"] = 0.0
		_look.overrides = wanted_still
		quiet_cpu = _look.process_image(plain, _look.frame)
		var strength := Vector2(_difference(noisy_cpu, quiet_cpu), _colour_noise(noisy_cpu, quiet_cpu))
		var drawn_strength := Vector2(_difference(noisy, quiet), _colour_noise(noisy, quiet))
		noisy.save_png(_out + "camera_grain_%d.png" % sensor)
		print("%-20s grain of sensor %d: exact %5.2f (colour %5.2f), compositor %5.2f (colour %5.2f)" % ["camera_grain", sensor, strength.x, strength.y, drawn_strength.x, drawn_strength.y])
		check(absf(drawn_strength.x / strength.x - 1.0) < 0.15 and absf(drawn_strength.y / strength.y - 1.0) < 0.2, "the grain of sensor %d is as strong" % sensor)
		if not _compositing:
			# what the sensor's grain adds to the frame (the exposure case above runs without grain)
			_look.overrides = one_chip
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
			for k in 5:
				await RenderingServer.frame_post_draw
			var started := Time.get_ticks_usec()
			for k in 40:
				await RenderingServer.frame_post_draw
			print("TIMING screen camera (sensor %d with grain): %.2f ms a frame (%d x %d)" % [sensor, (Time.get_ticks_usec() - started) / 40000.0, SIZE.x, SIZE.y])
	# the grain under the fast codec: what the codec keeps of it at a fine and at a coarse quality, from the exact picture
	if not _compositing:
		var kept := 0.0
		for quality in [0.95, 0.7, 0.4]:
			var coded := {"camera": 1, "camera_noise": 0.0, "camera_low_light": 0.5, "camera_reduction": 0, "camera_sharpen": 0, "camera_response": 0, "camera_fields": 0, "camera_frame_rate": 0, "compression": 1, "compression_quality": quality}
			_look.overrides = coded.duplicate()
			var coded_quiet_cpu := _look.process_image(plain, _look.frame)
			var coded_quiet := await _grab()
			coded["camera_noise"] = 0.8
			_look.overrides = coded
			var coded_noisy_cpu := _look.process_image(plain, _look.frame)
			var coded_noisy := await _grab()
			print("%-20s grain under the codec at quality %.2f: exact %5.2f, drawn %5.2f" % ["camera_codec_grain", quality, _difference(coded_noisy_cpu, coded_quiet_cpu), _difference(coded_noisy, coded_quiet)])
			kept += _difference(coded_noisy, coded_quiet) / _difference(coded_noisy_cpu, coded_quiet_cpu) / 3.0
			print("%-20s colour of it: exact %5.2f, drawn %5.2f" % ["camera_codec_grain", _colour_noise(coded_noisy_cpu, coded_quiet_cpu), _colour_noise(coded_noisy, coded_quiet)])
		check(absf(kept - 1.0) < 0.35, "the screen shader keeps as much grain under the fast codec as the exact one (%.2f of it)" % kept)
	_effect.enabled = false
	_screen.visible = false

	# the fields of an interlaced camera: of a picture that moves, the odd lines are those of the frame before (the exact effect needs that frame from a host, one picture has none)
	if _compositing:
		var interlaced := only.duplicate()
		interlaced.merge({"camera": 1, "camera_noise": 0, "camera_reduction": 0, "camera_sharpen": 0, "camera_smear": 0, "camera_response": 0, "camera_low_light": 0, "camera_frame_rate": 0, "camera_fields": 2})
		_look.overrides = interlaced.duplicate()
		var still := await _draw_either()
		check(_difference(still, plain) < 1.0, "a still picture has no fields to tell apart (%.2f)" % _difference(still, plain))
		var woven := await _moving(8)
		woven.save_png(_out + "woven.png")
		var shift := _edge(woven, 100) - _edge(woven, 101)
		print("%-20s moving 8 pixels a frame: the even lines are %d pixels ahead of the odd ones" % ["camera_woven", shift])
		check(absi(shift - 8) <= 1, "woven: the odd lines are a frame old")
		interlaced["camera_fields"] = 3
		_look.overrides = interlaced
		var blended := await _moving(8)
		blended.save_png(_out + "blended.png")
		check(absi(_edge(blended, 100) - _edge(blended, 101)) <= 1 and _difference(blended, woven) > 0.5, "blended: the lines are mixed")
		_effect.enabled = false
	else:
		await _screen_fields(only)
		await _screen_slow(only)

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
	for part in [["colour_down", {"chroma_delay_vertical": 8, "chroma_vert_blend": 1}], ["one_line_comb", {"chroma_demodulation": 2}], ["two_line_comb", {"chroma_demodulation": 3}], ["two_d", {"chroma_demodulation": 4}], ["two_d_adaptive", {"chroma_demodulation": 5}]]:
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
	# the parts of the signal that move or spoil rows, each alone on the chart. What it does is the difference from the same picture without it: measured on the exact picture and on the drawn one (noise cannot be matched
	# pixel for pixel, so its strength is what is compared; the head switch is not random: its rows too)
	for part in [["head_switch", {"head_switching": 1, "head_switching_height": 12, "head_switching_offset": 3, "head_switching_horizontal_shift": 72, "head_switching_mid_line": 1}],
			["edge_wave", {"vhs": 1, "vhs_tape_speed": 0, "vhs_chroma_loss": 0, "vhs_sharpen": 0, "vhs_edge_wave": 1, "vhs_edge_wave_intensity": 4}],
			["tracking_noise", {"tracking_noise": 1, "tracking_noise_height": 40}], ["tracking_wave", {"tracking_noise": 1, "tracking_noise_height": 40, "tracking_noise_snow_intensity": 0, "tracking_noise_noise_intensity": 0}],
			["tracking_grain", {"tracking_noise": 1, "tracking_noise_height": 40, "tracking_noise_snow_intensity": 0, "tracking_noise_wave_intensity": 0}],
			["tracking_snow", {"tracking_noise": 1, "tracking_noise_height": 40, "tracking_noise_snow_intensity": 0.3, "tracking_noise_noise_intensity": 0, "tracking_noise_wave_intensity": 0}],
			["snow_light", {"snow": 0.3}], ["snow", {"snow": 2.0}], ["snow_heavy", {"snow": 8.0}], ["snow_rows", {"snow": 2.0, "snow_anisotropy": 1.0}], ["snow_flat", {"snow": 2.0, "snow_anisotropy": 0.0}]]:
		var calm := {"use_field": 3, "composite_noise": 0, "luma_noise": 0, "chroma_noise": 0, "chroma_phase_noise": 0, "snow": 0, "head_switching": 0, "tracking_noise": 0, "vhs": 0, "vcr_deck": 0}
		_look.overrides = calm.duplicate()
		var calm_exact := _look.process_image(plain, _look.frame)
		var calm_drawn := await _draw_either()
		var spoiled := calm.duplicate()
		spoiled.merge(part[1], true)
		_look.overrides = spoiled
		var exact := _look.process_image(plain, _look.frame)
		var drawn_part := await _draw_either()
		exact.save_png(_out + part[0] + "_cpu.png")
		drawn_part.save_png(_out + part[0] + "_gpu.png")
		var strength := _difference(exact, calm_exact)
		var drawn_strength := _difference(drawn_part, calm_drawn)
		print("%-20s what it does to the picture: exact %5.2f, drawn %5.2f" % [part[0], strength, drawn_strength])
		if _compositing and strength > 0.3:
			check(drawn_strength / strength > 0.6 and drawn_strength / strength < 1.4, "%s: as strong as the exact one (%.2f against %.2f)" % [part[0], drawn_strength, strength])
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
	var sets: Array = range(256)
	if OS.get_cmdline_user_args().has("quick"):
		# a weak GPU spends minutes compiling all 256: none, all, each stage alone and each one missing
		sets = [0, 255]
		for stage in 8:
			sets += [1 << stage, 255 ^ (1 << stage)]
	for bits in sets:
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
