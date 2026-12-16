@tool
class_name NtscLook
extends Resource
## A look of the NTSC effect and which parts of it to draw. Every way of using the effect (compositor, screen shader, CPU) takes one.
##
## A stage runs when the look has it AND its switch here is on, so one look can be made cheaper without editing it.
##
## The inspector lists every control of the effect under "Controls", a section for each part. It shows the value of the look; what you change goes into `overrides`
## (only that is saved) and the revert arrow takes it out again. The same names work from code: `look.set("controls/vcr/vcr_wear", 0.4)`.

## A preset of ntsc-rs or a look of NTSCRT (JSON). Empty: the defaults of the effect.
@export_file("*.json") var look_path: String = "":
	set(value):
		look_path = value
		_look_values = {}
		_changed()
		notify_property_list_changed()   # the inspector shows the values of the new look
## Control name -> value, applied over the look ("vcr_wear": 0.4). `NtscLook.control_list()` names them all.
@export var overrides: Dictionary = {}:
	set(value):
		overrides = value
		_changed()
## Back to the look as it is: empties `overrides`.
@export_tool_button("Reset controls") var reset_controls: Callable = _reset_controls

@export_group("Stages")
@export var use_signal: bool = true:
	set(value):
		use_signal = value
		_changed()
@export var use_tape: bool = true:
	set(value):
		use_tape = value
		_changed()
## The television: vertical and horizontal hold, flagging, hum bars, tearing.
@export var use_tv: bool = true:
	set(value):
		use_tv = value
		_changed()
## The camera that filmed the picture: exposure, colour, grain, noise reduction, sharpening, a slow frame rate. Drawn by the compositor only (and `process_image`).
@export var use_camera: bool = true:
	set(value):
		use_camera = value
		_changed()
## How the compositor shrinks the picture for the camera and the codec: off, an average of what each pixel covers; on, the sharper filter of the exact effect, which costs more (README).
@export var sharp_capture: bool = false:
	set(value):
		sharp_capture = value
		_changed()
## The video codec: blocks, subsampled colour, lost data. Drawn by the compositor only (and `process_image`).
@export var use_compression: bool = true:
	set(value):
		use_compression = value
		_changed()
@export var use_resolution: bool = true:
	set(value):
		use_resolution = value
		_changed()
@export var use_crt: bool = true:
	set(value):
		use_crt = value
		_changed()
## The light around bright areas of the tube: four more samples a pixel.
@export var use_glow: bool = true:
	set(value):
		use_glow = value
		_changed()

@export_group("Time")
## Noise and tape move; off, `frame` is drawn again and again.
@export var animate: bool = true
@export var frame: int = 0
@export_range(1.0, 60.0) var frames_per_second: float = 29.97
## Rows of the tape table: how finely the damage is placed. 480 is a television picture.
@export_range(60, 960) var tape_rows: int = 480

const CONTROLS_PREFIX := "controls/"


## A picture of `process_image_async`: `await job.done` gives it, `image` holds it afterwards (null when it could not be made).
class Job extends RefCounted:
	signal done(image: Image)
	var image: Image
	var _request := {}
	var _look: Resource   # kept alive until the picture is made

static var _controls: Array = []   # of every control, in the order of the groups: {name, property, type, hint, hint_string, default}
var _look_values := {}             # control name -> the value the look itself gives it
var _processor: Object
var _lock := Mutex.new()
var _dirty := true
# the exact effect has a processor of its own, so that a picture made on a thread does not hold up the frames being drawn
var _exact: Object
var _exact_settings := {}
var _exact_lock := Mutex.new()
var _jobs: Array[Job] = []
var _jobs_lock := Mutex.new()
var _working := false
var _task := -1
var _forget := false


func _changed() -> void:
	_dirty = true
	emit_changed()


