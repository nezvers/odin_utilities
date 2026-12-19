#+build !js
package arena_example

// AN EXAMPLE of a game on the generic parts of the extension: the arena (odin_utilities/spacetimedb/arena) for Godot. The networking is `spacetimedb/session`'s `Lobby` (the same object that
// the generic class `SpacetimeDBLobby` of the extension wraps): this file only adds what the arena knows, its database and module, the game client (the rows of `player` and `coin`, the
// smoothing, the input) and a packed `snapshot` of the field. A game of your own does the same with its own client logic, or uses `SpacetimeDBLobby` + `SpacetimeDBClient` from GDScript
// (test_lobby.gd shows that with a different module). Drop this package and its line in entry.odin to leave the example out of a library build.
//
// The class `ArenaClient` (a RefCounted): `update` once a frame, `set_input` with the held direction, draw `snapshot`. No thread, no callback into Godot.
//
// The snapshot (a PackedByteArray, little endian: read it with a StreamPeerBuffer):
//     u32 game phase (see GamePhase), u32 players, u32 coins, u32 coins picked up since the start, u64 id of this player (0: not joined yet)
//     per player: u64 id, f32 x, f32 y (where to draw: smoothed), u32 score, u32 hue (0..255), u8 name length, the name
//     per coin: u64 id, f32 x, f32 y
//     then (added later, a reader that stops after the coins still works): u32 boosts, per boost f32 x, f32 y, then u8 1 when this player has a speed boost
// The field is 800 x 600 (arena_game FIELD_WIDTH, FIELD_HEIGHT).

import "core:encoding/endian"
import "core:strings"
import ge "../../../godot_extension"
import "../../../spacetimedb"
import game_lib "../../../spacetimedb/arena/game"
import "../../../spacetimedb/session"
import "../connections"

ARENA_DATABASE :: "arena"

// What `phase()` says: where the whole thing is
ArenaPhase :: enum u8 {
    IDLE,               // nothing started
    CONNECTING,         // a guest: the p2p connection to the host is being made (`stage()` and `notice()` tell the steps)
    PLAYING,            // the game client is open (`game_phase()` tells whether the first rows came)
    FAILED,             // `error()` says why; `leave()` goes back to IDLE
}

// The bits of the `flags` of `host` and `join`
FLAG_P2P :: 1           // host: make an invite for friends (without it the game is solo; the server is the same)
FLAG_RELAY :: 2         // host: also use a free DERP relay (a friend joins with the room name or the one code, even behind strict NATs)
FLAG_INTERNET :: 4      // host and join: find the public address with STUN (needs the internet)
FLAG_LOOPBACK :: 8      // host and join: also offer 127.0.0.1 (two programs on one computer: tests)

SNAPSHOT_MAX :: 8192

Arena :: struct {
    phase: ArenaPhase,
    lobby: session.Lobby,
    game: ^game_lib.Game,
    name: string,                       // heap copy
    server_folder: string,              // heap copy, "" for the built server of the library
    relays: string,                     // heap copy, the game's own relays ("": the public ones)
    relays_or_public: bool,
    snapshot: [SNAPSHOT_MAX]u8,
    picked_up: int,
    object: rawptr,                     // the engine object, for the signals of the Node flavour
    told_phase: ArenaPhase,
    told_guests: int,
}

@(private = "file")
arenaOf :: proc(instance: rawptr) -> ^Arena {
    return cast(^Arena)instance
}

// The game client opens on the endpoint of the lobby: a host's own server, a guest's tunnel
@(private = "file")
arenaOpenGame :: proc(arena: ^Arena) -> bool {
    arena.game = new(game_lib.Game)
    if !game_lib.GameOpen(arena.game, arena.lobby.endpoint, arena.name) {
        arena.lobby.failed = true
        copy(arena.lobby.error[:], arena.game.error)
        arena.lobby.error_length = len(arena.game.error)
        arena.phase = .FAILED
        return false
    }
    arena.phase = .PLAYING
    return true
}

// Goes back to IDLE: closes the game first, then the lobby (the server, the link)
@(private = "file")
arenaLeave :: proc(arena: ^Arena) {
    if arena.game != nil {
        game_lib.GameClose(arena.game)
        free(arena.game)
        arena.game = nil
    }
    session.LobbyLeave(&arena.lobby)
    delete(arena.name)
    arena.name = ""
    arena.picked_up = 0
    arena.phase = .IDLE
}

