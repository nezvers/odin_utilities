# fake_lan: notes for agents

Rules and commands for every library: [../AGENTS.md](../AGENTS.md). User description: README.md.

- A user mode proxy over a `p2p.Link` (no driver, no admin rights): the guests open the host game's ports on their own computer and carry TCP/UDP to the host's `127.0.0.1`; announcements (broadcast, multicast) of the host's game are caught and sent again on the guests' network. Hub and spoke: guests reach the host only.
- `profile.odin`: what a game uses (`t7777 u27015-27020 a4445@224.0.2.60!mc`), built in list `BUILTIN_SOURCES` (ports from the games' documentation, none tried against a real game here). `wire.odin`: the six message kinds. `lan.odin`: `FakeLan` engine, fixed storage (`new(FakeLan)`, ~1.3 MB), `LanUpdate` after `p2p.LinkUpdate`, the tests (two real Links on loopback, stand in TCP/UDP servers). `sockets.odin` + `multicast_*.odin`: core:net has no multicast, so the join is a raw setsockopt.
- The host allows only profile ports (plus the TCP port a Minecraft announcement names, `learned`). Messages are `p2p.MAX_PAYLOAD`; TCP chunks flow control comes from the Link window (`LinkSend` false = keep the data in `pending`).
- Loop guard: the guest's emit socket ports (`emit_ports`) are ignored by the host capture and the guest listeners (host and guest on one computer). `port_shift` lets a test run both roles on one machine.
- Tests need free ports 47731..47733 and 48731..48733 (fixed, no other package may use them).
- Presets (`BUILTIN_SOURCES`) are only text for `ProfileParse`; the demo fills one text field per part from a preset (`PortsFormat`, `Ip4Format`) and builds the profile from the fields (`PortsParse`, `Ip4Parse`): a user never writes the `t7777 a8888` syntax. Terraria's LAN list is UDP broadcast on 8888 (`a8888`), not tried against the game here.
- The demo (`demo_common/demo_room.odin`) exchanges codes by hand like p2p/tool/chat; its script stays off the internet (`ctx.log != nil`: no STUN, loopback candidates).
