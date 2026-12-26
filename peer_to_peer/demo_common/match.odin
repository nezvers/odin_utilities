package demo_common

// The game itself, without networking or drawing: squares that move in an arena and collect coins. The host runs it; a guest runs only `move`
// for its own square, to show it at once, so the two must stay the same arithmetic.

import p2p ".."

ARENA :: [2]f32{960, 560}
PLAYER_SIZE :: f32(28)
COIN_SIZE :: f32(14)
SPEED :: f32(260)               // arena units a second
TICK :: 60                      // steps a second, on every computer whatever its frame rate
MAX_PLAYERS :: 1 + p2p.MAX_PEERS
COINS :: 6

Buttons :: distinct u8
UP :: Buttons(1)
DOWN :: Buttons(2)
LEFT :: Buttons(4)
RIGHT :: Buttons(8)

Player :: struct {
    present: bool,
    position: [2]f32,           // of the center
    score: u16,
}

Match :: struct {
    players: [MAX_PLAYERS]Player,
    coins: [COINS][2]f32,
    random: u32,
}

// One tick of a square holding `buttons`.
move :: proc(position: [2]f32, buttons: Buttons) -> [2]f32 {
    direction: [2]f32
    if buttons & UP != {} { direction.y -= 1 }
    if buttons & DOWN != {} { direction.y += 1 }
    if buttons & LEFT != {} { direction.x -= 1 }
    if buttons & RIGHT != {} { direction.x += 1 }
    if direction.x != 0 && direction.y != 0 { direction *= 0.70710678 }
    next: [2]f32 = position + direction * (SPEED / TICK)
    return {clamp(next.x, PLAYER_SIZE / 2, ARENA.x - PLAYER_SIZE / 2), clamp(next.y, PLAYER_SIZE / 2, ARENA.y - PLAYER_SIZE / 2)}
}

match_init :: proc(match: ^Match, seed: u32) {
    match^ = {random = seed | 1}
    for &coin in match.coins {
        coin = random_place(match)
    }
}

random_place :: proc(match: ^Match) -> [2]f32 {
    next :: proc(match: ^Match) -> f32 {
        match.random ~= match.random << 13
        match.random ~= match.random >> 17
        match.random ~= match.random << 5
        return f32(match.random % 10000) / 10000
    }
    x: f32 = COIN_SIZE + next(match) * (ARENA.x - 2 * COIN_SIZE)
    y: f32 = COIN_SIZE + next(match) * (ARENA.y - 2 * COIN_SIZE)
    return {x, y}
}

match_join :: proc(match: ^Match, index: int) {
    // spread over the arena, in an order that keeps neighbours apart
    match.players[index] = {present = true, position = {ARENA.x * (0.15 + 0.7 * f32(index * 4 % MAX_PLAYERS) / f32(MAX_PLAYERS - 1)), ARENA.y * (0.25 if index % 2 == 0 else 0.75)}}
}

// The player is gone: its square leaves the arena (a player who takes the slot later starts at zero coins)
match_leave :: proc(match: ^Match, index: int) {
    match.players[index] = {}
}

match_collect :: proc(match: ^Match) {
    reach: f32 = (PLAYER_SIZE + COIN_SIZE) / 2
    for &player in match.players {
        if !player.present { continue }
        for &coin in match.coins {
            if abs(player.position.x - coin.x) < reach && abs(player.position.y - coin.y) < reach {
                player.score += 1
                coin = random_place(match)
            }
        }
    }
}
