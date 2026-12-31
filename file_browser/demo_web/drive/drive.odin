// The click-through of the file browser web demo in a real browser, driven with browser_drive: open a picture and a sound through the file chooser of the browser, play, save both back (the page
// downloads them), invert the picture and save it again. What the page does is read from the downloads (a save only works when the file was opened) and from the console (no errors).
// The coordinates are the ones of the window pictures of the demo (1280 x 720).
package drive

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:time"
import "core:thread"
import browser_drive "../../../browser_automation"
import web_serve "../../../web_file_server"

PICTURE :: "assets/textures/player_sheet.png"
SOUND :: "assets/sounds/damage_sound.wav"

ServeJob :: struct {
	server: ^web_serve.Server,
	stop: bool,
}

WAIT_MS :: 5000
GOLDEN :: "file_browser/demo_web/golden/inverted.png"
GOLDEN_DIFFERENT_SHARE :: 0.01

// Click and wait until the canvas shows a reaction (it changed and is quiet again): for what only shows on the canvas
clickAndWait :: proc(driver: ^browser_drive.Driver, x, y: f64) -> bool {
	before, _ := browser_drive.DriverPictureHash(driver)
	browser_drive.DriverClick(driver, x, y)
	return browser_drive.DriverWaitChanged(driver, before, 150, WAIT_MS) == .NONE
}

// Wait until the program took the `count`th chosen file (file_browser.js counts them: the chooser opened, the file was read, the program has it), then until the canvas is quiet
waitPicks :: proc(driver: ^browser_drive.Driver, count: int) -> bool {
	ok: bool = browser_drive.DriverWaitUntil(driver, fmt.tprintf("(window.fileBrowserPicksTaken || 0) >= %d", count), WAIT_MS) == .NONE
	// the next request is only taken once the page has settled (a click in the frames after the pick was lost now and then in Firefox)
	return browser_drive.DriverWaitStable(driver, 150, WAIT_MS) == .NONE && ok
}

// Wait until the page saved a file whose entry (`name:bytes`) contains `text`
waitDownload :: proc(driver: ^browser_drive.Driver, text: string) {
	deadline: time.Time = time.time_add(time.now(), WAIT_MS * time.Millisecond)
	for !strings.contains(browser_drive.DriverDownloads(driver), text) && time.diff(time.now(), deadline) > 0 {
		browser_drive.DriverWait(driver, 50)
	}
}

