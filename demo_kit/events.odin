package demo_kit

// Events: the demo (the game) says what happened, a script waits for it. One line where the thing happens:
//
//     if fps.PlayerCollideFloor(&player, ctx.delta_time) { kit.Emit(ctx, "land", fall_speed) }
//
// or, for a game that announces it with a signal already (event_signals), one line where the signal is set up: `kit.Forward(ctx, &landed, "land")`.
//
// A script (sim.odin) waits for events and goals, in any combination, and goes on with its next steps:
//
//     kit.Tap(.SPACE),
//     kit.Await(kit.On("jump")),                              // happened since the script last pressed something
//     kit.Await(kit.On("land", min_value = 5), kit.When(far)),   // both, in any order: an event and a goal of the test
//     kit.AwaitAny(kit.On("land"), kit.On("fell_out")),       // the first of them
//     kit.Never("fell_out", "the player stays in the level"), // from here to the end of the script
//
// `On` is an event of the demo, `When` a goal that only the test cares about (a proc that says if a value is reached; once true it stays reached for that Await).
//
// What an Await or `Happened` sees: the events since the script last pressed something (a key, a button, a drag), so a jump that happens while the key is still held
// is not missed and a landing of long ago does not count. An Await that is satisfied uses up what it saw, so two in a row mean "this, then that".
//
// Without a test an event costs a lookup in a small fixed table, nothing allocates.

import "core:fmt"
import "base:intrinsics"
import signal "../event_signals"

EVENT_NAMES :: 64           // different names a demo can emit
EVENT_NAME_LENGTH :: 32     // longer ones are cut
EVENT_HISTORY :: 16         // the latest of each name that are kept: a count in On or When cannot ask for more
EVENT_LISTENERS :: 8

// What a listener of `ctx.events.happened` gets
Event :: struct {
    name: string,
    value: f32,
    frame: int,
}

EventOccurrence :: struct {
    sequence: u32,          // 1, 2, 3... over all names: what came after what
    value: f32,
}

EventRecord :: struct {
    name: [EVENT_NAME_LENGTH]u8,
    length: int,
    total: int,             // how often since the demo started
    history: [EVENT_HISTORY]EventOccurrence,    // a ring, the newest at (total - 1) % EVENT_HISTORY
}

Events :: struct {
    records: [EVENT_NAMES]EventRecord,
    count: int,
    sequence: u32,
    mark: u32,              // what came up to here was before the last thing the script pressed, or was used up by an Await
    happened: signal.Signal(Event, EVENT_LISTENERS, 1, size_of(rawptr)),    // for who wants to be told (a sound, a counter on screen)
}

// Something happened. `value` is a number that goes with it (a landing speed, a score).
Emit :: proc(ctx: ^Context, name: string, value: f32 = 0) {
    events: ^Events = &ctx.events
    record: ^EventRecord = eventFind(events, name)
    if record == nil {
        if events.count >= EVENT_NAMES { return }
        record = &events.records[events.count]
        events.count += 1
        record.length = copy(record.name[:], name)
    }
    events.sequence += 1
    record.history[record.total % EVENT_HISTORY] = {sequence = events.sequence, value = value}
    record.total += 1
    Logf(ctx.log, ctx, .REACTION, "event %q %g", name, value)
    signal.SignalEmit(&events.happened, Event{name = string(record.name[:record.length]), value = value, frame = ctx.frame})
}

// How often `name` happened since the demo started
EventCount :: proc(ctx: ^Context, name: string) -> int {
    record: ^EventRecord = eventFind(&ctx.events, name)
    return record.total if record != nil else 0
}

// The value of the last `name`, 0 when there was none
EventValue :: proc(ctx: ^Context, name: string) -> f32 {
    record: ^EventRecord = eventFind(&ctx.events, name)
    if record == nil { return 0 }
    return record.history[(record.total - 1) % EVENT_HISTORY].value
}

// How often `name` happened since the script last pressed something (or since the Await before): for a Check, "one shot, one sound"
Happened :: proc(ctx: ^Context, name: string) -> int {
    count, _ := eventSince(&ctx.events, name, 0, min(f32))
    return count
}

// What a connection of `Forward` keeps: a signal that is forwarded needs room for it, `Signal(T, N, Q, kit.FORWARD_BOUND)`
Forwarded :: struct {
    ctx: ^Context,
    name: string,
}

