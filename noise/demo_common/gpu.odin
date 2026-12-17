package demo_common

// The GPU is a framework matter: a demo asks this procedure (set by demo_raylib) to run a generated shader. Nil where there is none (headless tests, the other frameworks until they have one).
GpuRender: proc(source: string, width, height: int, offset, step: [2]f32, seed: i32, out: []f32, zw: [2]f32) -> bool
