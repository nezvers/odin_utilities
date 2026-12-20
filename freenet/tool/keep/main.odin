#+build !js
package main

// How long does the public network keep a blob contract nobody reads? `put` writes one (a name from the time and a random part, a payload of
// the size you ask) and notes it in a text file; `check` opens each noted contract once and says whether its state is still there. Run `check`
// after a minute, an hour, a day: the answers say how long the sealed chunks of a killed sender stay (freenet/light/transfer.odin).
//
//   odin run freenet/tool/keep -- put [kb]        default 16 kB; prints the name and the time
//   odin run freenet/tool/keep -- check           every noted contract: age, found or gone
//
// The notes file is keep_notes.txt in the working folder (git ignored): name, unix time of the put, bytes, one line each.

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

import fn "../.."
import light "../../light"

NOTES :: "keep_notes.txt"

main :: proc() {
    if len(os.args) < 2 {
        fmt.println("usage: put [kb] | check")
        return
    }
    started: time.Tick = time.tick_now()
    clock :: proc(started: time.Tick) -> i64 {
        return i64(time.duration_milliseconds(time.tick_since(started)))
    }
    contract: []u8 = fn.CHUNK_CONTRACT
    switch os.args[1] {
    case "put":
        kb: int = 16
        if len(os.args) > 2 {
            kb, _ = strconv.parse_int(os.args[2])
        }
        random: [6]u8
        crypto.rand_bytes(random[:])
        name: string = fmt.tprintf("keep-%02x%02x%02x%02x%02x%02x", random[0], random[1], random[2], random[3], random[4], random[5])
        now_s: i64 = i64(fn.RoomWallMs() / 1000)
        state: []u8 = make([]u8, kb * 1024)
        defer delete(state)
        crypto.rand_bytes(state)
        version: u64 = fn.RoomWallMs()
        for i in 0 ..< 8 {
            state[i] = u8(version >> (8 * u64(i)))
        }
        node := new(light.Light)
        defer free(node)
        if !light.LightOpen(node, name, {blob_contract = contract, poll_ms = 200}) {
            fmt.println("cannot open")
            return
        }
        for !light.LightReady(node) && clock(started) < 60_000 {
            light.LightUpdate(node, clock(started))
            time.sleep(time.Millisecond)
        }
        if !light.LightBlobPut(node, state, clock(started)) {
            fmt.println("put refused")
            return
        }
        for light.LightBlobSending(node) && clock(started) < 90_000 {
            light.LightUpdate(node, clock(started))
            time.sleep(time.Millisecond)
        }
        if light.LightBlobSending(node) {
            fmt.println("the put did not finish")
            return
        }
        light.LightClose(node)
        line: string = fmt.tprintf("%s %d %d\n", name, now_s, len(state))
        old, _ := os.read_entire_file(NOTES, context.temp_allocator)
        combined: string = fmt.tprintf("%s%s", string(old), line)
        if os.write_entire_file(NOTES, transmute([]u8)combined) != nil {
            fmt.println("cannot write the notes")
        }
        fmt.printfln("put %s, %d bytes, stored in %.1f s", name, len(state), f64(clock(started)) / 1000)
    case "check":
        data, error := os.read_entire_file(NOTES, context.temp_allocator)
        if error != nil {
            fmt.println("no notes yet")
            return
        }
        for line in strings.split_lines(string(data), context.temp_allocator) {
            parts: []string = strings.split(line, " ", context.temp_allocator)
            if len(parts) != 3 {
                continue
            }
            put_s, _ := strconv.parse_i64(parts[1])
            size, _ := strconv.parse_int(parts[2])
            node := new(light.Light)
            began: i64 = clock(started)
            if !light.LightOpen(node, parts[0], {blob_contract = contract, poll_ms = 200}) {
                free(node)
                continue
            }
            for !light.LightReady(node) && clock(started) - began < 30_000 {
                light.LightUpdate(node, clock(started))
                time.sleep(time.Millisecond)
            }
            // a few polls: the state of the contract comes with the first answer
            for clock(started) - began < 6000 {
                light.LightUpdate(node, clock(started))
                time.sleep(time.Millisecond)
            }
            state, _ := light.LightBlob(node)
            age_min: f64 = f64(i64(fn.RoomWallMs() / 1000) - put_s) / 60
            fmt.printfln("%s age %.0f min: %s (%d of %d bytes)", parts[0], age_min, "FOUND" if len(state) == size else "GONE", len(state), size)
            light.LightClose(node)
            free(node)
        }
    }
}