FORWARD_BOUND :: size_of(Forwarded)

// Every emission of the signal is an event of this name too; a signal of f32 gives its payload as the value. `name` has to live as long as the connection (a literal).
Forward :: proc(ctx: ^Context, source: ^$S/signal.Signal($T, $N, $Q, $BOUND), name: string) -> bool {
    when T == f32 {
        _, ok := signal.SignalConnect(source, proc(value: f32, bound: Forwarded) { Emit(bound.ctx, bound.name, value) }, Forwarded{ctx = ctx, name = name})
    } else {
        _, ok := signal.SignalConnect(source, proc(bound: Forwarded) { Emit(bound.ctx, bound.name) }, Forwarded{ctx = ctx, name = name})
    }
    return ok
}

// ------------------------------------------------------------------------------------------------------------------------
// What a script waits for

// One thing an Await waits for: an event (`On`) or a goal (`When`)
Cond :: struct {
    event: string,
    count: int,
    min_value: f32,
    check: proc(ctx: ^Context) -> bool,
}

// The event `name`, `count` times, each with a value of at least `min_value`
On :: proc "contextless" (name: string, count: int = 1, min_value: f32 = min(f32)) -> Cond {
    return {event = name, count = clamp(count, 1, EVENT_HISTORY), min_value = min_value}
}

// A goal of the test: reached when `check` is true in any frame of the Await
When :: proc "contextless" (check: proc(ctx: ^Context) -> bool) -> Cond {
    return {check = check}
}

@(private)
eventFind :: proc(events: ^Events, name: string) -> ^EventRecord {
    key: string = name[:min(len(name), EVENT_NAME_LENGTH)]
    for i in 0 ..< events.count {
        record: ^EventRecord = &events.records[i]
        if string(record.name[:record.length]) == key { return record }
    }
    return nil
}

// How many of `name` are after the mark with at least that value, and the sequence of the `wanted`th of them (0: fewer than that)
@(private)
eventSince :: proc(events: ^Events, name: string, wanted: int, min_value: f32) -> (count: int, sequence: u32) {
    record: ^EventRecord = eventFind(events, name)
    if record == nil { return }
    for i in max(record.total - EVENT_HISTORY, 0) ..< record.total {
        occurrence: EventOccurrence = record.history[i % EVENT_HISTORY]
        if occurrence.sequence <= events.mark || occurrence.value < min_value { continue }
        count += 1
        if count == wanted { sequence = occurrence.sequence }
    }
    return
}

// The text of an Await that ran out of time lives here: the report only holds a string
@(private)
await_messages: [MAX_FAILURES][256]u8
@(private)
await_message_next: int

@(private)
countMessage :: proc(name: string, wanted: int, got: int) -> string {
    slot: int = intrinsics.atomic_add(&await_message_next, 1) % len(await_messages)
    return fmt.bprintf(await_messages[slot][:], "%q happened %d times, not %d", name, got, wanted)
}

// What is missing and what did happen: a mistyped name shows at once
@(private)
awaitMessage :: proc(ctx: ^Context, conds: []Cond, met: bit_set[0 ..< AWAIT_CONDITIONS], any_one: bool, frames: u32) -> string {
    slot: int = intrinsics.atomic_add(&await_message_next, 1) % len(await_messages)
    buffer: []u8 = await_messages[slot][:]
    length: int = len(fmt.bprintf(buffer, "Await%s ran out of %d frames, missing:", "Any" if any_one else "", frames))
    for cond, i in conds {
        if i in met { continue }
        if cond.check != nil {
            length += len(fmt.bprintf(buffer[length:], " goal %d", i + 1))
        } else {
            count, _ := eventSince(&ctx.events, cond.event, 0, cond.min_value)
            length += len(fmt.bprintf(buffer[length:], " %q (%d of %d)", cond.event, count, cond.count))
        }
    }
    length += len(fmt.bprintf(buffer[length:], "; happened:"))
    for i in 0 ..< ctx.events.count {
        record: ^EventRecord = &ctx.events.records[i]
        name: string = string(record.name[:record.length])
        count, _ := eventSince(&ctx.events, name, 0, min(f32))
        if count > 0 { length += len(fmt.bprintf(buffer[length:], " %s x%d", name, count)) }
    }
    return string(buffer[:length])
}
