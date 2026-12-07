@tool
class_name NtscLook
extends Resource
## A look of the NTSC effect and which parts of it to draw. Every way of using the effect (compositor, screen shader, CPU) takes one.
##
## A stage runs when the look has it AND its switch here is on, so one look can be made cheaper without editing it.

## A preset of ntsc-rs or a look of NTSCRT (JSON). Empty: the defaults of the effect.
@export_file("*.json") var look_path: String = "":
	set(value):
		look_path = value
		_changed()
## Control name -> value, applied over the look ("vcr_wear": 0.4). `NtscLook.control_list()` names them all.
@export var overrides: Dictionary = {}:
	set(value):
		overrides = value
		_changed()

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
			push_error("NtscLook: the extension is not loaded (odin run gdextension/tool/build -- gdextension/godot_ntsc <project> --release --import)")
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
		var scan_shape: float = p.get_control("crt_scan_shape")
		parameters[13] = scan_shape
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
		out = p.compression_data(size.x, size.y, at_frame)
	_lock.unlock()
	return out


## The exact effect on the CPU (every stage of the look, also the ones the shaders do not draw). Returns a new RGBA8 image.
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
		var bytes: PackedByteArray = p.process(source.get_data(), source.get_width(), source.get_height(), at_frame)
		if not bytes.is_empty():
			out = Image.create_from_data(source.get_width(), source.get_height(), false, Image.FORMAT_RGBA8, bytes)
	_lock.unlock()
	return out


## One line a control: "name|label|group|kind|min|max|default".
func control_list() -> PackedStringArray:
	var p := processor()
	return p.control_list() if p != null else PackedStringArray()
