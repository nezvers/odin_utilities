#+build !js
package p2p

// The meeting place on the public Freenet network, with no node program on the computer: the light node of `freenet/light` talks to a public
// gateway itself (a UDP session, polling every few seconds), so two programs that know only a room name find each other and then connect directly.
//
//     light := new(light.Light)                                  // about 600 kB: on the heap
//     if light.LightOpen(light, "a long secret room name") {
//         // every frame:
//         light.LightUpdate(light, now_ms)
//         LinkRendezvousUpdate(link, RendezvousFreenet(light), &state, "my name", now_ms)
//     }
//
// Latency is seconds (a poll every `poll_ms`, a gateway that routes), which is fine for finding each other and useless for game traffic: that stays on
// the direct link or the relay. The notes are the ones of the room contract (`freenet/notes.odin`), stamped by the writer's wall clock.

import light "../freenet/light"

RendezvousFreenet :: proc(node: ^light.Light) -> Rendezvous {
    return {user = node, post = rendezvousFreenetPost, fetch = rendezvousFreenetFetch}
}

@(private = "file")
rendezvousFreenetPost :: proc(user: rawptr, room: string, key: u32, data: []byte) -> bool {
    return light.LightPost(cast(^light.Light)user, key, data)
}

@(private = "file")
rendezvousFreenetFetch :: proc(user: rawptr, room: string, index: int, out: []byte) -> (length: int, ok: bool) {
    return light.LightFetch(cast(^light.Light)user, index, out)
}