## The `NtscProcessor` with this look loaded; nil when the extension is not built.
func processor() -> Object:
	if _processor == null:
		if not ClassDB.class_exists(&"NtscProcessor"):
			push_error("NtscLook: the extension is not loaded (odin run godot_extension/tool/build -- godot_extension/godot_ntsc <project> --release --import)")
			return null
		_processor = ClassDB.instantiate(&"NtscProcessor")
		_dirty = true
	if _dirty:
		_dirty = false
		_apply(_processor, _settings())
		_processor.set_hold(_hold_from, _hold_until)
	return _processor


## What a processor needs to have this look.
func _settings() -> Dictionary:
	var off := PackedStringArray()
	for stage in [["signal", use_signal], ["vcr", use_tape], ["tv", use_tv], ["camera", use_camera], ["compression", use_compression], ["resolution", use_resolution], ["crt", use_crt]]:
		if not stage[1]:
			off.append(stage[0])
	return {"look": look_path, "overrides": overrides.duplicate(), "off": off}


static func _apply(p: Object, settings: Dictionary) -> void:
	p.reset()
	if settings.look != "":
		var text := FileAccess.get_file_as_string(settings.look)
		if p.load_look(text) < 0:
			push_error("NtscLook: cannot read the look %s" % settings.look)
	for control_name in settings.overrides:
		if not p.set_control(str(control_name), float(settings.overrides[control_name])):
			push_error("NtscLook: no control called %s" % control_name)
	for stage in settings.off:
		p.set_stage(stage, false)


## The names of the shader stages that are on, as the #define words of ntsc_core.gdshaderinc.
func stage_defines() -> PackedStringArray:
	var defines := PackedStringArray()
	_lock.lock()
	var p := processor()
	if p != null:
		if p.has_stage("signal"):
			defines.append("NTSC_SIGNAL")
		if p.has_stage("vcr"):
			defines.append("NTSC_TAPE")
		if p.has_stage("tv"):
			defines.append("NTSC_TV")
		if p.has_stage("camera"):
			defines.append("NTSC_CAMERA")
		if p.has_stage("compression"):
			defines.append("NTSC_COMPRESSION")
		if p.has_stage("resolution"):
			defines.append("NTSC_RESOLUTION")
		if p.has_stage("crt"):
			defines.append("NTSC_CRT")
			if use_glow and p.get_control("crt_glow") > 0.0:
				defines.append("NTSC_GLOW")
	_lock.unlock()
	return defines


## Datamosh by hand: the decoder holds from `from_frame` (default: now). The picture of that frame stays as the smear buffer, every frame after it only moves it along with the motion of
## the source (no keyframe cleans it), until `release_datamosh` makes a whole picture arrive again. Needs the compression stage; the compositor draws it (the screen shader has no frame
## history and shows the picture without it). `process_image` shows it too, on the frames given in order.
## `frames` > 0 ends it by itself that many frames after it began (a whole picture arrives at from + frames); 0 holds until `release_datamosh`.
func hold_datamosh(from_frame: int = -1, frames: int = 0) -> void:
	_hold_base = null
	_hold_count += 1
	_hold_from = current_frame() if from_frame < 0 else from_frame
	_hold_until = _hold_from + frames if frames > 0 else 0
	_apply_hold()


## The hold starts from the picture on the screen: waits for the end of the frame being drawn (`RenderingServer.frame_post_draw`), takes the picture of `viewport` (default: the main
## one, with the effect on it) and makes it the smear buffer the way `hold_datamosh` does, so the moshed picture is exactly what the player saw when the event happened.
## `process_image` starts from it too (scaled to the picture it is given), so the exact and the compositor pictures can be compared. Use it with `await`; `frames` as in `hold_datamosh`.
func hold_datamosh_from_screen(viewport: Viewport = null, frames: int = 0) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	await RenderingServer.frame_post_draw
	var shown := viewport if viewport != null else tree.root
	var image := shown.get_texture().get_image()
	if image == null or image.is_empty():
		return
	image.convert(Image.FORMAT_RGBA8)
	hold_datamosh(-1, frames)
	_lock.lock()
	_hold_base = image
	_hold_serial += 1
	_lock.unlock()


