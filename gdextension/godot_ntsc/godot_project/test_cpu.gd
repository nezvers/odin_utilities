extends SceneTree
## Headless: the class of the extension and the resource that wraps it.

var failures := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		print("FAIL: ", what)


func _init() -> void:
	check(ClassDB.class_exists(&"NtscProcessor"), "the extension is loaded")
	var look: Resource = load("res://addons/ntsc/ntsc_look.gd").new()
	look.look_path = "res://looks/dirty_vcr.json"
	var processor: Object = look.processor()
	check(processor.has_stage("vcr") and processor.has_stage("crt"), "the look switches its stages on")
	check(look.stage_defines().has("NTSC_TAPE") and look.stage_defines().has("NTSC_CRT"), "and the shaders get them")
	look.use_tape = false
	check(not look.stage_defines().has("NTSC_TAPE") and not look.processor().has_stage("vcr"), "a stage can be switched off")
	look.use_tape = true
	look.overrides = {"vcr_wear": 0.8}
	check(is_equal_approx(look.processor().get_control("vcr_wear"), 0.8), "overrides win over the look")
	check(look.control_list().size() > 150, "every control is listed")

	var image := Image.create(320, 240, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.5, 0.5, 0.5, 0.5))
	var done: Image = look.process_image(image, 3)
	check(done != null and done.get_size() == Vector2i(320, 240), "a picture comes back")
	check(done.get_data() != image.get_data(), "and it is changed")
	check(absf(done.get_pixel(100, 100).a - 0.5) < 0.01, "alpha is kept")
	check(look.process_image(image, 3).get_data() == done.get_data(), "the same frame is the same picture")
	check(look.processor().process(PackedByteArray([1, 2, 3]), 320, 240, 0).is_empty(), "a wrong size is refused")

	var data: Array = look.gpu_data(Vector2i(640, 480), 5)
	check((data[0] as PackedFloat32Array).size() == 100, "100 shader numbers")
	check((data[1] as PackedByteArray).size() == look.tape_rows * 16 * 4, "a row table of four texels a row")

	check(look.compression_data(Vector2i(640, 480), 5).is_empty(), "no codec data without compression")
	look.overrides = {"compression": 1, "compression_block": 1}
	var codec: PackedFloat32Array = look.compression_data(Vector2i(640, 480), 5)
	check(codec.size() >= 64 + 3 * 64 and codec[1] == 8.0, "codec data with it")
	check(look.stage_defines().has("NTSC_COMPRESSION"), "and its stage")
	look.use_compression = false
	check(look.compression_data(Vector2i(640, 480), 5).is_empty(), "which can be switched off")
	look.use_compression = true
	look.overrides = {}

	check(look.capture_data(Vector2i(640, 480), 7).is_empty(), "no capture data without camera and codec")
	look.frames_per_second = 30.0
	look.overrides = {"camera": 1, "camera_frame_rate": 10}
	var capture: PackedFloat32Array = look.capture_data(Vector2i(640, 480), 7)
	check(capture.size() == 20 and capture[7] == 6.0 and capture[19] == 1.0, "a slow camera holds the frame it took")
	check(look.stage_defines().has("NTSC_CAMERA"), "and its stage")
	look.use_camera = false
	check(look.capture_data(Vector2i(640, 480), 7).is_empty(), "which can be switched off")
	look.use_camera = true
	look.overrides = {}

	var start := Time.get_ticks_usec()
	for k in 60:
		look.gpu_data(Vector2i(1280, 720), k)
	print("shader data on the CPU: %.2f ms a frame" % ((Time.get_ticks_usec() - start) / 60000.0))
	print("PASS" if failures == 0 else "FAILED %d" % failures)
	quit(0 if failures == 0 else 1)
