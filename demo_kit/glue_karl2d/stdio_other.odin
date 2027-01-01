#+build !linux:android
package demo_kit_karl2d

// Only an Android program has no console (stdio_android.odin)
@(private)
stdioToLog :: proc() {}

@(private)
stdioFlush :: proc(passed: bool) {}
