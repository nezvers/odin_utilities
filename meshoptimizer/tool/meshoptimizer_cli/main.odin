package meshoptimizer_cli

// The command line front end of the meshoptimizer library: reads a mesh (.obj, .gltf, .glb), runs the optimization chain of `meshopt.MeshOptimize` and writes
// the result (.obj, .glb), printing what changed. With no output file it only analyzes.
//
//     odin run meshoptimizer/tool/meshoptimizer_cli -- model.glb -o small.glb --ratio 0.25

import "core:fmt"
import "core:os"
import "core:strconv"
import mo "../.."
import io "../../../rendering/model_io"

USAGE :: `meshoptimizer_cli <input.obj|.gltf|.glb> [-o <output.obj|.glb>] [options]

  -o <file>             write the optimized mesh (without it the mesh is only analyzed)
  --ratio <0..1>        share of the triangles to keep (default 0.5)
  --error <0..1>        largest simplification error relative to the mesh size (default 0.05)
  --normal-weight <w>   how much simplification protects normals (default 1, 0 ignores them)
  --lock-border         keep the border of the mesh in place
  --sparse              the mesh is a small part of a bigger vertex buffer
  --prune               remove small disconnected parts while simplifying
  --regularize          make triangles more even while simplifying
  --no-permissive       do not collapse across attribute seams (flat shaded meshes then barely simplify)
  --no-weld             do not merge equal vertices
  --no-simplify         do not reduce the triangle count
  --no-cache            do not reorder for the vertex cache (also turns overdraw off)
  --no-overdraw         do not reorder to reduce overdraw
  --no-fetch            do not reorder the vertices
  -h, --help            this text
`

main :: proc() {
    settings: mo.Settings = mo.SETTINGS_DEFAULT
    input, output: string
    args: []string = os.args[1:]
    for i := 0; i < len(args); i += 1 {
        arg: string = args[i]
        number :: proc(args: []string, i: ^int) -> f32 {
            i^ += 1
            if i^ >= len(args) { fail("missing value for", args[i^ - 1]) }
            value, ok := strconv.parse_f32(args[i^])
            if !ok { fail("not a number:", args[i^]) }
            return value
        }
        switch arg {
        case "-h", "--help":
            fmt.print(USAGE)
            return
        case "-o":
            i += 1
            if i >= len(args) { fail("missing file after -o") }
            output = args[i]
        case "--ratio": settings.simplify_ratio = number(args, &i)
        case "--error": settings.simplify_error = number(args, &i)
        case "--normal-weight": settings.normal_weight = number(args, &i)
        case "--lock-border": settings.simplify_options += {.LockBorder}
        case "--sparse": settings.simplify_options += {.Sparse}
        case "--prune": settings.simplify_options += {.Prune}
        case "--regularize": settings.simplify_options += {.Regularize}
        case "--no-permissive": settings.simplify_options -= {.Permissive}
        case "--no-weld": settings.weld = false
        case "--no-simplify": settings.simplify = false
        case "--no-cache": settings.vertex_cache = false
        case "--no-overdraw": settings.overdraw = false
        case "--no-fetch": settings.vertex_fetch = false
        case:
            if len(arg) > 0 && arg[0] == '-' { fail("unknown option", arg) }
            if len(input) > 0 { fail("only one input file, got a second:", arg) }
            input = arg
        }
    }
    if len(input) == 0 {
        fmt.print(USAGE)
        os.exit(2)
    }
    model, ok := io.MeshLoadFileModel(input, context.allocator)
    vertices, indices, parts := model.vertices, model.indices, model.parts
    if !ok { fail("cannot read a mesh from", input) }

    // parts are optimized one by one and a vertex that two parts share is written for each: the output may need more vertices than the input
    out_vertices: []mo.Vertex = make([]mo.Vertex, len(vertices) if len(parts) == 0 else len(indices))
    out_indices: []u32 = make([]u32, len(indices))
    out_parts: []mo.Part = make([]mo.Part, len(parts))
    result: mo.Result
    if len(parts) > 0 {
        if !mo.MeshOptimizeParts(vertices, indices, parts, settings, out_vertices, out_indices, out_parts, &result, context.allocator) { fail("the mesh is not valid (indices outside the vertices?)") }
    } else if !mo.MeshOptimize(vertices, indices, settings, out_vertices, out_indices, &result, context.allocator) { fail("the mesh is not valid (indices outside the vertices?)") }

    fmt.printfln("%s:", input)
    report("before", result.before)
    report("after ", result.after)
    if settings.simplify { fmt.printfln("simplification error: %.4f", result.error) }
    if len(output) > 0 {
        if !io.MeshSaveFile(output, out_vertices[:result.vertex_count], out_indices[:result.index_count], out_parts, model.images) { fail("cannot write", output, "(.obj and .glb are written)") }
        fmt.println("wrote", output)
    }
}

report :: proc(label: string, stats: mo.Statistics) {
    fmt.printfln("  %s: %d vertices, %d triangles, ACMR %.3f, ATVR %.3f, overfetch %.3f, overdraw %.3f", label, stats.vertices, stats.triangles, stats.cache.acmr, stats.cache.atvr, stats.fetch.overfetch, stats.overdraw.overdraw)
}

fail :: proc(parts: ..string) -> ! {
    for part, i in parts {
        if i > 0 { fmt.eprint(" ") }
        fmt.eprint(part)
    }
    fmt.eprintln()
    os.exit(1)
}