@(private = "file")
arenaFail :: proc(arena: ^Arena) {
    arena.phase = .FAILED
}

// Starts the server with the game (a second or two: the call blocks), makes the invite for friends when asked, and opens the game on the server. False with `error()` set.
@(private = "file")
arenaHost :: proc(arena: ^Arena, name: string, root: string, port: int, flags: int, module: string) -> bool {
    arenaLeave(arena)
    arena.name = strings.clone(name if name != "" else "player")
    options: session.HostOptions = {
        root = root if root != "" else "arena_server", port = port, name = arena.name, database = ARENA_DATABASE,
        module_path = module if module != "" else spacetimedb.FixturePath("arena-odin"), server_folder = arena.server_folder, relays = arena.relays, relays_or_public = arena.relays_or_public,
        internet = flags & FLAG_P2P != 0 && flags & FLAG_INTERNET != 0,
        derp = flags & FLAG_P2P != 0 && flags & FLAG_RELAY != 0,
        loopback = flags & FLAG_LOOPBACK != 0,
    }
    if !session.LobbyHost(&arena.lobby, options) {
        arenaFail(arena)
        return false
    }
    return arenaOpenGame(arena)
}

// Begins joining a host by the code of its invite or by its room name; `update` goes on until the game is open. False with `error()` set.
@(private = "file")
arenaJoin :: proc(arena: ^Arena, code: string, name: string, flags: int) -> bool {
    arenaLeave(arena)
    arena.name = strings.clone(name if name != "" else "player")
    if !session.LobbyJoin(&arena.lobby, code, ARENA_DATABASE, {name = arena.name, relays = arena.relays, internet = flags & FLAG_INTERNET != 0, loopback = flags & FLAG_LOOPBACK != 0}) {
        arenaFail(arena)
        return false
    }
    arena.phase = .CONNECTING
    return true
}

// Once a frame: the lobby (link, tunnel, stages), the game client and the smoothing of the players
@(private = "file")
arenaUpdate :: proc(arena: ^Arena, delta_ms: int) {
    if arena.phase == .IDLE || arena.phase == .FAILED { return }
    session.LobbyUpdate(&arena.lobby)
    if arena.lobby.failed {
        arenaFail(arena)
        return
    }
    if arena.phase == .CONNECTING && arena.lobby.ready && !arenaOpenGame(arena) { return }
    if arena.phase == .PLAYING {
        game_lib.GamePoll(arena.game)
        game_lib.GameSmooth(arena.game, f32(delta_ms) / 1000)
        arena.picked_up += arena.game.picked_up
        arena.game.picked_up = 0
    }
}

@(private = "file")
arenaSnapshot :: proc(arena: ^Arena) -> []u8 {
    buffer: []u8 = arena.snapshot[:]
    at: int
    put32 :: proc(buffer: []u8, at: ^int, value: u32) {
        endian.put_u32(buffer[at^:], .Little, value)
        at^ += 4
    }
    putf :: proc(buffer: []u8, at: ^int, value: f32) {
        endian.put_f32(buffer[at^:], .Little, value)
        at^ += 4
    }
    put64 :: proc(buffer: []u8, at: ^int, value: u64) {
        endian.put_u64(buffer[at^:], .Little, value)
        at^ += 8
    }
    game: ^game_lib.Game = arena.game
    if game == nil || arena.phase != .PLAYING {
        put32(buffer, &at, u32(game_lib.Phase.CLOSED))
        put32(buffer, &at, 0)
        put32(buffer, &at, 0)
        put32(buffer, &at, 0)
        put64(buffer, &at, 0)
        return buffer[:at]
    }
    put32(buffer, &at, u32(game.phase))
    put32(buffer, &at, u32(game.player_count))
    put32(buffer, &at, u32(game.coin_count))
    put32(buffer, &at, u32(arena.picked_up))
    me_id: u64
    if me, found := game_lib.GameMe(game); found { me_id = me.id }
    put64(buffer, &at, me_id)
    for i in 0 ..< game.player_count {
        player := &game.players[i]
        x, y := game_lib.GamePosition(game, player)
        put64(buffer, &at, player.id)
        putf(buffer, &at, x)
        putf(buffer, &at, y)
        put32(buffer, &at, player.score)
        put32(buffer, &at, u32(player.hue))
        length: int = min(len(player.name), 255)
        buffer[at] = u8(length)
        at += 1
        copy(buffer[at:], player.name[:length])
        at += length
    }
    for i in 0 ..< game.coin_count {
        coin := &game.coins[i]
        put64(buffer, &at, coin.id)
        putf(buffer, &at, coin.x)
        putf(buffer, &at, coin.y)
    }
    put32(buffer, &at, u32(game.boost_count))
    for i in 0 ..< game.boost_count {
        putf(buffer, &at, game.boosts[i].x)
        putf(buffer, &at, game.boosts[i].y)
    }
    buffer[at] = 1 if game.boosted else 0
    at += 1
    return buffer[:at]
}

