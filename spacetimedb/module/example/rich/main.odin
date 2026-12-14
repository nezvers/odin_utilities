package main

// A module that uses what the library has besides primitive columns: an automatic increment primary key, a unique column, an index, identity, option, array and timestamp columns, columns of an
// enum and a struct, an update and a delete by index, and a scheduled reducer. The session test publishes it (bin/rich-odin.wasm, `odin run spacetimedb/tool/build_module -- spacetimedb/module/example/rich spacetimedb/bin/rich-odin.wasm`).

import "../../../bsatn"
import module "../.."

players, board, ticks, tick_log, units: module.Table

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
}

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
