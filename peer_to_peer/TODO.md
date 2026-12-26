# peer_to_peer TODO

Tick an item when it is done and verified (tests pass, committed).

## Next
- [x] (high) Birthday punching, random-port symmetric NAT against a port restricted NAT (`birthday.odin`, 2026-12-20).
- [ ] (later) Birthday punching on a real carrier NAT: waiting for hardware (2026-12-20: the home WAN and the mobile tethering are both cone NATs, `tool/meet` prints the NAT kinds; the sim passes 50 of 50). Run `tool/meet` between this PC and any network that prints "mapping DEPENDENT" to check real mapping table limits (256 extra sockets, about 1300 packets per second for a few seconds).
- [ ] (medium) Random against random (or against a counting symmetric NAT): both sides would send from many sockets and spray at once; the product of mappings and permissions has to be about 64000 for one meeting, so it needs about 250 x 250 per round and a longer window, untested for what real routers allow (mapping table sizes). Real routers are not tried: only the simulation proves the logic.
- [ ] (low) Birthday punching in the browser build: none (no sockets); the DERP relay or WebRTC carries it.
- [x] (medium) `TestRouterUdp` (portmap.odin) failed on the Windows runner of GitHub: its stand in router runs on a new thread, which a loaded runner does not start in time. The test waits for it now, and says what the router saw if it fails again.
- [x] (low) A larger send window: 256 messages and 256 KB instead of 64 (`INVITE_VERSION` 8). In fake_lan one connection went from 2.8 to 10 MB/s at 20 ms ping and from 0.7 to 2.5 MB/s at 80 ms.

## Deterministic sync (from the Cheetah review, see SIMULATION_SYNC.md)
- [x] (high) The rollback core `sim_sync`: `Sync(World, Input, Players, Ring)` with a snapshot ring, guesses = the player's last input, rollback and resimulation on a different late input, a world hash per tick, `SyncConfirmedTick`, double run debug mode. No network, no block hash.
- [x] (high) The packet of `sim_sync` (`sim_sync_net.odin`): nothing reliable: every tick one unreliable packet with all unconfirmed inputs, a confirmation tick and the hash of the newest confirmed tick; input delay, `SyncCanAdvance`, desync detection; tested over a line with 25% loss, duplicates, delay.
- [x] (high) `sim_sync_link`: `SyncLinkPump` sends the packet to each peer and feeds what arrives; tested with two real Links over a lossy delayed line.
- [x] (medium) The sample: `demo_common/rollback.odin`, coin grab for two peers without a referee on `sim_sync` (the same `move`, test over a lossy line). Not wired into the screens (the menu and the join by code know only the host authoritative session).
- [x] (medium) The menu choice for the rollback mode: the host's button, the host sends a reliable `R` message when the guest connects and the guest switches (`rollback_asked`). Not tried between two real programs and a relay yet (needs the internet and two windows).
- [x] (medium) Up to 4 players in the rollback game as a star: the host is player 0 and forwards what it knows of the others to each guest as its own buttons (masks of its `SyncNet`), `Sync.active` for a match with fewer players than the capacity, a Start button on the host (guests connected before it plays), the hello carries `R, player, count`. Tested with 3 players over bad lines (`test_rollback_three_players_play_the_same_match`). Limit: the host waits for the slowest guest before it forwards a tick, and a guest of a bad line slows the others; a real mesh (guests talking to each other) is not done (the Link is a star). Not tried between real programs.
- [x] (medium) A debug mode that runs each tick twice from the same snapshot and compares the hashes (`Sync.debug_double`).
- [x] (medium) `block_sync`: resync of a stale buffer by block hashes (HEADER, HASHES, NEEDS, BLOCK messages, two state machines, no allocation, verified by a hash of the whole). Not used yet.
- [ ] (medium) `ai_messaging`: update a stale but complete copy of a changed file through `block_sync` (an interrupted transfer already resumes by its `.part` file): new frames, a sha256 per block instead of FNV, the sender asks the receiver what it holds. Whole blocks only.
- [x] (medium) Input wait feedback for the clock and an adaptive input delay: each packet says how late the peer's inputs came (`late`), `SyncNetAdvise` raises the delay when they were more than a tick late and lowers it when more than three early (every 60 ticks), `Sync.max_ahead` makes the faster computer wait. Tested with 7 to 10 ticks of one way latency (`SyncNetAdaptiveDelayTest`). Also grows when a rollback played more ticks again than a budget (`SyncRollbackDepth`, `SyncNetAdvise` depth and budget).
- [ ] (low) Host migration refinements (amsg already elects a new host by the `.AUTO` race): probe the old host for 3 s before taking over, a room that says "ended" for a while.
- [x] (medium) The reason a code is refused: `InviteExplain`/`InviteFaultText` (another version, damaged, not a code) in the sample and `tool/chat`. A refusal packet is not possible (sealed with the code's secret).
- [ ] (low) Forward error correction on the reliable channel (GF(256) repair packets in proportion to the reported loss): measure with `tool/bench` on a lossy line first.
- [x] (low) Late join checkpoint (every `CHAIN_EVERY` = 300 ticks) with a hash chain: `SyncJoinOffer`, `SyncChainHead`, `SyncJoin` (verifies the donor's world against the head the other members report), `SyncJoinInputs`, `SyncJoinCatchUp`; tested with a lying donor (`SyncLateJoinTest`). Carried over the Link by `sim_sync_link/join.odin` (`Join`, `JoinStart`, tested on real sockets: `LateJoinOverLinkTest`). Not done: a referee in a star (a guest reaches only the host, so the head is not cross checked there; needs members that are connected to each other), a returning member claiming its own old checkpoint (use `block_sync` against it), a signed head (the chain is 64 bit FNV).
- [x] (medium) Sample game: make a watching late guest a player at an agreed tick (`Sync.active` changes on every end at the same tick, the host announces it with the tick, the host's forwarding masks change with it).

## Low priority
- [ ] Test the Kerberos login (the Negotiate scheme of an HTTP proxy, `proxy_sspi_windows.odin`) against a real Kerberos realm. Until then only the NTLM fallback was exercised (the computer
      the tests run on is not in a domain, so SSPI picks NTLM). A free way, scripted:
  - A MIT Kerberos KDC in a container (realm such as `TEST.LOCAL`, a user, the service `HTTP/proxy.test.local`) and Squid with `negotiate_kerberos_auth` and the keytab in a second one.
  - `proxy.test.local` in the hosts file (Kerberos needs the real name of the proxy, not an address), and a registry key under `HKLM\SYSTEM\CurrentControlSet\Control\Lsa\Kerberos\Domains\<REALM>`
    with the KDC address so Windows finds the realm (set by the script, removed afterwards; needs administrator rights once; Docker or WSL must be running).
  - New: Negotiate with an explicit user and password (`REALM\user:password` through SSPI with an identity), because a computer that is not in the realm has no ticket for the signed in user.
    It is useful on its own for logging in as another account.
  - A tool (`peer_to_peer/tool/...`) that sets it up, connects through the proxy by name, prints which package SSPI chose (Kerberos or NTLM) and checks the Squid log for a Kerberos authenticated user.
  - Other route, no new code: a Windows evaluation VM joined to a Samba AD domain, tested as a signed in domain user (heavy: an ISO, Hyper-V, an evaluation licence that expires).
- [ ] Kerberos on Linux and macOS (GSSAPI, a ticket from `kinit` or a keytab, the same service name rule). Nothing of it exists now: there the message asks for `DOMAIN\user:password` (NTLM).
