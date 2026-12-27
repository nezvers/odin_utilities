# freenet/light

## Build and run
```
odin test freenet/light -strict-style -vet                 # from odin_utilities: golden bytes, a fake gateway on loopback UDP (a port the system picks)
FREENET_LIVE=1 odin test freenet/light -strict-style -vet  # the same plus a test against the real public gateways (about 10 s, polite: one session at a time)
odin check freenet/light -no-entry-point -strict-style -vet
```

A light [Freenet](https://freenet.org) node written from the wire format of its UDP transport: no node program, no WebSocket, one package. It speaks to a public
gateway as a peer without ring connections (the gateways serve that: GET, PUT, UPDATE) and gives an application the same **room** as `freenet/local_node`: small
notes by key that everybody who knows the room's name can read and leave, the meeting place of `peer_to_peer`.

```odin
node := new(light.Light)                                 // about 600 kB, fixed buffers; import "odin_utilities/freenet/light"
light.LightOpen(node, "a long secret room name")         // no traffic yet
// every frame, with a clock in milliseconds:
light.LightUpdate(node, now_ms)                          // non blocking UDP: nothing waits
if light.LightReady(light) { light.LightPost(node, key, data) }
length, ok := light.LightFetch(node, 0, out[:])          // the notes of the room, fresh ones only
```

- The room is the contract of `freenet` (`RoomParameters`, `ROOM_CONTRACT`). The first member finds it missing and puts it; everybody polls with GET (`LightOptions.poll_ms`,
  3000 ms) and merges what it reads with the rule of the contract. Notifications of other peoples updates never reached a client without ring connections, so there is no push.
- Gateways: the three public ones are built in (`GATEWAYS_DEFAULT`); `LightOptions.gateways` replaces the list (a caller that has TLS can fetch `freenet.org/keys/gateways.toml`).
  Two tries per gateway, then the next one; a whole round without success pauses 30 s. `light.error` says what happened.
- The version we announce is 0.2.168. A gateway silently drops the intro of a version below its floor, so a gateway that never answers may mean the floor moved: see `AGENTS.md` and `FINDINGS.md` (the measurements the code is written from).
