extends Node3D
## The demo: a turning 3D scene, shown through the effect in each of the ways the addon offers.
## M way (compositor, screen shader, CPU photo, off) - L next look - 1..8 stages (signal, tape, resolution, crt, glow, tv, compression, camera)
## T television faults and C a video codec added to the look - P save a CPU picture.

const LOOKS := ["clean_crt", "mild_vhs", "medium_vhs", "dirty_vcr", "crt_aperture_mask", "cheap_camcorder", "webcam_glitchy_dataloss", "glitchy_block_video"]
const WAYS := ["compositor (3D only, the text stays sharp)", "screen shader (everything below it)", "CPU, exact (a still of the screen)", "off"]
const STAGES := ["use_signal", "use_tape", "use_resolution", "use_crt", "use_glow", "use_tv", "use_compression", "use_camera"]
const TV_FAULTS := {"tv": 1, "tv_roll": 0.25, "tv_slide": 0.25, "tv_bend": 0.4, "tv_hum": 0.4, "tv_tear": 0.3}
const CODEC := {"compression": 1, "compression_quality": 0.25, "compression_loss": 0.15, "resolution": 1, "resolution_width": 320}

var look := NtscLook.new()
var way := 0
var look_index := 1
var _faults := false
var _codec := false

var _effect := NtscCompositorEffect.new()
var _screen := NtscScreen.new()
var _photo := TextureRect.new()
var _label := Label.new()
var _spinning: Array[Node3D] = []


func _ready() -> void:
	look.look_path = "res://looks/%s.json" % LOOKS[look_index]
	_build_world()
	var below := CanvasLayer.new()
	add_child(below)
	_screen.look = look
	_screen.set_anchors_preset(Control.PRESET_FULL_RECT)
	below.add_child(_screen)
	_photo.set_anchors_preset(Control.PRESET_FULL_RECT)
	_photo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	below.add_child(_photo)
	var above := CanvasLayer.new()
	above.layer = 2
	add_child(above)
	_label.position = Vector2(12, 8)
	_label.add_theme_constant_override("outline_size", 6)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	above.add_child(_label)
	_effect.look = look
	_show_way()


func _build_world() -> void:
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.08, 0.1, 0.16)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.35, 0.35, 0.4)
	var world := WorldEnvironment.new()
	world.environment = environment
	var compositor := Compositor.new()
	compositor.compositor_effects = [_effect]
	world.compositor = compositor
	add_child(world)
	var camera := Camera3D.new()
	camera.position = Vector3(0, 1.6, 5.5)
	camera.rotation_degrees = Vector3(-14, 0, 0)
	add_child(camera)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 35, 0)
	add_child(sun)
	var colors := [Color.RED, Color.GREEN, Color.DODGER_BLUE, Color.GOLD, Color.WHITE]
	for k in colors.size():
		var mesh := MeshInstance3D.new()
		mesh.mesh = BoxMesh.new() if k % 2 == 0 else TorusMesh.new()
		var material := StandardMaterial3D.new()
		material.albedo_color = colors[k]
		mesh.material_override = material
		mesh.position = Vector3((k - 2) * 1.5, 0.0, -absf(k - 2) * 0.6)
		add_child(mesh)
		_spinning.append(mesh)


func _process(delta: float) -> void:
	for k in _spinning.size():
		_spinning[k].rotate(Vector3(0.3, 1.0, 0.1).normalized(), delta * (0.5 + 0.2 * k))
	var text := "M: %s\nL: %s\n" % [WAYS[way], LOOKS[look_index]]
	text += "T: television faults %s   C: video codec %s%s\n" % ["on" if _faults else "off", "on" if _codec else "off", " (camera and codec are not drawn by the screen shader)" if way == 1 else ""]
	for k in STAGES.size():
		text += "%d: %s %s   " % [k + 1, STAGES[k].trim_prefix("use_"), "on" if look.get(STAGES[k]) else "OFF"]
	text += "\nstages in the shader: %s" % " ".join(look.stage_defines()).replace("NTSC_", "").to_lower()
	if way == 0:
		text += "   GPU %.2f ms" % _effect.gpu_milliseconds
	_label.text = text + "\nP: save an exact CPU picture to user://"


func _show_way() -> void:
	_effect.enabled = way == 0
	_screen.visible = way == 1
	_photo.visible = way == 2
	if way == 2:
		_photograph()


## The exact effect on what the 3D scene shows now.
func _photograph() -> void:
	_photo.visible = false
	_label.visible = false
	await RenderingServer.frame_post_draw
	var shot := get_viewport().get_texture().get_image()
	_label.visible = true
	var done: Image = await look.process_image_async(shot, look.current_frame()).done
	if done != null:
		_photo.texture = ImageTexture.create_from_image(done)
	_photo.visible = way == 2


func _exit_tree() -> void:
	look.finish_images()


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	if key.keycode == KEY_M:
		way = (way + 1) % WAYS.size()
		_show_way()
	elif key.keycode == KEY_L:
		look_index = (look_index + 1) % LOOKS.size()
		look.look_path = "res://looks/%s.json" % LOOKS[look_index]
		_show_way()
	elif key.keycode == KEY_T or key.keycode == KEY_C:
		if key.keycode == KEY_T:
			_faults = not _faults
		else:
			_codec = not _codec
		var added := {}
		if _faults:
			added.merge(TV_FAULTS)
		if _codec:
			added.merge(CODEC)
		look.overrides = added
		_show_way()
	elif key.keycode >= KEY_1 and key.keycode <= KEY_8:
		var stage: String = STAGES[key.keycode - KEY_1]
		look.set(stage, not look.get(stage))
		_show_way()
	elif key.keycode == KEY_P:
		var done: Image = await look.process_image_async(get_viewport().get_texture().get_image(), look.current_frame()).done
		if done != null:
			done.save_png("user://ntsc_%d.png" % Time.get_ticks_msec())
