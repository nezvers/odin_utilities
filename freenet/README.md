# freenet

## Build and run
```
odin test . -strict-style -vet                       # offline tests: the bytes match the Rust library
odin run tool/room                                   # starts three local nodes (`freenet` in the PATH or FREENET_BIN), runs the tests with the live ones, stops them
FREENET_PORTS=7511,7512 odin test . -strict-style -vet   # the same against nodes that are running already
odin check . -no-entry-point -strict-style -vet
```

A client of a local [Freenet](https://freenet.org) node, written from its wire format (WebSocket on `127.0.0.1:7509`, bincode), and a **room**: small notes by key that
everybody who knows the room's name can read and leave, as the meeting place of `peer_to_peer` (`p2p.Rendezvous`). Two programs that know only a name find each other
through the Freenet network, then connect directly; no relay server of ours, no code pasted by hand.

```odin
room := new(local_node.Room)                                // about 270 kB; import "odin_utilities/freenet/local_node"
if local_node.RoomOpen(room, "a long secret room name") {   // the node must be running
    // every frame:
    local_node.RoomUpdate(room)
    p2p.LinkRendezvousUpdate(link, local_node.RoomProvider(room), &state, "my name", now_ms)
}
```

- `freenet.odin`: the requests (put, get, subscribe, update, close) and the answers of the node, `ContractKeyOf`, `Base58Id`. Allocation free: the caller gives the buffers.
- `notes.odin` (package `freenet`, pure, also builds for the web): the notes of a room, `RoomNotes`, the merge rule of the contract, `RoomParameters`, `RoomNotesFetch`. Shared by every client of a room.
- `local_node/` (package `local_node`): the client of a node on this computer or another one: `Room` (a WebSocket, the contract of the room, a cache of its notes), `RoomOpen/RoomUpdate/RoomPost/RoomClose`, `RoomProvider`. Imports `peer_to_peer` and `spacetimedb`.
- `light/` (package `light`, own README): a light node, no node program: the UDP client of a public gateway (`LightOpen/LightUpdate/LightPost/LightFetch`), the same room as `local_node`. Imports only this core.
- `room_contract/`: the contract (Rust, see AGENTS.md for building it), `room_contract.wasm`: the built contract that is embedded.

## What it needs and costs
- A node on the computer (`freenet` from freenet.org, runs as a service); it carries the traffic, finds the other members, punches its own holes.
- A note takes a fraction of a second to a second to reach the others (measured, `peer_to_peer/FREENET.md`); a room is for meeting and slow state, not for game input.
- The room name is the secret: the contract's address is a hash of it, the notes are not encrypted by the room (the invites carry their own session secret, as every invite does).
- The clocks of the members must agree to within 30 s (a note carries its writer's time; older ones are ignored).

## Known limits
- `RoomOpen(room, name, endpoint, token)`: a node on another computer is the same call with its address (`secure` for TLS), `token` goes out as `Authorization: Bearer`. Only the plumbing is tested (a fake node checks the request, close codes 4401, 4403 and 4503 have their own error text); a real hosted node was not available. The node answers only sources it trusts (its own network, or what the operator allowed). The `userToken` query of the node (for delegates) is not used.
- Notes are at most 512 bytes, a room keeps 32.
- A put of the contract goes out on every open (about 90 kB); the node merges it into the existing contract.
