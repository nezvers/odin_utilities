#+build !js
package arena_game

// The client of the arena game, without a window: it connects to the database, joins with a name, keeps the rows of `player` and `coin` in a cache, and sends the direction the player holds.
// A window (demo_common) only reads `players`, `coins` and `me` once a frame and draws them. The game itself runs in the database (arena/module); this is the part that every client has.
//
//     game: ^Game = new(Game)                                  // about 200 KB
//     GameOpen(game, {host = "127.0.0.1", port = 3000}, "Ada")
//     every frame: GamePoll(game); GameInput(game, dx, dy); GameSmooth(game, dt); draw game.players[:game.player_count]
//
// The rows come from the generated code of arena/schema (`odin run spacetimedb/arena/tool/schema` writes it from the module): `schema.Player`, `schema.CallJoin`, `schema.CallSetInput`.

import "base:runtime"
import "core:testing"
import "core:time"
import st "../.."
import schema "../schema"
import "../field"

PLAYERS_MAX :: 16
COINS_MAX :: 32
RECORDS_MAX :: 64
STEPS_PER_SECOND :: 20      // the database steps every 50 ms
FIELD_WIDTH :: field.WIDTH
FIELD_HEIGHT :: field.HEIGHT
BOOST_SECONDS :: 5            // how long the database keeps a boost (BOOST_MICROSECONDS of the module)
BOOST_FACTOR :: 2           // what arena/module multiplies a boosted player's speed by
BOOSTS_MAX :: 4
PLAYER_SPEED :: 120         // units a second: what arena/module moves a player (SPEED per tick)
TICK_LAG_MS :: 25           // on average an input waits this long for the next step of the server
DELAY_GUESS_MS :: 80        // the input delay used until one is measured
HELD_RUNS :: 32             // changes of direction remembered for the prediction
SENT_INPUTS :: 16           // inputs whose answer is timed
REST_SLACK :: 10            // units: while nothing is held a smaller difference to the database is left alone

Phase :: enum u8 {
    CLOSED,
    CONNECTING,         // the socket is open, the server has not greeted us yet
    JOINING,            // subscribed and joined, waiting for the first rows
    PLAYING,
    LOST,               // the connection is gone (it is reopened by itself)
}

// A direction and how long it was held
HeldRun :: struct {
    seconds: f32,
    dx, dy: i8,
}

// A direction that was sent and not answered yet
SentInput :: struct {
    request: u32,               // of the reducer call, 0: none
    at: time.Tick,
}

// Where a player is drawn: it follows the position of the database with a delay, so the 20 steps per second of the server look smooth
Smooth :: struct {
    id: u64,
    x, y: f32,
}

Game :: struct {
    connection: st.Connection,
    receive: [1 << 16]u8,
    message: [1 << 16]u8,
    cache: st.Cache,
    slots: [128]st.CacheSlot,
    buckets: [128]i32,
    bytes: [1 << 14]u8,
    events: [64]st.CacheEvent,
    tables_storage: [8]st.CacheTable,
    tables: schema.Tables,
    phase: Phase,
    name: [32]u8,
    name_length: int,
    host: [64]u8,                       // the connection keeps its strings by reference
    host_length: int,
    players: [PLAYERS_MAX]schema.Player,
    player_count: int,
    coins: [COINS_MAX]schema.Coin,
    coin_count: int,
    boosts: [BOOSTS_MAX]schema.Boost,   // speed boosts lying on the field
    boost_count: int,
    boost_began: time.Tick,             // when this client saw its boost start: the database sends the end as a row change, the countdown is counted from here
    boost_until: st.Timestamp,          // the `until` of our effect row: a second boost changes it, and the countdown starts again
    boosted: bool,                      // our player has a speed boost now (a row of `effect` with our identity): the prediction moves it faster
    records: [RECORDS_MAX]schema.Record, // what every person has done over all sessions (also of people who are not on the field now), by the order of the cache
    record_count: int,
    rounds: [1]schema.Round,            // the single row of the round: its number, the steps left and the winner of the last one
    round_count: int,
    smooth: [PLAYERS_MAX]Smooth,
    input_dx, input_dy: i8,
    sent_dx, sent_dy: i8,
    sent: [SENT_INPUTS]SentInput,       // by request id
    input_delay_ms: f32,                // from sending a direction until the database answers, with our row (there and back through every hop, smoothed), 0: not measured yet
    held: [HELD_RUNS]HeldRun,           // what was held lately, a ring: our own player is drawn ahead of the database by it
    held_newest: int,
    error: string,                      // the last refusal of the server (a reducer result) or of the connection
    picked_up: int,                     // coins that disappeared from the field since the start (for sounds and effects: read and reset)
    opened: time.Tick,                  // when `GameOpen` was called
    greeted_ms: f32,                    // how long after that the server greeted us (InitialConnection), 0: not yet
    synced_ms: f32,                     // and how long until the first rows of the database came (SubscribeApplied): the field is drawn from then on, 0: not yet
}

