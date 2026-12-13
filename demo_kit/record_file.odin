#+build !js
package demo_kit

// Where a recording comes from and goes to (record.odin): the folder of DEMO_RECORD

import "core:fmt"
import "core:os"
import "core:strings"

DEMO_RECORD :: #config(DEMO_RECORD, "")     // the folder; empty: the environment decides

// A recorder when this run is to be recorded, else nil. Freed by RecorderClose.
@(private)
RecorderOpen :: proc() -> ^Recorder {
    if DEMO_RECORD == "" && os.get_env("DEMO_RECORD", context.temp_allocator) == "" { return nil }
    return new(Recorder)
}

@(private)
RecorderClose :: proc(recorder: ^Recorder) {
    free(recorder)
}

// Writes <folder>/<name>.recorded.odin.txt. Nothing when nobody gave any input: a look at a demo does not replace a recording of it.
@(private)
RecorderSave :: proc(recorder: ^Recorder, ctx: ^Context, name: string) {
    if recorder.inputs == 0 { return }
    folder: string = DEMO_RECORD
    if folder == "" { folder = os.get_env("DEMO_RECORD", context.temp_allocator) }
    events: int
    for record in ctx.events.records[:ctx.events.count] { events += record.total }
    RecorderFinish(recorder, ctx)
    builder: strings.Builder = strings.builder_make()
    defer strings.builder_destroy(&builder)
    fmt.sbprintf(&builder, "// Recorded from the demo %q: %d frames, %d events.%s Paste it over the script of the demo.\n", name, recorder.frames, events, " CUT SHORT, it did not fit." if recorder.full else "")
    RecorderText(recorder, &builder)
    path: string = fmt.tprintf("%s/%s.recorded.odin.txt", folder, name)
    if err := os.write_entire_file(path, builder.buf[:]); err != nil {
        fmt.printfln("[DEMO RECORD] cannot write %s: %v", path, err)
        return
    }
    fmt.printfln("[DEMO RECORD] wrote %s: %d frames, %d steps, %d events", path, recorder.frames, recorder.count, events)
}
