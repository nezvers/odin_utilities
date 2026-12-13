// The sound effects web demo in a real browser, driven with browser_drive: the damage volume slider is dragged with the mouse (press, moves, release) and the volume that the program
// reports to the page (sfx_report.js) is what the drag did. Coordinates are the ones of the demo window (1280 x 720, demo_sfx.odin: the slider is at {10, 100, 350, 22}, the label on its left).
package drive

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import browser_drive "../../../browser_automation"
import web_serve "../../../web_file_server"

ServeJob :: struct {
	server: ^web_serve.Server,
	stop: bool,
}

WAIT_MS :: 5000
KEY_GAP_MS :: 150                // the program reads the keys once per frame
FRAME_SETTLE_MS :: 200           // a few frames: the release of a finger must be read before the next one goes down
GOLDEN :: "sound_effects/demo_web/golden/dragged.png"
GOLDEN_DIFFERENT_SHARE :: 0.01
VOLUME_Y :: 111.0                // the middle of the volume slider, the retrigger treshold slider is 30 below it and the pitch increment slider 60
START_X :: 250.0                 // inside its bar (the bar starts after the label, a few dozen pixels from the left)
AFTER_BAR_X :: 600.0             // right of the slider, far enough to reach its end
LEFT_OF_BAR_X :: 2.0
SLIDER_STEP :: 30.0              // the sliders are 30 pixels apart (demo_sfx.odin)

// the three settings the program reported in its last frame (volume, retrigger treshold, pitch increment), after the page was quiet for a moment
settings :: proc(driver: ^browser_drive.Driver) -> [3]f64 {
	browser_drive.DriverWait(driver, 200)
	text, _ := browser_drive.DriverEvaluate(driver, "window.sfxDamage.join(' ')")
	result: [3]f64
	rest: string = text
	for &value in result {
		space: int = strings.index_byte(rest, ' ')
		word: string = rest
		if space >= 0 {
			word = rest[:space]
			rest = rest[space + 1:]
		} else {
			rest = ""
		}
		value, _ = strconv.parse_f64(word)
	}
	return result
}