// How long the game has been waiting for the first rows of the database, in milliseconds (0 once they came): what a window shows instead of an empty field
GameWaitingMs :: proc(game: ^Game) -> f32 {
    if game.phase == .CLOSED || game.synced_ms > 0 { return 0 }
    return f32(time.duration_milliseconds(time.tick_since(game.opened)))
}

GameName :: proc(game: ^Game) -> string {
    return string(game.name[:game.name_length])
}

// Connects. The phases follow in GamePoll. False when the socket could not be opened.
// `token`: the ID token of a signed in player (oidc, see spacetimedb/auth.odin): the identity is then the one of the person, the same in every game. `refresh` (with `refresh_user`) renews it at a reconnect.
GameOpen :: proc(game: ^Game, endpoint: st.Endpoint, name: string, token: string = "", refresh: proc(user: rawptr) -> string = nil, refresh_user: rawptr = nil) -> bool {
    game^ = {}
    game.opened = time.tick_now()
    game.name_length = copy(game.name[:], name)
    game.host_length = copy(game.host[:], endpoint.host)
    st.CacheInit(&game.cache, {slots = game.slots[:], buckets = game.buckets[:], bytes = game.bytes[:], events = game.events[:], tables = game.tables_storage[:]})
    game.tables = schema.TablesAdd(&game.cache)
    config: st.ConnectionConfig = {endpoint = {host = string(game.host[:game.host_length]), port = endpoint.port, secure = endpoint.secure}, database = "arena", token = token, refresh = refresh, refresh_user = refresh_user}
    if !st.ConnectionOpen(&game.connection, config, game.receive[:], game.message[:]) {
        game.error = game.connection.error
        return false
    }
    game.phase = .CONNECTING
    return true
}

GameClose :: proc(game: ^Game) {
    if game.phase != .CLOSED { st.ConnectionClose(&game.connection) }
    game.phase = .CLOSED
}

// The all time record of this client's person (its identity), when the database has one
GameMyRecord :: proc(game: ^Game) -> (record: ^schema.Record, found: bool) {
    for i in 0 ..< game.record_count {
        if game.records[i].owner == game.connection.identity { return &game.records[i], true }
    }
    return nil, false
}

// The seconds a boost of ours has left (0 without one): counted from when this client saw it begin, so it is as exact as the delay of the row (a second boost taken while one runs
// is not told apart from the first: the countdown then reaches 0 early and the row ends it later)
GameBoostLeft :: proc(game: ^Game) -> f32 {
    if !game.boosted { return 0 }
    return max(BOOST_SECONDS - f32(time.duration_seconds(time.tick_since(game.boost_began))), 0.05)
}

// The round that is being played: its number, the seconds left (the row is written once a second) and the winner of the last round ('' when nobody took a coin)
GameRound :: proc(game: ^Game) -> (round: ^schema.Round, seconds_left: int, found: bool) {
    if game.round_count == 0 { return nil, 0, false }
    return &game.rounds[0], int(game.rounds[0].left + STEPS_PER_SECOND - 1) / STEPS_PER_SECOND, true
}

// The identity of this client and its row, when it has joined
GameMe :: proc(game: ^Game) -> (player: ^schema.Player, found: bool) {
    for i in 0 ..< game.player_count {
        if game.players[i].owner == game.connection.identity { return &game.players[i], true }
    }
    return nil, false
}

// The token to keep: with it the next start is the same player (the same identity owns the same row)
GameToken :: proc(game: ^Game) -> string {
    return st.ConnectionToken(&game.connection)
}

