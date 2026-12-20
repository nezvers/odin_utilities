#+build !js
package p2p

import "core:net"
import "core:testing"

@(test)
BirthdayPickPortsTest :: proc(t: ^testing.T) {
    seen: [1024]u64
    state: u32 = 7
    ports: [BIRTHDAY_SPRAY]int
    all: map[int]bool
    defer delete(all)
    for _ in 0 ..< 20 {
        count: int = BirthdayPickPorts(seen[:], &state, ports[:])
        testing.expect_value(t, count, BIRTHDAY_SPRAY)
        for k in 0 ..< count {
            testing.expect(t, ports[k] >= BIRTHDAY_PORT_MIN && ports[k] < 65536)
            testing.expect(t, !all[ports[k]])           // never the same port twice, also across rounds
            all[ports[k]] = true
        }
    }
    testing.expect_value(t, len(all), 20 * BIRTHDAY_SPRAY)

    // the same seed gives the same ports (the simulation is repeatable)
    first, second: [16]int
    a, b: [1024]u64
    sa, sb: u32 = 99, 99
    BirthdayPickPorts(a[:], &sa, first[:])
    BirthdayPickPorts(b[:], &sb, second[:])
    testing.expect_value(t, first, second)

    // a used up range ends instead of looping
    full: [1024]u64
    for word in 0 ..< 1024 {
        full[word] = ~u64(0)
    }
    testing.expect_value(t, BirthdayPickPorts(full[:], &state, ports[:]), 0)
}

@(test)
BirthdayRouteTest :: proc(t: ^testing.T) {
    birthday: Birthday
    one: net.Endpoint = {net.IP4_Address{203, 0, 113, 5}, 4000}
    two: net.Endpoint = {net.IP4_Address{203, 0, 113, 6}, 4001}
    _, found := BirthdayRouteFind(&birthday, one)
    testing.expect(t, !found)
    BirthdayRouteSet(&birthday, 0, one, 17)
    BirthdayRouteSet(&birthday, 1, two, 40)
    socket, ok := BirthdayRouteFind(&birthday, one)
    testing.expect(t, ok && socket == 17)
    socket, ok = BirthdayRouteFind(&birthday, two)
    testing.expect(t, ok && socket == 40)
    BirthdayRouteSet(&birthday, 0, one, 18)             // a peer has one route: it is replaced
    socket, _ = BirthdayRouteFind(&birthday, one)
    testing.expect_value(t, socket, 18)
}

BIRTHDAY_SEEDS :: #config(BIRTHDAY_SEEDS, 50)

// One run: a host behind a symmetric NAT with random ports and a host behind a port restricted NAT, everything seeded.
BirthdayRun :: proc(seed: u32, random_first: bool) -> (took: i64, punches: int, sprays: int, routed: bool) {
    sim: ^Sim = new(Sim)
    defer free(sim)
    SimInit(sim)
    random_nat: int = SimAddNat(sim, SimConfigOf(.SYMMETRIC_RANDOM))
    strict_nat: int = SimAddNat(sim, SimConfigOf(.PORT_RESTRICTED))
    sim.nats[random_nat].random = seed * 2654435761 + 1
    random_host: ^SimHost = SimAddHost(sim, random_nat)
    strict_host: ^SimHost = SimAddHost(sim, strict_nat)
    random_link: ^Link = SimLink(random_host)
    strict_link: ^Link = SimLink(strict_host)
    defer free(random_link)
    defer free(strict_link)
    random_link.id = seed * 2 + 1000001
    strict_link.id = seed * 2 + 1000002
    now: i64
    if random_first {
        took = SimConnect(sim, random_link, strict_link, &now)
    } else {
        took = SimConnect(sim, strict_link, random_link, &now)
    }
    for i in 0 ..< MAX_PEERS {
        routed ||= random_link.birthday.routes[i].used
    }
    return took, random_link.birthday.punches_sent, strict_link.birthday.sprays_sent, routed
}

// The pair that used to fail (SimExpected said so): random ports against a port restricted NAT, in both roles, 50 seeds each.
@(test)
SimBirthdayTest :: proc(t: ^testing.T) {
    for random_first in ([2]bool{true, false}) {
        connected: int
        total_ms, worst_ms: i64
        punches, sprays: int
        for seed in 1 ..= u32(BIRTHDAY_SEEDS) {
            took, sent, sprayed, routed := BirthdayRun(seed, random_first)
            if took >= 0 {
                connected += 1
                total_ms += took
                worst_ms = max(worst_ms, took)
                testing.expect(t, routed)
            }
            punches += sent
            sprays += sprayed
        }
        testing.expect(t, connected >= BIRTHDAY_SEEDS - 1)
    }
}
