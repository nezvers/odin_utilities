// Build the web version of the sound effects demo with web_build. Runs from any folder (the paths are relative to odin_utilities, the tool changes there first):
//
//   odin run sound_effects/demo_web/build_web -- [--check] [--drive chrome|edge|firefox] [--no-build] [--update-golden] [odin arguments such as -o:size]
//
// --check loads the page in a headless Chrome or Edge and fails when it writes errors to its console, --drive drags the damage volume slider with the mouse in that browser and reads
// the volume the program reports (exit code 3 when the browser is not installed); the page after the drags is compared with sound_effects/demo_web/golden/dragged.png, --update-golden writes it. The result is in sound_effects/demo_web/game/bin/web.
package main

import "core:fmt"
import "core:os"
import browser_drive "../../../browser_automation"
import web_build "../../../web_build"
import "../drive"

SOURCE :: "sound_effects/demo_web/game"

// The window has buttons, sliders and texts: a page that started and drew nothing has one color
DRAWN_COLORS :: 6

main :: proc() {
	// the paths of this tool are relative to odin_utilities: it works from any folder (`odin run demo_web/build_web` inside the library too)
	_ = os.set_working_directory(#directory + "../../..")
	check, no_build, update_golden: bool
	drive_browser: Maybe(browser_drive.Browser)
	odin_arguments: [dynamic]string
	arguments: []string = os.args[1:]
	for i := 0; i < len(arguments); i += 1 {
		switch arguments[i] {
		case "--check": check = true
		case "--no-build": no_build = true
		case "--update-golden": update_golden = true
		case "--drive":
			i += 1
			if i >= len(arguments) {
				fmt.eprintln("--drive needs chrome, edge or firefox")
				os.exit(1)
			}
			switch arguments[i] {
			case "chrome": drive_browser = .CHROME
			case "edge": drive_browser = .EDGE
			case "firefox": drive_browser = .FIREFOX
			case:
				fmt.eprintln("--drive needs chrome, edge or firefox")
				os.exit(1)
			}
		case: append(&odin_arguments, arguments[i])
		}
	}

	config: web_build.WebBuildConfig = {
		source_directory = SOURCE,
		title = "sound_effects demo",
		copy_files = {"karl2d/audio_backend_web_audio.js", "karl2d/audio_backend_web_audio_processor.js", SOURCE + "/sfx_report.js"},
		scripts = {"audio_backend_web_audio.js", "sfx_report.js"},
		imports_js = "{ ...karl2dAudioJsImports, ...sfxReportJsImports }",
		start_js = "setKarl2dAudioWasmMemory(exports.memory);",
		odin_arguments = odin_arguments[:],
	}
	if !no_build && !web_build.WebBuild(config) { os.exit(1) }
	output: string = web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory
	fmt.printfln("Done: %s", output)
	if browser, drive_it := drive_browser.?; drive_it {
		os.exit(drive.DragSlider(output, browser, update_golden))
	}
	if check {
		result: web_build.WebBuildCheckResult = web_build.WebBuildCheck(config, min_colors = DRAWN_COLORS)
		fmt.printfln("page check: %v %s", result.status, result.message)
		if result.status == .NO_BROWSER { os.exit(3) }
		if result.status == .FAILED || result.status == .NOT_RUN { os.exit(1) }
	}
}
