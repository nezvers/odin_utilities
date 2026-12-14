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

PLAYERS_MAX :: 16
COINS_MAX :: 32
FIELD_WIDTH :: 800
FIELD_HEIGHT :: 600
PLAYER_SPEED :: 120         // units a second: what arena/module moves a player (SPEED per tick)
TICK_LAG_MS :: 25           // on average an input waits this long for the next step of the server
DELAY_GUESS_MS :: 80        // the input delay used until one is measured
HELD_RUNS :: 32             // changes of direction remembered for the prediction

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
    tables_storage: [4]st.CacheTable,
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
    smooth: [PLAYERS_MAX]Smooth,
    input_dx, input_dy: i8,
    sent_dx, sent_dy: i8,
    input_waiting: bool,                // a direction was sent and our row does not show it yet
    input_sent: time.Tick,
    input_delay_ms: f32,                // from sending a direction until our row shows it (there and back through every hop, smoothed), 0: not measured yet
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
    for event in st.CacheEvents(&game.cache) {
        if event.table == game.tables.coin && event.kind == .DELETE { game.picked_up += 1 }
    }
    st.CacheClearEvents(&game.cache)
    inputArrived(game)
    _ = coins_before
}

// The direction that is held (each -1, 0 or 1): sent to the database when it changed
GameInput :: proc(game: ^Game, dx: i8, dy: i8) {
    game.input_dx, game.input_dy = dx, dy
    if game.phase != .PLAYING || (dx == game.sent_dx && dy == game.sent_dy) { return }
    if schema.CallSetInput(&game.connection, dx, dy) != 0 {
        game.sent_dx, game.sent_dy = dx, dy
        me, joined := GameMe(game)
        game.input_waiting = joined && (me.dx != dx || me.dy != dy)      // a row that has it already would answer at once
        game.input_sent = time.tick_now()
    }
}

// Our row shows the direction that was sent last: that is how long the input took
@(private)
inputArrived :: proc(game: ^Game) {
    if !game.input_waiting { return }
    me, joined := GameMe(game)
    if !joined || me.dx != game.sent_dx || me.dy != game.sent_dy { return }
    game.input_waiting = false
    took: f32 = f32(time.duration_milliseconds(time.tick_since(game.input_sent)))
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
            slot.x = clamp(slot.x + f32(game.input_dx) * PLAYER_SPEED * dt, 0, FIELD_WIDTH)
            slot.y = clamp(slot.y + f32(game.input_dy) * PLAYER_SPEED * dt, 0, FIELD_HEIGHT)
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
        x += f32(run.dx) * PLAYER_SPEED * seconds
        y += f32(run.dy) * PLAYER_SPEED * seconds
        left -= seconds
        if left <= 0 { break }
    }
    return clamp(x, 0, FIELD_WIDTH), clamp(y, 0, FIELD_HEIGHT)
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
