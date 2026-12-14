package main

// A module that uses what the library has besides primitive columns: an automatic increment primary key, a unique column, an index, identity, option, array and timestamp columns, columns of an
// enum and a struct, an update and a delete by index, a scheduled reducer, views, procedures, index ranges, a union and an HTTP request. The session test publishes it (bin/rich-odin.wasm, `odin run spacetimedb/tool/build_module -- spacetimedb/module/example/rich spacetimedb/bin/rich-odin.wasm`).

import "../../../bsatn"
import module "../.."

players, board, ticks, tick_log, units, scores, drawings: module.Table

PLAYER_COLUMNS :: []module.Column{{"id", .U64, nil}, {"name", .STRING, nil}, {"level", .U32, nil}, {"owner", .IDENTITY, nil}, {"score", .OPTION, .U32}, {"tags", .ARRAY, .STRING}, {"joined", .TIMESTAMP, nil}}

// Tables, their types and the arguments of reducers as Odin types (module/typed.odin); `player` above is described column by column
Board :: struct {
    id: u64             `st:"key"`,
    name: string        `st:"unique"`,
    points: u32,
}

Tick :: struct {
    scheduled_id: u64                   `st:"key,auto"`,
    scheduled_at: bsatn.ScheduleAt      `st:"schedule=on_tick"`,
}

Team :: enum {
    Red,
    Blue,
}

Position :: struct {
    x, y: f32,
}

Unit :: struct {
    id: u64                     `st:"key,auto"`,
    team: Team                  `st:"index"`,
    at: Position,
    path: []Position,
    target: Maybe(Position),
}

SpawnUnit :: struct {
    team: Team,
    at: Position,
}

RemoveTeam :: struct {
    team: Team,
}

// the rows of `player`, to read them by type
Player :: struct {
    id: u64,
    name: string,
    level: u32,
    owner: bsatn.Identity,
    score: Maybe(u32),
    tags: []string,
    joined: bsatn.Timestamp,
}

Nothing :: struct {}

PointsAbove :: struct {
    points: u32,
}

Score :: struct {
    id: u64             `st:"key,auto"`,
    game: string,
    points: u32,
}

// the scores of a game from `low` up to, not with, `high`
ScoreRange :: struct {
    game: string,
    low, high: u32,
}

Count :: struct {
    rows: u32,
}

// a union: variants that carry nothing, a struct or a single value
Blank :: struct {}

Circle :: struct {
    radius: f32,
}

Label :: distinct string

Shape :: union #no_nil {
    Blank,
    Circle,
    Label,
}

Drawing :: struct {
    id: u64             `st:"key,auto"`,
    shape: Shape,
}

Url :: struct {
    url: string,
}

Fetched :: struct {
    status: u32,
    length: u32,            // of the body
    dated: bool,            // there is a Date header
    error: string,
}

BoardTotal :: struct {
    entries: u64,
    points: u64,
}

@(export)
__preinit__10_define :: proc "c" () {
    module.Define(define)
}

define :: proc(m: ^module.Module) {
    // the name is unique (and so has an index of its own), the level has an index to look players up by
    players = module.TableAdd(m, "player", PLAYER_COLUMNS, public = true, primary_key = 0, options = {unique = {1}, auto_increment = 0, has_auto_increment = true, indexes = {{columns = {2}}}})
    board = module.TableAddOf(m, "board", Board, public = true)
    ticks = module.TableAddOf(m, "tick_schedule", Tick)
    tick_log = module.TableAdd(m, "tick_log", {{"id", .U64, nil}}, public = true, primary_key = 0, options = {auto_increment = 0, has_auto_increment = true})
    module.ReducerAdd(m, "create_player", {{"name", .STRING, nil}, {"level", .U32, nil}, {"tags", .ARRAY, .STRING}}, create_player)
    module.ReducerAdd(m, "remove_player", {{"name", .STRING, nil}}, remove_player)
    module.ReducerAddOf(m, "set_points", Board, set_points)     // its arguments are a row
    module.ReducerAdd(m, "start_ticks", {{"milliseconds", .U64, nil}}, start_ticks)
    module.ReducerAdd(m, "stop_ticks", nil, stop_ticks)
    module.ReducerAddScheduled(m, "on_tick", ticks, on_tick)

    // an enum and a struct as columns (with an index on the enum), in an array and an option, and as arguments
    units = module.TableAddOf(m, "unit", Unit, public = true)
    module.ReducerAddOf(m, "spawn_unit", SpawnUnit, spawn_unit)
    module.ReducerAddOf(m, "remove_team", RemoveTeam, remove_team)

    // a view for everybody, one for the caller, a procedure that answers and one that does not
    module.ViewAddOf(m, "leaders", Board, leaders, anonymous = true, key = "id")
    module.ViewAdd(m, "my_players", players, my_players, key = "id")
    module.ProcedureAddOf(m, "board_total", PointsAbove, BoardTotal, board_total)
    module.ProcedureAddOf(m, "nothing", Nothing, Nothing, nothing)

    // ranges: of an index of one column, and of the second column of one over two
    scores = module.TableAddOf(m, "score", Score, public = true, options = {indexes = {{columns = {1, 2}}}})
    module.ReducerAddOf(m, "add_score", Score, add_score)
    module.ReducerAddOf(m, "trim_scores", ScoreRange, trim_scores)
    module.ProcedureAddOf(m, "count_scores", ScoreRange, Count, count_scores)
    module.ProcedureAddOf(m, "players_above", PointsAbove, Count, players_above)

    drawings = module.TableAddOf(m, "drawing", Drawing, public = true)
    module.ReducerAddOf(m, "draw", Drawing, draw)
    module.ProcedureAddOf(m, "fetch", Url, Fetched, fetch)
}

