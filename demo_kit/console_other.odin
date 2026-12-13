#+build !windows
package demo_kit

// Only Windows gives a program a console window of its own
CloseOwnConsole :: proc() -> (closed: bool) { return }
