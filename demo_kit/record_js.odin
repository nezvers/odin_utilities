#+build js
package demo_kit

// The browser has no files: nothing records itself there (RecorderStart and RecorderFrame work, for a program that keeps the steps itself)

@(private)
RecorderOpen :: proc() -> ^Recorder {
    return nil
}

@(private)
RecorderClose :: proc(recorder: ^Recorder) {}

@(private)
RecorderSave :: proc(recorder: ^Recorder, ctx: ^Context, name: string) {}

Trace :: struct {}

@(private)
tracing :: proc() -> bool { return false }

@(private)
traceOpen :: proc(demo: string) -> ^Trace { return nil }

@(private)
traceFrame :: proc(trace: ^Trace, ctx: ^Context, input: ^Input) {}

@(private)
traceClose :: proc(trace: ^Trace) {}
