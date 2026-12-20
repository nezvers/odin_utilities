#+build !js
package light

// A gateway of our own on loopback UDP, written from the same wire facts as the client (the test is the other end of the session), and a
// live test against the real ones. The fake keeps rooms (the merge of the room contract through freenet.RoomNotesMerge), answers
// Connect, Get, Put by hash (NeedCode until it has seen the code), Put as a stream and Update, sends big states as a stream of fragments
// and drops the first copy of some client packets, so retransmission is part of every run.

import "core:crypto"
import "core:fmt"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"

import fn ".."

FAKE_PORT :: 3295           // fixed port of this file (tool/test checks that no two files share one)
SECOND_PORT :: 3294         // the second fake gateway (tests run side by side)
DEAD_PORT :: 3298           // nobody listens here

nowMs :: proc(start: time.Tick) -> i64 {
    return i64(time.duration_milliseconds(time.tick_since(start)))
}

// Runs the fake and the lights until `done` says so or 15 s passed.
runUntil :: proc(gateway: ^FakeGateway, lights: []^Light, done: proc(lights: []^Light) -> bool) -> bool {
    start: time.Tick = time.tick_now()
    for nowMs(start) < 15_000 {
        FakeGatewayPump(gateway)
        for light in lights {
            LightUpdate(light, nowMs(start))
        }
        if done(lights) {
            return true
        }
        time.sleep(2 * time.Millisecond)
    }
    return false
}

hasNote :: proc(light: ^Light, key: u32, text: string) -> bool {
    for i in 0 ..< fn.ROOM_NOTES {
        note: ^fn.RoomNote = &light.notes.notes[i]
        if note.used && note.key == key && string(note.data[:note.length]) == text {
            return true
        }
    }
    return false
}

@(test)
TwoLightsExchangeNotesThroughAFakeGatewayTest :: proc(t: ^testing.T) {
    gateway := new(FakeGateway)
    a := new(Light)
    b := new(Light)
    defer free(gateway)
    defer free(a)
    defer free(b)
    if !FakeGatewayStart(gateway, FAKE_PORT) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [1]Gateway = {{"127.0.0.1:3295", string(gateway.public_hex[:])}}
    options: LightOptions = {gateways = list[:], poll_ms = 100}
    testing.expect(t, LightOpen(a, "a room for the test", options))
    testing.expect(t, LightOpen(b, "a room for the test", options))
    both: [2]^Light = {a, b}
    testing.expect(t, runUntil(gateway, both[:], proc(lights: []^Light) -> bool { return LightReady(lights[0]) && LightReady(lights[1]) }), "both lights get ready")
    // The gateway did not know the code: the first light put the contract as a stream (82 fragments, some of them lost once).
    testing.expect(t, gateway.streamed_puts >= 1, "the contract was put as a stream")
    testing.expect(t, gateway.dropped > 0, "the fake dropped packets on purpose")

    data: string = "from a"
    testing.expect(t, LightPost(a, 0, transmute([]u8)data))
    more: string = "from b"
    testing.expect(t, LightPost(b, 7, transmute([]u8)more))
    testing.expect(t, runUntil(gateway, both[:], proc(lights: []^Light) -> bool {
        return hasNote(lights[0], 7, "from b") && hasNote(lights[1], 0, "from a")
    }), "each light reads the note of the other")
    out: [64]u8
    length, ok := LightFetch(b, 0, out[:])
    testing.expect(t, ok && length > 0, "a note is handed out")

    // Bigger than one packet: the state comes as a stream of fragments.
    big: [400]u8
    for i in 0 ..< len(big) {
        big[i] = 'x'
    }
    for key in u32(10) ..< 14 {
        testing.expect(t, LightPost(a, key, big[:]))
    }
    testing.expect(t, runUntil(gateway, both[:], proc(lights: []^Light) -> bool {
        count: int
        for i in 0 ..< fn.ROOM_NOTES {
            note: ^fn.RoomNote = &lights[1].notes.notes[i]
            if note.used && note.length == 400 {
                count += 1
            }
        }
        return count == 4
    }), "four notes of 400 bytes arrive as a stream")
    testing.expect(t, gateway.streamed_answers > 0, "the fake sent a long answer as fragments")
    testing.expect_value(t, a.error, "")
    // The version the gateway announced in its ack is kept: 0.2.178, floor 157 (below ours, so no note).
    testing.expect_value(t, a.gateway_patch, 178)
    testing.expect_value(t, a.gateway_floor, 157)
    testing.expect_value(t, LightVersionNote(a), "")
    a.gateway_floor = VERSION_PATCH + 1
    testing.expect(t, LightVersionNote(a) != "", "a floor above our version is said")
    LightClose(a)
    LightClose(b)
}

