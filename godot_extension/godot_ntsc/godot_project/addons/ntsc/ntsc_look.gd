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

static var _controls: Array = []   # of every control, in the order of the groups: {name, property, type, hint, hint_string, default}
var _look_values := {}             # control name -> the value the look itself gives it
var _processor: Object
var _lock := Mutex.new()
var _dirty := true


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
		_processor.reset()
		if look_path != "":
			var text := FileAccess.get_file_as_string(look_path)
			if _processor.load_look(text) < 0:
				push_error("NtscLook: cannot read the look %s" % look_path)
		for control_name in overrides:
			if not _processor.set_control(str(control_name), float(overrides[control_name])):
				push_error("NtscLook: no control called %s" % control_name)
		if not use_signal:
			_processor.set_stage("signal", false)
		if not use_tape:
			_processor.set_stage("vcr", false)
		if not use_tv:
			_processor.set_stage("tv", false)
		if not use_camera:
			_processor.set_stage("camera", false)
		if not use_compression:
			_processor.set_stage("compression", false)
		if not use_resolution:
			_processor.set_stage("resolution", false)
		if not use_crt:
			_processor.set_stage("crt", false)
	return _processor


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


## The frame to draw now.
func current_frame() -> int:
	if not animate:
		return frame
	return frame + int(Time.get_ticks_msec() * 0.001 * frames_per_second)


## [shader parameters (100 floats), row table bytes (4 x rows, RGBA float: tape and television)] for a picture of `size` pixels. Safe from the render thread.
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
## What needs the frames before (keyframes and datamosh, lost blocks, the bitrate buffer, woven fields) works on the images of the calls before: give the frames of a clip in order, at
## `frames_per_second`. `forget_frames` starts a new clip.
func process_image(image: Image, at_frame: int = 0, threads: int = 4) -> Image:
	var source := image.duplicate() as Image
	if source.is_compressed():
		source.decompress()
	source.convert(Image.FORMAT_RGBA8)
	_lock.lock()
	var out: Image = null
	var p := processor()
	if p != null:
		p.set_threads(threads)
		var bytes: PackedByteArray = p.process(source.get_data(), source.get_width(), source.get_height(), at_frame, frames_per_second)
		if not bytes.is_empty():
			out = Image.create_from_data(source.get_width(), source.get_height(), false, Image.FORMAT_RGBA8, bytes)
	_lock.unlock()
	return out


## Forgets the images given to `process_image` before.
func forget_frames() -> void:
	_lock.lock()
	var p := processor()
	if p != null:
		p.forget_frames()
	_lock.unlock()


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
		var control := {"name": part[0], "property": CONTROLS_PREFIX + group + "/" + part[0], "type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": "", "default": part[6].to_float()}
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