@(private = "file")
arenaCreate :: proc() -> rawptr {
    return new(Arena)
}

@(private = "file")
arenaBind :: proc(instance: rawptr, object: rawptr) {
    arenaOf(instance).object = object
}

@(private = "file")
arenaDestroy :: proc(instance: rawptr) {
    arenaLeave(arenaOf(instance))
    delete(arenaOf(instance).server_folder)
    delete(arenaOf(instance).relays)
    free(instance)
}

// One table of methods for both flavours: a RefCounted that a script updates, and a Node that updates itself
arena_methods := [?]ge.Method{
        // host(name, root, port, flags, module): `root` is the folder of the server (OS.get_user_data_dir() + "/arena_server"), `port` 0 is 3000, `module` "" is the built module of the library
        {"host", {.STRING, .STRING, .INT, .INT, .STRING}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            return ge.ValueBool(arenaHost(arenaOf(instance), string(a[0].text), string(a[1].text), int(a[2].number), int(a[3].number), string(a[4].text)))
        }},
        // set_server_folder(folder): where the two programs of the server are, for an exported game that ships them ("": the built ones of the library)
        {"set_server_folder", {.STRING}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arena: ^Arena = arenaOf(instance)
            delete(arena.server_folder)
            arena.server_folder = strings.clone(string(a[0].text))
            return {}
        }},
        // set_relays(names, public_too): relays of your own, as for SpacetimeDBLobby. Before `host` and `join`.
        {"set_relays", {.STRING, .BOOL}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arena: ^Arena = arenaOf(instance)
            delete(arena.relays)
            arena.relays, arena.relays_or_public = strings.clone(string(a[0].text)), a[1].number != 0
            return {}
        }},
        // join(code, name, flags): `code` is an invite code or a room name
        {"join", {.STRING, .STRING, .INT}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            return ge.ValueBool(arenaJoin(arenaOf(instance), string(a[0].text), string(a[1].text), int(a[2].number)))
        }},
        {"update", {.INT}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arenaUpdate(arenaOf(instance), int(a[0].number))
            return {}
        }},
        // set_input(dx, dy): the direction that is held, each -1, 0 or 1
        {"set_input", {.INT, .INT}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arena: ^Arena = arenaOf(instance)
            if arena.game != nil { game_lib.GameInput(arena.game, i8(clamp(a[0].number, -1, 1)), i8(clamp(a[1].number, -1, 1))) }
            return {}
        }},
        // input_delay(): ms from sending a direction until the database answers, -1 until measured
        {"input_delay", {}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arena: ^Arena = arenaOf(instance)
            delay: f32 = arena.game.input_delay_ms if arena.game != nil else 0
            return ge.ValueInt(i64(delay + 0.5) if delay > 0 else -1)
        }},
        {"leave", {}, .NONE, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arenaLeave(arenaOf(instance))
            return {}
        }},
        {"phase", {}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueInt(i64(arenaOf(instance).phase)) }},
        // the step of the p2p connection: 0 idle, 1 gathering addresses, 2 waiting for the relay, 3 finding a room, 4 ready (a host: the invite is made; a guest: the reply is made), 5 connected, 6 failed
        {"stage", {}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueInt(i64(session.LobbyStage(&arenaOf(instance).lobby))) }},
        // the phase of the game client: 0 closed, 1 connecting, 2 joining (waiting for the first rows), 3 playing, 4 connection lost
        {"game_phase", {}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arena: ^Arena = arenaOf(instance)
            return ge.ValueInt(i64(arena.game.phase) if arena.game != nil else 0)
        }},
        {"waiting_ms", {}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            arena: ^Arena = arenaOf(instance)
            return ge.ValueInt(i64(game_lib.GameWaitingMs(arena.game)) if arena.game != nil else 0)
        }},
        {"invite", {}, .STRING, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueText(session.LobbyInvite(&arenaOf(instance).lobby)) }},
        {"room", {}, .STRING, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueText(session.LobbyRoom(&arenaOf(instance).lobby)) }},
        {"reply", {}, .STRING, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueText(session.LobbyReply(&arenaOf(instance).lobby)) }},
        // connections(): as SpacetimeDBLobby has it, one {name, path, ping} per friend that is connected (a guest: the host)
        {"connections", {}, .ARRAY, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return connections.ConnectionsValue(&arenaOf(instance).lobby) }},
        {"notice", {}, .STRING, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueText(session.LobbyNotice(&arenaOf(instance).lobby)) }},
        {"error", {}, .STRING, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueText(session.LobbyError(&arenaOf(instance).lobby)) }},
        // accept_reply(text): a host pastes the reply code of a friend (needed when the invite names no relay)
        {"accept_reply", {.STRING}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueBool(session.LobbyAcceptReply(&arenaOf(instance).lobby, string(a[0].text))) }},
        // a guest whose invite names no relay has to send its `reply()` back to the host
        {"needs_reply", {}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueBool(session.LobbyNeedsReply(&arenaOf(instance).lobby)) }},
        // a host whose relay is up: a friend needs only the invite (or the room name), no reply
        {"relay_ready", {}, .BOOL, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueBool(session.LobbyRelayReady(&arenaOf(instance).lobby)) }},
        // friends whose connection is made
        {"guests", {}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value { return ge.ValueInt(i64(session.LobbyGuests(&arenaOf(instance).lobby))) }},
        // what a pasted text is: 0 empty, 1 not a code, 2 an invite, 3 a reply, 4 a room name
        {"code_kind", {.STRING}, .INT, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            kind, _, _ := session.CodeInspect(string(a[0].text))
            return ge.ValueInt(i64(kind))
        }},
        // who made the code (the name in it, or the room name)
        {"code_from", {.STRING}, .STRING, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            return ge.ValueText(session.LobbyCodeFrom(&arenaOf(instance).lobby, string(a[0].text)))
        }},
        {"snapshot", {}, .BYTES, proc(instance: rawptr, a: []ge.Value) -> ge.Value {
            return {kind = .BYTES, text = arenaSnapshot(arenaOf(instance))}
        }},
}