// Reads what the network has, keeps the cache and the lists for drawing up to date, reconnects when the connection was lost. Once a frame.
GamePoll :: proc(game: ^Game) {
    if game.phase == .CLOSED { return }
    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    coins_before: int = game.coin_count
    for {
        message, got := st.ConnectionPoll(&game.connection, allocator)
        if !got { break }
        st.CacheApply(&game.cache, message)
        #partial switch value in message {
        case st.InitialConnection:
            game.greeted_ms = max(f32(time.duration_milliseconds(time.tick_since(game.opened))), 1)
            schema.SubscribeAll(&game.connection, 1)
            schema.CallJoin(&game.connection, GameName(game))
            game.phase = .JOINING
        case st.SubscribeApplied:
            game.phase = .PLAYING
            if game.synced_ms == 0 { game.synced_ms = max(f32(time.duration_milliseconds(time.tick_since(game.opened))), 1) }
        case st.ReducerResult:
            inputAnswered(game, value.request_id)
            if value.outcome == .ERROR {
                reader: st.Reader = st.ReaderMake(value.value)
                game.error = st.ReadString(&reader)
            }
        }
    }
    if game.connection.dropped {
        game.phase = .LOST
        if st.ConnectionMaintain(&game.connection) {
            st.CacheClear(&game.cache)
            game.tables = schema.TablesAdd(&game.cache)
            game.phase = .CONNECTING
            game.sent_dx, game.sent_dy = 0, 0
        }
    }
    game.player_count = len(st.CacheCollect(&game.cache, game.tables.player, schema.PlayerRead, game.players[:]))
    game.coin_count = len(st.CacheCollect(&game.cache, game.tables.coin, schema.CoinRead, game.coins[:]))
    game.boost_count = len(st.CacheCollect(&game.cache, game.tables.boost, schema.BoostRead, game.boosts[:]))
    effects: [PLAYERS_MAX]schema.Effect
    boosted_before: bool = game.boosted
    game.boosted = false
    for effect in st.CacheCollect(&game.cache, game.tables.effect, schema.EffectRead, effects[:]) {
        if effect.owner == game.connection.identity {
            game.boosted = true
            if !boosted_before || effect.until != game.boost_until { game.boost_began = time.tick_now() }
            game.boost_until = effect.until
        }
    }
    game.record_count = len(st.CacheCollect(&game.cache, game.tables.record, schema.RecordRead, game.records[:]))
    game.round_count = len(st.CacheCollect(&game.cache, game.tables.round, schema.RoundRead, game.rounds[:]))
    for event in st.CacheEvents(&game.cache) {
        if event.table == game.tables.coin && event.kind == .DELETE { game.picked_up += 1 }
    }
    st.CacheClearEvents(&game.cache)
    _ = coins_before
}

// A jump of `DASH_DISTANCE` units in the direction that is held, for a coin of this round: the database decides (it refuses without a coin or a direction, `game.error` says why).
// The held direction is sent first, so the jump goes where the keys point now.
GameDash :: proc(game: ^Game) {
    if game.phase != .PLAYING { return }
    schema.CallDash(&game.connection)
}

// The direction that is held (each -1, 0 or 1): sent to the database when it changed
GameInput :: proc(game: ^Game, dx: i8, dy: i8) {
    game.input_dx, game.input_dy = dx, dy
    if game.phase != .PLAYING || (dx == game.sent_dx && dy == game.sent_dy) { return }
    request: u32 = schema.CallSetInput(&game.connection, dx, dy)
    if request == 0 { return }
    game.sent_dx, game.sent_dy = dx, dy
    game.sent[request % SENT_INPUTS] = {request = request, at = time.tick_now()}
}

// The answer to a reducer call: when it is one of our inputs, that is how long an input takes. By its number, so a quick tap is not timed by the answer to the one before.
@(private)
inputAnswered :: proc(game: ^Game, request: u32) {
    sent: ^SentInput = &game.sent[request % SENT_INPUTS]
    if request == 0 || sent.request != request { return }
    sent.request = 0
    took: f32 = max(f32(time.duration_milliseconds(time.tick_since(sent.at))), 1)
    game.input_delay_ms = took if game.input_delay_ms == 0 else game.input_delay_ms * 0.7 + took * 0.3
}

