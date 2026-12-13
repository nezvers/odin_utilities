#+build !js
package demo_kit

// Where a recording comes from and goes to (record.odin): the folder of DEMO_RECORD, and the file of DEMO_TRACE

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

// A trace (the environment variable DEMO_TRACE names a file) is the input of a run written while it happens, each frame before the demo sees it: a run that dies,
// by a panic or a bad index, has what led there on disk. Only input, no Awaits. The file is left open at the end (`script: []kit.Step = {`, the steps): a Wait and
// the closing brace make a script of it, tool/random adds them.
Trace :: struct {
    recorder: Recorder,
    file: ^os.File,
}

@(private)
tracing :: proc() -> bool {
    return os.get_env("DEMO_TRACE", context.temp_allocator) != ""
}

@(private)
traceOpen :: proc(demo: string) -> ^Trace {
    path: string = os.get_env("DEMO_TRACE", context.temp_allocator)
    if path == "" { return nil }
    file, err := os.open(path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
    if err != nil {
        fmt.printfln("[DEMO TRACE] cannot write %s: %v", path, err)
        return nil
    }
    trace: ^Trace = new(Trace)
    trace.file = file
    RecorderStart(&trace.recorder)
    trace.recorder.input_only = true
    fmt.fprintf(file, "// The input of a random run of the demo %q. Paste it over the script of the demo.\nscript: []kit.Step = {{\n", demo)
    return trace
}

@(private)
traceFrame :: proc(trace: ^Trace, ctx: ^Context, input: ^Input) {
    recorder: ^Recorder = &trace.recorder
    RecorderFrame(recorder, ctx, input)
    if recorder.count == 0 { return }
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for step in recorder.steps[:recorder.count] { recorderStepText(step, &builder) }
    os.write(trace.file, builder.buf[:])
    recorder.count, recorder.text_length = 0, 0       // written: a run of any length fits
}

@(private)
traceClose :: proc(trace: ^Trace) {
    if trace == nil { return }
    os.close(trace.file)
    free(trace)
}
