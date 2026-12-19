package main

// The module of the arena game, written in Odin: the whole game runs in the database. Players join with a name, tell the server which way they hold their stick (`set_input`), and a scheduled
// reducer (`tick`, every 50 ms) moves everybody, lets them pick up coins and puts new coins on the field. Clients only send their input and draw the rows they subscribe to (`player`, `coin`).
// Build: `odin run spacetimedb/tool/build_module -- spacetimedb/arena/module spacetimedb/bin/arena-odin.wasm`.

import "../../bsatn"
import sdb "../../module"
import "../field"

FIELD_WIDTH :: field.WIDTH
FIELD_HEIGHT :: field.HEIGHT
SPEED :: 6.0                // units per tick: 120 per second
PICKUP :: 22.0              // distance at which a player takes a coin
COIN_TARGET :: 8
MAX_PLAYERS :: 16
MAX_COINS :: 32
TICK_MICROSECONDS :: 50_000
BOOST_FACTOR :: 2.0         // a player with a speed boost moves this many times as far in a step
BOOST_MICROSECONDS :: 5_000_000     // how long a boost lasts: a one shot scheduled reducer (`expire_boost`) takes it away after this time
BOOST_EVERY_TICKS :: 200    // a boost lies on the field every 10 s while none is there
MAX_BOOSTS :: 2
DASH_COST :: 1              // coins that a dash costs (taken from the score of the round)
DASH_DISTANCE :: 120.0      // units: 20 steps of walking in one jump
ROUND_TICKS :: 1200         // a round lasts a minute; the player with the most coins at its end wins and everybody starts again at 0
ROUND_PUBLISH_TICKS :: 20   // the public row of the round is written once a second, not at every step

Player :: struct {
    id: u64,
    owner: bsatn.Identity,
    name: [32]u8,
    name_length: int,
    x, y: f32,
    dx, dy: i8,
    score: u32,
    hue: u8,
    connection: bsatn.ConnectionId, // the connection that owns the player now: the last one that joined. A person who comes back (the same identity) takes the player over, and the disconnect of
                                    // the OLD connection must not remove it (the identity of a signed in person is the same in every window)
}

Coin :: struct {
    id: u64,
    x, y: f32,
}

// What a person has done over all their sessions, kept when the player leaves the field: the key is the identity, which a signed in person keeps in every window and every game
Record :: struct {
    owner: bsatn.Identity,
    name: [32]u8,
    name_length: int,
    coins: u64,         // every coin ever taken
    best: u32,          // the most coins in one round
    sessions: u32,      // how often the person joined (a join that takes over a running player is not a new session)
    wins: u32,          // rounds won
}

// The round everybody sees (a single row, id 1); `left` counts the steps to its end. `winner` is the last round's.
Round :: struct {
    number: u32,
    left: u32,
    winner: [32]u8,
    winner_length: int,
    winner_score: u32,
}

// A speed boost lying on the field (taken like a coin, then it is gone)
Boost :: struct {
    id: u64,
    x, y: f32,
}

// Who has a speed boost now (one row per person, key = the identity; a second boost renews it). The row is the truth: `tick` moves a player faster while it exists, `expire_boost` deletes it.
Effect :: struct {
    owner: bsatn.Identity,
    until: i64,             // microseconds since the Unix epoch: when the boost ends. A scheduled call that comes for an older boost finds a later time here and leaves the row
}

players, coins, world, ticks, records, rounds, boosts, effects, expiries: sdb.Table

