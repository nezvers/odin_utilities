package splats

// The CPU reference draw: every projected splat, back to front (the order from SplatsSort), blended over an RGBA8 buffer the caller
// cleared. It is the picture a GPU draw must match, so it is plain: per pixel the Gaussian falloff of ProjectedAlpha, then the
// "over" operator in the 8 bit colour space of the buffer (as 3D Gaussian splatting does it).
//
// Limits: no tile binning and no early out (a pixel that is already opaque is still visited), so it is for reference pictures and
// a few thousand splats; a pixel below 1/255 of alpha is skipped. With a `ParallelPool` the rows are split into bands drawn on its threads (the same bytes).

import "core:math"
import "core:sync"

// Under this many splats or rows the wake up of the threads costs more than the draw (a splat of the reference is a few thousand pixels)
DRAW_PARALLEL_SPLATS :: 300
DRAW_PARALLEL_ROWS :: 32

@(private)
DrawJob :: struct {
    projected: []Projected,
    order:     []u32,
    pixels:    []u8,
    width, height: int,
    scene:     SceneDepth,
    blended:   int,
}

ALPHA_FLOOR :: 1.0 / 255.0

// Blends the splats in `order` (indices into `projected`) over `pixels` (width * height * 4 bytes, RGBA, row 0 on top). Returns
// the number of pixels that were blended, which is what the fill cost of a GPU would be. With `scene` (see objects.odin) a splat fades where it meets
// the objects: the caller has drawn them into `pixels` already, this only lowers the alpha of the splats.
SplatsDraw :: proc(projected: []Projected, order: []u32, pixels: []u8, width, height: int, scene: SceneDepth = {}, pool: ^ParallelPool = nil) -> int {
    assert(len(pixels) >= width * height * 4)
    if pool == nil || len(order) < DRAW_PARALLEL_SPLATS {
        return SplatsDrawRows(projected, order, pixels, width, height, scene, 0, height)
    }
    // Bands of rows: every pixel still gets its splats in the same order, so the picture is the same bytes as the serial one
    job: DrawJob = {projected, order, pixels, width, height, scene, 0}
    ParallelRangeMin(pool, height, DRAW_PARALLEL_ROWS, proc(first, last: int, user: rawptr) {
        job: ^DrawJob = (^DrawJob)(user)
        n: int = SplatsDrawRows(job.projected, job.order, job.pixels, job.width, job.height, job.scene, first, last)
        sync.atomic_add(&job.blended, n)
    }, &job)
    return job.blended
}

// The rows `row_first` ..< `row_last` of SplatsDraw (a splat is clipped to them); the bands of a parallel draw are disjoint, so they need no lock
SplatsDrawRows :: proc(projected: []Projected, order: []u32, pixels: []u8, width, height: int, scene: SceneDepth, row_first, row_last: int) -> int {
    blended: int = 0
    faded: bool = scene.softness > 0 && len(scene.depth) > 0
    for index in order {
        p: Projected = projected[index]
        reach_x: f32 = math.sqrt(p.major.x * p.major.x + p.minor.x * p.minor.x)
        reach_y: f32 = math.sqrt(p.major.y * p.major.y + p.minor.y * p.minor.y)
        x0: int = max(int(math.floor(p.centre.x - reach_x)), 0)
        x1: int = min(int(math.ceil(p.centre.x + reach_x)), width - 1)
        y0: int = max(int(math.floor(p.centre.y - reach_y)), row_first)
        y1: int = min(int(math.ceil(p.centre.y + reach_y)), min(height, row_last) - 1)
        // Per splat: the two axes as covectors, so a pixel needs two dot products (units of the quad's half size).
        major_scale: f32 = 1 / (p.major.x * p.major.x + p.major.y * p.major.y)
        minor_scale: f32 = 1 / (p.minor.x * p.minor.x + p.minor.y * p.minor.y)
        opacity: f32 = f32(p.color.a) / 255
        for y in y0 ..= y1 {
            dy: f32 = f32(y) + 0.5 - p.centre.y
            for x in x0 ..= x1 {
                dx: f32 = f32(x) + 0.5 - p.centre.x
                a: f32 = (dx * p.major.x + dy * p.major.y) * major_scale
                b: f32 = (dx * p.minor.x + dy * p.minor.y) * minor_scale
                r2: f32 = a * a + b * b
                if r2 >= 1 {
                    continue
                }
                alpha: f32 = opacity * falloff(r2)
                if faded {
                    mid: f32 = p.depth + p.depth_slope.x * dx + p.depth_slope.y * dy
                    alpha *= SceneFade(SceneDepthAt(scene, x, y, width, height), mid, p.depth_extent * math.sqrt(1 - r2), scene.softness)
                }
                if alpha < ALPHA_FLOOR {
                    continue
                }
                at: int = (y * width + x) * 4
                for k in 0 ..< 3 {
                    pixels[at + k] = u8(f32(pixels[at + k]) * (1 - alpha) + f32(p.color[k]) * alpha + 0.5)
                }
                blended += 1
            }
        }
    }
    return blended
}
