#+build !js
package demo_common

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import kit "../../../demo_kit"

// Both tests use the state of the demo, which is a global
@(private = "file")
state_lock: sync.Mutex

// Fills what is freed with a byte no text has, so that a text that is drawn after its memory was given back is seen each time, not only when the memory happens to be gone
@(private = "file")
FREED :: 0xDD

@(private = "file")
poisonProc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, location: runtime.Source_Code_Location) -> ([]byte, mem.Allocator_Error) {
    under: ^mem.Allocator = cast(^mem.Allocator)data
    if mode == .Free && old_memory != nil { mem.set(old_memory, FREED, old_size) }
    return under.procedure(under.data, mode, size, alignment, old_memory, old_size, location)
}

@(private = "file")
stale_text: bool
@(private = "file")
bad_format: bool        // a text with a mark of fmt in it: an argument too many or too few

// The headless backend measures and does not look at the letters: this one reads them, as a window does
@(private = "file")
textCheck :: proc(backend: ^kit.Backend, font: kit.Font, text: string, position: kit.Vec2, size: f32, color: kit.Color) {
    if strings.index_byte(text, FREED) >= 0 || strings.index_byte(text, 0) >= 0 { stale_text = true }
    // a format that random keys left unfinished in the source (`format = "%.2"`) is shown as the program would show it
    if strings.contains(text, "%!") && !formatTyped() { bad_format = true }
}

// Every edit frees what was read from the source and reads it again. No label of the frame may still point there when it is drawn.
@(test)
test_no_text_is_drawn_after_its_memory_was_freed :: proc(t: ^testing.T) {
    sync.mutex_lock(&state_lock)
    defer sync.mutex_unlock(&state_lock)
    under: mem.Allocator = context.allocator
    context.allocator = {poisonProc, &under}
    state: kit.HeadlessState
    backend: kit.Backend
    kit.HeadlessInit(&backend, &state)
    backend.draw_text_font = textCheck
    stale_text, bad_format = false, false
    for demo in demos { kit.TestDemo(demo, &backend) }
    testing.expect(t, !stale_text, "a text of the script was drawn after an edit freed it")
    // and what nobody thought of
    keys: kit.KeySet
    for key in kit.Key { if key != .None { keys += {key} } }
    for seed in 0 ..< RANDOM_SEEDS {
        random: kit.Demo = demo_editor
        script: [1]kit.Step = {kit.RandomInput(keys, 1500, look = 40, click = true, seed = u64(RANDOM_SEED + seed))}
        random.script = script[:]
        kit.TestDemo(random, &backend)
    }
    testing.expect(t, !bad_format, "a text was made with a wrong format")
    testing.expect(t, !stale_text, "a text was drawn after an edit freed it")
}

// More of it, split over programs: -define:RANDOM_SEED=100 -define:RANDOM_SEEDS=20
@(private = "file")
RANDOM_SEED :: #config(RANDOM_SEED, 1)
@(private = "file")
RANDOM_SEEDS :: #config(RANDOM_SEEDS, 4)

// Random keys and clicks: nothing may crash, and no frame may have a problem
@(test)
test_random_input_breaks_nothing :: proc(t: ^testing.T) {
    sync.mutex_lock(&state_lock)
    defer sync.mutex_unlock(&state_lock)
    testing.expect(t, kit.RunRandom(demos, RANDOM_SEED, RANDOM_SEEDS, 1500), "random input finds nothing")
}

// The editor with simulated input and its checks, without a window.
@(test)
test_demos_run_their_scripts :: proc(t: ^testing.T) {
    sync.mutex_lock(&state_lock)
    defer sync.mutex_unlock(&state_lock)
    state: kit.HeadlessState
    backend: kit.Backend
    kit.HeadlessInit(&backend, &state)
    for demo in demos {
        report: kit.Report = kit.TestDemo(demo, &backend)
        for failure in report.failures[:min(report.failed, kit.MAX_FAILURES)] {
            testing.expectf(t, false, "%s, frame %d: %s", demo.name, failure.frame, failure.message)
        }
        testing.expectf(t, report.finished, "%s: the script did not reach its end", demo.name)
        testing.expectf(t, report.draw_calls > 0, "%s: nothing was drawn", demo.name)
    }
}