PLAYER_COLUMNS :: []sdb.Column{{"id", .U64, nil}, {"owner", .IDENTITY, nil}, {"name", .STRING, nil}, {"x", .F32, nil}, {"y", .F32, nil}, {"dx", .I8, nil}, {"dy", .I8, nil}, {"score", .U32, nil}, {"hue", .U8, nil}, {"connection", .CONNECTION_ID, nil}}
COIN_COLUMNS :: []sdb.Column{{"id", .U64, nil}, {"x", .F32, nil}, {"y", .F32, nil}}
WORLD_COLUMNS :: []sdb.Column{{"id", .U64, nil}, {"seed", .U64, nil}, {"ticks", .U64, nil}, {"round_start", .U64, nil}, {"round_ticks", .U64, nil}, {"owner", .IDENTITY, nil}}
ROUND_COLUMNS :: []sdb.Column{{"id", .U64, nil}, {"number", .U32, nil}, {"left", .U32, nil}, {"winner", .STRING, nil}, {"winner_score", .U32, nil}}
RECORD_COLUMNS :: []sdb.Column{{"owner", .IDENTITY, nil}, {"name", .STRING, nil}, {"coins", .U64, nil}, {"best", .U32, nil}, {"sessions", .U32, nil}, {"wins", .U32, nil}}
BOOST_COLUMNS :: []sdb.Column{{"id", .U64, nil}, {"x", .F32, nil}, {"y", .F32, nil}}
EFFECT_COLUMNS :: []sdb.Column{{"owner", .IDENTITY, nil}, {"until", .TIMESTAMP, nil}}
EXPIRY_COLUMNS :: []sdb.Column{{"scheduled_id", .U64, nil}, {"scheduled_at", .SCHEDULE_AT, nil}, {"owner", .IDENTITY, nil}}
TICK_COLUMNS :: []sdb.Column{{"scheduled_id", .U64, nil}, {"scheduled_at", .SCHEDULE_AT, nil}}

@(export)
__preinit__10_define :: proc "c" () {
    sdb.Define(define)
}

define :: proc(m: ^sdb.Module) {
    players = sdb.TableAdd(m, "player", PLAYER_COLUMNS, public = true, primary_key = 0, options = {unique = {1}, auto_increment = 0, has_auto_increment = true})
    coins = sdb.TableAdd(m, "coin", COIN_COLUMNS, public = true, primary_key = 0, options = {auto_increment = 0, has_auto_increment = true})
    records = sdb.TableAdd(m, "record", RECORD_COLUMNS, public = true, primary_key = 0)
    rounds = sdb.TableAdd(m, "round", ROUND_COLUMNS, public = true, primary_key = 0)
    boosts = sdb.TableAdd(m, "boost", BOOST_COLUMNS, public = true, primary_key = 0, options = {auto_increment = 0, has_auto_increment = true})
    effects = sdb.TableAdd(m, "effect", EFFECT_COLUMNS, public = true, primary_key = 0)
    expiries = sdb.TableAdd(m, "boost_expiry", EXPIRY_COLUMNS, primary_key = 0, options = {auto_increment = 0, has_auto_increment = true, schedule_reducer = "expire_boost", schedule_column = 1})
    world = sdb.TableAdd(m, "world", WORLD_COLUMNS, primary_key = 0)
    ticks = sdb.TableAdd(m, "tick_schedule", TICK_COLUMNS, primary_key = 0, options = {auto_increment = 0, has_auto_increment = true, schedule_reducer = "tick", schedule_column = 1})
    sdb.ReducerAdd(m, "init", nil, initialise, .INIT)
    sdb.ReducerAdd(m, "identity_connected", nil, connected, .ON_CONNECT)
    sdb.ReducerAdd(m, "identity_disconnected", nil, disconnected, .ON_DISCONNECT)
    sdb.ReducerAdd(m, "join", {{"name", .STRING, nil}}, join)
    sdb.ReducerAdd(m, "set_round_ticks", {{"ticks", .U32, nil}}, set_round_ticks)
    sdb.ReducerAdd(m, "dash", nil, dash)
    sdb.ReducerAdd(m, "set_input", {{"dx", .I8, nil}, {"dy", .I8, nil}}, set_input)
    sdb.ReducerAddScheduled(m, "tick", ticks, tick)
    sdb.ReducerAddScheduled(m, "expire_boost", expiries, expire_boost)
}

// ---- rows ---------------------------------------------------------------------------------------------------------------------------------------------------------

