#+build !js
package main

// How much data the public Freenet network moves through the light node, measured, not guessed: one writer and one reader (two sessions of
// this process, a room of their own) and the real gateways. The writer fills all 32 notes of the room with 500 bytes each and the reader
// has to see every one of them; a round is that whole trip. Rounds run back to back, and `--parallel N` runs N rooms at once (what a
// file transfer split over several rooms would get).
//
//   odin run freenet/tool/speed -- [--rounds 10] [--parallel 1] [--poll 200] [--gap 0]
//
// Measured 2026-12-20 (home WAN): posting all 32 notes at once, the gateway applies only a few (4 of 32), 20 posts a second half of them, 7 a
// second (`--gap 150`) all of them: one room moves 16 kB in about 4.8 s (3.3 kB/s). Rooms in parallel add up: 8 rooms 21 kB/s, 15 rooms
// about 50 kB/s; at 24 rooms and more (48 sessions) rounds stall. A lost update is never repeated by Freenet (UPDATE has no answer).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"

import fn "../.."
import light "../../light"

NOTE_BYTES :: 500
ROUND_TIMEOUT_MS :: 30_000

Lane :: struct {
    writer, reader: ^light.Light,
    round: u32,                     // the round in flight, 0: none yet
    started_ms: i64,
    rounds_done: int,
    bytes: int,
    slowest_ms: i64,
    fastest_ms: i64,
    next_key: u32,                  // keys of the round still to be posted
    failed: bool,
    last_post: i64,
}

main :: proc() {
    rounds: int = 10
    parallel: int = 1
    poll_ms: i64 = 200
    gap_ms: i64 = 0                 // pause between two posts of one writer
    for i := 1; i + 1 < len(os.args); i += 2 {
        value, _ := strconv.parse_int(os.args[i + 1])
        switch os.args[i] {
        case "--rounds":
            rounds = value
        case "--parallel":
            parallel = clamp(value, 1, 64)
        case "--poll":
            poll_ms = i64(value)
        case "--gap":
            gap_ms = i64(value)
        }
    }
    lanes := make([]Lane, parallel)
    defer delete(lanes)
    stamp: u64 = fn.RoomWallMs()
    for &lane, index in lanes {
        lane.writer, lane.reader = new(light.Light), new(light.Light)
        room: string = fmt.tprintf("speed-%d-%d-%d", stamp, os.get_pid(), index)
        options: light.LightOptions = {poll_ms = poll_ms}
        if !light.LightOpen(lane.writer, room, options) || !light.LightOpen(lane.reader, room, options) {
            fmt.eprintln("cannot open the light nodes")
            return
        }
        lane.fastest_ms = max(i64)
    }
    started: time.Tick = time.tick_now()
    now :: proc(started: time.Tick) -> i64 {
        return i64(time.duration_milliseconds(time.tick_since(started)))
    }
    fmt.printfln("%d room(s), %d rounds each, %d bytes a note, poll %d ms: waiting for the gateways", parallel, rounds, NOTE_BYTES, poll_ms)
    payload: [NOTE_BYTES]u8
    measured_from: i64 = -1
    for {
        clock: i64 = now(started)
        all_done: bool = true
        for &lane in lanes {
            light.LightUpdate(lane.writer, clock)
            light.LightUpdate(lane.reader, clock)
            if lane.failed || lane.rounds_done >= rounds {
                continue
            }
            all_done = false
            if !light.LightReady(lane.writer) || !light.LightReady(lane.reader) {
                continue
            }
            if lane.round == 0 || lane.next_key >= fn.ROOM_NOTES && roundSeen(&lane) {
                if lane.round != 0 {
                    elapsed: i64 = clock - lane.started_ms
                    lane.rounds_done += 1
                    lane.bytes += fn.ROOM_NOTES * NOTE_BYTES
                    lane.slowest_ms, lane.fastest_ms = max(lane.slowest_ms, elapsed), min(lane.fastest_ms, elapsed)
                    if lane.rounds_done >= rounds {
                        continue
                    }
                }
                lane.round += 1
                lane.next_key = 0
                lane.started_ms = clock
                if measured_from < 0 {
                    measured_from = clock
                }
            }
            // the writer posts as many keys as its queue takes this frame
            for lane.next_key < fn.ROOM_NOTES && clock - lane.last_post >= gap_ms {
                lane.last_post = clock
                put(payload[0:], lane.round)
                put(payload[4:], lane.next_key)
                if !light.LightPost(lane.writer, lane.next_key, payload[:]) {
                    break
                }
                lane.next_key += 1
            }
            if clock - lane.started_ms > ROUND_TIMEOUT_MS {
                fmt.printfln("a round took more than %d s: stopping that room", ROUND_TIMEOUT_MS / 1000)
                lane.failed = true
            }
        }
        if all_done {
            break
        }
        time.sleep(time.Millisecond)
    }
    elapsed: i64 = now(started) - max(measured_from, 0)
    total: int
    for lane in lanes {
        total += lane.bytes
        fmt.printfln("a room: %d rounds, fastest %d ms, slowest %d ms, errors %q %q", lane.rounds_done, lane.fastest_ms if lane.rounds_done > 0 else 0, lane.slowest_ms, lane.writer.error, lane.reader.error)
    }
    fmt.printfln("moved %d bytes in %.1f s: %.1f kB/s in all (note payload only, one way)", total, f64(elapsed) / 1000, f64(total) / 1024 / max(f64(elapsed) / 1000, 0.001))
    for lane in lanes {
        light.LightClose(lane.writer)
        light.LightClose(lane.reader)
    }
}

// True when the reader holds all 32 notes of the round in flight.
roundSeen :: proc(lane: ^Lane) -> bool {
    seen: [fn.ROOM_NOTES]bool
    out: [fn.ROOM_NOTE_MAX]u8
    for index in 0 ..< fn.ROOM_NOTES {
        length, ok := light.LightFetch(lane.reader, index, out[:])
        if !ok {
            break
        }
        if length >= 8 && get(out[0:]) == lane.round {
            key: u32 = get(out[4:])
            if key < fn.ROOM_NOTES {
                seen[key] = true
            }
        }
    }
    for value in seen {
        if !value {
            return false
        }
    }
    return true
}

put :: proc(out: []u8, value: u32) {
    for i in 0 ..< 4 {
        out[i] = u8(value >> (8 * u32(i)))
    }
}

get :: proc(in_: []u8) -> u32 {
    return u32(in_[0]) | u32(in_[1]) << 8 | u32(in_[2]) << 16 | u32(in_[3]) << 24
}