// Exit codes: 0 passed, 1 failed, 3 the browser is not installed
DragSlider :: proc(directory: string, browser: browser_drive.Browser, update_golden: bool = false) -> int {
	name: string = browser_drive.BrowserName(browser)
	server: web_serve.Server
	if !web_serve.ServerInit(&server, {directory = directory, port = 0}) {
		fmt.eprintln("could not listen on a free port")
		return 1
	}
	defer web_serve.ServerShutdown(&server)
	job: ServeJob = {server = &server}
	runner: ^thread.Thread = thread.create_and_start_with_poly_data(&job, proc(job: ^ServeJob) {
		web_serve.ServerRun(job.server, &job.stop)
	})
	defer {
		sync.atomic_store(&job.stop, true)
		thread.join(runner)
		thread.destroy(runner)
	}

	driver: ^browser_drive.Driver = new(browser_drive.Driver)
	defer free(driver)
	#partial switch error := browser_drive.DriverStart(driver, {browser = browser}); error {
	case .NONE:
	case .NO_BROWSER:
		fmt.printfln("%s is not installed: the drag was not run", name)
		return 3
	case:
		fmt.printfln("%s did not start: %v %s", name, error, browser_drive.DriverLastError(driver))
		return 1
	}
	defer browser_drive.DriverStop(driver)

	failures: int
	check :: proc(failures: ^int, ok: bool, what: string, detail: string = "") {
		if ok { return }
		failures^ += 1
		fmt.printfln("  FAIL %s %s", what, detail)
	}

	check(&failures, browser_drive.DriverNavigate(driver, fmt.tprintf("http://127.0.0.1:%d/", server.port)) == .NONE, "the page loads", browser_drive.DriverLastError(driver))
	check(&failures, browser_drive.DriverWaitUntil(driver, "window.odinStarted === true") == .NONE, "the page starts")
	check(&failures, browser_drive.DriverWaitUntil(driver, "window.sfxDamage !== undefined", WAIT_MS) == .NONE, "the program reports the settings")
	start: [3]f64 = settings(driver)
	check(&failures, start[0] == 0.5 && start[1] == 0.25 && abs(start[2] - 0.01) < 0.0001, "the damage settings start at 0.5, 0.25 and 0.01", fmt.tprint(start))

	// the value follows the mouse position on the bar, so the end of a drag decides: past the bar it is the maximum, left of it the minimum.
	// The sliders are told apart by their rectangle only: a drag on one must leave the other two alone
	names := [3]string{"volume", "retrigger treshold", "pitch increment"}
	maximum := [3]f64{1, 1, 0.2}
	before: [3]f64 = start
	for slider in 0 ..< 3 {
		y: f64 = VOLUME_Y + f64(slider) * SLIDER_STEP
		browser_drive.DriverDrag(driver, START_X, y, AFTER_BAR_X, y)
		now: [3]f64 = settings(driver)
		for other in 0 ..< 3 {
			expected: f64 = maximum[slider] if other == slider else before[other]
			check(&failures, abs(now[other] - expected) < 0.0001, fmt.tprintf("a drag past the end of the %s bar sets its maximum and leaves the %s alone", names[slider], names[other]), fmt.tprintf("%s is %v, expected %v", names[other], now[other], expected))
		}
		before = now
	}
	for slider in 0 ..< 3 {
		y: f64 = VOLUME_Y + f64(slider) * SLIDER_STEP
		browser_drive.DriverDrag(driver, START_X, y, LEFT_OF_BAR_X, y)
		check(&failures, settings(driver)[slider] == 0, fmt.tprintf("a drag left of the %s bar sets its minimum", names[slider]))
	}
	// the same with a finger (Karl2D turns the first touch into the mouse): a touch drag past the end of a bar sets that slider to its maximum and the others stay at the 0 of the loop above
	for slider in 0 ..< 3 {
		y: f64 = VOLUME_Y + f64(slider) * SLIDER_STEP
		browser_drive.DriverTouchDrag(driver, START_X, y, AFTER_BAR_X, y)
		now: [3]f64 = settings(driver)
		for other in 0 ..< 3 {
			expected: f64 = maximum[slider] if other == slider else 0
			check(&failures, abs(now[other] - expected) < 0.0001, fmt.tprintf("a touch drag on the %s slider moves it to its maximum and not the %s one", names[slider], names[other]), fmt.tprintf("%s is %v, expected %v", names[other], now[other], expected))
		}
		browser_drive.DriverTouchDrag(driver, START_X, y, LEFT_OF_BAR_X, y)
		browser_drive.DriverWait(driver, FRAME_SETTLE_MS)
	}
	// the keyboard: a mouse press dropped the focus, so Tab goes to the first widget (the two buttons, then the sliders in the order they are drawn); Right and Left move the focused
	// slider by a twentieth of its range, which stays inside of [minimum, maximum]. All three sliders are at 0 here. Space is left alone: on a button it would play the sound
	key :: proc(driver: ^browser_drive.Driver, name: string, modifiers: bit_set[browser_drive.Modifier] = {}) {
		browser_drive.DriverPress(driver, name, modifiers)
		browser_drive.DriverWait(driver, KEY_GAP_MS)
	}
	near :: proc(now: [3]f64, expected: [3]f64) -> bool {
		for value, i in now { if abs(value - expected[i]) > 0.0001 { return false } }
		return true
	}
	for _ in 0 ..< 3 { key(driver, "Tab") }
	key(driver, "ArrowRight")
	key(driver, "ArrowRight")
	check(&failures, near(settings(driver), {0.1, 0, 0}), "Tab, Tab, Tab and Right twice move the volume slider by 0.1", fmt.tprint(settings(driver)))
	key(driver, "Tab")
	key(driver, "ArrowRight")
	check(&failures, near(settings(driver), {0.1, 0.05, 0}), "the next Tab and Right move the retrigger treshold slider by 0.05", fmt.tprint(settings(driver)))
	key(driver, "Tab")
	for _ in 0 ..< 3 { key(driver, "ArrowRight") }
	check(&failures, near(settings(driver), {0.1, 0.05, 0.03}), "the next Tab and Right three times move the pitch increment slider by 0.03 (a twentieth of 0.2 each)", fmt.tprint(settings(driver)))
	key(driver, "Tab", {.SHIFT})
	key(driver, "ArrowLeft")
	check(&failures, near(settings(driver), {0.1, 0, 0.03}), "Shift+Tab goes back to the retrigger slider and Left takes its 0.05 off", fmt.tprint(settings(driver)))
	key(driver, "Tab", {.SHIFT})
	key(driver, "ArrowLeft")
	key(driver, "ArrowLeft")
	key(driver, "ArrowLeft")
	check(&failures, near(settings(driver), {0, 0, 0.03}), "Shift+Tab to the volume slider and Left three times stop at its minimum", fmt.tprint(settings(driver)))
	// a slider that is dragged with the mouse after the keyboard is not stuck on the focus: the next drag below sets its value from the mouse again
	browser_drive.DriverDrag(driver, START_X, VOLUME_Y + 2 * SLIDER_STEP, LEFT_OF_BAR_X, VOLUME_Y + 2 * SLIDER_STEP)
	check(&failures, settings(driver)[2] == 0, "a mouse drag after the keyboard still moves a slider")

	// somewhere between: more to the right is more, and the drag does not jump to an end (the volume slider)
	browser_drive.DriverDrag(driver, START_X, VOLUME_Y, 150, VOLUME_Y)
	low: f64 = settings(driver)[0]
	browser_drive.DriverDrag(driver, START_X, VOLUME_Y, 300, VOLUME_Y)
	high: f64 = settings(driver)[0]
	check(&failures, low > 0 && low < high && high < 1, "a drag inside the bar sets a value that grows with the end point", fmt.tprintf("150 -> %v, 300 -> %v", low, high))
	// the other two keep a middle value for the picture: the pitch increment one 80% along its bar
	browser_drive.DriverDrag(driver, START_X, VOLUME_Y + SLIDER_STEP, 280, VOLUME_Y + SLIDER_STEP)
	browser_drive.DriverDrag(driver, START_X, VOLUME_Y + 2 * SLIDER_STEP, 200, VOLUME_Y + 2 * SLIDER_STEP)
	// a press outside of the sliders does not move any
	picture: [3]f64 = settings(driver)
	browser_drive.DriverDrag(driver, 700, 400, 100, 400)
	check(&failures, settings(driver) == picture, "a drag that starts away from the sliders leaves the settings alone", fmt.tprint(settings(driver)))

	// the page with the three sliders at the places of the last drags: the same in every browser within 1% of the pixels, the page draws its own font
	browser_drive.DriverWaitStable(driver, 200, WAIT_MS)
	if update_golden {
		os.make_directory_all("sound_effects/demo_web/golden")
		check(&failures, browser_drive.DriverScreenshot(driver, GOLDEN) == .NONE, "the golden picture is written")
		fmt.printfln("golden picture written: %s (look at it before you commit it)", GOLDEN)
	} else {
		ratio, diff_error := browser_drive.DriverPictureDiff(driver, GOLDEN)
		check(&failures, diff_error == .NONE && ratio <= GOLDEN_DIFFERENT_SHARE, "the page looks like the golden picture", fmt.tprintf("%.4f of the pixels differ (error %v); --update-golden writes a new one when the change is intended", ratio, diff_error))
	}

	check(&failures, len(browser_drive.DriverConsoleErrors(driver)) == 0, "the page ends without console errors", browser_drive.DriverConsoleErrors(driver))
	if failures > 0 {
		fmt.printfln("%s slider drag: FAILED, %d checks", name, failures)
		return 1
	}
	fmt.printfln("%s slider drag: PASSED (low %.2f, high %.2f)", name, low, high)
	return 0
}