readPlayer :: proc(reader: ^bsatn.Reader) -> Player {
    player: Player
    player.id = bsatn.ReadU64(reader)
    player.owner = bsatn.ReadIdentity(reader)
    name: string = bsatn.ReadString(reader)
    player.name_length = copy(player.name[:], name)
    player.x, player.y = bsatn.ReadF32(reader), bsatn.ReadF32(reader)
    player.dx, player.dy = bsatn.ReadI8(reader), bsatn.ReadI8(reader)
    player.score = bsatn.ReadU32(reader)
    player.hue = bsatn.ReadU8(reader)
    player.connection = bsatn.ReadConnectionId(reader)
    return player
}

writePlayer :: proc(writer: ^bsatn.Writer, player: ^Player) {
    bsatn.WriteU64(writer, player.id)
    bsatn.WriteIdentity(writer, player.owner)
    bsatn.WriteString(writer, string(player.name[:player.name_length]))
    bsatn.WriteF32(writer, player.x)
    bsatn.WriteF32(writer, player.y)
    bsatn.WriteI8(writer, player.dx)
    bsatn.WriteI8(writer, player.dy)
    bsatn.WriteU32(writer, player.score)
    bsatn.WriteU8(writer, player.hue)
    bsatn.WriteConnectionId(writer, player.connection)
}

readRecord :: proc(reader: ^bsatn.Reader) -> Record {
    record: Record
    record.owner = bsatn.ReadIdentity(reader)
    name: string = bsatn.ReadString(reader)
    record.name_length = copy(record.name[:], name)
    record.coins = bsatn.ReadU64(reader)
    record.best = bsatn.ReadU32(reader)
    record.sessions = bsatn.ReadU32(reader)
    record.wins = bsatn.ReadU32(reader)
    return record
}

writeRecord :: proc(writer: ^bsatn.Writer, record: ^Record) {
    bsatn.WriteIdentity(writer, record.owner)
    bsatn.WriteString(writer, string(record.name[:record.name_length]))
    bsatn.WriteU64(writer, record.coins)
    bsatn.WriteU32(writer, record.best)
    bsatn.WriteU32(writer, record.sessions)
    bsatn.WriteU32(writer, record.wins)
}

findRecord :: proc(owner: bsatn.Identity) -> (record: Record, found: bool) {
    Found :: struct {
        record: Record,
        found: bool,
    }
    result: Found
    key: [32]u8
    writer: bsatn.Writer = bsatn.WriterMake(key[:])
    bsatn.WriteIdentity(&writer, owner)
    sdb.TableFind(records, {0}, bsatn.WriterBytes(&writer), &result, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        found: ^Found = cast(^Found)user
        found.record = readRecord(row)
        found.found = true
        return false
    })
    return result.record, result.found
}

// Inserts the record of a person who has none yet, else writes the changed one
saveRecord :: proc(record: ^Record, is_new: bool) -> string {
    row: [128]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    writeRecord(&writer, record)
    if is_new { return sdb.TableInsert(records, bsatn.WriterBytes(&writer)) }
    return sdb.TableUpdate(records, {0}, bsatn.WriterBytes(&writer))
}

findEffect :: proc(owner: bsatn.Identity) -> (effect: Effect, found: bool) {
    Found :: struct {
        effect: Effect,
        found: bool,
    }
    result: Found
    key: [32]u8
    writer: bsatn.Writer = bsatn.WriterMake(key[:])
    bsatn.WriteIdentity(&writer, owner)
    sdb.TableFind(effects, {0}, bsatn.WriterBytes(&writer), &result, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        found: ^Found = cast(^Found)user
        found.effect = {owner = bsatn.ReadIdentity(row), until = bsatn.ReadI64(row)}
        found.found = true
        return false
    })
    return result.effect, result.found
}

// A person gets a boost for `BOOST_MICROSECONDS` from `now`: the effect row is written (or renewed), and the end is scheduled once, as a row of `boost_expiry`
giveBoost :: proc(owner: bsatn.Identity, now: bsatn.Timestamp) -> string {
    until: i64 = i64(now) + BOOST_MICROSECONDS
    row: [48]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    bsatn.WriteIdentity(&writer, owner)
    bsatn.WriteI64(&writer, until)
    _, has := findEffect(owner)
    if has {
        if message := sdb.TableUpdate(effects, {0}, bsatn.WriterBytes(&writer)); message != "" { return message }
    } else {
        if message := sdb.TableInsert(effects, bsatn.WriterBytes(&writer)); message != "" { return message }
    }
    schedule: [64]u8
    schedule_writer: bsatn.Writer = bsatn.WriterMake(schedule[:])
    bsatn.WriteU64(&schedule_writer, 0)
    sdb.WriteScheduleTime(&schedule_writer, bsatn.Timestamp(until))
    bsatn.WriteIdentity(&schedule_writer, owner)
    return sdb.TableInsert(expiries, bsatn.WriterBytes(&schedule_writer))
}

