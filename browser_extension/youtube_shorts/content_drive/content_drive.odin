// The content script of the extension on a mock page, in a real browser: the page is served from this machine (127.0.0.1) and the extension is a copy of the chromium build: its
// manifest matches http://127.0.0.1/ and its content script tells the background the youtube.com address of the mock one (the real name cannot be used: youtube.com is HSTS preloaded, a
// browser takes http:// to it to https:// and a mock server has no certificate). The Odin background really answers the content script (it parses the address), so this tests the whole
// path: address -> background -> buttons in the page -> click -> background -> label.
package content_drive

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import browser_drive "../../../browser_automation"
import web_serve "../../../web_file_server"
import "core:sync"
import "core:thread"

SHORT_ID :: "abcdefghijk"       // a short with no place for the buttons: the floating bar
COLUMN_ID :: "abcdefghijl"      // a short with the action column of YouTube's player
PAGE :: `<!doctype html><title>mock short</title><link rel="icon" href="data:,"><body style="font-family:sans-serif"><p>A mock short, there is no player on this page.</p></body>`

COLUMN_PAGE :: `<!doctype html><title>mock short with a column</title><link rel="icon" href="data:,"><body><reel-action-bar-view-model style="display:block;width:80px;height:300px"></reel-action-bar-view-model></body>`
WATCH_PAGE :: `<!doctype html><title>mock watch page</title><link rel="icon" href="data:,"><body><ytd-watch-metadata><div id="top-level-buttons-computed" style="height:40px;width:400px"></div></ytd-watch-metadata></body>`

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
	if (!os.exists(fmt.tprintf("%s/shorts/%s", site, SHORT_ID)) && os.make_directory_all(fmt.tprintf("%s/shorts/%s", site, SHORT_ID)) != nil) {
		fmt.eprintln("could not make the folder of the mock page")
		return 1
	}
	if os.write_entire_file(fmt.tprintf("%s/shorts/%s/index.html", site, SHORT_ID), PAGE) != nil { return 1 }
	if (!os.exists(fmt.tprintf("%s/shorts/%s", site, COLUMN_ID)) && os.make_directory_all(fmt.tprintf("%s/shorts/%s", site, COLUMN_ID)) != nil) || (!os.exists(fmt.tprintf("%s/watch", site)) && os.make_directory_all(fmt.tprintf("%s/watch", site)) != nil) { return 1 }
	if os.write_entire_file(fmt.tprintf("%s/shorts/%s/index.html", site, COLUMN_ID), COLUMN_PAGE) != nil { return 1 }
	if os.write_entire_file(fmt.tprintf("%s/watch/index.html", site), WATCH_PAGE) != nil { return 1 }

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
	rewritten, _ := strings.replace_all(string(script), needle, fmt.tprintf(`ask("url:" + href.replace(%q, "https://www.youtube.com/").replace("/watch/", "/watch?v=%s"))`, mock_prefix, SHORT_ID), context.temp_allocator)
	// a redirect would load the real youtube.com: the copy only notes where it would go, in the page (a content script has a world of its own, only the DOM is shared)
	redirect_call :: `location.replace(reply.slice("redirect:".length))`
	if !strings.contains(rewritten, redirect_call) {
		fmt.eprintln("content.js no longer has the redirect call: update content_drive")
		return 1
	}
	rewritten, _ = strings.replace_all(rewritten, redirect_call, `document.documentElement.dataset.redirectedTo = reply.slice("redirect:".length)`, context.temp_allocator)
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
	// Download: the native helper is not registered for the id of this copy, so the click opens the panel that says so (and where to read how to install it)
	if bar {
		browser_drive.DriverEvaluate(driver, "document.querySelector('#odin-floating-bar .odin-download-short button').click()")
		panel: bool = browser_drive.DriverWaitUntil(driver, "!!document.getElementById('odin-download-panel')", 5000) == .NONE
		panel_text, _ := browser_drive.DriverEvaluate(driver, "(document.getElementById('odin-download-panel') || {innerText: ''}).innerText")
		check(&failures, panel && strings.contains(panel_text, "download helper is not installed") && strings.contains(panel_text, "How to install it"), "Download without the native helper opens the panel that says so", panel_text)
	}

	redirected, _ := browser_drive.DriverEvaluate(driver, "String(document.documentElement.dataset.redirectedTo)")
	check(&failures, redirected == "undefined", "a short is not redirected while the setting is off", redirected)

	// the places of YouTube's own markup: the action column of a short and the row under a video (the mock has the elements the content script looks for, nothing else of YouTube)
	check(&failures, browser_drive.DriverNavigate(driver, fmt.tprintf("%sshorts/%s/", mock_prefix, COLUMN_ID)) == .NONE, "the mock short with a column loads", browser_drive.DriverLastError(driver))
	in_column: bool = browser_drive.DriverWaitUntil(driver, "!!document.querySelector('reel-action-bar-view-model .odin-save-short')", 10000) == .NONE
	floating, _ := browser_drive.DriverEvaluate(driver, "String(!!document.getElementById('odin-floating-bar'))")
	check(&failures, in_column && floating == "false", "on a short with the action column the buttons go into it, not into the floating bar")
	check(&failures, browser_drive.DriverNavigate(driver, fmt.tprintf("%swatch/", mock_prefix)) == .NONE, "the mock watch page loads", browser_drive.DriverLastError(driver))
	in_row: bool = browser_drive.DriverWaitUntil(driver, "!!document.querySelector('#top-level-buttons-computed .odin-save-short') && !!document.querySelector('#top-level-buttons-computed .odin-download-short')", 10000) == .NONE
	check(&failures, in_row, "on a watch page Save and Download go into the row under the video")

	// the setting is changed from a page of the extension (the options page sends the same message), then the short is opened again: the background answers with the watch address
	id: string = strings.clone(browser_drive.DriverExtensionId(driver, "Shorts Helper"), context.temp_allocator)
	check(&failures, len(id) > 0, "the extension has an id")
	if len(id) > 0 {
		check(&failures, browser_drive.DriverNavigate(driver, fmt.tprintf("chrome-extension://%s/options/options.html", id)) == .NONE, "the options page loads", browser_drive.DriverLastError(driver))
		_, set_error := browser_drive.DriverEvaluate(driver, `chrome.runtime.sendMessage("set:redirect=1")`)
		check(&failures, set_error == .NONE, "the background takes the setting", browser_drive.DriverLastError(driver))
		browser_drive.DriverNavigate(driver, url)
		went: bool = browser_drive.DriverWaitUntil(driver, "!!document.documentElement.dataset.redirectedTo", 10000) == .NONE
		target, _ := browser_drive.DriverEvaluate(driver, "String(document.documentElement.dataset.redirectedTo)")
		check(&failures, went && target == fmt.tprintf("https://www.youtube.com/watch?v=%s", SHORT_ID), "with the setting on the short is redirected to its watch address", target)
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

LIVE_WATCH :: "https://www.youtube.com/watch?v=jNQXAC9IVRw"     // the first video on YouTube
LIVE_SHORT :: "https://www.youtube.com/shorts"                    // the Shorts feed opens on some short

// Not part of tool/test: the extension on the real youtube.com (needs the network). Tells where the buttons went: `row` under a video and `column` in a short mean that YouTube's markup
// is still what the content script looks for, `floating` means that it is not (or the page did not draw yet). Exit codes: 0 both places found, 1 not, 3 the browser is not installed.
LiveCheck :: proc(folder: string, browser: browser_drive.Browser) -> int {
	browser_name: string = browser_drive.BrowserName(browser)
	absolute, path_error := filepath.abs(folder, context.temp_allocator)
	if path_error != nil { return 1 }
	driver: ^browser_drive.Driver = new(browser_drive.Driver)
	defer free(driver)
	#partial switch error := browser_drive.DriverStart(driver, {browser = browser, extension = absolute}); error {
	case .NONE:
	case .NO_BROWSER:
		fmt.printfln("%s is not installed", browser_name)
		return 3
	case:
		fmt.printfln("%s did not start: %v %s", browser_name, error, browser_drive.DriverLastError(driver))
		return 1
	}
	defer browser_drive.DriverStop(driver)

	failures, skipped: int
	for page in ([?]struct { url, expected, what: string }{{LIVE_WATCH, "row", "a video"}, {LIVE_SHORT, "column", "a short"}}) {
		if browser_drive.DriverNavigate(driver, page.url) != .NONE {
			fmt.printfln("  FAIL %s did not load: %s", page.what, browser_drive.DriverLastError(driver))
			failures += 1
			continue
		}
		found: bool = browser_drive.DriverWaitUntil(driver, "!!document.querySelector('.odin-save-short') || location.hostname.startsWith('consent.')", 30000) == .NONE
		// in the EU a fresh profile gets the consent page first: nothing of the extension runs there
		host, _ := browser_drive.DriverEvaluate(driver, "location.hostname")
		if host == "consent.youtube.com" {
			// the profile is a throwaway one: "Reject all" (the privacy friendly answer) sends the browser on to the page that was asked for
			browser_drive.DriverEvaluate(driver, "(([...document.querySelectorAll('button')].find(b => /reject all/i.test(b.innerText + ' ' + (b.getAttribute('aria-label') || ''))) || {click() {}}).click())")
			back: bool = browser_drive.DriverWaitUntil(driver, "location.hostname.endsWith('www.youtube.com')", 20000) == .NONE
			if !back {
				fmt.printfln("  skip %s: the cookie consent page could not be answered", page.what)
				skipped += 1
				continue
			}
			found = browser_drive.DriverWaitUntil(driver, "!!document.querySelector('.odin-save-short')", 30000) == .NONE
		}
		slot, _ := browser_drive.DriverEvaluate(driver, "(document.querySelector('.odin-save-short') || {dataset: {slot: 'none'}}).dataset.slot")
		if !found || slot != page.expected {
			fmt.printfln("  FAIL %s: the buttons are in %q, expected %q", page.what, slot, page.expected)
			failures += 1
		} else {
			fmt.printfln("  ok   %s: the buttons are in the %s", page.what, slot)
		}
	}
	if failures > 0 {
		fmt.printfln("%s live youtube.com: FAILED, %d checks", browser_name, failures)
		return 1
	}
	if skipped > 0 {
		fmt.printfln("%s live youtube.com: %d page(s) not checked (consent page)", browser_name, skipped)
		return 3
	}
	fmt.printfln("%s live youtube.com: PASSED", browser_name)
	return 0
}
