// Build the check that runs the float hashes of peer_to_peer/float_check and det_math in a browser (wasm), and serve it. Runs from any folder (the paths are relative to odin_utilities, the tool changes there first):
//
//   odin run peer_to_peer/float_check/web_check/build_web -- [--open] [--port N]
//   odin run peer_to_peer/float_check/web_check/build_web -- --headless     build, serve, load the page in every installed browser (Chrome, Edge, Firefox) with browser_drive, print each verdict; exit code 0 passed, 1 failed, 3 no browser found
//
// The page title is the hashes of the groups; `--headless` compares them with the native ones. `--build-only` stops after the build (the folder is peer_to_peer/float_check/web_check/game/bin/web: serve it and open it in a browser, or read it with
// a headless one: chrome --headless --dump-dom http://127.0.0.1:PORT/).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import browser_drive "../../../../browser_automation"
import det "../../../det_math"
import fc "../../../float_check"
import web_build "../../../../web_build"
import web_serve "../../../../web_file_server"

SOURCE :: "peer_to_peer/float_check/web_check/game"

main :: proc() {
	// the paths of this tool are relative to odin_utilities: it works from any folder (`odin run demo_web/build_web` inside the library too)
	_ = os.set_working_directory(#directory + "../../../..")
	open_browser, build_only, headless: bool
	// 0: a port the system says is free, so two runs at once never meet (the address is printed)
	port: int = 0
	arguments: []string = os.args[1:]
	for i := 0; i < len(arguments); i += 1 {
		switch arguments[i] {
		case "--open": open_browser = true
		case "--build-only": build_only = true
		case "--headless": headless = true
		case "--port":
			i += 1
			value: int
			ok: bool
			if i < len(arguments) { value, ok = strconv.parse_int(arguments[i]) }
			if !ok {
				fmt.eprintln("--port needs a number")
				os.exit(1)
			}
			port = value
		case:
			fmt.eprintln("Usage: odin run peer_to_peer/float_check/web_check/build_web -- [--open] [--build-only] [--headless] [--port N]")
			os.exit(1)
		}
	}
	config: web_build.WebBuildConfig = {
		source_directory = SOURCE,
		title = "float web check",
		copy_files = {"peer_to_peer/float_check/web_check/float_web_check.js"},
		scripts = {"float_web_check.js"},
		imports_js = "floatWebCheckImports",
	}
	if !web_build.WebBuild(config) { os.exit(1) }
	output: string = web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory
	fmt.printfln("Done: %s", output)
	if build_only { return }
	if headless { os.exit(runHeadless(output)) }
	server: web_serve.Server
	if !web_serve.ServerInit(&server, {directory = output, port = port, log = true}) {
		if port != 0 { fmt.eprintfln("Could not listen on port %d, is something else using it?", port) } else { fmt.eprintln("Could not listen on a free port") }
		os.exit(1)
	}
	defer web_serve.ServerShutdown(&server)
	buffer: [64]u8
	url: string = web_serve.ServerUrl(&server, buffer[:])
	fmt.printfln("Serving at %s (Ctrl+C to stop)", url)
	if open_browser { web_serve.ServerOpenBrowser(url) }
	web_serve.ServerRun(&server)
}

ServeJob :: struct {
	server: ^web_serve.Server,
	stop: bool,
}

// Which groups must give the same bits in the browser as natively: the arithmetic groups and the f32 functions that Odin writes itself or that are IEEE exact. `sin`, `cos`, `tan`, `asin`,
// `exp`, `pow`, `mod` and every f64 function call a math library (the browser's own in wasm) and are only shown. The det_math hash (last) must always be the golden one.
mustAgree :: proc(name: string) -> bool {
	if !strings.contains(name, "f32 ") && !strings.contains(name, "f64 ") { return true }
	for suffix in ([?]string{" arithmetic", "(fusable)", "+ fusable", "vector step"}) {
		if strings.contains(name, suffix) { return true }
	}
	// the f32 functions a simulation uses: written in Odin or IEEE exact (the f64 ones went through the browser's math in Chrome: `f64 ln` differed there)
	if strings.has_prefix(name, "f32 ") {
		for suffix in ([?]string{" ln", " atan2", " atan", " sqrt"}) {
			if strings.has_suffix(name, suffix) { return true }
		}
	}
	return false
}

// Serve the build and let every installed browser (Chrome, Edge, Firefox) load it, compare the hashes of the title with the native ones.
// Exit codes: 0 every browser agreed, 1 one differed, 3 no browser is installed.
runHeadless :: proc(output: string) -> int {
	server: web_serve.Server
	if !web_serve.ServerInit(&server, {directory = output, port = 0}) {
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
	native := fc.FloatChecks()

	driver: ^browser_drive.Driver = new(browser_drive.Driver)
	defer free(driver)
	tried, failed: int
	passed: strings.Builder
	strings.builder_init(&passed, context.temp_allocator)
	for browser in ([?]browser_drive.Browser{.CHROME, .EDGE, .FIREFOX}) {
		if len(browser_drive.BrowserFind(browser)) == 0 { continue }
		tried += 1
		name: string = browser_drive.BrowserName(browser)
		if error := browser_drive.DriverStart(driver, {browser = browser}); error != .NONE {
			fmt.printfln("%s did not start: %v %s", name, error, browser_drive.DriverLastError(driver))
			failed += 1
			continue
		}
		browser_drive.DriverNavigate(driver, fmt.tprintf("http://127.0.0.1:%d/", server.port))
		browser_drive.DriverWaitUntil(driver, "document.title.startsWith('FLOAT')", 60000)
		verdict, _ := browser_drive.DriverEvaluate(driver, "document.title")
		browser_drive.DriverStop(driver)
		hashes := strings.fields(verdict, context.temp_allocator)
		bad: int
		if len(hashes) != len(native) + 2 || hashes[0] != "FLOAT" {
			fmt.printfln("%s: no hashes came back (%s)", name, verdict)
			bad += 1
		} else {
			for group, index in native {
				same := hashes[index + 1] == fmt.tprintf("%016x", group.hash)
				must := mustAgree(group.name)
				if !same && must { bad += 1 }
				if !same || must { fmt.printfln("  %-40s %s %s", group.name, "same" if same else "DIFFERENT", "(must agree)" if must else "(a library call)") }
			}
			golden := hashes[len(native) + 1] == fmt.tprintf("%016x", det.DetMathHash())
			fmt.printfln("  %-40s %s (must agree)", "det_math", "same" if golden else "DIFFERENT")
			if !golden { bad += 1 }
		}
		fmt.printfln("%s: %s", name, "float bits agree" if bad == 0 else "FLOAT BITS DIFFER")
		if bad == 0 {
			if strings.builder_len(passed) > 0 { strings.write_string(&passed, ", ") }
			strings.write_string(&passed, name)
		} else {
			failed += 1
		}
	}
	if tried == 0 {
		fmt.println("no Chrome, Edge or Firefox found: the browser check was not run")
		return 3
	}
	if failed > 0 {
		fmt.printfln("FLOAT FAILED in %d of %d browsers (agreed in: %s)", failed, tried, strings.to_string(passed))
		return 1
	}
	fmt.printfln("FLOAT PASS in %s", strings.to_string(passed))
	return 0
}
