# freenet TODO

## Next
- [x] `light/`: the UDP client of a public gateway (2026-12-20): session, Connect/Get/Put/Update, the room, fake gateway and live tests.
- [x] `peer_to_peer` glue: `p2p.RendezvousFreenet(light)` (`peer_to_peer/rendezvous_freenet.odin`, `#+build !js`).
- [x] (high) Mailbox (2026-12-20): `peer_to_peer/mailbox.odin`, the link datagrams as notes of the room when no direct path works (text only, seconds of delay), so Freenet needs no relay. Open: (medium) measure it between two real networks with a symmetric NAT; (done) the mailbox has its own room (`p2p.FreenetMailbox`), so 32 notes serve a star of a host and 4 busy guests; more members need several mailbox rooms (open); (low) files over a faster second path (a Freenet stream) are not tried.
- [ ] (medium) `light`: push of other clients' updates (a ring connection to the acceptor of a Connect answer, or an exact summary exchange); polling every 3 s is the stand in. Watch the version floor of the gateways (`light/AGENTS.md`).
- [ ] (low) `light`: GET answers that are operation streams (over 64 kB), IPv6 gateways.
- [x] Bearer token and a node on another computer (`RoomOpen` endpoint and token). TLS tried 2026-12-19 (throw away TLS 1.3 proxy with a self signed certificate in front of two real nodes of `tool/room up`): the client refuses the certificate by default with a clear text, `P2P_CA_FILE=<cert>` trusts it and both rooms were ready (put and subscribe through TLS), `P2P_TLS_VERIFY=off` works too. Open (low): a hosted node with a certificate of a public authority and a token (needs an account at a host).
- [x] (medium) `tool/room` starts nodes for the live tests. Still open: running it from `tool/test` (needs a node program on every machine).
- [ ] (low) Streamed answers (`StreamHeader`/`StreamChunk`) for states over 64 kB, if a contract ever needs it.
- [ ] (low) Web build: a WebSocket from the page (the node is on the computer, the page is not).
