#+build !windows
package main

// Only Windows: elsewhere the window stays where Godot opens it
GodotWindows :: struct { move: bool }

godotWindows :: proc(seen: ^GodotWindows) {}
