// The content script of the extension on a mock page, in a real browser: the page is served from this machine (127.0.0.1) and the extension is a copy of the chromium build: its
// manifest matches http://127.0.0.1/ and its content script tells the background the youtube.com address of the mock one (the real name cannot be used: youtube.com is HSTS preloaded, a
// browser takes http:// to it to https:// and a mock server has no certificate). The Odin background really answers the content script (it parses the address), so this tests the whole
// path: address -> background -> buttons in the page -> click -> background -> label.
package content_drive

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import browser_drive "../../../browser_drive"
import web_serve "../../../web_serve"
import "core:sync"
import "core:thread"

SHORT_ID :: "abcdefghijk"
PAGE :: `<!doctype html><title>mock short</title><link rel="icon" href="data:,"><body style="font-family:sans-serif"><p>A mock short, there is no player on this page.</p></body>`

ServeJob :: struct {
	server: ^web_serve.Server,
	stop: bool,
}

// `folder` is the unpacked chromium build. Exit codes: 0 passed, 1 failed, 3 the browser is not installed
ContentCheck :: proc(folder: string, browser: browser_drive.Browser) -> int {
	browser_name: string = browser_drive.BrowserName(browser)
	temp, _ := os.temp_directory(context.temp_allocator)
	work: string = fmt.tprintf("%s/odin_utilities_content_drive", temp)
	os.remove_all(work)
	defer os.remove_all(work)
	site: string = fmt.tprintf("%s/site", work)
	copy_folder: string = fmt.tprintf("%s/extension", work)
	if os.make_directory_all(fmt.tprintf("%s/shorts/%s", site, SHORT_ID)) != nil {
		fmt.eprintln("could not make the folder of the mock page")
		return 1
	}
	if os.write_entire_file(fmt.tprintf("%s/shorts/%s/index.html", site, SHORT_ID), PAGE) != nil { return 1 }

	// the manifest of the copy matches the mock address
	absolute, path_error := filepath.abs(folder, context.temp_allocator)
	if path_error != nil || os.copy_directory_all(copy_folder, absolute) != nil {
		fmt.eprintfln("%s: could not copy the extension", folder)
		return 1
	}
	manifest_path: string = fmt.tprintf("%s/manifest.json", copy_folder)
	manifest, manifest_error := os.read_entire_file(manifest_path, context.temp_allocator)
	if manifest_error != nil { return 1 }
	patched, _ := strings.replace_all(string(manifest), "https://www.youtube.com/", "http://127.0.0.1/", context.temp_allocator)
	if os.write_entire_file(manifest_path, patched) != nil { return 1 }

	server: web_serve.Server
	if !web_serve.ServerInit(&server, {directory = site, port = 0}) {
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

	// the content script of the copy tells the background the real address of the page
	script_path: string = fmt.tprintf("%s/content.js", copy_folder)
	script, script_error := os.read_entire_file(script_path, context.temp_allocator)
	if script_error != nil { return 1 }
	mock_prefix: string = fmt.tprintf("http://127.0.0.1:%d/", server.port)
	needle :: `ask("url:" + href)`
	if !strings.contains(string(script), needle) {
		fmt.eprintln("content.js no longer has ask(\"url:\" + href): update content_drive")
		return 1
	}
	rewritten, _ := strings.replace_all(string(script), needle, fmt.tprintf(`ask("url:" + href.replace(%q, "https://www.youtube.com/"))`, mock_prefix), context.temp_allocator)
	if os.write_entire_file(script_path, rewritten) != nil { return 1 }

	driver: ^browser_drive.Driver = new(browser_drive.Driver)
	defer free(driver)
	#partial switch error := browser_drive.DriverStart(driver, {browser = browser, extension = copy_folder}); error {
	case .NONE:
	case .NO_BROWSER:
		fmt.printfln("%s is not installed: the content script was not checked", browser_name)
		return 3
	case:
		fmt.printfln("%s did not start: %v %s", browser_name, error, browser_drive.DriverLastError(driver))
		return 1
	}
	defer browser_drive.DriverStop(driver)

	failures: int
	check :: proc(failures: ^int, ok: bool, what: string, detail: string = "") {
		if ok { return }
		failures^ += 1
		fmt.printfln("  FAIL %s %s", what, detail)
	}

	url: string = fmt.tprintf("%sshorts/%s/", mock_prefix, SHORT_ID)
	check(&failures, browser_drive.DriverNavigate(driver, url) == .NONE, "the mock page loads", browser_drive.DriverLastError(driver))
	// no place for the buttons on this page: after a few ticks the content script shows its floating bar
	bar: bool = browser_drive.DriverWaitUntil(driver, "!!document.getElementById('odin-floating-bar')", 15000) == .NONE
	check(&failures, bar, "the content script shows its bar on a short")
	if bar {
		text, _ := browser_drive.DriverEvaluate(driver, "document.getElementById('odin-floating-bar').innerText")
		check(&failures, strings.contains(text, "Save") && strings.contains(text, "Download"), "the bar has a Save and a Download button", text)
		// Save goes to the background (the Odin code keeps the list) and the label tells that it did
		browser_drive.DriverEvaluate(driver, "document.querySelector('#odin-floating-bar .odin-save-short button').click()")
		saved: bool = browser_drive.DriverWaitUntil(driver, "document.getElementById('odin-floating-bar').innerText.includes('Saved')", 5000) == .NONE
		after, _ := browser_drive.DriverEvaluate(driver, "document.getElementById('odin-floating-bar').innerText")
		check(&failures, saved, "Save is answered by the background: the label turns to Saved", after)
	}
	errors: string = browser_drive.DriverConsoleErrors(driver)
	check(&failures, len(errors) == 0, "no console errors", errors)

	if failures > 0 {
		fmt.printfln("%s content script: FAILED, %d checks", browser_name, failures)
		return 1
	}
	fmt.printfln("%s content script: PASSED", browser_name)
	return 0
}
