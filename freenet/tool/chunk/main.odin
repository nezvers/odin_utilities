#+build !js
package main

// A contract written in Odin (`freenet/chunk_contract`, WASM) on the public Freenet network: builds it, puts it, and measures how long one
// streamed state of N bytes takes from a writer to a reader (two sessions of this process, the real gateways).
//
//   odin run freenet/tool/chunk                         builds the contract, then measures 4, 16, 32 and 100 kB, three times each
//   odin run freenet/tool/chunk -- --sizes 8,64 --times 5 --poll 200
//   odin run freenet/tool/chunk -- --hash               only checks how the code hash of a contract file is made
//   odin run freenet/tool/chunk -- --write freenet/chunk_contract.contract    builds the contract and writes the contract file that `freenet` embeds

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

import fn "../.."
import light "../../light"
import blake3 "../../../openid_connect/blake3_hash"
import pcap "../../../process_capture"

main :: proc() {
    os.set_working_directory(#directory + "/../../..")
    sizes: [dynamic]int
    defer delete(sizes)
    times: int = 3
    poll_ms: i64 = 200
    only_hash: bool
    write_to: string
    for i := 1; i < len(os.args); i += 1 {
        switch os.args[i] {
        case "--hash":
            only_hash = true
        case "--write":
            i += 1
            write_to = os.args[i]
        case "--times":
            i += 1
            times, _ = strconv.parse_int(os.args[i])
        case "--poll":
            i += 1
            value, _ := strconv.parse_int(os.args[i])
            poll_ms = i64(value)
        case "--sizes":
            i += 1
            for part in strings.split(os.args[i], ",", context.temp_allocator) {
                value, _ := strconv.parse_int(part)
                append(&sizes, value * 1024)
            }
        }
    }
    if len(sizes) == 0 {
        append(&sizes, 4 * 1024, 16 * 1024, 32 * 1024, 100 * 1024)
    }
    room: fn.ContractFile
    room, _ = fn.ContractFileParse(fn.ROOM_CONTRACT)
    fmt.println("code hash of the room contract is blake3 of its wasm:", codeHash(room.wasm) == room.code_hash)
    if only_hash {
        return
    }

    contract, built := buildContract()
    if !built {
        return
    }
    defer delete(contract)
    if write_to != "" {
        if os.write_entire_file(write_to, contract) != nil {
            fmt.eprintln("cannot write", write_to)
        } else {
            fmt.printfln("wrote %s: %d bytes", write_to, len(contract))
        }
        return
    }
    fmt.printfln("contract built: %d bytes of wasm", len(contract) - fn.CONTRACT_FILE_HEADER)

    name: string = fmt.tprintf("chunk-%d-%d", fn.RoomWallMs(), os.get_pid())
    options: light.LightOptions = {poll_ms = poll_ms, blob_contract = contract}
    writer, reader := new(light.Light), new(light.Light)
    defer free(writer)
    defer free(reader)
    if !light.LightOpen(writer, name, options) || !light.LightOpen(reader, name, options) {
        fmt.eprintln("cannot open the light nodes")
        return
    }
    started: time.Tick = time.tick_now()
    clock :: proc(started: time.Tick) -> i64 {
        return i64(time.duration_milliseconds(time.tick_since(started)))
    }
    pump :: proc(writer, reader: ^light.Light, started: time.Tick) {
        light.LightUpdate(writer, clock(started))
        light.LightUpdate(reader, clock(started))
        time.sleep(time.Millisecond)
    }
    for !(light.LightReady(writer) && light.LightReady(reader)) {
        pump(writer, reader, started)
        if clock(started) > 60_000 {
            fmt.println("the contract was not stored in 60 s:", writer.error, reader.error)
            return
        }
    }
    fmt.printfln("both sessions ready after %d ms", clock(started))

    state: []u8 = make([]u8, 110 * 1024)
    defer delete(state)
    for size in sizes {
        for round in 0 ..< times {
            crypto.rand_bytes(state[:size])
            version := u64(fn.RoomWallMs()) + u64(round)         // the contract keeps the newest version, the first 8 bytes
            for i in 0 ..< 8 {
                state[i] = u8(version >> (8 * u64(i)))
            }
            wanted: []u8 = state[:size]
            _, before := light.LightBlob(reader)
            begin: i64 = clock(started)
            if !light.LightBlobPut(writer, wanted, begin) {
                fmt.printfln("%d kB: the put was refused (%s)", size / 1024, writer.error)
                break
            }
            arrived: i64 = -1
            stored: i64 = -1
            for clock(started) - begin < 40_000 {
                pump(writer, reader, started)
                if stored < 0 && !light.LightBlobSending(writer) {
                    stored = clock(started) - begin
                }
                bytes, changes := light.LightBlob(reader)
                if changes != before && len(bytes) == size && mem.compare(bytes, wanted) == 0 {
                    arrived = clock(started) - begin
                    break
                }
            }
            // the next round starts when the gateway answered "stored" for this one
            for waited := clock(started); light.LightBlobSending(writer) && clock(started) - waited < 15_000; {
                pump(writer, reader, started)
            }
            if stored < 0 {
                stored = clock(started) - begin
            }
            if arrived < 0 {
                fmt.printfln("%d kB round %d: not seen by the reader in 40 s (stored answer after %d ms) %s %s", size / 1024, round + 1, stored, writer.error, reader.error)
            } else {
                fmt.printfln("%d kB round %d: stored after %d ms, read after %d ms: %.1f kB/s", size / 1024, round + 1, stored, arrived, f64(size) / 1024 / (f64(arrived) / 1000))
            }
        }
    }
    light.LightClose(writer)
    light.LightClose(reader)
}

codeHash :: proc(wasm: []u8) -> (hash: [fn.HASH_SIZE]u8) {
    hasher: blake3.Blake3Hasher
    blake3.Blake3Init(&hasher)
    blake3.Blake3Update(&hasher, wasm)
    blake3.Blake3Final(&hasher, hash[:])
    return
}

// Builds `freenet/chunk_contract` for WASM and wraps it as a contract file: 8 bytes of version, the code hash, the module.
buildContract :: proc() -> (file: []u8, ok: bool) {
    out: string = "chunk_contract.wasm.tmp"
    state, _, error, err := pcap.Exec({command = {"odin", "build", "freenet/chunk_contract", "-target:freestanding_wasm32", "-no-entry-point", "-o:size", "-strict-style", "-vet", fmt.tprintf("-out:%s", out)}}, context.allocator)
    defer delete(error)
    if err != nil || state.exit_code != 0 {
        fmt.eprintln("the contract did not build:", string(error))
        return nil, false
    }
    defer os.remove(out)
    wasm, read_error := os.read_entire_file(out, context.allocator)
    if read_error != nil {
        return nil, false
    }
    defer delete(wasm)
    file = make([]u8, fn.CONTRACT_FILE_HEADER + len(wasm))
    version: []u8 = fn.ROOM_CONTRACT
    copy(file[:8], version[:8])
    hash: [fn.HASH_SIZE]u8 = codeHash(wasm)
    copy(file[8:], hash[:])
    copy(file[fn.CONTRACT_FILE_HEADER:], wasm)
    return file, true
}
