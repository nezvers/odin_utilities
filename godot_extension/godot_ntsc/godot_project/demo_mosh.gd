extends Node3D
## Datamosh by hand: a cube turns and travels across a small scene. When it is on the screen the decoder is held (`hold_datamosh`), so the picture of that moment stays as the smear
## buffer and the moving cube drags it along, until the hold ends and a whole picture comes back. The compositor draws it (Forward+, Mobile); with Compatibility the screen shader does, over the scene's own picture.
## Space: hold now - R: release now - H: hold for HOLD_FRAMES frames at the same spot automatically on or off (on at start).
## Scripted: `odin run godot_extension/tool/window_test -- godot_extension/godot_ntsc/godot_project demo_mosh.tscn -- <out folder>` saves a picture before, during and after the hold and quits.

const FPS := 30.0
const TRIP := 90             # frames for the cube to cross the screen
const HOLD_FRAMES := 50
const TRIGGER_AT := 0.35     # share of the trip where the cube is already on the screen

var look := NtscLook.new()
var _effect := NtscCompositorEffect.new()
var _cube: MeshInstance3D
var _scene := SubViewport.new()      # the 3D scene alone: the picture a hold takes has no text over it
var _label := Label.new()
var _auto := true
var _out := ""
var _shots := {}


func _ready() -> void:
	var arguments := OS.get_cmdline_user_args()
	if arguments.size() > 0:
		if not preload("res://test_display.gd").allowed():
			get_tree().quit(1)
			return
		_out = arguments[0].path_join("")
		DirAccess.make_dir_recursive_absolute(_out)
		get_window().size = Vector2i(640, 480)
	var container := SubViewportContainer.new()
	container.stretch = true
	container.set_anchors_preset(Control.PRESET_FULL_RECT)
	_scene.size = Vector2i(640, 480)
	container.add_child(_scene)
	add_child(container)
	_build_world()
	look.frames_per_second = FPS
	look.animate = _out == ""
	look.overrides = {"ntsc_signal": 0, "use_field": 3, "compression": 1, "compression_quality": 0.9, "compression_keyframes": 0.0}
	_effect.look = look
	var compositor := Compositor.new()
	compositor.compositor_effects = [_effect]
	var world := WorldEnvironment.new()
	world.environment = _environment()
	var layer := CanvasLayer.new()
	add_child(layer)
	if RenderingServer.get_rendering_device() != null:
		world.compositor = compositor
	else:
		# Compatibility has no compositor: the screen shader draws the scene's picture (and the hold of it)
		var screen := NtscScreen.new()
		screen.look = look
		screen.source = _scene.get_texture()
		screen.set_anchors_preset(Control.PRESET_FULL_RECT)
		layer.add_child(screen)
	_scene.add_child(world)
	_label.position = Vector2(8, 8)
	layer.add_child(_label)


func _environment() -> Environment:
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.45, 0.6, 0.75)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.5, 0.5, 0.55)
	environment.ambient_light_energy = 0.6
	return environment


# A checker of two colours: flat colours give a motion search nothing to follow, so the smear needs texture
func _checker(a: Color, b: Color, cells: int) -> ImageTexture:
	var image := Image.create(cells * 16, cells * 16, false, Image.FORMAT_RGB8)
	for y in image.get_height():
		for x in image.get_width():
			image.set_pixel(x, y, a if (x / 16 + y / 16) % 2 == 0 else b)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)


func _shape(mesh: Mesh, color: Color, at: Vector3, texture: Texture2D = null) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.albedo_texture = texture
	instance.material_override = material
	instance.position = at
	_scene.add_child(instance)
	return instance


func _build_world() -> void:
	var camera := Camera3D.new()
	camera.position = Vector3(0, 1.6, 6)
	camera.rotation_degrees = Vector3(-12, 0, 0)
	_scene.add_child(camera)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -30, 0)
	_scene.add_child(sun)
	var floor_mesh := PlaneMesh.new()
	floor_mesh.size = Vector2(30, 30)
	var ground := _shape(floor_mesh, Color.WHITE, Vector3(0, -0.5, 0), _checker(Color(0.3, 0.55, 0.3), Color(0.55, 0.75, 0.45), 8))
	(ground.material_override as StandardMaterial3D).uv1_scale = Vector3(15, 15, 1)
	var sphere := SphereMesh.new()
	sphere.radius = 0.7
	sphere.height = 1.4
	_shape(sphere, Color.WHITE, Vector3(-2.2, 0.2, -1.5), _checker(Color(0.85, 0.25, 0.2), Color(0.95, 0.8, 0.7), 4))
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = 0.5
	cylinder.bottom_radius = 0.5
	cylinder.height = 1.8
	_shape(cylinder, Color.WHITE, Vector3(2.4, 0.4, -2.0), _checker(Color(0.9, 0.8, 0.25), Color(0.3, 0.3, 0.3), 4))
	var cone := CylinderMesh.new()
	cone.top_radius = 0.0
	cone.bottom_radius = 0.8
	cone.height = 1.6
	_shape(cone, Color(0.4, 0.3, 0.8), Vector3(0.2, 0.3, -3.5))
	var box := BoxMesh.new()
	box.size = Vector3(1.6, 1.6, 1.6)
	_cube = _shape(box, Color.WHITE, Vector3(-4, 0.5, 0), _checker(Color(0.95, 0.95, 0.95), Color(0.15, 0.2, 0.7), 2))


# The cube's place at `frame`: across the screen and back again, turning
func _place(frame: int) -> void:
	var turn := fmod(float(frame), TRIP) / TRIP
	_cube.position.x = lerpf(-4.2, 4.2, turn)
	_cube.rotation = Vector3(frame * 0.09, frame * 0.14, frame * 0.05)


func _process(_delta: float) -> void:
	var frame := look.current_frame()
	_place(frame)
	var trip := frame % TRIP
	if _auto and trip == int(TRIP * TRIGGER_AT) and not look.is_datamosh_held(frame):
		look.hold_datamosh_from_screen(_scene, HOLD_FRAMES)
	_label.text = "frame %d  %s\nSpace hold - R release - H auto hold %s" % [frame, "HELD" if look.is_datamosh_held(frame) else "whole", "on" if _auto else "off"]
	if _out != "":
		_script(frame)


func _unhandled_key_input(event: InputEvent) -> void:
	if not event.pressed or event.echo:
		return
	match event.keycode:
		KEY_SPACE:
			look.hold_datamosh_from_screen(_scene)
		KEY_R:
			look.release_datamosh()
		KEY_H:
			_auto = not _auto


# A scripted run steps the frames itself: a picture on the trigger, in the middle of the hold and after it
func _script(frame: int) -> void:
	var step := look.frame + 1
	var trigger := int(TRIP * TRIGGER_AT)
	var shots := {trigger - 1: "before", trigger + 20: "held_20", trigger + HOLD_FRAMES - 1: "held_end", trigger + HOLD_FRAMES + 3: "after"}
	if shots.has(frame) and not _shots.has(frame):
		_shots[frame] = true
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(_out + shots[frame] + ".png")
		print("saved ", shots[frame])
	look.frame = step
	if frame > trigger + HOLD_FRAMES + 4:
		print("PASS" if _shots.size() == 4 else "FAIL: pictures %d" % _shots.size())
		get_tree().quit(0 if _shots.size() == 4 else 1)
