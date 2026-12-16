// What Godot loads: the class `NtscProcessor` (RefCounted) over `Processor`. The CompositorEffect, the screen shader and the resources that use it are GDScript and shaders in
// godot_project/addons/ntsc: they only need numbers from here.
package godot_ntsc

import "core:slice"
import "core:strings"
import ge "../../godot_extension"
import ntsc "../../openfx/example_ntsc"

@(private)
processorOf :: proc(instance: rawptr) -> ^Processor {
    return cast(^Processor)instance
}

@(private)
processor_methods := [?]ge.Method{
    {"load_look", {.STRING}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        return ge.ValueInt(i64(ProcessorLoadLook(processorOf(instance), string(a[0].text))))
    }},
    // forgets the pictures of the calls of `process` before
    {"forget_frames", {}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        HistoryClear(&processorOf(instance).history)
        return {}
    }},
    {"reset", {}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        ProcessorReset(processorOf(instance))
        return {}
    }},
    {"set_control", {.STRING, .FLOAT}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        return ge.ValueBool(ProcessorSet(processorOf(instance), string(a[0].text), a[1].real[0]))
    }},
    {"get_control", {.STRING}, .FLOAT, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        control, found := ControlFind(string(a[0].text))
        return ge.ValueFloat(processorOf(instance).values[control] if found else 0)
    }},
    // the datamosh hold: from frame, until frame (0: it goes on); a first frame below 0 ends it
    {"set_hold", {.INT, .INT}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        ProcessorSetHold(processorOf(instance), int(a[0].number), int(a[1].number))
        return {}
    }},
    // RGBA8 bytes, width, height: the picture of the screen a hold starts from (the exact effect); empty bytes drop it
    {"set_hold_base", {.BYTES, .INT, .INT}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        ProcessorSetHoldBase(processorOf(instance), a[0].text, int(a[1].number), int(a[2].number))
        return {}
    }},
    {"set_stage", {.STRING, .BOOL}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        return ge.ValueBool(ProcessorStageSet(processorOf(instance), string(a[0].text), a[1].number != 0))
    }},
    {"has_stage", {.STRING}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        return ge.ValueBool(ProcessorStageOn(processorOf(instance), string(a[0].text)))
    }},
    // the controls, a line each (ControlLine)
    {"control_list", {}, .PACKED_STRINGS, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        items: []ge.Value = make([]ge.Value, len(ntsc.Control), context.temp_allocator)
        builder: strings.Builder = strings.builder_make(context.temp_allocator)
        for control in ntsc.Control {
            items[int(control)] = ge.ValueText(strings.clone(ControlLine(control, &builder), context.temp_allocator))
        }
        return {kind = .PACKED_STRINGS, items = items}
    }},
    {"set_threads", {.INT}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        ProcessorSetThreads(processorOf(instance), int(a[0].number))
        return {}
    }},
    // RGBA8 bytes of an Image, width, height, frame, source frames a second -> the processed bytes, empty when the size is wrong. The pictures are kept for the frames after them (history.odin).
    {"process", {.BYTES, .INT, .INT, .INT, .FLOAT}, .BYTES, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        pixels: []u8 = slice.clone(a[0].text, context.temp_allocator)
        if !ProcessorProcess(processorOf(instance), pixels, int(a[1].number), int(a[2].number), int(a[3].number), f32(a[4].real[0])) { return {kind = .BYTES} }
        return {kind = .BYTES, text = pixels}
    }},
    {"gpu_parameters", {.INT, .INT, .INT}, .PACKED_FLOAT32S, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        p: []f32 = make([]f32, GPU_PARAMETER_FLOATS, context.temp_allocator)
        ProcessorGpuParameters(processorOf(instance), max(int(a[0].number), 1), max(int(a[1].number), 1), int(a[2].number), p)
        return {kind = .PACKED_FLOAT32S, floats32 = p}
    }},
    // rows, frame -> 16 floats a row (four RGBA texels: three of the tape, one of the television)
    {"tape_rows", {.INT, .INT}, .PACKED_FLOAT32S, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        rows: int = clamp(int(a[0].number), 1, MAX_SIZE)
        table: []f32 = make([]f32, rows * TABLE_ROW_FLOATS, context.temp_allocator)
        ProcessorTapeRows(processorOf(instance), rows, int(a[1].number), table)
        return {kind = .PACKED_FLOAT32S, floats32 = table}
    }},
    // width, height, frame, source frames a second -> the capture picture and the camera, empty without camera and compression
    {"capture_data", {.INT, .INT, .INT, .FLOAT}, .PACKED_FLOAT32S, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        width, height: int = clamp(int(a[0].number), 1, MAX_SIZE), clamp(int(a[1].number), 1, MAX_SIZE)
        data: []f32 = make([]f32, ntsc.CAPTURE_GPU_FLOATS, context.temp_allocator)
        if !ProcessorCapture(processorOf(instance), width, height, int(a[2].number), f32(a[3].real[0]), data) { data = {} }
        return {kind = .PACKED_FLOAT32S, floats32 = data}
    }},
    // width, height, frame, source frames a second (the frames between keyframes) -> the data of the compute passes of the codec, empty without compression
    {"compression_data", {.INT, .INT, .INT, .FLOAT}, .PACKED_FLOAT32S, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
        processor: ^Processor = processorOf(instance)
        width, height: int = clamp(int(a[0].number), 0, MAX_SIZE), clamp(int(a[1].number), 0, MAX_SIZE)
        data: []f32 = make([]f32, ProcessorCompressionFloats(processor, width, height, int(a[2].number), f32(a[3].real[0])), context.temp_allocator)
        if len(data) > 0 { ProcessorCompression(processor, width, height, int(a[2].number), data, f32(a[3].real[0])) }
        return {kind = .PACKED_FLOAT32S, floats32 = data}
    }},
}

@(private)
processor_class: ge.Class = {
    name = "NtscProcessor",
    parent = "RefCounted",
    create = proc() -> rawptr {
        processor: ^Processor = new(Processor)
        ProcessorInit(processor)
        return processor
    },
    destroy = proc(instance: rawptr) {
        ProcessorDestroy(processorOf(instance))
        free(processorOf(instance))
    },
    methods = processor_methods[:],
}

@(private)
classes := [?]^ge.Class{&processor_class}

@(export)
godot_ntsc_entry :: proc "c" (get: ge.GetProcAddress, library: ge.Library, initialization: ^ge.Initialization) -> ge.GdBool {
    return ge.Entry(get, library, initialization, classes[:])
}
