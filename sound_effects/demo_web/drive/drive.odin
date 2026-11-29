// The sound effects web demo in a real browser, driven with browser_drive: the damage volume slider is dragged with the mouse (press, moves, release) and the volume that the program
// reports to the page (sfx_report.js) is what the drag did. Coordinates are the ones of the demo window (1280 x 720, demo_sfx.odin: the slider is at {10, 100, 350, 22}, the label on its left).
package drive

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:thread"
import browser_drive "../../../browser_drive"
import web_serve "../../../web_serve"

ServeJob :: struct {
	server: ^web_serve.Server,
	stop: bool,
}

WAIT_MS :: 5000
GOLDEN :: "sound_effects/demo_web/golden/dragged.png"
GOLDEN_DIFFERENT_SHARE :: 0.01
SLIDER_Y :: 111.0                // the middle of the damage volume slider
START_X :: 250.0                 // inside its bar (the bar starts after the label, a few dozen pixels from the left)
AFTER_BAR_X :: 600.0             // right of the slider, far enough to reach its end
LEFT_OF_BAR_X :: 2.0

// the volume the program reported in its last frame, after the page was quiet for a moment
volume :: proc(driver: ^browser_drive.Driver) -> f64 {
	browser_drive.DriverWait(driver, 200)
	text, _ := browser_drive.DriverEvaluate(driver, "String(window.sfxDamageVolume)")
	value, _ := strconv.parse_f64(text)
	return value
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
	check(&failures, browser_drive.DriverWaitUntil(driver, "window.sfxDamageVolume !== undefined", WAIT_MS) == .NONE, "the program reports the volume")
	start: f64 = volume(driver)
	check(&failures, start == 0.5, "the damage volume starts at 0.5", fmt.tprint(start))

	// the value follows the mouse position on the bar, so the end of a drag decides: past the bar it is the maximum, left of it the minimum
	browser_drive.DriverDrag(driver, START_X, SLIDER_Y, AFTER_BAR_X, SLIDER_Y)
	maximum: f64 = volume(driver)
	check(&failures, maximum == 1, "a drag past the right end of the bar sets the maximum", fmt.tprint(maximum))
	browser_drive.DriverDrag(driver, START_X, SLIDER_Y, LEFT_OF_BAR_X, SLIDER_Y)
	minimum: f64 = volume(driver)
	check(&failures, minimum == 0, "a drag left of the bar sets the minimum", fmt.tprint(minimum))
	// somewhere between: more to the right is more, and the drag does not jump to an end
	browser_drive.DriverDrag(driver, START_X, SLIDER_Y, 150, SLIDER_Y)
	low: f64 = volume(driver)
	browser_drive.DriverDrag(driver, START_X, SLIDER_Y, 300, SLIDER_Y)
	high: f64 = volume(driver)
	check(&failures, low > 0 && low < high && high < 1, "a drag inside the bar sets a value that grows with the end point", fmt.tprintf("150 -> %v, 300 -> %v", low, high))
	// a press outside of the slider does not move it
	browser_drive.DriverDrag(driver, 700, 400, 100, 400)
	after: f64 = volume(driver)
	check(&failures, after == high, "a drag that starts away from the slider leaves the volume alone", fmt.tprint(after))

	// the page with the volume at `high` (the end point of the last drag that hit the slider): the same in every browser within 1% of the pixels, the page draws its own font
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
