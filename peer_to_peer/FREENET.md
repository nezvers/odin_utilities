# Freenet as a way to need DERP less

Notes from reading Freenet (December 2026) and a first measurement. Nothing in `peer_to_peer` uses Freenet yet.

## What DERP does here, and what Freenet could take over

| Job | DERP today | Freenet |
|---|---|---|
| Meeting: a host publishes an invite under a room key, a guest finds it and answers | relay rooms, `SIGNAL` packets | a room contract: the invite and the reply are state that both sides subscribe to |
| Hole punching help | STUN, the relay as introducer | nodes punch holes themselves; the introducer is the peer that routed the connect |
| Data when no direct path exists | the relay forwards packets | contract updates between subscribers (state, not packets) |

Freenet suits slow shared state (chat, rooms, records, inboxes). It is not a packet relay: every message is a contract update that goes through merge and is replicated to the hosting peers.

## What a client needs (from `freenet-stdlib`, `freenet-core` docs)

- A local node (`freenet network`) and a WebSocket to it (default port 7509). The app sends `ClientRequest::ContractOp` (Put, Get, Update, Subscribe, Unsubscribe) and receives `UpdateNotification`.
- Two encodings: bincode and flatbuffers (schemas in `freenet-stdlib/schemas/flatbuffers`). A TypeScript client exists.
- A contract is a WASM module with `validate_state`, `update_state` (a commutative merge), `summarize_state` and `get_state_delta`. The arena modules already show how to build such a module in Odin (`spacetimedb/module`).
- `freenet-stdlib` and `freenet-migrate` are LGPL-3, `freenet-core` is AGPL: write our own client from the wire format, do not copy their code.

## Measurement, 2026-12-19

Three local nodes on 127.x.0.1 (one gateway, two peers; `--min-number-of-connections 1`), release 0.2.178 of the node. The ping app of `freenet-core/apps/freenet-ping` (a contract that merges timestamps per peer), changed to print `now - timestamp` for every update it receives. Both clients write the same contract at the same rate, one per node, so the numbers are the delay from a client's write to the other client's notification (through its own node, the network and the other node). Same machine, same clock, loopback: no network delay is included.

| Rate per client | median | p95 | notes |
|---|---|---|---|
| 1 per second | 60 to 120 ms | about 130 ms | own echo through one node: 20 to 45 ms |
| 2 per second | 36 and 63 ms (the two directions) | 54 and 81 ms | |
| 5 per second | 115 and 89 ms | 379 and 495 ms | tail up to 770 ms |
| 10 per second | seconds | up to 19 s | updates pile up, almost nothing arrives |
| 20 per second | hundreds of ms and growing | | `contract queue full, try again later` errors, the other client's updates barely arrive |

What this says: a contract that every player writes to at 20 steps a second does not work (the node rejects and queues), and the ping contract (whole state merged for every update) is not a tuned contract. Up to about 2 updates per second per writer the delay is a good fraction of a second even with a network delay added; 5 per second has a bad tail.

The measurement is not a verdict on the design: it is one contract, loopback, three nodes, a node that was not tuned. Not changed by a tiny state (see the second measurement); still untested: a real network and more nodes between the two peers.

## Second measurement: tiny state, no logging

The same run with the contract changed to keep one timestamp per peer (state a few dozen bytes) and its 30 log calls removed. It was not faster: 2 per second 51 and 81 ms (as before), 5 per second 454 and 425 ms median (p95 above 1.1 s, worse than before), 10 per second 2.6 and 7.9 s, 20 per second the same "contract queue full" errors. So the limit is not the size of the state or the contract's logging: it is the node's handling of one update (validate, merge, summary, fan out, in a Wasm sandbox) and its queue per contract. Writing at game rates needs batching (one update per 200 to 500 ms carrying many inputs) or is simply the wrong tool; one contract per player pair would not change the per-update cost, only spread the queue.

## Done: the room provider

The `freenet` library (next to this one) implements it: a client of the local node written from the wire format, a room contract and `freenet.RoomProvider` for `LinkRendezvousUpdate`. Two real UDP links that knew only a room name met through two local nodes in about 1.5 s (live test `RoomConnectsTwoLinksTest`).

## Plan, if it is taken further

1. Rendezvous first (the interface exists: `rendezvous.odin`, `Rendezvous.post/fetch`): a room contract with the host's invite and the guests' replies, behind a small interface in `peer_to_peer` (paste codes, DERP rooms, Freenet), as an optional glue package so the core library keeps no dependency on a node.
2. Then state sync of slow things (arena records, rounds, scores) as contract updates: 1 to 2 per second is what the measurement supports.
3. Game input stays on the direct UDP path; DERP stays as its relay fallback.

How the spike was run (kept outside the repository, in the git ignored `references/freenet`): a Python launcher started the gateway and two peers with `--is-gateway`, `--gateway ip:port,hex-pubkey`, `--skip-load-from-network` (the keys are raw 32 byte X25519 secrets in hex), the contract was built with `fdev build --features contract`, and the ping app was run with the same tag, ttl and frequency on both nodes (the contract key depends on those parameters).
