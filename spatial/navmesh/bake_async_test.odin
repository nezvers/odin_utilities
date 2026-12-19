#+build !js
package navmesh

import "core:testing"
import "core:time"
import geo "../geometry3d"

asyncWait :: proc(job: ^AsyncBake) -> (swapped: bool, err: BakeError) {
    for _ in 0 ..< 2000 {
        swapped, err = AsyncBakePoll(job)
        if swapped || !AsyncBakeBusy(job) {
            return
        }
        time.sleep(5 * time.Millisecond)
    }
    return false, .NONE
}

@(test)
test_a_bake_on_a_thread_is_swapped_in_and_the_front_map_stays_whole :: proc(t: ^testing.T) {
    triangles: [96]geo.Triangle
    count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
    plain: int = count
    count += boxTriangles(geo.Box{{30, 0, 0}, {32, 2, 14}}, triangles[count:])
    list: TriangleList = {triangles = triangles[:plain]}
    source: Source = SourceFromList(&list)
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0.4
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 200)
    defer delete(pool)
    tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(tile_storage)
    tile: NavMesh
    NavMeshInit(&tile, tile_storage)
    storages: [2]NavMeshStorage = {NavMeshStorageMake(20000, 100000, 20000, 1000), NavMeshStorageMake(20000, 100000, 20000, 1000)}
    defer NavMeshStorageFree(storages[0])
    defer NavMeshStorageFree(storages[1])
    maps: [2]NavMesh
    NavMeshInit(&maps[0], storages[0])
    NavMeshInit(&maps[1], storages[1])
    area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
    testing.expect_value(t, NavMeshBakeTiles(&maps[0], &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
    before: int = maps[0].polygon_count
    out: [64]vec3
    paths: PathStorage = PathStorageMake(20000)
    defer PathStorageFree(paths)
    straight: PathResult = NavMeshPath(&maps[0], &paths, {25, 0, 5}, {38, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL})

    job: AsyncBake
    AsyncBakeInit(&job, &maps[0], &maps[1], &tile, pool, scratch)
    list.triangles = triangles[:count] // the wall is there now
    testing.expect(t, AsyncBakeStart(&job, config, source, area, 20, 0.4))
    testing.expect(t, !AsyncBakeStart(&job, config, source, area, 20, 0.4), "one bake at a time")
    // while it runs the front map is the old one and answers
    testing.expect(t, AsyncBakeFront(&job) == &maps[0])
    testing.expect_value(t, maps[0].polygon_count, before)
    swapped, err := asyncWait(&job)
    testing.expect(t, swapped)
    testing.expect_value(t, err, BakeError.NONE)
    testing.expect(t, AsyncBakeFront(&job) == &maps[1], "the new map is the front one")
    testing.expect(t, !AsyncBakeBusy(&job))
    round: PathResult = NavMeshPath(AsyncBakeFront(&job), &paths, {25, 0, 5}, {38, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL})
    testing.expect(t, round.length > straight.length + 5, "the new map knows the wall")

    // an aborted bake is dropped: no swap, the front stays
    list.triangles = triangles[:plain]
    testing.expect(t, AsyncBakeStart(&job, config, source, area, 20, 0.4))
    AsyncBakeAbort(&job)
    swapped, err = asyncWait(&job)
    testing.expect(t, !swapped)
    testing.expect_value(t, err, BakeError.NONE)
    testing.expect(t, AsyncBakeFront(&job) == &maps[1])
    testing.expect(t, !AsyncBakeBusy(&job))
    // and a bake that fails reports it without a swap (a tile size of 0)
    testing.expect(t, AsyncBakeStart(&job, config, source, area, 0, 0.4))
    swapped, err = asyncWait(&job)
    testing.expect(t, !swapped)
    testing.expect_value(t, err, BakeError.BAD_CONFIG)
}
