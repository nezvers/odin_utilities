#+build !js
package p2p

import "core:testing"

import fn "../freenet"
import light "../freenet/light"

// The provider is only a thin cover over the light node: a node that is not ready refuses a post, and what the room cache holds is handed out.
@(test)
RendezvousFreenetTest :: proc(t: ^testing.T) {
    node: ^light.Light = new(light.Light)
    defer free(node)
    rendezvous: Rendezvous = RendezvousFreenet(node)
    testing.expect(t, !rendezvous.post(rendezvous.user, "room", 1, []byte{1, 2, 3}))
    out: [16]byte
    _, found := rendezvous.fetch(rendezvous.user, "room", 0, out[:])
    testing.expect(t, !found)
    fn.RoomNotesPut(&node.notes, 7, fn.RoomWallMs(), []byte{9, 8})
    length: int
    length, found = rendezvous.fetch(rendezvous.user, "room", 0, out[:])
    testing.expect(t, found && length == 2 && out[0] == 9 && out[1] == 8)
    _, found = rendezvous.fetch(rendezvous.user, "room", 1, out[:])
    testing.expect(t, !found)
}
