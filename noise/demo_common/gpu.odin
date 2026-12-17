package demo_common

import noise ".."

// The GPU is a framework matter: a demo asks this procedure (set by demo_raylib) to run a generated shader. Nil where there is none (headless tests, the other frameworks until they have one).
GpuRender: proc(source: string, width, height: int, offset, step: [2]f32, seed: i32, out: []f32, zw: [2]f32) -> bool

// For a framework that can not read a picture back: draws `rect` with the shader of a source made with `GlslFlavor.IMAGE_KARL2D` (`GpuFlavor` says which one the adapter wants).
GpuDraw: proc(source: string, rect: [4]f32, offset, step: [2]f32, seed: i32, zw, range: [2]f32) -> bool
GpuFlavor: noise.GlslFlavor = .PACKED