response_buffer: [64 * 1024]u8

fetch :: proc(ctx: ^module.ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer) {
    wanted: Url
    if !bsatn.ReadValue(args, &wanted) { panic("the arguments are wrong") }
    response, error := module.HttpSend({url = wanted.url, headers = {{"accept", "*/*"}}, timeout_ms = 10_000}, response_buffer[:])
    _, dated := module.HttpHeaderValue(response, "date")
    bsatn.WriteValue(result, Fetched{u32(response.status), u32(len(response.body)), dated, error})
}

draw :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    drawing: Drawing
    if !bsatn.ReadValue(args, &drawing) { return "the arguments are wrong" }
    if circle, is_circle := drawing.shape.(Circle); is_circle && circle.radius <= 0 { return "a circle needs a radius" }
    return module.TableInsertOf(drawings, &drawing)
}

add_score :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    score: Score
    if !bsatn.ReadValue(args, &score) { return "the arguments are wrong" }
    return module.TableInsertOf(scores, &score)
}

trim_scores :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    wanted: ScoreRange
    if !bsatn.ReadValue(args, &wanted) { return "the arguments are wrong" }
    deleted, ok := module.TableDeleteRange(scores, {1, 2}, module.Included(wanted.low), module.Excluded(wanted.high), prefix = {wanted.game})
    if !ok { return "the delete failed" }
    if deleted == 0 { return "no score in that range" }
    return ""
}

count_scores :: proc(ctx: ^module.ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer) {
    wanted: ScoreRange
    if !bsatn.ReadValue(args, &wanted) { panic("the arguments are wrong") }
    count: Count
    if !module.TransactionBegin() { panic("no transaction") }
    found: bool = module.TableRange(scores, {1, 2}, module.Included(wanted.low), module.Excluded(wanted.high), &count, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        score: Score
        if !bsatn.ReadValue(row, &score) { return false }
        (^Count)(user).rows += 1
        return true
    }, prefix = {wanted.game})
    module.TransactionCommit()
    if !found { panic("the range could not be read") }
    bsatn.WriteValue(result, count)
}

// Players with a level above this one (the index of `level`, open at the top)
players_above :: proc(ctx: ^module.ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer) {
    above: PointsAbove
    if !bsatn.ReadValue(args, &above) { panic("the arguments are wrong") }
    count: Count
    if !module.TransactionBegin() { panic("no transaction") }
    found: bool = module.TableRange(players, {2}, module.Excluded(above.points), module.Bound(u32){}, &count, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        player: Player
        if !bsatn.ReadValue(row, &player) { return false }
        (^Count)(user).rows += 1
        return true
    })
    module.TransactionCommit()
    if !found { panic("the range could not be read") }
    bsatn.WriteValue(result, count)
}

// The entries of the board with 20 points or more
leaders :: proc(ctx: ^module.ViewContext) {
    module.TableScan(board, ctx, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        entry: Board
        if !bsatn.ReadValue(row, &entry) { return false }
        if entry.points >= 20 { module.ViewRowOf((^module.ViewContext)(user), entry) }
        return true
    })
}