@(test)
ASilentAndARefusingGatewayAreSkippedTest :: proc(t: ^testing.T) {
    gateway := new(FakeGateway)
    light := new(Light)
    defer free(gateway)
    defer free(light)
    if !FakeGatewayStart(gateway, SECOND_PORT, 1) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [3]Gateway = {
        {"127.0.0.1:3298", "00000000000000000000000000000000000000000000000000000000000000ff"},
        {"127.0.0.1:3294", string(gateway.public_hex[:])},
        {"127.0.0.1:3294", string(gateway.public_hex[:])},
    }
    // The first gateway never answers, the second refuses once (the ack says Err) and then takes us. Two tries each.
    options: LightOptions = {gateways = list[:], poll_ms = 100, give_up_ms = 400}
    testing.expect(t, LightOpen(light, "another room", options))
    seen_silence: bool
    start: time.Tick = time.tick_now()
    for nowMs(start) < 20_000 && !LightReady(light) {
        FakeGatewayPump(gateway)
        LightUpdate(light, nowMs(start))
        if light.error == NO_ANSWER {
            seen_silence = true
        }
        time.sleep(2 * time.Millisecond)
    }
    testing.expect(t, seen_silence, "silence is reported with the text about the version")
    testing.expect(t, LightReady(light), "the light gets ready at the working gateway")
    testing.expect_value(t, light.error, "")
    LightClose(light)
}

@(test)
LiveGatewaysKeepANoteTest :: proc(t: ^testing.T) {
    if os.get_env("FREENET_LIVE", context.temp_allocator) != "1" {
        fmt.println("SKIPPED: a live test against the public gateways, set FREENET_LIVE=1")
        return
    }
    random: [6]u8
    crypto.rand_bytes(random[:])
    name: string = fmt.tprintf("odin-light-live-%02x%02x%02x%02x%02x%02x", random[0], random[1], random[2], random[3], random[4], random[5])
    first := new(Light)
    second := new(Light)
    defer free(first)
    defer free(second)
    // One connection at a time: the first leaves its note and goes, the second reads it from the network.
    start: time.Tick = time.tick_now()
    testing.expect(t, LightOpen(first, name, {poll_ms = 1000}))
    for nowMs(start) < 60_000 && !LightReady(first) {
        LightUpdate(first, nowMs(start))
        time.sleep(5 * time.Millisecond)
    }
    if !LightReady(first) {
        fmt.println("live: the first light did not get ready:", first.error)
    }
    testing.expect(t, LightReady(first), "the first light gets ready")
    text: string = "a note through the real gateway"
    testing.expect(t, LightPost(first, 5, transmute([]u8)text))
    for _ in 0 ..< 200 {                    // give the update time to leave and be confirmed
        LightUpdate(first, nowMs(start))
        time.sleep(5 * time.Millisecond)
    }
    LightClose(first)
    time.sleep(3 * time.Second)
    testing.expect(t, LightOpen(second, name, {poll_ms = 1000}))
    for nowMs(start) < 120_000 && !hasNote(second, 5, text) {
        LightUpdate(second, nowMs(start))
        time.sleep(5 * time.Millisecond)
    }
    if !hasNote(second, 5, text) {
        fmt.println("live: the second light did not read the note:", second.error)
    }
    testing.expect(t, hasNote(second, 5, text), "the second light reads the note back")
    LightClose(second)
}

// A name server that fails right when a node is opened again must not cost a round of attempts: the address the name had before is used.
@(test)
AGatewayNameThatFailsToResolveUsesTheLastAddressTest :: proc(t: ^testing.T) {
    name: string = "gateway-that-does-not-exist.invalid:31337"
    _, found := resolvedFind(name)
    testing.expect(t, !found)
    resolvedKeep(name, {address = net.IP4_Loopback, port = DEAD_PORT})
    endpoint, again := resolvedFind(name)
    testing.expect(t, again && endpoint.port == DEAD_PORT)
    light := new(Light)
    defer free(light)
    list: [1]Gateway = {{name, "0000000000000000000000000000000000000000000000000000000000000000"}}
    testing.expect(t, LightOpen(light, "a room", {gateways = list[:]}))
    LightUpdate(light, 0)
    testing.expect_value(t, light.error, "")
    testing.expect_value(t, light.state, LightState.INTRO)
    LightClose(light)
}

// The payload of a streamed GET answer (key, StoreResponse): the state comes out, anything else is refused.
@(test)
StreamedStateParsesTest :: proc(t: ^testing.T) {
    data: [64 + 1 + 8 + 5 + 1]u8
    data[64] = 1
    data[65] = 5
    copy(data[73:], "hello")
    state, ok := MessageParseStreamedState(data[:])
    testing.expect(t, ok)
    testing.expect_value(t, string(state), "hello")
    data[len(data) - 1] = 1                 // a contract came along: not for us
    _, ok = MessageParseStreamedState(data[:])
    testing.expect(t, !ok)
    _, ok = MessageParseStreamedState(data[:40])
    testing.expect(t, !ok)
}