arena_class: ge.Class = {
    name = "ArenaClient",
    parent = "RefCounted",
    create = arenaCreate,
    destroy = arenaDestroy,
    bind = arenaBind,
    methods = arena_methods[:],
}

arena_signals := [?]ge.Signal{
    {"phase_changed", {.INT}},          // the new `phase()`: 1 connecting, 2 playing, 3 failed, 0 back to idle
    {"guest_count_changed", {.INT}},    // a host: friends whose connection is made
    {"failed", {.STRING}},              // the text of `error()`
}

// The Node flavour: add it to the tree and it updates every frame by itself (the delta comes from the engine) and leaves when it leaves the tree. Same methods as ArenaClient, `update` is not needed.
arena_node_class: ge.Class = {
    name = "ArenaClientNode",
    parent = "Node",
    create = arenaCreate,
    destroy = arenaDestroy,
    bind = arenaBind,
    signals = arena_signals[:],
    methods = arena_methods[:],
    virtuals = {
        {"_process", proc(instance: rawptr, delta: f64) { arenaNodeUpdate(arenaOf(instance), delta) }},
        {"_exit_tree", proc(instance: rawptr, delta: f64) { arenaLeave(arenaOf(instance)) }},
    },
}

@(private = "file")
arenaNodeUpdate :: proc(arena: ^Arena, delta: f64) {
    arenaUpdate(arena, int(delta * 1000))
    if arena.phase != arena.told_phase {
        arena.told_phase = arena.phase
        ge.Emit(arena.object, "phase_changed", {ge.ValueInt(i64(arena.phase))})
        if arena.phase == .FAILED { ge.Emit(arena.object, "failed", {ge.ValueText(session.LobbyError(&arena.lobby))}) }
    }
    guests: int = session.LobbyGuests(&arena.lobby)
    if guests != arena.told_guests {
        arena.told_guests = guests
        ge.Emit(arena.object, "guest_count_changed", {ge.ValueInt(i64(guests))})
    }
}
