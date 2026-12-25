// Web build of the karl2d demo. Run from the web_build directory:
//   odin run demo_karl2d/build_web -- [--check | --update-golden] [--browser chrome|edge|firefox] -o:size
// `--check` (exit code 3 when no browser is installed) then loads the page in a headless Chrome or Edge and reports what it writes to its console as an error. Everything else after `--` goes to `odin build`. The result is in demo_karl2d/game/bin/web, serve that folder.
package main

import "core:fmt"
import "core:os"
import browser_drive "../../../browser_automation"
import web_build "../.."

// The demo draws four textures, a font and a text: a page that started and drew nothing (a resource that did not load) has one color
DRAWN_COLORS :: 16
GOLDEN :: "demo_karl2d/golden/page.png"

main :: proc() {
	check, update_golden: bool
	browser: Maybe(browser_drive.Browser)
	odin_arguments: [dynamic]string
	arguments: []string = os.args[1:]
	for i := 0; i < len(arguments); i += 1 {
		argument: string = arguments[i]
		switch argument {
		case "--browser":
			// the browser --check uses (the first installed one by default)
			i += 1
			if i >= len(arguments) { fmt.eprintln("--browser needs chrome, edge or firefox"); os.exit(2) }
			switch arguments[i] {
			case "chrome": browser = .CHROME
			case "edge": browser = .EDGE
			case "firefox": browser = .FIREFOX
			case: fmt.eprintln("--browser needs chrome, edge or firefox"); os.exit(2)
			}
		case "--check": check = true
		case "--update-golden": update_golden, check = true, true // writes the stored picture --check compares with
		case: append(&odin_arguments, argument)
		}
	}
	config: web_build.WebBuildConfig = {
		source_directory = "demo_karl2d/game",
		title = "web_build demo",
		// karl2d plays audio through JavaScript on the web
		copy_files = {"../karl2d/audio_backend_web_audio.js", "../karl2d/audio_backend_web_audio_processor.js"},
		scripts = {"audio_backend_web_audio.js"},
		imports_js = "karl2dAudioJsImports",
		start_js = "setKarl2dAudioWasmMemory(exports.memory);",
		odin_arguments = odin_arguments[:],
	}
	if !web_build.WebBuild(config) {
		os.exit(1)
	}
	fmt.printfln("Done: %s. Serve that folder, for example `python -m http.server` inside of it.", web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory)
	if check {
		result: web_build.WebBuildCheckResult = web_build.WebBuildCheck(config, browser, min_colors = DRAWN_COLORS, golden = GOLDEN, update_golden = update_golden)
		fmt.printfln("page check: %v %s", result.status, result.message)
		if result.status == .NO_BROWSER { os.exit(3) }
		if result.status == .FAILED || result.status == .NOT_RUN { os.exit(1) }
	}
}
