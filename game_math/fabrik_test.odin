#+build !js
package game_math

import "core:testing"
import "core:math"

// --- Tests ---

@(private="file")
chain_lengths_hold :: proc(points: [][2]f32, lengths: []f32) -> bool {
    for i in 0 ..< len(points) - 1 {
        if abs(Vec2Mag(points[i + 1] - points[i]) - lengths[i]) > 1e-3 { return false }
    }
    return true
}

@(test)
test_fabrik_lengths_and_stretch :: proc(t: ^testing.T) {
    points: [4][2]f32 = {{0, 0}, {3, 4}, {3, 4 + 2}, {3, 4 + 2 + 1}}
    lengths: [3]f32
    total: f32 = FabrikLengths(points[:], lengths[:])
    testing.expect_value(t, lengths, [3]f32{5, 2, 1})
    testing.expect_value(t, total, f32(8))

    FabrikStretch(points[:], lengths[:], {1, 0})
    testing.expect_value(t, points, [4][2]f32{{0, 0}, {5, 0}, {7, 0}, {8, 0}})
}

@(test)
test_fabrik_reaches_a_target_within_range :: proc(t: ^testing.T) {
    points: [4][2]f32 = {{0, 0}, {1, 0}, {2, 0}, {3, 0}}
    lengths: [3]f32
    Fabrik(points[:], lengths[:], {1.5, 1.5}, 32, 0.001)

    testing.expect_value(t, points[0], [2]f32{0, 0})                         // the root never moves
    testing.expect(t, Vec2Mag(points[3] - [2]f32{1.5, 1.5}) < 0.01, "the tip reaches the target")
    testing.expect(t, chain_lengths_hold(points[:], lengths[:]), "every segment keeps its length")
}

@(test)
test_fabrik_straightens_toward_an_unreachable_target :: proc(t: ^testing.T) {
    points: [3][2]f32 = {{0, 0}, {1, 1}, {2, 0}}
    lengths: [2]f32
    Fabrik(points[:], lengths[:], {0, 100}, 8, 0.001)
    testing.expect(t, Vec2Mag(points[2] - [2]f32{0, 2 * math.SQRT_TWO}) < 1e-3, "points straight at the target")
    testing.expect(t, abs(points[1].x) < 1e-3 && points[1].y > 0, "and the middle joint is on the line")
}

@(test)
test_fabrik_pull_passes :: proc(t: ^testing.T) {
    points: [3][2]f32 = {{0, 0}, {1, 0}, {2, 0}}
    lengths: [2]f32 = {1, 1}

    FabrikPullBack(points[:], lengths[:], {0, 5})                               // drag the root, the rest follows
    testing.expect_value(t, points[0], [2]f32{0, 5})
    testing.expect(t, chain_lengths_hold(points[:], lengths[:]))

    FabrikPullFront(points[:], lengths[:], {4, 4})                              // drag the tip
    testing.expect_value(t, points[2], [2]f32{4, 4})
    testing.expect(t, chain_lengths_hold(points[:], lengths[:]))
}

@(test)
test_a_chain_pulled_onto_one_of_its_points_stays_whole :: proc(t: ^testing.T) {
    points: [4][2]f32 = {{0, 0}, {10, 0}, {20, 0}, {30, 0}}
    lengths: [3]f32
    total: f32 = FabrikLengths(points[:], lengths[:])
    chain :: proc(points: [][2]f32) -> (sum: f32) {
        for i in 0 ..< len(points) - 1 { sum += Vec2Mag(points[i + 1] - points[i]) }
        return
    }
    FabrikPullBack(points[:], lengths[:], points[1])
    testing.expect(t, abs(chain(points[:]) - total) < 0.001)         // false for NaN
    FabrikPullFront(points[:], lengths[:], points[2])
    testing.expect(t, abs(chain(points[:]) - total) < 0.001)
    Fabrik(points[:], lengths[:], points[0], 4, 0.01)                // reach for the own root
    testing.expect(t, abs(chain(points[:]) - total) < 0.001)
}
