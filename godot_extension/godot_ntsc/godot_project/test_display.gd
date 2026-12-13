extends RefCounted
## The scenes that open a window run only where `godot_extension/tool/window_test` put them (the display chosen for visual testing), without the focus and letting the mouse through.


## False (and says why) when this run may not show a window here.
static func allowed() -> bool:
	var wanted := OS.get_environment("WINDOW_TEST_RECT")
	if wanted == "":
		print("FAIL: run this through godot_extension/tool/window_test (see README), it puts the window on the display for visual testing")
		return false
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_MOUSE_PASSTHROUGH, true)
	if wanted == "any":
		return true
	var parts := wanted.split_floats(",")
	var screen := DisplayServer.window_get_current_screen()
	var here := Rect2i(DisplayServer.screen_get_position(screen), DisplayServer.screen_get_size(screen))
	# Godot may report a display scaled by the scale of the primary one: the same place and shape times one factor is the display asked for
	var factor := here.size.x / parts[3]
	var place := Vector2(here.position) / factor - Vector2(parts[1], parts[2])
	var same := screen == int(parts[0]) and absf(here.size.y / factor - parts[4]) < 4.0 and place.length() < 6.0
	if not same:
		print("FAIL: the window is on screen %d %s, not on the display asked for (screen,x,y,width,height) %s" % [screen, here, wanted])
		return false
	print("window on the display asked for: screen %d %s" % [screen, here])
	return true
