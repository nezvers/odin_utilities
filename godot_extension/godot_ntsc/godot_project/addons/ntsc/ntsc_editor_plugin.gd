@tool
extends EditorPlugin
## The inspector only knows a row by its property name; the effect has a label and a hint for each control.
## A row of `NtscLook` is drawn here instead, so it shows the label and the hint as its tooltip.

var _inspector := NtscControlInspector.new()


func _enter_tree() -> void:
	add_inspector_plugin(_inspector)


func _exit_tree() -> void:
	remove_inspector_plugin(_inspector)


class NtscControlInspector extends EditorInspectorPlugin:
	func _can_handle(object: Object) -> bool:
		return object is NtscLook

	func _parse_property(_object: Object, _type: Variant.Type, name: String, _hint: PropertyHint, _hint_string: String, _usage: int, _wide: bool) -> bool:
		var control: Dictionary = NtscLook._control_of(StringName(name))
		if control.is_empty():
			return false
		add_property_editor(name, NtscControlRow.new(control))
		return true


class NtscControlRow extends EditorProperty:
	var _control: Dictionary
	var _slider: EditorSpinSlider
	var _check: CheckBox
	var _choice: OptionButton
	var _updating := false

	func _init(control: Dictionary) -> void:
		_control = control
		label = control.label if control.label != "" else control.name
		tooltip_text = control.tip   # the inspector overwrites it with its own key, `_make_custom_tooltip` shows ours
		match control.type:
			TYPE_BOOL:
				_check = CheckBox.new()
				_check.toggled.connect(_changed)
				add_child(_check)
				add_focusable(_check)
			TYPE_INT when control.hint == PROPERTY_HINT_ENUM:
				_choice = OptionButton.new()
				_choice.clip_text = true
				for option: String in control.options:
					_choice.add_item(option)
				_choice.item_selected.connect(_changed)
				add_child(_choice)
				add_focusable(_choice)
			_:
				_slider = EditorSpinSlider.new()
				_slider.min_value = control.min
				_slider.max_value = control.max
				_slider.step = 1.0 if control.type == TYPE_INT else 0.001
				_slider.exp_edit = control.log
				_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				_slider.value_changed.connect(_changed)
				add_child(_slider)
				add_focusable(_slider)

	func _ready() -> void:
		# the inspector names the row after the property when it adds it, after `_init`
		label = _control.label if _control.label != "" else _control.name

	func _make_custom_tooltip(_for_text: String) -> Object:
		var tip := Label.new()
		tip.text = _control.tip if _control.tip != "" else label
		tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		tip.custom_minimum_size.x = 320
		return tip

	func _changed(value: Variant) -> void:
		if not _updating:
			emit_changed(get_edited_property(), value)

	func _update_property() -> void:
		var value: Variant = get_edited_object()[get_edited_property()]
		_updating = true
		if _check != null:
			_check.button_pressed = value
		elif _choice != null:
			_choice.select(int(value))
		else:
			_slider.value = float(value)
		_updating = false
