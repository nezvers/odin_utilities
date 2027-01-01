package main

// `odin run compute_shaders/tool/references [-- --update] [--list]`: clones the sources the compute library follows into `references/` of
// odin_utilities (git ignored there). Shallow and sparse: only the folders that hold compute shaders or the design to read, so the big
// repositories (llama.cpp, onnxruntime) cost a few MB. A clone that is there is left alone (`--update` pulls it). What each one is for:
// `compute_shaders/docs/REFERENCES.md`. Safe to run again.

import "core:fmt"
import "core:os"
import "core:strings"
import capture "../../../process_capture"

Reference :: struct {
    name:    string,     // the folder in references/
    url:     string,
    sparse:  []string,   // only these folders (empty: the whole repository)
    purpose: string,
}

REFERENCES :: [?]Reference{
    {"llama.cpp", "https://github.com/ggml-org/llama.cpp.git", {"ggml/src/ggml-vulkan/vulkan-shaders", "ggml/src/ggml-metal"}, "quantized matmul, batch 1 GEMV, flash attention, cooperative matrix (GLSL, MSL), MIT"},
    {"onnxruntime", "https://github.com/microsoft/onnxruntime.git", {"onnxruntime/core/providers/webgpu", "onnxruntime/contrib_ops/webgpu"}, "WGSL matmul, GEMV, subgroup matrix templates, shader and buffer management, MIT"},
    {"VkFFT", "https://github.com/DTolm/VkFFT.git", {}, "the portable FFT generator (Stockham, Bluestein), MIT"},
    {"wgpu_sort", "https://github.com/KeKsBoTer/wgpu_sort.git", {}, "a WGSL radix sort with key and value, BSD-2"},
    {"vello", "https://github.com/linebender/vello.git", {"research/vello_shaders", "vello_gpu_shaders"}, "WGSL reduce and scan kernels that run on any WebGPU, Apache-2.0 or MIT"},
    {"ncnn", "https://github.com/Tencent/ncnn.git", {"src/layer/vulkan/shader"}, "per layer Vulkan kernels: convolution, depthwise, fused activations, BSD-3"},
    {"RTNeural", "https://github.com/jatinchowdhury18/RTNeural.git", {}, "the CPU latency baseline for small real time audio models, BSD-3"},
    {"kompute", "https://github.com/KomputeProject/kompute.git", {"src", "examples", "docs"}, "the smallest buffer, kernel and sequence API of a compute layer, Apache-2.0"},
    {"GPUSorting", "https://github.com/b0nes164/GPUSorting.git", {}, "OneSweep and reduce then scan radix sort with decoupled look back in HLSL, MIT (not bb_segsort, LGPL)"},
    {"webgpu-samples", "https://github.com/webgpu/webgpu-samples.git", {"sample/bitonicSort", "sample/timestampQuery", "sample/visionTransformer", "sample/imageBlur"}, "WGSL compute samples, timestamp queries, a transformer, BSD-3"},
    {"mesa_radix_sort", "https://fuchsia.googlesource.com/third_party/mesa", {"src/vulkan/runtime/radix_sort"}, "the subgroup radix sort of Google's Fuchsia compute library, tuned per GPU (Fuchsia's mirror of Mesa; upstream Mesa no longer has the folder), MIT"},
    {"wgpu", "https://github.com/gfx-rs/wgpu.git", {"naga", "examples/features/src"}, "Naga (WGSL, SPIR-V, HLSL, MSL, GLSL translation) and the compute examples, MIT or Apache-2.0"},
}

run :: proc(command: []string, working_dir: string = "") -> bool {
    state, _, _, err := capture.Exec({command = command, working_dir = working_dir}, context.temp_allocator)
    return err == nil && state.exit_code == 0
}

main :: proc() {
    update, list: bool
    for argument in os.args[1:] {
        switch argument {
        case "--update": update = true
        case "--list": list = true
        case:
            fmt.eprintln("unknown option", argument)
            os.exit(2)
        }
    }
    table := REFERENCES
    if list {
        for reference in table { fmt.printfln("%-16s %s\n%16s %s", reference.name, reference.url, "", reference.purpose) }
        return
    }
    // odin_utilities is two levels above this tool's library folder
    root: string = strings.concatenate({#directory, "../../../"}, context.temp_allocator)
    folder: string = fmt.tprintf("%sreferences", root)
    _ = os.make_directory_all(folder)
    ignore: string = fmt.tprintf("%s/.gitignore", folder)
    if !os.exists(ignore) { _ = os.write_entire_file(ignore, transmute([]u8)string("*\n")) }
    cloned, present, failed: int
    for reference in table {
        path: string = fmt.tprintf("%s/%s", folder, reference.name)
        if os.exists(path) {
            present += 1
            if update && run({"git", "pull", "--ff-only"}, path) { fmt.printfln("updated %s", reference.name) }
            continue
        }
        fmt.printfln("cloning %s (%s)", reference.name, reference.purpose)
        ok: bool
        if len(reference.sparse) == 0 {
            ok = run({"git", "clone", "--depth", "1", reference.url, path})
        } else {
            ok = run({"git", "clone", "--depth", "1", "--filter=blob:none", "--sparse", reference.url, path})
            if ok {
                command: [dynamic]string
                append(&command, "git", "sparse-checkout", "set")
                for dir in reference.sparse { append(&command, dir) }
                ok = run(command[:], path)
            }
        }
        if ok { cloned += 1 } else { failed += 1; fmt.eprintfln("could not clone %s", reference.url) }
    }
    fmt.printfln("references: %d cloned, %d there, %d failed", cloned, present, failed)
    if failed > 0 { os.exit(1) }
}