// The scheduled end of one boost (the row is the argument). A person who took another boost meanwhile has a later `until`: that boost has its own call, this one does nothing.
expire_boost :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    _ = bsatn.ReadU64(args)
    _ = bsatn.ReadScheduleAt(args)
    owner: bsatn.Identity = bsatn.ReadIdentity(args)
    if bsatn.ReaderFailed(args) { return "a scheduled boost end has its row" }
    effect, found := findEffect(owner)
    if !found || effect.until > i64(ctx.timestamp) { return "" }
    key: [32]u8
    writer: bsatn.Writer = bsatn.WriterMake(key[:])
    bsatn.WriteIdentity(&writer, owner)
    sdb.TableDeleteBy(effects, {0}, bsatn.WriterBytes(&writer))
    return ""
}

// The player of an identity (the unique index on `owner`)
findPlayer :: proc(owner: bsatn.Identity) -> (player: Player, found: bool) {
    Found :: struct {
        player: Player,
        found: bool,
    }
    result: Found
    key: [32]u8
    writer: bsatn.Writer = bsatn.WriterMake(key[:])
    bsatn.WriteIdentity(&writer, owner)
    sdb.TableFind(players, {1}, bsatn.WriterBytes(&writer), &result, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        found: ^Found = cast(^Found)user
        found.player = readPlayer(row)
        found.found = true
        return false
    })
    return result.player, result.found
}

savePlayer :: proc(player: ^Player) -> string {
    row: [128]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    writePlayer(&writer, player)
    return sdb.TableUpdate(players, {0}, bsatn.WriterBytes(&writer))
}

// ---- the random numbers: a xorshift generator whose state is a row of the private table `world` (so the game is the same for every replica of the database) -----

World :: struct {
    seed: u64,
    ticks: u64,
    round_start: u64,       // the step at which the round began
    round_ticks: u64,       // how many steps it lasts
    owner: bsatn.Identity,  // who published the database (the `init` caller): only that identity changes the length of a round
}

readWorld :: proc() -> World {
    state: World
    sdb.TableScan(world, &state, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        state: ^World = cast(^World)user
        _ = bsatn.ReadU64(row)
        state.seed, state.ticks = bsatn.ReadU64(row), bsatn.ReadU64(row)
        state.round_start, state.round_ticks = bsatn.ReadU64(row), bsatn.ReadU64(row)
        state.owner = bsatn.ReadIdentity(row)
        return false
    })
    return state
}

writeWorldRow :: proc(writer: ^bsatn.Writer, state: World) {
    bsatn.WriteU64(writer, 1)
    bsatn.WriteU64(writer, state.seed)
    bsatn.WriteU64(writer, state.ticks)
    bsatn.WriteU64(writer, state.round_start)
    bsatn.WriteU64(writer, state.round_ticks)
    bsatn.WriteIdentity(writer, state.owner)
}

writeWorld :: proc(state: World) -> string {
    row: [96]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    writeWorldRow(&writer, state)
    return sdb.TableUpdate(world, {0}, bsatn.WriterBytes(&writer))
}

readRound :: proc() -> Round {
    round: Round
    sdb.TableScan(rounds, &round, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        round: ^Round = cast(^Round)user
        _ = bsatn.ReadU64(row)
        round.number, round.left = bsatn.ReadU32(row), bsatn.ReadU32(row)
        name: string = bsatn.ReadString(row)
        round.winner_length = copy(round.winner[:], name)
        round.winner_score = bsatn.ReadU32(row)
        return false
    })
    return round
}