// Moves what is drawn towards where the database has the players (`dt` in seconds). The others are eased towards their rows; our own player moves at once with what is held and is pulled
// towards where the database will have it (`ownTarget`), so it does not wait for the server to answer.
GameSmooth :: proc(game: ^Game, dt: f32) {
    follow: f32 = min(1, dt * 14)
    remember(game, dt)
    me, joined := GameMe(game)
    for i in 0 ..< game.player_count {
        player: ^schema.Player = &game.players[i]
        slot: ^Smooth
        for &entry in game.smooth {
            if entry.id == player.id { slot = &entry }
        }
        if slot == nil {
            for &entry in game.smooth {
                if entry.id == 0 {
                    slot = &entry
                    slot^ = {id = player.id, x = player.x, y = player.y}
                    break
                }
            }
        }
        if slot == nil { continue }
        if joined && player.id == me.id && game.phase == .PLAYING {
            target_x, target_y: f32 = ownTarget(game, player)
            speed: f32 = PLAYER_SPEED * (BOOST_FACTOR if game.boosted else 1)
            slot.x, slot.y = field.Move(slot.x, slot.y, f32(game.input_dx) * speed * dt, f32(game.input_dy) * speed * dt)
            off_x, off_y: f32 = target_x - slot.x, target_y - slot.y
            // the database moves in steps, so a tap ends a few units off: pulling the dot there after the key is let go is seen, doing it with the next move is not
            resting: bool = game.input_dx == 0 && game.input_dy == 0 && off_x * off_x + off_y * off_y < REST_SLACK * REST_SLACK
            if resting { continue }
            correct: f32 = min(1, dt * 8)
            slot.x += (target_x - slot.x) * correct
            slot.y += (target_y - slot.y) * correct
            continue
        }
        slot.x += (player.x - slot.x) * follow
        slot.y += (player.y - slot.y) * follow
    }
    // forget the players that left
    for &entry in game.smooth {
        if entry.id == 0 { continue }
        present: bool
        for i in 0 ..< game.player_count { if game.players[i].id == entry.id { present = true } }
        if !present { entry = {} }
    }
}

@(private)
remember :: proc(game: ^Game, dt: f32) {
    run: ^HeldRun = &game.held[game.held_newest]
    if run.dx != game.input_dx || run.dy != game.input_dy {
        game.held_newest = (game.held_newest + 1) % HELD_RUNS
        run = &game.held[game.held_newest]
        run^ = {dx = game.input_dx, dy = game.input_dy}
    }
    run.seconds = min(run.seconds + dt, 10)     // no more than any delay that is predicted
}

// The row of our player is as old as the input delay: what was held in that time is not in it yet
@(private)
ownTarget :: proc(game: ^Game, player: ^schema.Player) -> (x: f32, y: f32) {
    delay_ms: f32 = game.input_delay_ms if game.input_delay_ms > 0 else DELAY_GUESS_MS
    left: f32 = min(delay_ms + TICK_LAG_MS, 600) / 1000
    x, y = player.x, player.y
    for back in 0 ..< HELD_RUNS {
        run: HeldRun = game.held[(game.held_newest - back + HELD_RUNS) % HELD_RUNS]
        seconds: f32 = min(run.seconds, left)
        speed: f32 = PLAYER_SPEED * (BOOST_FACTOR if game.boosted else 1)
        x, y = field.Move(x, y, f32(run.dx) * speed * seconds, f32(run.dy) * speed * seconds)
        left -= seconds
        if left <= 0 { break }
    }
    return x, y
}

// The direction for a player at (x, y) to walk to the target around the walls (a bot or a test that goes to a coin): `field.Direction`.
GameSteer :: proc(x, y, target_x, target_y: f32) -> (dx: i8, dy: i8) {
    return field.Direction(x, y, target_x, target_y)
}

// Where to draw a player
GamePosition :: proc(game: ^Game, player: ^schema.Player) -> (x: f32, y: f32) {
    for entry in game.smooth {
        if entry.id == player.id && entry.id != 0 { return entry.x, entry.y }
    }
    return player.x, player.y
}

// A server that answers `delay` late, played without one: our dot moves on the first frame, stays with the held key and does not go back when it is let go
@(test)
test_our_own_player_does_not_wait_for_the_server :: proc(t: ^testing.T) {
    game: ^Game = new(Game)
    defer free(game)
    game.phase = .PLAYING
    game.player_count = 1
    game.players[0] = {id = 1, x = 100, y = 300}       // its owner is the identity of the connection: both zero
    DELAY :: 0.2
    game.input_delay_ms = DELAY * 1000 - TICK_LAG_MS
    DT :: f32(1.0 / 60.0)
    HELD :: 60              // frames the key is down
    GameSmooth(game, DT)    // the first frame places the dot
    for frame in 1 ..= 100 {
        game.input_dx = 1 if frame <= HELD else 0
        shown: f32 = clamp(f32(frame) * DT - DELAY, 0, f32(HELD) * DT)                 // how long the row has moved
        game.players[0].x = 100 + PLAYER_SPEED * f32(int(shown * 20)) / 20             // in the steps of the server
        GameSmooth(game, DT)
        x, _ := GamePosition(game, &game.players[0])
        wanted: f32 = 100 + PLAYER_SPEED * f32(min(frame, HELD)) * DT
        if frame == 1 { testing.expect(t, x > 101, "moves at once") }
        testing.expectf(t, abs(x - wanted) < 8, "frame %d: drawn at %.1f, the key says %.1f", frame, x, wanted)
    }
}