## How many holds were begun: a screen that follows the hold starts again when it changes.
func hold_count() -> int:
	return _hold_count


## [serial, the Image] of the picture a hold from the screen started with, [] when it did not. Safe from the render thread.
func hold_base() -> Array:
	_lock.lock()
	var out := [] if _hold_base == null or _hold_from < 0 else [_hold_serial, _hold_base]
	_lock.unlock()
	return out


var _hold_base: Image
var _hold_count := 0
var _exact_base_serial := -1
var _exact_base_size := Vector2i.ZERO
var _hold_serial := 0


## Ends the hold at `at_frame` (default: now): that frame is a whole picture. A frame in the future schedules the release; asking again moves it.
func release_datamosh(at_frame: int = -1) -> void:
	if _hold_from < 0:
		return
	_hold_until = maxi(current_frame() if at_frame < 0 else at_frame, _hold_from + 1)
	_apply_hold()


## Forgets the hold and its release.
func clear_datamosh() -> void:
	_hold_base = null
	_hold_from = -1
	_hold_until = 0
	_apply_hold()


## Whether the decoder is held at `at_frame` (default: now).
func is_datamosh_held(at_frame: int = -1) -> bool:
	var now := current_frame() if at_frame < 0 else at_frame
	return _hold_from >= 0 and now >= _hold_from and (_hold_until <= 0 or now < _hold_until)


var _hold_from := -1
var _hold_until := 0


func _apply_hold() -> void:
	_lock.lock()
	var p := processor()
	if p != null:
		p.set_hold(_hold_from, _hold_until)
	_lock.unlock()


## The frame to draw now.
func current_frame() -> int:
	if not animate:
		return frame
	return frame + int(Time.get_ticks_msec() * 0.001 * frames_per_second)


## [shader parameters (104 floats), row table bytes (4 x rows, RGBA float: tape and television)] for a picture of `size` pixels. Safe from the render thread.
## The first call after a control, the look or the size changed measures the signal filters (about 1 ms); after that it costs next to nothing.
func gpu_data(size: Vector2i, at_frame: int) -> Array:
	_lock.lock()
	var p := processor()
	var out: Array = []
	if p != null:
		var parameters: PackedFloat32Array = p.gpu_parameters(size.x, size.y, at_frame)
		var table: PackedFloat32Array = p.tape_rows(tape_rows, at_frame)
		out = [parameters, table.to_byte_array()]
	_lock.unlock()
	return out


## The data of the capture passes (ntsc_camera.gdshaderinc) for a picture of `size` pixels; empty without camera and compression. Safe from the render thread.
func capture_data(size: Vector2i, at_frame: int) -> PackedFloat32Array:
	_lock.lock()
	var p := processor()
	var out := PackedFloat32Array()
	if p != null:
		out = p.capture_data(size.x, size.y, at_frame, frames_per_second)
	_lock.unlock()
	return out


## The data of the codec's compute passes for a picture of `size` pixels (ntsc_codec.gdshaderinc); empty without compression. Safe from the render thread.
func compression_data(size: Vector2i, at_frame: int) -> PackedFloat32Array:
	_lock.lock()
	var p := processor()
	var out := PackedFloat32Array()
	if p != null:
		out = p.compression_data(size.x, size.y, at_frame, frames_per_second)
	_lock.unlock()
	return out


## The exact effect on the CPU (every stage of the look, also the ones the shaders do not draw). Returns a new RGBA8 image.
## It takes tens of milliseconds and more: `process_image_async` does it on a thread.
## What needs the frames before (keyframes and datamosh, lost blocks, the bitrate buffer, woven fields) works on the images of the calls before: give the frames of a clip in order, at
## `frames_per_second`. `forget_frames` starts a new clip.
func process_image(image: Image, at_frame: int = 0, threads: int = 4) -> Image:
	finish_images()   # the frames before this one, in their order
	var request := _request(image, at_frame, threads)
	return null if request.is_empty() else _make_exact(request)


