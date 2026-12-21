#+build !js
package chunk_store_files

import "core:math"
import "core:os"
import "core:testing"
import cs ".."
import iso "../../isosurface3d"

@(private = "file")
PATH :: "chunk_store_pack_world_test.pack"

@(private = "file")
CHUNK :: 4

@(private = "file")
ENTRIES :: 512

@(private = "file")
SIZE :: iso.Vec3i{10, 9, 11}

@(private = "file")
worldValue :: proc(p: [3]int) -> f32 {
    return math.sin(f32(p.x) * 0.37) + math.cos(f32(p.y) * 0.29) + math.sin(f32(p.z) * 0.41 + 1)
}

@(private = "file")
generator :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    for i in 0 ..< len(values) {
        x, y, z := i % CHUNK, (i / CHUNK) % CHUNK, i / (CHUNK * CHUNK)
        values[i] = worldValue({key.x * CHUNK + x, key.y * CHUNK + y, key.z * CHUNK + z})
        materials[i] = 1
    }
}

// A terrain window over a pack file, in two sessions: dig, scroll far enough that chunks are evicted and written, close; then open the file again, and the dig is there
// (and the scrolled-over world is the generated one).
@(test)
ChunkPackWorldSessionsTest :: proc(t: ^testing.T) {
    os.remove(PATH)
    defer os.remove(PATH)
    SAMPLES :: CHUNK * CHUNK * CHUNK
    {
        entries: [ENTRIES]PackEntry
        scratch: [PACK_RECORD_HEAD + SAMPLES * 5]u8
        pack: Pack
        testing.expect(t, ChunkPackOpen(&pack, PATH, SAMPLES, true, entries[:], scratch[:], generator))
        slots: [12]cs.Slot                                           // fewer than the window needs: chunks are evicted all the time
        values: [12 * SAMPLES]f32
        layers: [12 * SAMPLES]u8
        index: [32]i32
        store: cs.Store
        cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], &pack, ChunkPackGenerate, ChunkPackEvict, index[:])
        field: [SIZE.x * SIZE.y * SIZE.z]f32
        materials: [SIZE.x * SIZE.y * SIZE.z]u8
        window: iso.World = {store = &store, chunk = {CHUNK, CHUNK, CHUNK}}
        iso.IsoSurfaceWorldFill(field[:], SIZE, &window, materials[:])
        region: iso.Region = iso.IsoSurfaceBrush(field[:], SIZE, {from = {4, 3, 5}, to = {4, 3, 5}, radius = 2, strength = -5, hardness = 1, low = -9, high = 9}, materials[:], 2)
        testing.expect(t, region.min.x <= region.max.x)
        edited: f32 = field[4 + 3 * SIZE.x + 5 * SIZE.x * SIZE.y]
        testing.expect(t, edited < -3, "the dig is in the window")
        for shift in ([3]iso.Vec3i{{20, 0, 0}, {0, 13, 7}, {-20, -13, -7}}) {
            iso.IsoSurfaceWorldScroll(field[:], SIZE, shift, &window, materials[:])
        }
        iso.IsoSurfaceWorldStore(field[:], SIZE, &window, materials[:])
        cs.ChunkStoreFlush(&store)
        testing.expect(t, pack.saved > 0 && pack.failed == 0)
        ChunkPackClose(&pack)
    }
    {
        entries: [ENTRIES]PackEntry
        scratch: [PACK_RECORD_HEAD + SAMPLES * 5]u8
        pack: Pack
        testing.expect(t, ChunkPackOpen(&pack, PATH, SAMPLES, true, entries[:], scratch[:], generator))
        defer ChunkPackClose(&pack)
        testing.expect(t, pack.count > 0)
        slots: [64]cs.Slot
        values: [64 * SAMPLES]f32
        layers: [64 * SAMPLES]u8
        store: cs.Store
        cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], &pack, ChunkPackGenerate, ChunkPackEvict)
        field: [SIZE.x * SIZE.y * SIZE.z]f32
        materials: [SIZE.x * SIZE.y * SIZE.z]u8
        window: iso.World = {store = &store, chunk = {CHUNK, CHUNK, CHUNK}}
        iso.IsoSurfaceWorldFill(field[:], SIZE, &window, materials[:])
        testing.expect(t, field[4 + 3 * SIZE.x + 5 * SIZE.x * SIZE.y] < -3, "the dig of the first session is there")
        testing.expect_value(t, materials[4 + 3 * SIZE.x + 5 * SIZE.x * SIZE.y], u8(1))      // digging leaves the material
        far: f32 = field[0] - worldValue({0, 0, 0})
        testing.expect(t, abs(far) < 0.0001, "samples nobody touched are the generated world")
        testing.expect(t, pack.loaded > 0)
    }
}