// Exit codes: 0 passed, 1 failed, 3 the browser is not installed
ClickThrough :: proc(directory: string, browser: browser_drive.Browser, screenshots: string, update_golden: bool = false) -> int {
	name: string = browser_drive.BrowserName(browser)
	picture, picture_error := filepath.abs(PICTURE, context.temp_allocator)
	sound, sound_error := filepath.abs(SOUND, context.temp_allocator)
	if picture_error != nil || sound_error != nil || !os.exists(picture) || !os.exists(sound) {
		fmt.eprintln("run it from odin_utilities: the assets are not found")
		return 1
	}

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
		fmt.printfln("%s is not installed: the click-through was not run", name)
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
	shot :: proc(driver: ^browser_drive.Driver, directory: string, name: string, step: string) {
		if len(directory) == 0 { return }
		os.make_directory_all(directory)
		browser_drive.DriverScreenshot(driver, fmt.tprintf("%s/%s_%s.png", directory, name, step))
	}

	// the browser is muted: the audio contexts show that the sound still ran
	check(&failures, browser_drive.DriverTrackAudio(driver) == .NONE, "audio contexts are tracked")
	check(&failures, browser_drive.DriverNavigate(driver, fmt.tprintf("http://127.0.0.1:%d/", server.port)) == .NONE, "the page loads", browser_drive.DriverLastError(driver))
	// the wasm starts after the page: the template says when the first frame ran
	check(&failures, browser_drive.DriverWaitUntil(driver, "window.odinStarted === true") == .NONE, "the page starts")
	check(&failures, browser_drive.DriverWaitForLog(driver, "odin started", 2000) == .NONE, "the page says it started on the console", browser_drive.DriverLog(driver))
	check(&failures, browser_drive.DriverTrackDownloads(driver) == .NONE, "downloads are tracked")
	check(&failures, len(browser_drive.DriverConsoleErrors(driver)) == 0, "the page starts without console errors", browser_drive.DriverConsoleErrors(driver))
	shot(driver, screenshots, name, "1_start")

	// open a picture
	browser_drive.DriverAnswerFileChooser(driver, picture)
	// the first one by the keyboard: a click on an empty place gives the page the focus (Firefox takes the first Tab for the canvas itself), Tab goes to the first button, Enter presses it
	browser_drive.DriverClick(driver, 900, 400)
	// Tab moves the focus ring on and Shift+Tab moves it back: the picture is the same after the way back
	quietHash :: proc(driver: ^browser_drive.Driver) -> u64 {
		browser_drive.DriverWaitStable(driver, 150, WAIT_MS)
		hash, _ := browser_drive.DriverPictureHash(driver)
		return hash
	}
	before_tab: u64 = quietHash(driver)
	browser_drive.DriverPress(driver, "Tab")
	first_button: u64 = quietHash(driver)
	browser_drive.DriverPress(driver, "Tab")
	second_button: u64 = quietHash(driver)
	browser_drive.DriverPress(driver, "Tab", {.SHIFT})
	check(&failures, first_button != before_tab, "Tab moves the focus to the first button")
	check(&failures, second_button != first_button, "the next Tab moves it on")
	check(&failures, quietHash(driver) == first_button, "Shift+Tab moves it back to the first button")
	browser_drive.DriverPress(driver, "Enter")
	check(&failures, waitPicks(driver, 1), "the program takes the picture")
	check(&failures, browser_drive.DriverFileDialogs(driver) == 1, "Open picture opens the file chooser of the browser")
	shot(driver, screenshots, name, "2_picture")

	// open a sound, play it
	browser_drive.DriverAnswerFileChooser(driver, sound)
	browser_drive.DriverClick(driver, 224, 58)
	check(&failures, waitPicks(driver, 2), "the program takes the sound")
	check(&failures, browser_drive.DriverFileDialogs(driver) == 2, "Open sound opens the file chooser of the browser")
	check(&failures, clickAndWait(driver, 274, 96), "Play changes the page (the played counter)")
	shot(driver, screenshots, name, "3_sound")

	audio: string = browser_drive.DriverAudio(driver)
	check(&failures, strings.has_prefix(audio, "running:") && !strings.has_prefix(audio, "running:0.00"), "the sound ran in the muted browser (an audio context that runs and has played)", audio)

	// save both back: the buttons only work when the files were opened
	browser_drive.DriverClick(driver, 312, 58)
	waitDownload(driver, "player_sheet.png:747")
	browser_drive.DriverClick(driver, 446, 58)
	waitDownload(driver, "damage_sound.wav:27328")
	downloads: string = browser_drive.DriverDownloads(driver)
	check(&failures, strings.contains(downloads, "player_sheet.png:747"), "the picture is saved with its 747 bytes", downloads)
	check(&failures, strings.contains(downloads, "damage_sound.wav:27328"), "the sound is saved with its 27328 bytes", downloads)

	// change the picture, save it under its new name
	check(&failures, clickAndWait(driver, 65, 96), "Invert changes the picture")
	browser_drive.DriverClick(driver, 312, 58)
	waitDownload(driver, "player_sheet_inverted.png:")
	downloads = browser_drive.DriverDownloads(driver)
	check(&failures, strings.contains(downloads, "player_sheet_inverted.png:"), "the inverted picture is saved under its new name", downloads)
	// the buttons fade from hover to rest: a picture taken before they are done is another one every run
	browser_drive.DriverWaitStable(driver, 200, WAIT_MS)
	shot(driver, screenshots, name, "4_inverted")

	// the last picture is the same in every browser (the page draws its own font): a stored one catches a page that draws the wrong thing
	if update_golden {
		os.make_directory_all("file_browser/demo_web/golden")
		check(&failures, browser_drive.DriverScreenshot(driver, GOLDEN) == .NONE, "the golden picture is written")
		fmt.printfln("golden picture written: %s (look at it before you commit it)", GOLDEN)
	} else {
		ratio, diff_error := browser_drive.DriverPictureDiff(driver, GOLDEN)
		check(&failures, diff_error == .NONE && ratio <= GOLDEN_DIFFERENT_SHARE, "the page looks like the golden picture", fmt.tprintf("%.4f of the pixels differ (error %v); --update-golden writes a new one when the change is intended", ratio, diff_error))
	}

	check(&failures, len(browser_drive.DriverConsoleErrors(driver)) == 0, "the page ends without console errors", browser_drive.DriverConsoleErrors(driver))
	if failures > 0 {
		fmt.printfln("%s click-through: FAILED, %d checks", name, failures)
		return 1
	}
	fmt.printfln("%s click-through: PASSED (%s)", name, downloads)
	return 0
}
