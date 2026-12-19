#+build !js
#+build !freestanding
package field

import "core:testing"

@(test)
test_a_player_stops_at_a_wall_and_slides_along_it :: proc(t: ^testing.T) {
    // walking right into the wall at x 500..524 (y 110..280) from the left stops RADIUS before it
    x, y := Move(400, 200, 200, 0)
    testing.expect(t, x <= 500 - RADIUS && x > 500 - RADIUS - MOVE_STEP, "stopped at the wall")
    testing.expect_value(t, y, f32(200))
    // moving diagonally along it keeps the free part of the move
    x, y = Move(480, 200, 30, 30)
    testing.expect(t, x <= 500 - RADIUS)
    testing.expect_value(t, y, f32(230))
}

@(test)
test_a_long_move_does_not_jump_over_a_wall :: proc(t: ^testing.T) {
    x, _ := Move(300, 200, 400, 0)
    testing.expect(t, x < 500, "the wall holds")
    // the field edge
    corner_x, corner_y := Move(10, 10, -50, -50)
    testing.expect_value(t, corner_x, f32(0))
    testing.expect_value(t, corner_y, f32(0))
}

@(test)
test_no_wall_is_on_the_edge_so_every_corner_is_reachable :: proc(t: ^testing.T) {
    walls := OBSTACLES
    for wall in walls {
        testing.expect(t, wall.x - RADIUS > 0 && wall.y - RADIUS > 0 && wall.x + wall.w + RADIUS < WIDTH && wall.y + wall.h + RADIUS < HEIGHT)
    }
    testing.expect(t, !Blocked(0, 0) && !Blocked(WIDTH, 0) && !Blocked(0, HEIGHT) && !Blocked(WIDTH, HEIGHT))
}

@(test)
test_a_start_needs_room_on_all_sides :: proc(t: ^testing.T) {
    testing.expect(t, Roomy(400, 50) || Roomy(100, 300))
    testing.expect(t, !Roomy(5, 5), "a corner is too tight")
    testing.expect(t, !Roomy(490, 200), "next to a wall")
    testing.expect(t, !Roomy(400, 300), "inside the block in the middle")
}
