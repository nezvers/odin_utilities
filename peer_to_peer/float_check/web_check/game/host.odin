#+build js
// Runs the float checks and the det_math hash in the page and hands the bits to the page (float_web_check.js), which shows them as the title for the build_web tool to compare
// with the native ones. A web_build package: init, step, shutdown.
package game

import fc "../.."
import det "../../../det_math"

foreign import web "float_web_check"

@(default_calling_convention = "contextless")
foreign web {
	report :: proc(index: int, count: int, low: u32, high: u32) ---
}

init :: proc() {
	groups := fc.FloatChecks()
	for group, index in groups {
		report(index, len(groups) + 1, u32(group.hash), u32(group.hash >> 32))
	}
	hash := det.DetMathHash()
	report(len(groups), len(groups) + 1, u32(hash), u32(hash >> 32))
}

step :: proc() -> bool {
	return false
}

shutdown :: proc() {}