// A tap the server's steps missed leaves the dot where it was drawn; a real difference (the server did not move us) is still corrected
@(test)
test_a_tap_does_not_slide_back :: proc(t: ^testing.T) {
    game: ^Game = new(Game)
    defer free(game)
    game.phase = .PLAYING
    game.player_count = 1
    game.players[0] = {id = 1, x = 100, y = 300}
    game.input_delay_ms = 100
    DT :: f32(1.0 / 60.0)
    GameSmooth(game, DT)
    furthest: f32 = 100
    for frame in 1 ..= 40 {
        game.input_dx = 1 if frame <= 4 else 0             // the row never moves
        GameSmooth(game, DT)
        x, _ := GamePosition(game, &game.players[0])
        testing.expectf(t, x >= furthest - 0.01, "frame %d: went back from %.2f to %.2f", frame, furthest, x)
        furthest = max(furthest, x)
    }
    testing.expect(t, furthest > 105 && furthest < 100 + REST_SLACK, "the tap shows")
    game.players[0].x = 200
    for _ in 0 ..< 60 { GameSmooth(game, DT) }
    x, _ := GamePosition(game, &game.players[0])
    testing.expectf(t, abs(x - 200) <= REST_SLACK, "a big difference is corrected: %.1f", x)
}

// The delay is timed by the number of the call, so the answer to an older tap does not count for a newer one
@(test)
test_an_answer_times_its_own_input :: proc(t: ^testing.T) {
    game: ^Game = new(Game)
    defer free(game)
    old: time.Tick = time.tick_add(time.tick_now(), -200 * time.Millisecond)
    game.sent[7 % SENT_INPUTS] = {request = 7, at = old}
    game.sent[8 % SENT_INPUTS] = {request = 8, at = time.tick_now()}
    inputAnswered(game, 7)
    testing.expectf(t, game.input_delay_ms >= 200 && game.input_delay_ms < 260, "%.0f ms", game.input_delay_ms)
    before: f32 = game.input_delay_ms
    inputAnswered(game, 7)                                  // answered already
    inputAnswered(game, 7 + SENT_INPUTS)                    // another call in the same place
    testing.expect_value(t, game.input_delay_ms, before)
}

@(test)
test_steering_gets_around_the_walls :: proc(t: ^testing.T) {
    // from and to, with a wall (or the block in the middle) between
    pairs: [9][4]f32 = {{400, 200, 600, 200}, {620, 330, 450, 330}, {300, 300, 500, 300}, {450, 300, 340, 300}, {240, 100, 240, 440}, {678, 263, 569, 450}, {678, 263, 545, 453}, {678, 263, 479, 494}, {678, 263, 585, 541}}
    for pair in pairs {
        x, y: f32 = pair[0], pair[1]
        arrived: bool
        for _ in 0 ..< 900 {
            dx, dy := GameSteer(x, y, pair[2], pair[3])
            x, y = field.Move(x, y, f32(dx) * 6, f32(dy) * 6)
            if (x - pair[2]) * (x - pair[2]) + (y - pair[3]) * (y - pair[3]) < 22 * 22 { arrived = true; break }
        }
        testing.expectf(t, arrived, "from (%v, %v) to (%v, %v): stopped at (%v, %v)", pair[0], pair[1], pair[2], pair[3], x, y)
    }
}

// Every spot of the field where a coin can lie (where a player can stand) is reached from several starts: nothing a coin can be placed at traps a walking bot (one did, next to a wall)
@(test)
test_steering_reaches_every_coin_spot :: proc(t: ^testing.T) {
    starts: [3][2]f32 = {{60, 60}, {400, 540}, {678, 263}}
    failures: int
    for start in starts {
        for target_y: f32 = 20; target_y <= 580; target_y += 40 {
            for target_x: f32 = 20; target_x <= 780; target_x += 40 {
                if field.Blocked(target_x, target_y) { continue }
                x, y: f32 = start[0], start[1]
                arrived: bool
                for _ in 0 ..< 1200 {
                    dx, dy := GameSteer(x, y, target_x, target_y)
                    x, y = field.Move(x, y, f32(dx) * 6, f32(dy) * 6)
                    if (x - target_x) * (x - target_x) + (y - target_y) * (y - target_y) < 22 * 22 { arrived = true; break }
                }
                if !arrived && failures < 5 {
                    testing.expectf(t, false, "from (%v, %v) to (%v, %v): stopped at (%v, %v)", start[0], start[1], target_x, target_y, x, y)
                }
                if !arrived { failures += 1 }
            }
        }
    }
    testing.expect_value(t, failures, 0)
}
