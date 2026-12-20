# Odin client of the Freenet gateway transport: findings (2026-12-20)

These are the measurements of the spike that came before this package (a throw away program, not in the repository); `light` is written from them.
Wire facts only, written from observation of the public gateway gw1.freenet.org:31337 plus layouts read in freenet-core (AGPL, no code copied).
No public IP or secret is stored here. Every stage ran against one gateway, one connection at a time.

## Verdict
A gateway serves a transient, non ring client over the plain UDP session: Connect, GET, SUBSCRIBE, PUT (code hash and full contract as a stream) and UPDATE all work. Only push notifications of other peoples updates did not arrive in three variants. An all Odin light node is feasible; polling GET replaces the push.

## Stage A: the session (works)
Intro (see memory file) then ack, then data packets. Packet = `0x02 | nonce 12 | AES-128-GCM ciphertext | tag 16`, max 1200 bytes (plaintext at most 1171).

| Fact | Value |
|---|---|
| We decrypt with | the 16 byte session key we put into the intro |
| We encrypt with | the key in the gateway's AckConnectionV2 (its "inbound" key) |
| Nonce | any unique 12 bytes; we use 4 random bytes + u64 LE counter (starts at 2^62) |
| Confirmation | no special packet: the gateway completes the handshake on the first packet that decrypts under its key. We send a NoOp with confirm_receipt [0] |
| Our packet ids | start at 1 (0 is the gateway's ack); gateway ids also count up from 1 |
| Ping | payload tag 4 + u64 sequence; Pong tag 5 + same sequence; neither is ever acked. Gateway pings about every 5 s and answers ours; 5 unanswered pings kill the session, 120 s silence too |
| Receipts | `confirm_receipt` Vec<u32> piggybacks on any packet. Ack only ShortMessage, StreamFragment, Upgrade. Do NOT ack NoOps (gateway NoOps are pure receipt carriers; acking them is an endless ping pong) |
| Version we announce | 0.2.168 (floor 157). From 0.2.169 peers may send zstd compressed NetMessages (prefix `01 00 00 00`), and Odin has no zstd; announcing 168 avoids it |
| Gateway version | ff 00 02 00 b2 00 9d 01 = 0.2.178, floor 157, format 1 |

What the gateway sends unasked once a Connect was sent (not before): NeighborHosting HostingAnnounce (ids of contracts it hosts), InterestSync ChangeInterests, ObservedAddress. All decoded, all can be ignored.

ShortMessage (tag 1) = u64 length + one bincode `NetMessage`. NetMessage = u32 0 (V1) + NetMessageV1 tag u32:
Connect 0, Put 1, Get 2, Subscribe 3, Update 4, Aborted 5, NeighborHosting 6, InterestSync 7, ReadyState 8, SubscribeHint 9.

Primitive layouts (bincode 1.x, little endian, fixed ints): Vec/Bytes = u64 len + bytes; Option = u8 0/1; bool = u8; enum = u32 tag; usize = u64; ContractInstanceId = 32 raw bytes; ContractKey = 32 id + 32 code hash (64 raw bytes); SocketAddr = u32 0 (V4) + 4 bytes + u16 port (tag 1 = V6); Location = f64; Transaction = Ulid as its 26 char Crockford string (u64 26 + text) + Option<Ulid> parent (u8 0); the ULID's last byte is the op type (Connect 0, Put 1, Get 2, Subscribe 3, Update 4), first 48 bits the unix ms; public key = Vec<u8> of 32; VisitedPeers = 64 raw bytes (bloom, no length), all zero is fine.

## Stage B: ring Connect (works)
Request: `NetMessage V1 | tag 0 | ConnectMsg::Request(0) | Transaction | desired_location f64 | joiner.pub_key (u64 32 + 32 random bytes) | PeerAddr::Unknown (u32 0) | ttl u8 | visited 64 zero bytes | uphill_budget u8 8` (165 bytes).
Answers seen: `ObservedAddress` (variant 2: Transaction + SocketAddr = our public endpoint, STUN like, within 1 s), then either `Response` (variant 1: Transaction + acceptor PeerKeyLocation = 32 byte key + PeerAddr tag 1 + SocketAddr of a ring peer, 1 to 4 s) or `Rejected` (variant 3: Transaction + f64). The gateway does not need the Connect for GET/SUBSCRIBE, but sends its hosting announcements only after it.

## Stage C: contract operations (all work for a non ring client)
All requests are ShortMessages. htl 6 worked; answers carry `hop_count`.

| Op | Request layout | Answer |
|---|---|---|
| GET | Get tag 2, variant 0: tx, instance_id 32, fetch_contract u8, htl u64, visited 64, subscribe u8 | unknown key: variant 1 Response: tx, id 32, result u32 1 (NotFound), hop u64. Found with code held by the node: variant 5 ResponseCodeHash: tx, id 32, key 64, state (Vec), params (Vec), hop u64 (state inline, within 1 s). A found key can also come as variant 1 with result 0: key 64, StoreResponse{state Option<Vec>, contract Option<container>}, hop |
| SUBSCRIBE | Subscribe tag 3, variant 0: tx, id 32, htl u64, visited 64, is_renewal u8 | variant 1 Response: tx, id 32, result u32 0 (Subscribed: key 64) or 1 (NotFound), hop u64. Hop 4 reached the gateway's holder in about 1 s |
| PUT, code already known (RequestCodeHash) | Put tag 1, variant 9: tx, key 64, params Vec, related_contracts u64 0, state Vec, htl u64, skip_list u64 0 | unknown code: variant 10 NeedCode: tx, code_hash 32. Known: variant 1 Response: tx, key 64, hop u64 ("stored") |
| PUT, full contract | announce ShortMessage Put variant 2 RequestStreaming: tx, stream_id u32, key 64, total_size u64, htl u64, skip_list u64 0, subscribe u8; then the stream | variant 1 Response "stored, hop_count 10" about 0.3 s after the last fragment. Room contract 92110 byte body, 82 fragments |
| UPDATE | Update tag 4, variant 0 RequestUpdate: tx, key 64, related u64 0, state Vec (the full new state) | no reply at all; the gateway merged it with the contract (a later GET showed both notes) |

Stream layout (operation streams): StreamFragment payload tag 2 = stream_id u32 (TOP BIT SET, `0x80000000 | n`; without it the gateway reads the assembled bytes as a NetMessage, fails and silently drops our whole session) + total_length u64 + fragment_number u32 (from 1) + payload Vec + metadata Option (we send 0). Payload per fragment 1130 bytes, no receipts piggybacked on fragments. Stream body of a PUT = bincode PutStreamingPayload: `ContractContainer::Wasm (u32 0) | V1 (u32 0) | wasm Vec | code_hash 32 | params Vec | key 64 | related u64 0 | state Vec`. The gateway confirms every fragment in its NoOp receipts; retransmit unconfirmed ones with the same packet id. The node evicts streams slower than 32 KB/s: send the 82 fragments in a burst of groups of 4 (about 1 s), not 6 s.

State read back after PUT of the room contract: our note, later stamp wins, two keys merged after UPDATE (contract rules run on the gateway side as expected).

## What did not work / is unknown
- Push notification, settled 2026-12-20 by reading freenet-core (`operations/update.rs get_broadcast_targets_update`): an update is sent only to peers that are in the connection manager (ring connections) and advertised hosting the contract; a plain subscriber is not a target (the interest manager arm was removed upstream, #4642), so no message of ours can make a gateway push to us. Polling is the design. Earlier tries: a client subscribed (SUBSCRIBE answered "Subscribed") never received a `BroadcastTo` when a second client updated the same contract. Tried 3 variants, all silent: plain subscribe; plus InterestSync Interests{FNV-1a hash of the 32 id bytes} (the gateway answers with SummaryDigests: `u64 1 | hash u32 | Option tag 1 | 16 byte digest`); plus an empty Summaries entry and a NeighborHosting HostingAnnounce of the contract. Unknown whether a ring connection (an acceptor from a Connect Response, which needs NAT hole punching) is required, or the summary exchange must be answered exactly. Polling with GET works and is cheap (one packet each way).
- Not tried: V6, QUIC upgrade (payload tag 7, ignorable: never sent to us), ResponseStreaming of big GET states (state here was 21 bytes; a big answer would arrive as StreamFragments, reassembly is only logged), subscribing through a Connect Response acceptor.
- Contract hosting persistence of our test contract is public: the room `odin-spike-gateway-test` exists on the network (about 21 to 42 bytes of state).

## Size of an Odin light node
Session + keepalive + receipts 450, bincode helpers 150, message encoders and decoders (Connect, Get, Subscribe, Put, Update, interest) 500, stream send and receive with retransmit and reassembly 350, gateway list, retry, reconnect, rate limit etiquette 200, adapter to the existing `Rendezvous` (GET poll + UPDATE + PUT-if-missing) 200: about 1800 to 2200 lines. A hosting ring peer stays 6 to 10k.

## Recommendation
Build the light node: gateway session, GET polling, UPDATE and PUT. Keep the node program out. Re check the version floor each release (the intro refuses a version below the gateway's floor silently), keep the announced version at 0.2.168 or add zstd, and use the gateway list from freenet.org for failover. Investigate push notification once (acceptor connection) before relying on polling latency.