## `process_image` on a thread of the WorkerThreadPool, the game runs on: `var picture: Image = await look.process_image_async(shot, frame).done`.
## The look and the image are taken as they are now; pictures are made one after the other in the order asked for. Call it from the main thread.
func process_image_async(image: Image, at_frame: int = 0, threads: int = 4) -> Job:
	# a game that quits while a picture is being made would crash: it is waited for when the tree goes
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.root != null and not tree.root.tree_exiting.is_connected(finish_images):
		tree.root.tree_exiting.connect(finish_images)
	var job := Job.new()
	job._request = _request(image, at_frame, threads)
	job._look = self
	_jobs_lock.lock()
	_jobs.append(job)
	var start := not _working
	_working = true
	_jobs_lock.unlock()
	if start:
		finish_images()   # the task that has run out
		_task = WorkerThreadPool.add_task(_work, false, "NTSC process_image")
	return job


## Waits until the pictures asked for with `process_image_async` are made (their `done` follows with the next frame). For leaving a scene or the game.
func finish_images() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


## Forgets the images given to `process_image` and `process_image_async` before: the next one starts a new clip.
func forget_frames() -> void:
	_forget = true


func _request(image: Image, at_frame: int, threads: int) -> Dictionary:
	if _exact == null:
		if not ClassDB.class_exists(&"NtscProcessor"):
			push_error("NtscLook: the extension is not loaded")
			return {}
		_exact = ClassDB.instantiate(&"NtscProcessor")
	var request := {"source": image.duplicate(), "frame": at_frame, "threads": threads, "rate": frames_per_second, "settings": _settings(), "forget": _forget, "hold": [_hold_from, _hold_until], "base": hold_base()}
	_forget = false
	return request


func _make_exact(request: Dictionary) -> Image:
	var source: Image = request.source
	if source.is_compressed():
		source.decompress()
	source.convert(Image.FORMAT_RGBA8)
	_exact_lock.lock()
	if request.forget:
		_exact.forget_frames()
	if request.settings != _exact_settings:
		_exact_settings = request.settings
		_apply(_exact, _exact_settings)
	_exact.set_hold(request.hold[0], request.hold[1])
	var base: Array = request.base
	var serial: int = base[0] if not base.is_empty() else -1
	if serial != _exact_base_serial or (serial >= 0 and source.get_size() != _exact_base_size):
		_exact_base_serial = serial
		_exact_base_size = source.get_size()
		if serial < 0:
			_exact.set_hold_base(PackedByteArray(), 0, 0)
		else:
			var picture: Image = (base[1] as Image).duplicate()
			picture.resize(source.get_width(), source.get_height(), Image.INTERPOLATE_BILINEAR)
			_exact.set_hold_base(picture.get_data(), picture.get_width(), picture.get_height())
	_exact.set_threads(request.threads)
	var bytes: PackedByteArray = _exact.process(source.get_data(), source.get_width(), source.get_height(), request.frame, request.rate)
	_exact_lock.unlock()
	if bytes.is_empty():
		return null
	return Image.create_from_data(source.get_width(), source.get_height(), false, Image.FORMAT_RGBA8, bytes)


# on the thread: until there is nothing left to make
func _work() -> void:
	while true:
		_jobs_lock.lock()
		var job: Job = _jobs.pop_front()
		if job == null:
			_working = false
		_jobs_lock.unlock()
		if job == null:
			return
		if not job._request.is_empty():
			job.image = _make_exact(job._request)
		_finished.call_deferred(job)


func _finished(job: Job) -> void:
	if not _working:
		finish_images()
	job._look = null
	job._request = {}
	job.done.emit(job.image)


