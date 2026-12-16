#+build !js
package game_math

// FractalRender on several threads (thread_lanes: the caller is one of them). The rows are dealt out in turn, lane k takes k, k + n, ...: the rows of a view cost very differently (the set is
// slow, the sky is fast) and a band of rows per thread would leave most of them idle. The picture is the same as FractalRender's.

import lanes "../thread_lanes"

@(private="file")
FractalJob :: struct {
    fractal: Fractal,
    pixels: []u8,
    width, height: int,
    time: f32,
}

FractalRenderThreads::proc(f: Fractal, pixels: []u8, width, height: int, time: f32 = 0, threads: int = 4) {
    job: FractalJob = {fractal = f, pixels = pixels, width = width, height = height, time = time}
    lanes.Run(clamp(threads, 1, min(lanes.LANES_MAX, height)), proc(lane: ^lanes.Lane, user: rawptr) {
        job: ^FractalJob = cast(^FractalJob)user
        count: int = lanes.LaneCount(lane)
        for y := lanes.LaneIndex(lane); y < job.height; y += count {
            FractalRenderRows(job.fractal, job.pixels, job.width, job.height, y, y + 1, job.time)
        }
    }, &job)
}