my_players :: proc(ctx: ^module.ViewContext) {
    module.TableScan(players, ctx, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        view: ^module.ViewContext = (^module.ViewContext)(user)
        player: Player
        if !bsatn.ReadValue(row, &player) { return false }
        if player.owner == view.sender { module.ViewRowOf(view, player) }
        return true
    })
}

// How many entries of the board have this many points or more, and what they have together
board_total :: proc(ctx: ^module.ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer) {
    above: PointsAbove
    if !bsatn.ReadValue(args, &above) { panic("the arguments are wrong") }
    Sum :: struct {
        above: u32,
        total: BoardTotal,
    }
    sum: Sum = {above = above.points}
    if !module.TransactionBegin() { panic("no transaction") }
    module.TableScan(board, &sum, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
        sum: ^Sum = (^Sum)(user)
        entry: Board
        if !bsatn.ReadValue(row, &entry) { return false }
        if entry.points >= sum.above {
            sum.total.entries += 1
            sum.total.points += u64(entry.points)
        }
        return true
    })
    if !module.TransactionCommit() { panic("the transaction was not kept") }
    bsatn.WriteValue(result, sum.total)
}

nothing :: proc(ctx: ^module.ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer) {}

// A unit stands where it is told, with a path of that one place and no target
spawn_unit :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    spawn: SpawnUnit
    if !bsatn.ReadValue(args, &spawn) { return "the arguments are wrong" }
    path: [1]Position = {spawn.at}
    unit: Unit = {team = spawn.team, at = spawn.at, path = path[:]}
    if message := module.TableInsertOf(units, &unit); message != "" { return message }
    if unit.id == 0 { return "the unit got no number" }
    return ""
}

remove_team :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    remove: RemoveTeam
    if !bsatn.ReadValue(args, &remove) { return "the arguments are wrong" }
    key: [8]u8
    writer: bsatn.Writer = bsatn.WriterMake(key[:])
    bsatn.WriteValue(&writer, remove.team)
    deleted, ok := module.TableDeleteBy(units, {1}, bsatn.WriterBytes(&writer))
    if !ok { return "the delete failed" }
    if deleted == 0 { return "no unit of that team" }
    return ""
}

create_player :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    name: string = bsatn.ReadString(args)
    level: u32 = bsatn.ReadU32(args)
    tag_count: int = bsatn.ReadLength(args, 4)
    if bsatn.ReaderFailed(args) { return "the arguments are wrong" }
    row: [512]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    bsatn.WriteU64(&writer, 0)                      // the database numbers it
    bsatn.WriteString(&writer, name)
    bsatn.WriteU32(&writer, level)
    bsatn.WriteIdentity(&writer, ctx.sender)
    bsatn.WriteTag(&writer, 1)                      // score: none
    bsatn.WriteLength(&writer, tag_count)
    for _ in 0 ..< tag_count { bsatn.WriteString(&writer, bsatn.ReadString(args)) }
    bsatn.WriteI64(&writer, i64(ctx.timestamp))
    if bsatn.WriterFailed(&writer) || bsatn.ReaderFailed(args) { return "the player does not fit" }
    if message := module.TableInsert(players, bsatn.WriterBytes(&writer)); message != "" { return message }
    module.Log(module.LOG_INFO, "player made")
    return ""
}

remove_player :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    name: string = bsatn.ReadString(args)
    key: [128]u8
    writer: bsatn.Writer = bsatn.WriterMake(key[:])
    bsatn.WriteString(&writer, name)
    deleted, ok := module.TableDeleteBy(players, {1}, bsatn.WriterBytes(&writer))
    if !ok { return "the delete failed" }
    if deleted == 0 { return "no such player" }
    return ""
}

set_points :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    row: Board
    if !bsatn.ReadValue(args, &row) { return "the arguments are wrong" }
    if message := module.TableUpdateOf(board, {0}, &row); message != "" {
        if message != "no row with that key" { return message }
        return module.TableInsertOf(board, &row)
    }
    return ""
}

start_ticks :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    milliseconds: u64 = bsatn.ReadU64(args)
    tick: Tick = {scheduled_at = {micros = i64(milliseconds) * 1000}}
    return module.TableInsertOf(ticks, &tick)
}

stop_ticks :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    module.TableClear(ticks)
    return ""
}

on_tick :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    row: [8]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    bsatn.WriteU64(&writer, 0)
    return module.TableInsert(tick_log, bsatn.WriterBytes(&writer))
}
