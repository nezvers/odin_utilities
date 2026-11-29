#+build !js
package options

import "core:fmt"
import "core:testing"
import kit "../../../demo_kit"
import shorts ".."

// The page against the real background logic, with simulated clicks and no window
@(test)
test_options_script :: proc(t: ^testing.T) {
	OptionsLoopbackInit(true)
	state: kit.HeadlessState
	backend: kit.Backend
	kit.HeadlessInit(&backend, &state)
	report: kit.Report = kit.TestDemo(demo, &backend)
	for failure in report.failures[:min(report.failed, kit.MAX_FAILURES)] {
		testing.expectf(t, false, "frame %d: %s", failure.frame, failure.message)
	}
	testing.expect(t, report.finished, "the script reached its end")
	testing.expect(t, report.draw_calls > 0, "something was drawn")

	// a page that has no list yet and the first reply: nothing crashes, the empty state is shown. Same test: the page is a global, tests run in threads
	OptionsLoopbackInit(false)
	OptionsOnReply("list\n")
	testing.expect_value(t, page.count, 0)
	OptionsOnReply("list\nbad line\naaaaaaaaaaa\tok\n")
	testing.expect_value(t, page.count, 1)

	// ten saved shorts, two pages: Previous and Next with the keyboard. In this test too (the page is a global)
	OptionsLoopbackInit(false)
	for i in 0 ..< 10 {
		shorts.StoreToggle(&loopback_store, fmt.tprintf("page%07d", i), "a short")
	}
	paging_demo: kit.Demo = demo
	paging_demo.script = paging_script
	paging_backend: kit.Backend
	paging_state: kit.HeadlessState
	kit.HeadlessInit(&paging_backend, &paging_state)
	paging_report: kit.Report = kit.TestDemo(paging_demo, &paging_backend)
	for failure in paging_report.failures[:min(paging_report.failed, kit.MAX_FAILURES)] {
		testing.expectf(t, false, "paging, frame %d: %s", failure.frame, failure.message)
	}
	testing.expect(t, paging_report.finished, "the paging script reached its end")
}

// Three toggles, eight rows of Open and Remove, then Previous and Next: the last widget is Next, so the first Shift+Tab (no focus yet) goes there
@(private = "file")
paging_script: []kit.Step = {
	kit.Wait(3),
	kit.Check(proc(ctx: ^kit.Context) -> bool { return page.count == 10 && page.first_row == 0 }, "ten shorts, the first page"),
	// a click on an empty place drops the focus the earlier script left (the gui state is global), so Shift+Tab starts from the end
	kit.Click({600, 500}),
	kit.KeyDownStep(.LEFT_SHIFT), kit.Tap(.TAB), kit.KeyUpStep(.LEFT_SHIFT),
	kit.Tap(.SPACE),
	kit.Wait(2),
	kit.Check(proc(ctx: ^kit.Context) -> bool { return page.first_row == 8 }, "Shift+Tab goes to Next (the last widget) and Space shows the second page"),
	kit.KeyDownStep(.LEFT_SHIFT), kit.Tap(.TAB), kit.KeyUpStep(.LEFT_SHIFT),
	kit.Tap(.SPACE),
	kit.Wait(2),
	kit.Check(proc(ctx: ^kit.Context) -> bool { return page.first_row == 0 }, "Shift+Tab again goes to Previous and Space shows the first page"),
	// Previous is focused on the first page: Space does nothing more
	kit.Tap(.SPACE),
	kit.Wait(2),
	kit.Check(proc(ctx: ^kit.Context) -> bool { return page.first_row == 0 }, "Previous on the first page stays on it"),
	// Tab goes on to Next: the second page, and a second Space on the last page does not go past the end (rows 9 - 10)
	kit.Tap(.TAB),
	kit.Tap(.SPACE),
	kit.Wait(2),
	kit.Check(proc(ctx: ^kit.Context) -> bool { return page.first_row == 8 }, "Tab goes on to Next, Space shows the second page"),
	kit.Tap(.SPACE),
	kit.Wait(2),
	kit.Check(proc(ctx: ^kit.Context) -> bool { return page.first_row == 8 && page.count == 10 }, "Next on the last page stays on it"),
}