writeRound :: proc(round: ^Round, is_new: bool) -> string {
    row: [96]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    bsatn.WriteU64(&writer, 1)
    bsatn.WriteU32(&writer, round.number)
    bsatn.WriteU32(&writer, round.left)
    bsatn.WriteString(&writer, string(round.winner[:round.winner_length]))
    bsatn.WriteU32(&writer, round.winner_score)
    if is_new { return sdb.TableInsert(rounds, bsatn.WriterBytes(&writer)) }
    return sdb.TableUpdate(rounds, {0}, bsatn.WriterBytes(&writer))
}

// 0 ..< 1
random :: proc(state: ^World) -> f32 {
    x: u64 = state.seed
    x ~= x << 13
    x ~= x >> 7
    x ~= x << 17
    state.seed = x
    return f32(x >> 40) / f32(1 << 24)
}

// ---- reducers ---------------------------------------------------------------------------------------------------------------------------------------------------

initialise :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    row: [96]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    writeWorldRow(&writer, World{seed = 0x9E3779B97F4A7C15, round_ticks = ROUND_TICKS, owner = ctx.sender})
    if message := sdb.TableInsert(world, bsatn.WriterBytes(&writer)); message != "" { return message }
    round: Round = {number = 1, left = ROUND_TICKS}
    if message := writeRound(&round, true); message != "" { return message }
    schedule: [32]u8
    schedule_writer: bsatn.Writer = bsatn.WriterMake(schedule[:])
    bsatn.WriteU64(&schedule_writer, 0)
    sdb.WriteScheduleInterval(&schedule_writer, TICK_MICROSECONDS)
    return sdb.TableInsert(ticks, bsatn.WriterBytes(&schedule_writer))
}

// The owner of the database sets how long a round lasts (a new round begins at once); the tests use it to see a round end in seconds
set_round_ticks :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    length: u32 = bsatn.ReadU32(args)
    if bsatn.ReaderFailed(args) { return "a round lasts a number of steps" }
    state: World = readWorld()
    if ctx.sender != state.owner { return "only the owner of the database sets the round" }
    state.round_ticks = u64(clamp(length, 20, 72000))
    state.round_start = state.ticks
    round: Round = readRound()
    round.left = u32(state.round_ticks)
    if message := writeRound(&round, false); message != "" { return message }
    return writeWorld(state)
}

connected :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    return ""
}

// A player who leaves (or loses the connection) leaves the field. Only the connection that owns the player removes it: when the same identity joined again from another window, the old connection
// that the server only now notices as gone is not the owner any more.
disconnected :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    player, exists := findPlayer(ctx.sender)
    if !exists || player.connection != ctx.connection { return "" }
    key: [32]u8
    writer: bsatn.Writer = bsatn.WriterMake(key[:])
    bsatn.WriteIdentity(&writer, ctx.sender)
    sdb.TableDeleteBy(players, {1}, bsatn.WriterBytes(&writer))
    return ""
}

join :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    name: string = bsatn.ReadString(args)
    if bsatn.ReaderFailed(args) || len(name) == 0 || len(name) > 24 { return "a player needs a name of 1 to 24 letters" }
    state: World = readWorld()
    player, exists := findPlayer(ctx.sender)
    record, has_record := findRecord(ctx.sender)
    record.owner = ctx.sender
    record.name_length = copy(record.name[:], name)
    if exists {
        player.name_length = copy(player.name[:], name)
        player.connection = ctx.connection          // the player is taken over by the connection that joins now
        if message := saveRecord(&record, !has_record); message != "" { return message }
        return savePlayer(&player)
    }
    record.sessions += 1
    if message := saveRecord(&record, !has_record); message != "" { return message }
    player = {owner = ctx.sender, connection = ctx.connection, hue = u8(random(&state) * 255)}
    // somewhere with room to walk in every direction: not in a wall, not squeezed against one (the walls take a small part of the field, a few tries are plenty)
    for _ in 0 ..< 64 {
        player.x, player.y = random(&state) * FIELD_WIDTH, random(&state) * FIELD_HEIGHT
        if field.Roomy(player.x, player.y) { break }
    }
    player.name_length = copy(player.name[:], name)
    row: [128]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    writePlayer(&writer, &player)
    if message := sdb.TableInsert(players, bsatn.WriterBytes(&writer)); message != "" { return message }
    return writeWorld(state)
}

