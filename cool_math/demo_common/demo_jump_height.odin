#+private file
package demo_common

import "core:fmt"
import cm ".."
import kit "../../demo_kit"

@(private="package")
demo_jump_height: kit.Demo = {
    name = "jump height",
    init = init,
    update = update,
    draw = draw,
    script = script,
}

ground_y: f32 = 600.0
player_rect: kit.Rect = {0, 0, 32, 32}
is_grounded: bool = false
jump_impulse: f32 = 60
gravity: f32 = 60
target_height: f32 = 64
jump_time: f32 = 100        // in hundredths of a second, the spinner shows whole numbers
velocity: kit.Vec2 = {}
timer: f32 = 0

init :: proc(ctx: ^kit.Context) {
    ground_y = 600
    jump_impulse = 60
    gravity = 60
    target_height = 64
    jump_time = 100
    velocity = {}
    timer = 0
    is_grounded = false
    player_rect.x = ctx.screen.x * 0.6 - player_rect.z * 0.5
    player_rect.y = ground_y - player_rect.w
}

update :: proc(ctx: ^kit.Context) {
    delta_time: f32 = ctx.delta_time
    // Order of updating velocity matters relative to updating position, applying gravity, collision and jump impulse
    velocity.y += gravity * delta_time

    // collide with floor
    if player_rect.y + player_rect.w >= ground_y {
        player_rect.y = ground_y - player_rect.w
        is_grounded = true
        velocity.y = 0
        timer = 0
    } else {
        timer += delta_time
    }

    // JUMP
    // a Tab-focused button owns Space then: it presses the button and the player stays
    if !ctx.ui_focus && kit.KeyPressed(&ctx.input, .SPACE) && is_grounded {
        is_grounded = false
        // Negative impulse, because up direction is negative
        velocity.y = -jump_impulse
    }

    // Update position
    player_rect.y += velocity.y * delta_time
}

SPINNER_X :: 10
BUTTON_X :: 260

draw :: proc(ctx: ^kit.Context) {
    // ground line and the height the jump should reach
    kit.DrawLine(ctx, {0, ground_y}, {ctx.screen.x, ground_y}, 1, kit.BLACK)
    kit.DrawLine(ctx, {player_rect.x - player_rect.z, ground_y - target_height}, {player_rect.x + player_rect.z * 2, ground_y - target_height}, 1, kit.GRAY)
    kit.DrawRect(ctx, player_rect, {158, 255, 0, 255})

    spinner: kit.Rect = {SPINNER_X, 10, 240, 25}
    kit.Spinner(ctx, spinner, "Jump Impulse", &jump_impulse, 1, 1, 1000)
    spinner.y += 30
    kit.Spinner(ctx, spinner, "Gravity", &gravity, 1, 1, 1000)
    spinner.y += 30
    kit.Spinner(ctx, spinner, "Jump Height", &target_height, 1, 1, 1000)
    spinner.y += 30
    kit.Spinner(ctx, spinner, "Time", &jump_time, 1, 1, 10000)

    // Calculation buttons: set one value from two others
    buttons: kit.Rect = {BUTTON_X, 10, 130, 25}
    if kit.Button(ctx, buttons, "Gravity, Time") { jump_impulse = cm.get_impulse_time(gravity, jump_time * 0.01) }
    buttons.y += 30
    if kit.Button(ctx, buttons, "Impulse, Time") { gravity = cm.get_gravity_time(jump_impulse, jump_time * 0.01) }
    buttons.y += 30
    if kit.Button(ctx, buttons, "Impulse, Gravity") { target_height = cm.get_height(jump_impulse, gravity) }
    buttons.y += 30
    if kit.Button(ctx, buttons, "Impulse, Gravity (T)") { jump_time = cm.get_time(jump_impulse, gravity) * 100 }
    // 2nd column
    buttons.x += 10 + buttons.z
    buttons.y = 10
    if kit.Button(ctx, buttons, "Gravity, Height") { jump_impulse = cm.get_impulse_height(target_height, gravity) }

    kit.DrawText(ctx, fmt.tprintf("Time: %.2f", timer), {ctx.screen.x * 0.5, 10}, 20, kit.GRAY)
    kit.DrawText(ctx, "space: jump", {ctx.screen.x * 0.5, 40}, 18, kit.GRAY)
}

