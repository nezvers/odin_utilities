package main

// Bakes a glTF model into a color atlas and a surface atlas and writes both as PNG files, to look at what the bake makes.
//   odin run tool/bake -- <model.gltf> [out_prefix] [grid] [texels]
// The textures are read from the folder of the model.

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import im "../.."
import impostor_gltf "../../glue_gltf"
import models3d "../../../../rendering/gltf"

main :: proc() {
    if len(os.args) < 2 {
        fmt.println("usage: bake <model.gltf> [out_prefix] [grid] [texels]")
        os.exit(2)
    }
    arena: virtual.Arena
    _ = virtual.arena_init_growing(&arena)
    allocator := virtual.arena_allocator(&arena)

    path: string = os.args[1]
    prefix: string = os.args[2] if len(os.args) > 2 else "bake"
    grid: int = strconv.parse_int(os.args[3]) or_else 5 if len(os.args) > 3 else 5
    texels: int = strconv.parse_int(os.args[4]) or_else 64 if len(os.args) > 4 else 64

    model, loaded := models3d.ModelLoadGltf(path, allocator)
    if !loaded {
        fmt.println("cannot load", path)
        os.exit(1)
    }
    models3d.ModelUpdateNodes(&model)
    triangles: []im.BakeTriangle = make([]im.BakeTriangle, impostor_gltf.TriangleCount(&model), allocator)
    impostor_gltf.Triangles(&model, triangles)
    materials: []im.BakeMaterial = make([]im.BakeMaterial, len(model.materials), allocator)
    if !impostor_gltf.Materials(&model, filepath.dir(path), materials, allocator) { fmt.println("a texture did not decode") }

    params: im.BakeParams = {grid = im.GridMake(grid), texels = texels, samples = 3}
    samples: []im.BakeSample = make([]im.BakeSample, im.BakeSampleCount(params), allocator)
    valid: []u8 = make([]u8, im.BakeTexelCount(params), allocator)
    size: [2]int = im.AtlasSize(params)
    color: []u8 = make([]u8, size.x * size.y * 4, allocator)
    surface: []u8 = make([]u8, size.x * size.y * 4, allocator)
    card, ok := im.BakeTextured(params, triangles, materials, {samples, valid}, color, surface)
    if !ok {
        fmt.println("the bake failed")
        os.exit(1)
    }
    fmt.println("triangles", len(triangles), "materials", len(materials), "card", card)
    write :: proc(name: string, pixels: []u8, size: [2]int) {
        // the png writer wants an image: the pixels are copied into a dynamic array
        img: image.Image = {width = size.x, height = size.y, channels = 4, depth = 8}
        append(&img.pixels, ..pixels)
        err := png.save_to_file(name, &img)
        fmt.println(name, err)
    }
    write(fmt.tprintf("%s_color.png", prefix), color, size)
    write(fmt.tprintf("%s_surface.png", prefix), surface, size)
}