set_input :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    dx, dy: i8 = bsatn.ReadI8(args), bsatn.ReadI8(args)
    if bsatn.ReaderFailed(args) { return "the input is a direction" }
    player, exists := findPlayer(ctx.sender)
    if !exists { return "join first" }
    dx, dy = clamp(dx, -1, 1), clamp(dy, -1, 1)
    if player.dx == dx && player.dy == dy { return "" }
    player.dx, player.dy = dx, dy
    return savePlayer(&player)
}

// A jump in the direction that is held, paid with coins of this round: a reducer with a cost. A refusal rolls everything back and tells the caller why.
dash :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    player, exists := findPlayer(ctx.sender)
    if !exists { return "join first" }
    if player.dx == 0 && player.dy == 0 { return "hold a direction to dash" }
    if player.score < DASH_COST { return "a dash costs a coin" }
    player.score -= DASH_COST
    player.x, player.y = field.Move(player.x, player.y, f32(player.dx) * DASH_DISTANCE, f32(player.dy) * DASH_DISTANCE)
    return savePlayer(&player)
}

// The scheduled step: everybody moves, takes the coins they touch, and the field gets new coins
@(private = "file")
field_players: [MAX_PLAYERS]Player
@(private = "file")
field_coins: [MAX_COINS]Coin
@(private = "file")
field_boosts: [MAX_BOOSTS]Boost
@(private = "file")
boosted: [MAX_PLAYERS]bsatn.Identity