impulse_before_space: f32 // the impulse the script set by hand before Space
gravity_before_keys, height_before_keys: f32

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return is_grounded }, "starts on the ground"),
    // let the demo compute an impulse for the wanted height: the "Gravity, Height" button of the second column
    kit.Click({BUTTON_X + 140 + 10, 20}),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(jump_impulse - cm.get_impulse_height(target_height, gravity)) < 0.001 }, "the button sets the impulse from the height and the gravity"),
    // the button was clicked: Space is the game's key now, it must not press that button again (the impulse we change here would be computed anew)
    kit.Check(proc(ctx: ^kit.Context) -> bool { impulse_before_space = jump_impulse + 0.5; jump_impulse = impulse_before_space; return true }, "change the impulse by hand"),
    kit.Tap(.SPACE),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !is_grounded && velocity.y < 0 }, "space jumps"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return jump_impulse == impulse_before_space }, "and does not press the button that was clicked"),
    kit.Wait(240),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return is_grounded }, "and the player comes down"),
    // the jump reaches the height the formula said: watch the top of it
    kit.Tap(.SPACE),
    kit.Wait(85),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return player_rect.y + player_rect.w < ground_y - target_height * 0.9 }, "at the top the jump has reached the wanted height"),
    kit.Wait(240),
    kit.Click({SPINNER_X + 220, 20}),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return jump_impulse > 0 }, "the plus of a spinner changes the value"),
    kit.Wait(2),
    kit.Capture("cool_math_jump_height_end"),
    kit.Wait(1),
    // the keyboard (after the capture: a focus ring would change the stored picture). The click on the plus dropped the focus, so Tab starts at the first widget: the minus
    // of the first spinner, then its plus. Each spinner is two buttons in the Tab order, the five calculation buttons follow the four spinners
    kit.Check(proc(ctx: ^kit.Context) -> bool { impulse_before_space = jump_impulse; gravity_before_keys = gravity; height_before_keys = target_height; return true }, "the values are noted"),
    kit.Tap(.TAB), kit.Tap(.TAB),
    kit.Tap(.SPACE),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(jump_impulse - (impulse_before_space + 1)) < 0.001 && gravity == gravity_before_keys }, "Tab, Tab and Space press the plus of the first spinner, and only it"),
    // widgets 3 and 4 are the minus and the plus of the gravity spinner
    kit.Tap(.TAB), kit.Tap(.TAB),
    kit.Tap(.ENTER),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(gravity - (gravity_before_keys + 1)) < 0.001 && abs(jump_impulse - (impulse_before_space + 1)) < 0.001 }, "two more Tabs and Enter press the plus of the second spinner: only that value changes"),
    // seven more Tabs: the plus of the gravity spinner is widget 4, the third calculation button "Impulse, Gravity" is widget 11
    kit.Tap(.TAB), kit.Tap(.TAB), kit.Tap(.TAB), kit.Tap(.TAB), kit.Tap(.TAB), kit.Tap(.TAB), kit.Tap(.TAB),
    kit.Tap(.ENTER),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return target_height != height_before_keys && abs(target_height - cm.get_height(jump_impulse, gravity)) < 0.001 }, "widget 11 is Impulse, Gravity: Enter sets the height from the impulse and the gravity that the keys changed"),
    // Space is the jump key, but a button that Tab focused owns it: it presses the button and the player stays (a click drops the focus, then Space only jumps). The player first has to be on the ground
    kit.Wait(240),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return is_grounded }, "the player is on the ground again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { height_before_keys = target_height; jump_impulse = max(jump_impulse, 1); gravity_before_keys = gravity; target_height += 7; return true }, "the height is changed by hand"),
    kit.Tap(.SPACE),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(target_height - cm.get_height(jump_impulse, gravity)) < 0.001 }, "Space presses the focused button: the height is computed again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return is_grounded }, "and the player does not jump"),
}