## One line a control: "name|label|group|kind|min|max|default|logarithmic|options" (options of a choice separated by ';').
func control_list() -> PackedStringArray:
	var p := processor()
	return p.control_list() if p != null else PackedStringArray()


func _reset_controls() -> void:
	overrides = {}
	notify_property_list_changed()


static func _control_table() -> Array:
	if not _controls.is_empty() or not ClassDB.class_exists(&"NtscProcessor"):
		return _controls
	var lister: Object = ClassDB.instantiate(&"NtscProcessor")
	var groups := {}   # group -> its controls, so a section of the inspector is in one piece
	for line: String in lister.control_list():
		var part := line.split("|")
		var group := part[2] if part[2] != "" else "general"
		var control := {"name": part[0], "property": CONTROLS_PREFIX + group + "/" + part[0], "type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": "", "default": part[6].to_float(), "label": part[1], "min": part[4].to_float(), "max": part[5].to_float(), "log": part[7] == "1", "options": part[8].split(";") if part[8] != "" else PackedStringArray(), "tip": part[9] if part.size() > 9 else ""}
		match part[3]:
			"bool":
				control.type = TYPE_BOOL
				control.hint = PROPERTY_HINT_NONE
			"choice":
				control.type = TYPE_INT
				control.hint = PROPERTY_HINT_ENUM
				control.hint_string = part[8].replace(",", " /").replace(";", ",")
			"int":
				control.type = TYPE_INT
				control.hint_string = "%d,%d,1" % [part[4].to_float(), part[5].to_float()]
			_:
				control.hint_string = "%s,%s,0.001%s" % [part[4], part[5], ",exp" if part[7] == "1" else ""]
		if not groups.has(group):
			groups[group] = []
		groups[group].append(control)
	for group in groups:
		_controls.append_array(groups[group])
	return _controls


## The value the look gives a control (not what `overrides` or the stage switches make of it).
func _look_value(control_name: String) -> float:
	if _look_values.is_empty():
		var reader: Object = ClassDB.instantiate(&"NtscProcessor")
		if look_path != "":
			reader.load_look(FileAccess.get_file_as_string(look_path))
		for control in _control_table():
			_look_values[control.name] = reader.get_control(control.name)
	return _look_values.get(control_name, 0.0)


static func _as_type(value: float, type: int) -> Variant:
	if type == TYPE_BOOL:
		return value >= 0.5
	return roundi(value) if type == TYPE_INT else value


## The control of an inspector property, empty when it is none.
static func _control_of(property: StringName) -> Dictionary:
	if not str(property).begins_with(CONTROLS_PREFIX):
		return {}
	for control in _control_table():
		if control.property == str(property):
			return control
	return {}


func _get_property_list() -> Array[Dictionary]:
	var list: Array[Dictionary] = []
	for control in _control_table():
		# shown, not saved: `overrides` holds what was changed
		list.append({"name": control.property, "type": control.type, "hint": control.hint, "hint_string": control.hint_string, "usage": PROPERTY_USAGE_EDITOR})
	return list


func _get(property: StringName) -> Variant:
	var control := _control_of(property)
	if control.is_empty():
		return null
	return _as_type(float(overrides.get(control.name, _look_value(control.name))), control.type)


func _set(property: StringName, value: Variant) -> bool:
	var control := _control_of(property)
	if control.is_empty():
		return false
	var changed := overrides.duplicate()
	if is_equal_approx(float(value), _look_value(control.name)):
		changed.erase(control.name)   # what the revert arrow does
	else:
		changed[control.name] = float(value)
	overrides = changed
	return true


func _property_can_revert(property: StringName) -> bool:
	return not _control_of(property).is_empty()


func _property_get_revert(property: StringName) -> Variant:
	var control := _control_of(property)
	return null if control.is_empty() else _as_type(_look_value(control.name), control.type)