tick :: proc(ctx: ^sdb.ReducerContext, args: ^bsatn.Reader) -> string {
    state: World = readWorld()
    state.ticks += 1

    Counts :: struct {
        players, coins: int,
    }
    counts: Counts
    sdb.TableScan(players, &counts, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        counts: ^Counts = cast(^Counts)user
        if counts.players < MAX_PLAYERS {
            field_players[counts.players] = readPlayer(row)
            counts.players += 1
        } else {
            _ = readPlayer(row)
        }
        return true
    })
    sdb.TableScan(coins, &counts, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        counts: ^Counts = cast(^Counts)user
        coin: Coin = {id = bsatn.ReadU64(row), x = bsatn.ReadF32(row), y = bsatn.ReadF32(row)}
        if counts.coins < MAX_COINS {
            field_coins[counts.coins] = coin
            counts.coins += 1
        }
        return true
    })

    boost_count, boosted_count: int
    sdb.TableScan(boosts, &boost_count, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        count: ^int = cast(^int)user
        boost: Boost = {id = bsatn.ReadU64(row), x = bsatn.ReadF32(row), y = bsatn.ReadF32(row)}
        if count^ < MAX_BOOSTS {
            field_boosts[count^] = boost
            count^ += 1
        }
        return true
    })
    sdb.TableScan(effects, &boosted_count, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        count: ^int = cast(^int)user
        if count^ < MAX_PLAYERS {
            boosted[count^] = bsatn.ReadIdentity(row)
            count^ += 1
        }
        return true
    })
    boost_taken: [MAX_BOOSTS]bool
    taken: [MAX_COINS]bool
    for i in 0 ..< counts.players {
        player: ^Player = &field_players[i]
        changed: bool
        if player.dx != 0 || player.dy != 0 {
            speed: f32 = SPEED
            for k in 0 ..< boosted_count { if boosted[k] == player.owner { speed *= BOOST_FACTOR } }
            player.x, player.y = field.Move(player.x, player.y, f32(player.dx) * speed, f32(player.dy) * speed)
            changed = true
        }
        for j in 0 ..< boost_count {
            if boost_taken[j] { continue }
            ox, oy: f32 = field_boosts[j].x - player.x, field_boosts[j].y - player.y
            if ox * ox + oy * oy <= PICKUP * PICKUP {
                boost_taken[j] = true
                if message := giveBoost(player.owner, ctx.timestamp); message != "" { return message }
            }
        }
        for j in 0 ..< counts.coins {
            if taken[j] { continue }
            ox, oy: f32 = field_coins[j].x - player.x, field_coins[j].y - player.y
            if ox * ox + oy * oy <= PICKUP * PICKUP {
                taken[j] = true
                player.score += 1
                changed = true
                if record, found := findRecord(player.owner); found {
                    record.coins += 1
                    record.best = max(record.best, player.score)
                    if message := saveRecord(&record, false); message != "" { return message }
                }
            }
        }
        if changed {
            if message := savePlayer(player); message != "" { return message }
        }
    }
    for j in 0 ..< boost_count {
        if !boost_taken[j] { continue }
        key: [8]u8
        writer: bsatn.Writer = bsatn.WriterMake(key[:])
        bsatn.WriteU64(&writer, field_boosts[j].id)
        sdb.TableDeleteBy(boosts, {0}, bsatn.WriterBytes(&writer))
        boost_count -= 1
    }
    if boost_count == 0 && counts.players > 0 && state.ticks % BOOST_EVERY_TICKS == 0 {
        boost_x, boost_y: f32
        for _ in 0 ..< 32 {
            boost_x, boost_y = 20 + random(&state) * (FIELD_WIDTH - 40), 20 + random(&state) * (FIELD_HEIGHT - 40)
            if field.Roomy(boost_x, boost_y) { break }
        }
        row: [16]u8
        writer: bsatn.Writer = bsatn.WriterMake(row[:])
        bsatn.WriteU64(&writer, 0)
        bsatn.WriteF32(&writer, boost_x)
        bsatn.WriteF32(&writer, boost_y)
        if message := sdb.TableInsert(boosts, bsatn.WriterBytes(&writer)); message != "" { return message }
    }
    round_over: bool = state.ticks >= state.round_start + state.round_ticks
    remaining: int = counts.coins
    for j in 0 ..< counts.coins {
        if !taken[j] { continue }
        key: [8]u8
        writer: bsatn.Writer = bsatn.WriterMake(key[:])
        bsatn.WriteU64(&writer, field_coins[j].id)
        sdb.TableDeleteBy(coins, {0}, bsatn.WriterBytes(&writer))
        remaining -= 1
    }
    for remaining < COIN_TARGET {
        row: [16]u8
        writer: bsatn.Writer = bsatn.WriterMake(row[:])
        bsatn.WriteU64(&writer, 0)
        coin_x, coin_y: f32
        for _ in 0 ..< 32 {
            coin_x, coin_y = 20 + random(&state) * (FIELD_WIDTH - 40), 20 + random(&state) * (FIELD_HEIGHT - 40)
            if !field.Blocked(coin_x, coin_y) { break }      // where a player can stand: a coin in the margin of a wall would be reachable from one side only
        }
        bsatn.WriteF32(&writer, coin_x)
        bsatn.WriteF32(&writer, coin_y)
        if message := sdb.TableInsert(coins, bsatn.WriterBytes(&writer)); message != "" { return message }
        remaining += 1
    }
    round: Round
    if round_over || state.ticks % ROUND_PUBLISH_TICKS == 0 {
        round = readRound()
        if round_over {
            // the most coins wins (the first of equal scores); nobody who took none wins
            best: int = -1
            for i in 0 ..< counts.players {
                if field_players[i].score > 0 && (best < 0 || field_players[i].score > field_players[best].score) { best = i }
            }
            round.winner_length, round.winner_score = 0, 0
            if best >= 0 {
                round.winner_length = copy(round.winner[:], string(field_players[best].name[:field_players[best].name_length]))
                round.winner_score = field_players[best].score
                if record, found := findRecord(field_players[best].owner); found {
                    record.wins += 1
                    if message := saveRecord(&record, false); message != "" { return message }
                }
            }
            for i in 0 ..< counts.players {
                if field_players[i].score == 0 { continue }
                field_players[i].score = 0
                if message := savePlayer(&field_players[i]); message != "" { return message }
            }
            round.number += 1
            state.round_start = state.ticks
        }
        round.left = u32(state.round_start + state.round_ticks - min(state.ticks, state.round_start + state.round_ticks))
        if message := writeRound(&round, false); message != "" { return message }
    }
    return writeWorld(state)
}
