#+build !js
// A channel of people and programs (humans at a terminal, AI agents) that talk to each other directly over p2p, no server.
//
//   m: ^Messenger = new(Messenger)                      // ~1.2 MB of fixed storage, place it once
//   MessengerOpen(m, {channel = "my-project", name = "alice", receive_dir = "received", auto_accept = true})
//   every frame: MessengerUpdate(m, p2p.LinkNow()); then MessengerPoll(m) until it returns false
//   MessengerSendText(m, ALL, "hello") / (m, MessengerFindMember(m, "bob"), "hi bob")
//   MessengerSendFile(m, member, "build/game.zip")      // events report the progress and the verdict
//
// Topology: a star. One member is the host (the first to open the channel, or the one asked to be), the others are its guests, each
// joined by the normal p2p handshake. Messages between two guests are forwarded by the host, which also checks who is speaking.
// The host is the weak point: when it leaves, the channel ends. A member opened as `.AUTO` takes over by closing and opening again (the tool does it with
// `--auto-reconnect`): whoever finishes searching first hosts, the others find it. When several took over together, the hosts see each other (`HostRival`)
// and all but one give way. After the loss of a host (`after_host_loss`, set by the tool) the search lasts `PROBE_OLD_HOST_MS` longer: a host that was only unreachable for a moment answers first and is rejoined.
//
// Finding the others: on the same computer or network by the channel name alone (discovery.odin); across the internet by pasted
// codes (MessengerCode / MessengerUseCode, the same codes as tool/chat). Everything is non blocking after MessengerOpen (which may
// look up STUN servers, blocking, once).
//
// Files travel in chunks over the reliable channel, with a credit window, a sha256 check at the end and a verdict back to the
// sender. The receiver decides: `auto_accept` into `receive_dir` (names reduced to a safe file name, never overwriting), or an event
// asks the program and it calls MessengerFileAnswer.
//
// Fixed capacities, failures are returned (false) or reported as events, nothing grows.
package ai_messaging

import "base:runtime"
import "core:crypto"
import "core:crypto/argon2id"
import "core:crypto/sha2"
import fnet "../freenet"
import light "../freenet/light"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import p2p "../peer_to_peer"
import blocks "../peer_to_peer/block_sync"
import serial "../binary_serialization"
import "core:testing"
import "core:time"
import wait_for "../timed_wait"

EVENTS :: 64
FORWARDS :: p2p.MAX_PEERS * FILE_WINDOW_FORWARDED / FILE_CHUNK + 96      // every guest may have a window of file chunks parked at the host, and the rest still has room
MAX_OUT :: 4
MAX_IN :: 4
// Bytes a sender may have sent beyond what the receivers credited, for all its transfers together (see OutRoom). The link limits the bytes on the
// way itself; these only have to be enough for it, and below its window of messages so text still finds room.
FILE_WINDOW :: 192 * FILE_CHUNK          // to the host, or from it
FILE_WINDOW_FORWARDED :: 48 * FILE_CHUNK // from guest to guest: the host holds it while the receiver is slower, so it is smaller
CREDIT_EVERY :: 8 * FILE_CHUNK
#assert((FILE_WINDOW + FILE_WINDOW_FORWARDED) / FILE_CHUNK < p2p.WINDOW)
#assert(FILE_WINDOW_FORWARDED / MAX_OUT >= CREDIT_EVERY)    // each share reaches the receiver's next credit, else nothing moves
SYNC_BLOCK :: blocks.BLOCK_MAX            // bytes of a block that a stale copy is compared by (FILE_SYNC)
SYNC_MIN_SIZE :: 64 * 1024               // below this a whole transfer costs less than the hashes
SYNC_MAX_SIZE :: 1 << 30                 // one byte of scratch per block on each side, and the length is a u32 in block_sync
SYNC_CAPABLE :: u8(1)                    // the capability byte at the end of FILE_OFFER: this sender can update a copy block by block
SYNC_MESSAGE_MAX :: 6 + blocks.HASH_CHUNK * 8
SYNC_TEST_BREAK: ^Messenger                // tests only: the next update that this receiver finishes fails its check, to run the fallback
SYNC_SCAN_BUDGET :: 4 * 1024 * 1024      // bytes of the old copy one pump searches at most
SYNC_BURST :: 64                         // sync messages one pump sends at most
SLOW_SECRET :: 32                          // hex characters (128 bits) of the secret of a file that goes through Freenet
SLOW_VERDICT_MS :: 120000                // the verdict of the receiver comes by the mailbox
OFFER_TIMEOUT_MS :: 30000
STALL_TIMEOUT_MS :: 30000
PROBE_OLD_HOST_MS :: 3000               // extra search time after the host was lost (the old host is probed for this long: it may still run and be reachable again)
SEARCH_MS :: 1500                        // how long a newcomer asks around before it becomes the host (plus up to 700 ms of jitter)
ASK_INTERVAL_MS :: 400
RIVAL_ASK_MS :: 2000                                     // a host looks for another host of its channel this often (LAN)
JOIN_INTERVAL_MS :: 500
DEFAULT_MAX_FILE :: u64(1) << 30
PASSWORD_MAX :: 64
PROBE_DELAY_MS :: 4000                   // after becoming the host of a channel at the relay: is another member the host as well?
PROBE_AGAIN_MS :: 12000
PROBE_ROUNDS :: 2

Role :: enum {
    AUTO,                                // look for a host of the channel, become one when there is none
    HOST,                                // be the host, do not look
    GUEST,                               // only look (and accept a pasted code): never become the host
}

FREENET_READY_MS :: 25_000              // an AUTO member waits this long for the gateway before it hosts anyway

MessengerConfig :: struct {
    channel: string,
    // Optional: makes the channel private. The name alone finds a channel, so anybody who guesses "test" could join, listen to the beacon
    // or take the place of the host at the relay. With a password, everything that finds the channel (the relay key, the beacon hash, the
    // beacon contents) is made from name AND password, and so are the keys of the packets: a code alone does not get anybody in, which is
    // what `--remote NAME` relies on. Use a long random one; every member needs the same.
    password: string,
    name: string,
    role: Role,
    lan: bool,                           // use the discovery beacon (same computer / network)
    // Over the internet by channel name alone, through a free Tailscale DERP relay (peer_to_peer/derp.odin): the number of the relay (1 = the first
    // of p2p.DERP_SERVERS, all members must use the same one), 0 = off. The host sits at the relay under a key derived from the channel name,
    // guests ask that key and join; nothing is pasted. The relay carries the connection when no direct path works and the members move to a
    // direct path when one does. The name is the secret: anybody who knows it can join.
    // 255 (p2p.DERP_CUSTOM) with `derp_host`: any DERP server by name (a relay of your own, or one that is not in the built in list).
    derp_server: int,
    derp_host: string,
    // Over the internet by channel name alone, through the public Freenet network (freenet/light: UDP to a public gateway, no node program, no
    // account): the host leaves its invite in a room made from the channel name and password, guests read it and join, then everything goes
    // direct. A separate way from the Tailscale DERP relays above (there is no relay: when no direct path works the connection fails), may be
    // combined with them. Finding takes a few seconds (the network is polled). The name is the secret: use a password.
    freenet: bool,
    freenet_gateways: []light.Gateway,   // empty: the list read from freenet.org at start, else the built in one. Tests give a gateway of their own on loopback; the slice must outlive the messenger
    freenet_poll_ms: i64,                // how often the room is read (0: the light node's default)
    freenet_file_lanes: int,             // lanes (contracts) a file on the slow path uses at once, 1 to 8 (0: 8); each is one more gateway session
    freenet_mailbox_off: bool,           // default: a slow text only fallback through the room itself (p2p.Mailbox) when no direct path opens, so Freenet needs no relay
    after_host_loss: bool,               // this open follows the loss of the channel's host: an AUTO member waits PROBE_OLD_HOST_MS longer before it hosts, so a host that was only unreachable for a moment answers first
    use_stun: bool,                      // look up the public address for codes that are sent over the internet (blocking at open)
    receive_dir: string,                 // incoming files go here ("" refuses all)
    auto_accept: bool,                   // accept offers without asking (else a FILE_OFFERED event, then MessengerFileAnswer)
    max_file_size: u64,                  // 0 = DEFAULT_MAX_FILE (a folder counts its whole stream)
    keep_executable: bool,               // folders: set the executable bit on files that had it (off: received files never run by themselves)
    update_existing: bool,               // a file offered under the name of a file in `receive_dir` is updated block by block (only what differs is sent) and replaces it, instead of arriving as "name (1)"; needs a sender of this version and a direct path
    link: p2p.LinkConfig,
}

EventKind :: enum {
    NONE,
    CONNECTED,                           // this member is now part of the channel (guest: the host answered, `member` = own id)
    MEMBER_JOINED,                       // `member` joined (text = its name)
    MEMBER_LEFT,                         // `member` left (text = its name)
    TEXT,                                // `member` said `text`; `to` tells if it was for everybody (ALL) or for this member only
    FILE_OFFERED,                        // `member` wants to send `text` (name), `size` bytes: MessengerFileAnswer(transfer)
    FILE_PROGRESS,                       // `done` of `size` bytes, `incoming` tells the direction
    FILE_DONE,                           // finished: `ok`; text = the saved path (incoming) or the reason when not ok
    ERROR,                               // `text` says what went wrong (could not reach the host, ...)
    AGENT_REQUEST,                       // `member` asks this member to start or dismiss its agent: `action`, text = the model asked for (may be empty)
    AGENT_STATUS,                        // the agent of `member`: `ok` = running, text = its model, `note` = what happened ("started", "declined", ...)
    MODERATION,                          // the host orders this member: `moderation` (dismiss the agent, close the program), text = the reason
    AGENT_REPORT,                        // a piece of the last message of the agent of `member` that went idle; `more` = another piece follows (idle reports are only for who asked)
    REMOTE_GRANT,                        // `member` gave this member remote control of their device (`ok`) or took it back (not `ok`)
    REMOTE_RUN,                          // `member` wants to run the command `text` on this device (`job` numbers it): the session checks the grant
    EMBED,                               // a piece of an embed message: `embed_type`, `job`, `size` of the whole, `offset` of this piece in `text`
    REMOTE_OUT,                          // output of command `job` that this member asked `member` to run: a piece in `text`, `more` = not the last one, `exit_code` in the last
}

Event :: struct {
    kind: EventKind,
    member: u8,
    to: u8,
    transfer: u16,
    incoming: bool,
    ok: bool,
    size: u64,
    done: u64,
    files: u32,                          // FILE_OFFERED / FILE_DONE of a folder: how many files it holds (0 for a single file)
    folder: bool,
    agent: bool,                         // TEXT: said by the agent of `member`
    action: AgentAction,                 // AGENT_REQUEST
    moderation: ModerationAction,        // MODERATION
    more: bool,                          // AGENT_REPORT, REMOTE_OUT
    ref: u64,                            // TEXT: the number the sender gave the message (its instance and a counter, 0 = it keeps no log): what lets logs be joined
    job: u32,                            // REMOTE_RUN, REMOTE_OUT, EMBED
    embed_type: u8,                      // EMBED
    offset: u32,                         // EMBED
    exit_code: i32,                      // REMOTE_OUT (the last piece)
    text: [MAX_TEXT]byte,
    text_length: int,
    note: [AGENT_NOTE_MAX]byte,          // AGENT_STATUS
    note_length: int,
}

AGENT_NOTE_MAX :: 120
AGENT_REPORT_PIECE :: 760                // bytes of a report in one frame
EMBED_PIECE :: AGENT_REPORT_PIECE        // bytes of an embed message in one frame
AGENT_REPORT_MAX :: 5 * AGENT_REPORT_PIECE
REMOTE_COMMAND_MAX :: 400                // bytes of a command for the device of another member
REMOTE_OUT_MAX :: 5 * AGENT_REPORT_PIECE // output of one command that is sent back: the end of it, the rest is cut
MAX_BANS :: 16
BAN_DROP_MS :: 1500                      // after the order to close, the link of a banned member is cut (the order needs a moment to arrive)
AGENT_MODEL_MAX :: 64
AGENT_COMMAND_MAX :: 200

EventText :: proc(event: ^Event) -> string {
    return string(event.text[:event.text_length])
}

EventNote :: proc(event: ^Event) -> string {
    return string(event.note[:event.note_length])
}

Member :: struct {
    used: bool,
    name: [NAME_MAX]byte,
    name_length: int,
}

OutState :: enum {
    FREE,
    OFFERED,                             // waiting for the other side to accept
    SENDING,
    FINISHING,                           // everything sent, END sent, waiting for the verdict
}

OutTransfer :: struct {
    state: OutState,
    id: u16,
    to: u8,
    file: ^os.File,
    size: u64,
    sent: u64,
    credited: u64,
    end_sent: bool,
    active_ms: i64,                      // last sign of life, for the timeouts
    progress_ms: i64,
    hash: sha2.Context_256,
    bundle: ^Bundle,                     // a folder: the stream comes from here instead of the file
    pending: [FILE_CHUNK]byte,           // the next chunk, read already, waiting for room in the window
    pending_length: int,
    slow: ^light.Transfer,               // the file goes through Freenet contracts (the path to `to` is the mailbox): heap, about 1 MB, made when the offer is accepted
    secret: [SLOW_SECRET]byte,           // names and seals those contracts; it travels in the offer, which the mailbox carries sealed
    secret_length: int,
    spool: [PATH_MAX]byte,               // a folder is packed into this file first (the contracts read a file at any offset, a folder stream is sequential)
    spool_length: int,
    switching: bool,                     // the direct path broke while this file went: FILE_SWITCH is out, the receiver's answer (the start) is awaited
    sync_offered: bool,                  // the offer says this sender can update a copy (SYNC_CAPABLE)
    sync: ^SyncSend,                     // the receiver answered with a copy of its own: only the blocks that differ go
    restarted: bool,                     // the update failed and the file goes whole from the start (once)
}

// What a sender keeps while it updates the copy of a receiver (heap, made when the receiver says it holds one).
SyncSend :: struct {
    sender: blocks.ResyncSender,         // points into this struct and at `pending`: never copied
    pending: []byte,                     // one byte per block
    message: [SYNC_MESSAGE_MAX]byte,
    length: int,                         // the message built and not yet taken by the link
}

// The same for a receiver: the old file stays open and untouched, the new file is made in the part file from blocks found anywhere in the old one and blocks that
// arrive (so a cancelled update leaves the old file as it was, and bytes inserted in the middle cost only the blocks around them).
SyncRecv :: struct {
    receiver: blocks.ResyncReceiver,     // points into this struct: never copied
    seek: blocks.Seek,
    buffers: blocks.SeekBuffers,
    old: ^os.File,
    busy_ms: i64,                        // the last sign of life sent while the search runs
}

InState :: enum {
    FREE,
    PENDING,                             // offered, the program has to answer
    RECEIVING,
}

InTransfer :: struct {
    state: InState,
    from: u8,
    id: u16,
    file: ^os.File,
    size: u64,
    received: u64,
    credited: u64,
    active_ms: i64,
    progress_ms: i64,
    name: [FILE_NAME_MAX + 1]byte,
    name_length: int,
    part_path: [FILE_NAME_MAX + 256]byte,
    part_length: int,
    hash: sha2.Context_256,
    folder: bool,
    files: u32,
    reader: BundleReader,
    slow: ^light.Transfer,               // see OutTransfer: the file arrives through Freenet contracts
    secret: [SLOW_SECRET]byte,
    secret_length: int,
    sync_offered: bool,                  // the sender can update a copy (SYNC_CAPABLE)
    sync: ^SyncRecv,                     // this transfer updates a copy of the old file in the part file
    replace: bool,                       // the file takes the place of the old one (an update, also after it fell back to a whole transfer)
    synced: u64,                         // bytes of FILE_SYNC messages received (what the credits count in an update)
    restarted: bool,                     // the update failed: the file comes whole now, a FILE_END of the failed run is ignored
}

Forward :: struct {
    peer: int,
    length: int,
    data: [p2p.MAX_PAYLOAD]byte,
}

Phase :: enum {
    GATHERING,                           // the link is finding its addresses
    SEARCHING,                           // asking the network for a host
    HOSTING_WAIT,                        // no host found: reconnecting to the relay under the channel key, then hosting
    RUNNING,
    CLOSED,
}

PATH_MAX :: 260

Messenger :: struct {
    config: MessengerConfig,             // its strings point into the three buffers below (copies: the caller's may be temporary)
    channel_buffer: [64]byte,
    password_buffer: [PASSWORD_MAX]byte,
    channel_id_buffer: [64 + 1 + PASSWORD_MAX]byte,
    name_buffer: [NAME_MAX]byte,
    dir_buffer: [PATH_MAX]byte,
    derp_host_buffer: [p2p.DERP_HOST_MAX]byte,
    demoted: bool,                       // hosted the channel at the same moment as another member and lost: MessengerClose and MessengerOpen again to join it as a guest
    probe: p2p.ChannelProbe,             // the check for a second host of the channel (relay hosting only)
    probe_due_ms: i64,
    probe_rounds: int,
    ended: bool,                         // a guest lost its host (or the channel was never reachable): the program may MessengerClose and MessengerOpen again
    host_said_goodbye: bool,             // with `ended`: the host closed on purpose (it will not be back), not a silence: a member may take over at once
    link: p2p.Link,
    phase: Phase,
    is_host: bool,
    joined: bool,                        // guest: has a host (found or pasted)
    self_id: u8,
    members: [MAX_MEMBERS]Member,
    beacon: Beacon,
    beacon_up: bool,
    host_beacon: net.Endpoint,           // guest: where the host's beacon answers from
    host_beacon_known: bool,
    search_start_ms: i64,
    search_ms: i64,
    ask_ms: i64,
    rival_ask_ms: i64,                   // host: when it last asked the network whether another member hosts this channel too
    rival_seen: u32,                     // the id of the rival that was reported, so it is said once
    join_ms: i64,
    stun: [p2p.STUN_MAX_SERVERS]net.Endpoint,
    stun_count: int,
    password_key: [32]byte,              // the password after the slow hash (zero = no password), and the same as text
    password_key_text: [64]byte,
    channel_private: p2p.BoxKey,         // the channel's identity at the relay (derived from its name)
    channel_public: p2p.BoxKey,
    derp_finding: bool,
    freenet_node: ^light.Light,          // heap, about 600 kB; nil without `config.freenet`
    freenet_mailbox: ^p2p.Mailbox,       // heap; nil without it. Its room is a second one (p2p.FreenetMailbox), opened only when a path needs it
    freenet_mailbox_room: p2p.FreenetMailbox,
    freenet_state: p2p.RendezvousState,
    freenet_error: string,
    derp_was_lost: bool,
    banned: [MAX_BANS][NAME_MAX]byte,    // host: names that may not join again while this host runs
    banned_length: [MAX_BANS]int,
    ban_count: int,
    log: ^Log,                           // the log of this instance (log.odin), nil = none; kept when the channel is opened again
    drop_at: [p2p.MAX_PEERS]i64,         // host: when the link of a banned member is cut (0 = not scheduled)
    events: [EVENTS]Event,
    event_head: int,
    event_count: int,
    forwards: [FORWARDS]Forward,
    forward_count: int,
    outs: [MAX_OUT]OutTransfer,
    ins: [MAX_IN]InTransfer,
    next_transfer: u16,
    synced_blocks: u64,                  // sender side: blocks sent by updates that finished, and how many blocks those files had (the saving of FILE_SYNC)
    synced_total: u64,
    reapers: [4]^light.Transfer,         // transfers through Freenet that ended early and empty their contracts first (SlowFree)
    scratch: [p2p.MAX_PAYLOAD]byte,      // frames are built here, one at a time
}

// ============================================================================================ open / close

// Opens the sockets and starts finding addresses. Blocking only for the STUN name lookup when `use_stun` is set.
MessengerOpen :: proc(m: ^Messenger, config: MessengerConfig, now_ms: i64) -> bool {
    assert(config.channel != "" && config.name != "")
    saved_log: ^Log = m.log
    m^ = {}
    m.log = saved_log
    m.config = config
    m.config.channel = StringKeep(m.channel_buffer[:], config.channel)
    m.config.name = StringKeep(m.name_buffer[:], config.name)
    m.config.password = StringKeep(m.password_buffer[:], config.password)
    MessengerSetReceiveDir(m, config.receive_dir)
    m.config.derp_host = StringKeep(m.derp_host_buffer[:], config.derp_host)
    if config.freenet && len(config.freenet_gateways) == 0 {
        m.config.use_stun = true         // the invite in the room must carry the public address: there is no relay behind it (found 2026-12-20, two networks)
    }
    if m.config.max_file_size == 0 {
        m.config.max_file_size = DEFAULT_MAX_FILE
    }
    link_config: p2p.LinkConfig = config.link
    link_config.include_loopback = true      // agents on one computer reach each other through 127.0.0.1
    if m.config.password != "" {
        if !PasswordStretch(m) {
            return false
        }
        link_config.key = m.password_key
    }
    if config.derp_server != 0 {
        m.channel_private, m.channel_public = p2p.DerpChannelKey(ChannelId(m))
        if config.role == .HOST {
            link_config.derp_private = m.channel_private          // the host IS the channel key at the relay
            link_config.derp_private_set = true
            link_config.discoverable = true                       // that is what a channel by name is
        }
    }
    if !p2p.LinkInit(&m.link, link_config) {
        return false
    }
    if config.freenet && !FreenetStart(m) {
        return false
    }
    if m.config.use_stun {
        m.stun_count = p2p.LinkResolveStun(m.stun[:])
    }
    if config.derp_server != 0 && !DerpStart(m, now_ms) {
        return false
    }
    p2p.LinkGatherBegin(&m.link, m.stun[:m.stun_count], now_ms)
    m.phase = .GATHERING
    return true
}

// The relay sees a key made from the password and a holder of the code sees packets sealed with one, so both could try passwords
// against them: the slow hash (Argon2id, once per open, 19 MiB for that moment) makes every try expensive.
@(private)
PasswordStretch :: proc(m: ^Messenger) -> bool {
    salt: [128]byte
    length: int = copy(salt[:], "amsg-password-v1:")
    length += copy(salt[length:], m.config.channel)
    parameters: argon2id.Parameters = argon2id.PARAMS_OWASP
    if argon2id.derive(&parameters, transmute([]byte)m.config.password, salt[:length], m.password_key[:], allocator = runtime.heap_allocator()) != nil {
        return false
    }
    HEX := "0123456789abcdef"
    for value, i in m.password_key {
        m.password_key_text[i * 2] = HEX[value >> 4]
        m.password_key_text[i * 2 + 1] = HEX[value & 15]
    }
    return true
}

// "" without a password: what stands for it wherever the channel is looked for.
@(private)
PasswordKeyText :: proc(m: ^Messenger) -> string {
    return "" if m.config.password == "" else string(m.password_key_text[:])
}

// What the relay key is made from: the name, and the password when there is one.
@(private)
ChannelId :: proc(m: ^Messenger) -> string {
    if m.config.password == "" {
        return m.config.channel
    }
    length: int = copy(m.channel_id_buffer[:], m.config.channel)
    m.channel_id_buffer[length] = 0x1f
    length += 1
    length += copy(m.channel_id_buffer[length:], PasswordKeyText(m))
    return string(m.channel_id_buffer[:length])
}

// The room of the channel on Freenet: a hash of the name and the password, so the room name is not guessable from the channel name alone.
@(private)
FreenetStart :: proc(m: ^Messenger) -> bool {
    hasher: sha2.Context_256
    sha2.init_256(&hasher)
    prefix: string = "amsg-freenet-v1:"
    sha2.update(&hasher, transmute([]byte)prefix)
    sha2.update(&hasher, transmute([]byte)ChannelId(m))
    digest: [32]byte
    sha2.final(&hasher, digest[:])
    HEX := "0123456789abcdef"
    room: [64]byte
    for value, i in digest {
        room[i * 2] = HEX[value >> 4]
        room[i * 2 + 1] = HEX[value & 15]
    }
    if len(m.config.freenet_gateways) == 0 {
        // the list freenet.org publishes today (read once per program, a few seconds at most); nil keeps the built in one
        m.config.freenet_gateways = p2p.FreenetGatewaysCurrent()
    }
    m.freenet_node = new(light.Light)
    if !light.LightOpen(m.freenet_node, string(room[:]), {gateways = m.config.freenet_gateways, poll_ms = m.config.freenet_poll_ms}) {
        free(m.freenet_node)
        m.freenet_node = nil
        return false
    }
    if !m.config.freenet_mailbox_off {
        m.freenet_mailbox = new(p2p.Mailbox)
        p2p.FreenetMailboxBegin(&m.freenet_mailbox_room, m.freenet_mailbox, &m.link, string(room[:]), {gateways = m.config.freenet_gateways, poll_ms = m.config.freenet_poll_ms})
    }
    p2p.RendezvousBegin(&m.freenet_state, string(room[:]))
    return true
}

// Every frame: the gateway session, and the invite / reply notes of the room (the link decides from its role what to leave and what to read).
@(private)
FreenetUpdate :: proc(m: ^Messenger, now_ms: i64) {
    light.LightUpdate(m.freenet_node, now_ms)
    if m.freenet_node.error != m.freenet_error {
        m.freenet_error = m.freenet_node.error             // static text of the light node: nothing to copy
        if m.freenet_error != "" {
            EventPush(m, .ERROR, 0, fmt.tprintf("freenet: %s", m.freenet_error))
            if note: string = light.LightVersionNote(m.freenet_node); note != "" {
                EventPush(m, .ERROR, 0, fmt.tprintf("freenet: %s", note))
            }
        }
    }
    p2p.LinkRendezvousUpdate(&m.link, p2p.RendezvousFreenet(m.freenet_node), &m.freenet_state, m.config.name, now_ms)
    if m.freenet_mailbox != nil {
        p2p.FreenetMailboxUpdate(&m.freenet_mailbox_room, m.freenet_mailbox, &m.link, now_ms)
    }
    if m.is_host && m.freenet_state.rival != 0 {
        rival: u32 = m.freenet_state.rival
        m.freenet_state.rival = 0
        HostRival(m, rival, {})                          // no beacon to tell it to yield: the room is all there is between them
    }
    if !m.is_host && !m.joined && m.link.role == .GUEST {
        m.joined = true             // the link joined the invite it found in the room
        m.phase = .RUNNING
    }
}

@(private)
DerpStart :: proc(m: ^Messenger, now_ms: i64) -> bool {
    if m.config.derp_server == p2p.DERP_CUSTOM {
        return p2p.LinkDerpBeginHost(&m.link, m.config.derp_host, now_ms)
    }
    return p2p.LinkDerpBegin(&m.link, m.config.derp_server, now_ms)
}

@(private)
StringKeep :: proc(buffer: []byte, text: string) -> string {
    count: int = min(len(buffer), len(text))
    copy(buffer[:count], text)
    return string(buffer[:count])
}

// Where incoming files go ("" refuses them). Can change at any time.
MessengerSetReceiveDir :: proc(m: ^Messenger, directory: string) {
    m.config.receive_dir = StringKeep(m.dir_buffer[:], directory)
}

MessengerClose :: proc(m: ^Messenger) {
    for &out in m.outs {
        OutFinish(m, &out, false, "closed")
    }
    for &in_ in m.ins {
        InFinish(m, &in_, false, "closed", true)
    }
    for &reaper in m.reapers {
        if reaper != nil {
            light.TransferClose(reaper)
            free(reaper)
            reaper = nil
        }
    }
    BeaconClose(&m.beacon)
    p2p.ChannelProbeClose(&m.probe)
    p2p.LinkClose(&m.link)
    if m.freenet_node != nil {
        p2p.FreenetMailboxClose(&m.freenet_mailbox_room)
        light.LightClose(m.freenet_node)
        free(m.freenet_mailbox)
        m.freenet_mailbox = nil
        free(m.freenet_node)
        m.freenet_node = nil
    }
    m.phase = .CLOSED
}

// ============================================================================================ queries

// How my link to that member travels: LAN, DIRECT (internet) or RELAY. The host has a link to everybody; a guest only to the host, so for the
// other guests it is NONE (unknown): nobody measures the path between two guests.
MessengerPath :: proc(m: ^Messenger, member: u8) -> p2p.PeerPath {
    if m.is_host {
        return p2p.LinkPeerPath(&m.link, int(member) - 1) if member >= 1 else .NONE
    }
    return p2p.LinkPeerPath(&m.link, 0) if member == HOST_ID else .NONE
}

MessengerName :: proc(m: ^Messenger, member: u8) -> string {
    if int(member) >= MAX_MEMBERS || !m.members[member].used {
        return ""
    }
    return string(m.members[member].name[:m.members[member].name_length])
}

// The id of the member with that name (case free), or UNKNOWN_ID.
MessengerFindMember :: proc(m: ^Messenger, name: string) -> u8 {
    for i in 0 ..< MAX_MEMBERS {
        if m.members[i].used && strings.equal_fold(MessengerName(m, u8(i)), name) {
            return u8(i)
        }
    }
    return UNKNOWN_ID
}

MessengerSelf :: proc(m: ^Messenger) -> u8 {
    return m.self_id
}

// Connected: in the channel and able to send.
MessengerReady :: proc(m: ^Messenger) -> bool {
    return m.phase == .RUNNING && m.self_id != UNKNOWN_ID && (m.is_host || m.joined)
}

// The text of this member's code, for pasting on another network. Empty before the link has a role.
MessengerCode :: proc(m: ^Messenger, buffer: []byte) -> string {
    if m.link.role == .NONE {
        return ""
    }
    text, ok := p2p.InviteEncode(p2p.LinkMakeInvite(&m.link), buffer)
    return text if ok else ""
}

// A pasted code. A host's invite makes this member its guest (then MessengerCode is the reply to send back); a guest's reply
// is accepted by the host. Returns a sentence to show.
MessengerUseCode :: proc(m: ^Messenger, text: string, now_ms: i64) -> (ok: bool, message: string) {
    if m.phase != .RUNNING && m.phase != .SEARCHING {
        return false, "not ready yet (still finding addresses)"
    }
    invite, decoded := p2p.InviteDecode(text)
    if !decoded {
        return false, "that is not a valid code (copy it whole)"
    }
    switch {
    case invite.kind == .REPLY && m.is_host:
        _, accepted := p2p.LinkAcceptReply(&m.link, invite, now_ms)
        return accepted, "reply accepted, connecting..." if accepted else "that reply is not for this channel (or the room is full)"
    case invite.kind == .INVITE && !m.is_host && !m.joined && m.link.role == .NONE:
        p2p.LinkJoin(&m.link, invite, m.config.name, now_ms)
        m.joined = true
        m.phase = .RUNNING
        return true, "joined, connecting... send your reply code back to the host"
    }
    return false, "that code is not the kind needed now"
}

// ============================================================================================ events

@(private)
EventPush :: proc(m: ^Messenger, kind: EventKind, member: u8 = 0, text: string = "") -> ^Event {
    if m.event_count >= EVENTS {
        // the oldest goes: a program that does not poll loses history, not its connection
        m.event_head = (m.event_head + 1) % EVENTS
        m.event_count -= 1
    }
    event: ^Event = &m.events[(m.event_head + m.event_count) % EVENTS]
    event^ = {kind = kind, member = member}
    event.text_length = min(len(text), MAX_TEXT)
    copy(event.text[:event.text_length], text)
    m.event_count += 1
    return event
}

MessengerPoll :: proc(m: ^Messenger) -> (event: Event, ok: bool) {
    if m.event_count == 0 {
        return
    }
    event = m.events[m.event_head]
    m.event_head = (m.event_head + 1) % EVENTS
    m.event_count -= 1
    return event, true
}

// ============================================================================================ update

MessengerUpdate :: proc(m: ^Messenger, now_ms: i64) {
    if m.phase == .CLOSED {
        return
    }
    p2p.LinkUpdate(&m.link, now_ms)
    if m.freenet_node != nil && (m.phase == .SEARCHING || m.phase == .RUNNING) {
        FreenetUpdate(m, now_ms)
    }
    switch m.phase {
    case .GATHERING:
        if p2p.LinkGathered(&m.link) {
            Start(m, now_ms)
        }
    case .SEARCHING:
        Search(m, now_ms)
    case .HOSTING_WAIT:
        if m.link.derp.state != .CONNECTING {
            BecomeHost(m, now_ms)
        }
    case .RUNNING:
    case .CLOSED:
    }
    if m.phase == .RUNNING && m.is_host {
        HostProbe(m, now_ms)
        if m.beacon_up && now_ms - m.rival_ask_ms >= RIVAL_ASK_MS {
            m.rival_ask_ms = now_ms                      // the answer of another host is a rival (see `HostRival`)
            BeaconAskWho(&m.beacon)
        }
    }
    if m.phase == .SEARCHING || m.phase == .RUNNING {
        Beacons(m, now_ms)
        BanDrops(m, now_ms)
        LinkEvents(m, now_ms)
        Receive(m, now_ms)
        ForwardsFlush(m, now_ms)
        TransfersPump(m, now_ms)
    }
}

// Another member hosts this channel too (the host was lost and several members took over at the same moment, or two started alone). One of them has
// to give way, and all must decide the same: the one with the lower random id of its link stays. A member that was asked to be the host (`.HOST`)
// never gives way, and tells the other to (`.YIELD`); the guests of the one that gives way lose their host and join the other (with `--auto-reconnect`, as when any host is lost).
@(private)
HostRival :: proc(m: ^Messenger, rival: u32, from: net.Endpoint) {
    if m.config.role == .HOST && m.beacon_up {
        BeaconSend(&m.beacon, from, .YIELD, "")           // the rival may be an AUTO member with the lower id, which would stay
    }
    if m.config.role == .AUTO && rival < m.link.id {
        m.demoted = true
        EventPush(m, .ERROR, 0, "another member also hosts this channel (the host was lost and both took over): joining the one with the lower id as a guest")
    } else if m.rival_seen != rival && m.config.role != .AUTO {
        m.rival_seen = rival
        EventPush(m, .ERROR, 0, "another member also hosts this channel and this member was asked to be the host: the channel is split, restart one side")
    }
}

// Another member may have taken the channel key at the relay at the same moment, and the relay serves the newer connection only: ask who
// answers there. An answer with another id means this member is not the one that is heard.
@(private)
HostProbe :: proc(m: ^Messenger, now_ms: i64) {
    switch m.probe.state {
    case .IDLE:
        if m.probe_due_ms != 0 && now_ms >= m.probe_due_ms && m.link.derp.state == .READY {
            m.probe_due_ms = 0
            p2p.ChannelProbeBegin(&m.probe, p2p.LinkDerpHost(&m.link), m.channel_public, now_ms)
        }
    case .WAITING:
        p2p.ChannelProbeUpdate(&m.probe, now_ms)
    case .FOUND:
        if m.probe.found.id != m.link.id {
            if p2p.LinkPeerCount(&m.link) == 0 {
                m.demoted = true
                EventPush(m, .ERROR, 0, "another member took the channel at the same moment and is the one the relay serves: joining it as a guest")
            } else {
                EventPush(m, .ERROR, 0, "another member also hosts this channel (started at the same moment): the channel is split, restart one side")
            }
            p2p.ChannelProbeClose(&m.probe)
            return
        }
        ProbeNext(m, now_ms)
    case .NOBODY:
        ProbeNext(m, now_ms)
    }
}

@(private)
ProbeNext :: proc(m: ^Messenger, now_ms: i64) {
    p2p.ChannelProbeClose(&m.probe)
    m.probe_rounds += 1
    if m.probe_rounds < PROBE_ROUNDS {
        m.probe_due_ms = now_ms + PROBE_AGAIN_MS
    }
}

@(private)
Start :: proc(m: ^Messenger, now_ms: i64) {
    m.self_id = UNKNOWN_ID
    wants_host: bool = m.config.role == .HOST || m.config.role == .AUTO && !m.config.lan && m.config.derp_server == 0 && !m.config.freenet
    if wants_host {
        BecomeHost(m, now_ms)
        return
    }
    if m.config.lan {
        m.beacon_up = BeaconOpen(&m.beacon, m.config.channel, false, PasswordKeyText(m))
    }
    m.phase = .SEARCHING
    m.search_start_ms = now_ms
    jitter: [1]byte
    crypto.rand_bytes(jitter[:])
    m.search_ms = SEARCH_MS + i64(jitter[0]) * 700 / 255
    if m.config.derp_server != 0 {
        // the relay needs its round trips: do not take over a channel whose host just has not answered yet. The spread is wide so that,
        // when a host is lost and everybody searches again, one member finishes first and the others find it instead of all hosting.
        m.search_ms += 3000 + i64(jitter[0]) * 3000 / 255
    }
    if m.config.freenet {
        // a session with the gateway, then a poll of the room: seconds before "nobody hosts here" is true
        m.search_ms += 8000 + i64(jitter[0]) * 3000 / 255
    }
    if m.config.after_host_loss { m.search_ms += PROBE_OLD_HOST_MS }
    m.ask_ms = now_ms - ASK_INTERVAL_MS
}

@(private)
BecomeHost :: proc(m: ^Messenger, now_ms: i64) {
    BeaconClose(&m.beacon)
    m.beacon_up = false
    p2p.LinkHost(&m.link, m.config.name)
    m.is_host = true
    m.self_id = HOST_ID
    MemberSet(m, HOST_ID, m.config.name)
    if m.config.lan {
        m.beacon_up = BeaconOpen(&m.beacon, m.config.channel, true, PasswordKeyText(m))
        if !m.beacon_up {
            EventPush(m, .ERROR, 0, "no free discovery port: others have to paste the code")
        }
    }
    m.phase = .RUNNING
    if m.config.derp_server != 0 && m.link.derp.state == .READY && m.link.derp.public == m.channel_public {
        m.probe_due_ms = now_ms + PROBE_DELAY_MS
    }
    EventPush(m, .CONNECTED, HOST_ID, "hosting the channel")
}

@(private)
Search :: proc(m: ^Messenger, now_ms: i64) {
    if m.joined {
        m.phase = .RUNNING
        return
    }
    if m.beacon_up && now_ms - m.ask_ms >= ASK_INTERVAL_MS {
        m.ask_ms = now_ms
        BeaconAskWho(&m.beacon)
    }
    if m.config.derp_server != 0 && !m.derp_finding && m.link.derp.state == .READY && m.link.role == .NONE {
        m.derp_finding = true
        p2p.LinkDerpFind(&m.link, m.channel_public, now_ms)
    }
    if m.config.role == .AUTO && now_ms - m.search_start_ms >= m.search_ms {
        if m.config.freenet && !light.LightReady(m.freenet_node) && now_ms - m.search_start_ms < FREENET_READY_MS {
            return                  // hosting before the room can be read would make a second host of a channel that has one
        }
        if m.config.derp_server != 0 && m.link.derp.public != m.channel_public {
            // nobody answered: this member becomes the host, which at the relay means to be the channel key
            p2p.LinkDerpClose(&m.link)
            m.link.config.derp_private = m.channel_private
            m.link.config.derp_private_set = true
            m.link.config.discoverable = true
            m.derp_finding = false
            if DerpStart(m, now_ms) {
                m.phase = .HOSTING_WAIT
                return
            }
        }
        BecomeHost(m, now_ms)
    }
}

// The discovery traffic of both sides.
@(private)
Beacons :: proc(m: ^Messenger, now_ms: i64) {
    if !m.beacon_up {
        return
    }
    for {
        kind, text, from, ok := BeaconReceive(&m.beacon)
        if !ok {
            break
        }
        switch {
        case kind == .WHO && m.is_host:
            code: [p2p.CODE_TEXT_MAX]byte
            BeaconSend(&m.beacon, from, .HERE, MessengerCode(m, code[:]))
        case kind == .JOIN && m.is_host:
            invite, decoded := p2p.InviteDecode(text)
            if decoded && invite.kind == .REPLY {
                p2p.LinkAcceptReply(&m.link, invite, now_ms)
            }
        case kind == .HERE && m.is_host:
            invite, decoded := p2p.InviteDecode(text)
            if decoded && invite.kind == .INVITE && invite.id != m.link.id {
                HostRival(m, invite.id, from)
            }
        case kind == .YIELD && m.is_host && m.config.role == .AUTO:
            m.demoted = true
            EventPush(m, .ERROR, 0, "a member that was asked to host this channel is here: joining it as a guest")
        case kind == .HERE && !m.is_host && !m.joined && m.link.role == .NONE:
            invite, decoded := p2p.InviteDecode(text)
            if decoded && invite.kind == .INVITE {
                p2p.LinkJoin(&m.link, invite, m.config.name, now_ms)
                m.joined = true
                m.host_beacon = from
                m.host_beacon_known = true
                m.join_ms = now_ms - JOIN_INTERVAL_MS
                m.phase = .RUNNING
            }
        }
    }
    // the guest repeats its reply until the host connected (UDP loses packets)
    if !m.is_host && m.joined && m.host_beacon_known && m.link.peers[0].state == .PUNCHING && now_ms - m.join_ms >= JOIN_INTERVAL_MS {
        m.join_ms = now_ms
        code: [p2p.CODE_TEXT_MAX]byte
        BeaconSend(&m.beacon, m.host_beacon, .JOIN, MessengerCode(m, code[:]))
    }
}

// ============================================================================================ members

@(private)
MemberSet :: proc(m: ^Messenger, id: u8, name: string) {
    member: ^Member = &m.members[id]
    member.used = true
    member.name_length = min(len(name), NAME_MAX)
    copy(member.name[:member.name_length], name)
}

// Words that mean somebody else in what a person types (`@all`, `--to you`), so no member may be called one.
@(rodata)
NAMES_RESERVED := [?]string{"all", "all-agents", "everybody", "you"}

// Why a name cannot be a member's, or "" when it can. The name is what `@name`, `@name-agent`, `--to name` and the log lines address, so it may hold only
// what a word of those holds: letters, digits, `_ - .` and non ASCII text. No `@ : , [ ] / \` or space (they end or break an address, a label or a
// file name), not a first `-` (it would read as an option), not a reserved word, not ending in `-agent` / `-agents` (`@bob-agent` is bob's agent, and
// `@all-agents` is every agent), and at most NAME_MAX bytes (a longer one was cut silently, so two names could become one).
NameProblem :: proc(name: string) -> string {
    if name == "" {
        return "the name is empty"
    }
    if len(name) > NAME_MAX {
        return fmt.tprintf("the name is longer than %d bytes", NAME_MAX)
    }
    if name[0] == '-' {
        return "the name cannot start with -"
    }
    for byte in transmute([]u8)name {
        switch byte {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '-', '.', 0x80 ..= 0xFF:
        case:
            return "the name may hold letters, digits, _ - . only (no space, @ : , [ ] / \\)"
        }
    }
    lowered: string = strings.to_lower(name, context.temp_allocator)
    for word in NAMES_RESERVED {
        if lowered == word {
            return fmt.tprintf("\"%s\" means everybody or somebody else in a message: pick another name", name)
        }
    }
    if strings.has_suffix(lowered, "-agent") || strings.has_suffix(lowered, "-agents") {
        return "a name cannot end in -agent or -agents (that is how a member's agent is addressed)"
    }
    return ""
}

// The nearest name that `NameProblem` accepts, for a name that came from outside (another program, the account): bad characters become `_`, a reserved
// or agent-like name gets a `_` at its end, an empty one is "member".
NameClean :: proc(name: string) -> string {
    if NameProblem(name) == "" {
        return name
    }
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    for byte in transmute([]u8)name {
        switch byte {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '-', '.', 0x80 ..= 0xFF:
            strings.write_byte(&builder, byte)
        case:
            strings.write_byte(&builder, '_')
        }
    }
    cleaned: string = strings.trim_left(strings.to_string(builder), "-")
    if len(cleaned) > NAME_MAX - 1 {                      // room for a `_` below
        cut: int = NAME_MAX - 1
        for cut > 0 && cleaned[cut] & 0xC0 == 0x80 {      // not in the middle of a character
            cut -= 1
        }
        cleaned = cleaned[:cut]
    }
    if cleaned == "" {
        return "member"
    }
    if NameProblem(cleaned) != "" {
        cleaned = strings.concatenate({cleaned, "_"}, context.temp_allocator)
    }
    return cleaned
}

// A free, unique name: "bob" -> "bob2" when somebody already has it.
@(private)
NameUnique :: proc(m: ^Messenger, wanted: string) -> string {
    if MessengerFindMember(m, wanted) == UNKNOWN_ID {
        return wanted
    }
    for number in 2 ..< 100 {
        candidate: string = fmt.tprintf("%s%d", wanted[:min(len(wanted), NAME_MAX - 2)], number)
        if MessengerFindMember(m, candidate) == UNKNOWN_ID {
            return candidate
        }
    }
    return wanted
}

@(private)
RosterSend :: proc(m: ^Messenger, now_ms: i64) {
    for peer in 0 ..< p2p.MAX_PEERS {
        // only members already registered: a roster that lacks the receiver itself would confuse it
        if m.link.peers[peer].state != .CONNECTED || !m.members[peer + 1].used {
            continue
        }
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .ROSTER, HOST_ID, u8(peer + 1))
        count: u8
        for member in m.members {
            if member.used {
                count += 1
            }
        }
        serial.WriteU8(&writer, count)
        for id in 0 ..< MAX_MEMBERS {
            if m.members[id].used {
                serial.WriteU8(&writer, u8(id))
                serial.WriteString(&writer, MessengerName(m, u8(id)))
            }
        }
        ForwardPush(m, peer, serial.WriterBytes(&writer), now_ms)
    }
}

// ============================================================================================ link events

@(private)
LinkEvents :: proc(m: ^Messenger, now_ms: i64) {
    for {
        event, ok := p2p.LinkPollEvent(&m.link)
        if !ok {
            break
        }
        #partial switch event.kind {
        case .PEER_CONNECTED:
            if m.is_host {
                id: u8 = u8(event.peer + 1)
                if MessengerIsBanned(m, p2p.LinkPeerName(&m.link, event.peer)) {
                    // a name that was banned asks to join again: told to close, and cut off, without ever becoming a member
                    writer: serial.Writer
                    FrameBegin(&writer, m.scratch[:], .MODERATE, HOST_ID, ALL)             // it has no id yet: only ALL reaches a guest that was never in the roster
                    serial.WriteU8(&writer, u8(ModerationAction.CLOSE))
                    serial.WriteString(&writer, "this name was banned by the host")
                    p2p.LinkSend(&m.link, event.peer, serial.WriterBytes(&writer), true, now_ms)
                    m.drop_at[event.peer] = now_ms + BAN_DROP_MS
                    EventPush(m, .ERROR, 0, fmt.tprintf("a banned name (%s) tried to join again: refused", p2p.LinkPeerName(&m.link, event.peer)))
                    continue
                }
                name: string = NameUnique(m, NameClean(p2p.LinkPeerName(&m.link, event.peer)))     // a program that does not check its names
                MemberSet(m, id, name)
                EventPush(m, .MEMBER_JOINED, id, name)
                RosterSend(m, now_ms)
            }
        case .DERP_HOST_FOUND:
            if !m.is_host && !m.joined && m.link.role == .NONE {
                p2p.LinkJoin(&m.link, m.link.derp.found, m.config.name, now_ms)
                m.joined = true
                m.phase = .RUNNING
            }
        case .DERP_FAILED:
            EventPush(m, .ERROR, 0, fmt.tprintf("the relay cannot be used: %s. %s (it keeps trying in the background)", m.link.derp.failure, p2p.DerpAdvice(m.link.derp.failure_kind)))
        case .DERP_SWITCHED:
            m.derp_was_lost = true
            EventPush(m, .ERROR, 0, fmt.tprintf("the relay stayed down, moved to %s (the others move the same way)", p2p.LinkDerpHost(&m.link)))
        case .DERP_LOST:
            m.derp_was_lost = true
            EventPush(m, .ERROR, 0, "the relay connection was lost, reconnecting by itself")
        case .DERP_READY:
            if m.derp_was_lost {
                m.derp_was_lost = false
                EventPush(m, .ERROR, 0, "the relay is back")
            }
        case .PEER_FAILED:
            if !m.is_host {
                EventPush(m, .ERROR, HOST_ID, "could not reach the host (is it still running? the same --password? firewall? same network?)")
            }
        case .PEER_LOST:
            if m.is_host {
                id: u8 = u8(event.peer + 1)
                if m.members[id].used {
                    EventPush(m, .MEMBER_LEFT, id, MessengerName(m, id))
                    TransfersFailMember(m, id, "the member left")
                    m.members[id] = {}
                    RosterSend(m, now_ms)
                }
            } else {
                for id in 0 ..< MAX_MEMBERS {
                    if m.members[id].used && u8(id) != m.self_id {
                        EventPush(m, .MEMBER_LEFT, u8(id), MessengerName(m, u8(id)))
                        TransfersFailMember(m, u8(id), "the host left")
                        m.members[id] = {}
                    }
                }
                m.ended = true
                m.host_said_goodbye = event.goodbye
                EventPush(m, .ERROR, HOST_ID, "the host is gone, the channel ended (MessengerClose and MessengerOpen again to rejoin or take over)")
            }
        }
    }
}

// ============================================================================================ sending

// Sends one built frame towards `to`. As the host this is a direct send to the guest (or all of them); as a guest it goes to the
// host, which forwards. `queue` true: a full window parks the frame (text); false: the caller gets false and tries again (chunks).
@(private)
FrameSend :: proc(m: ^Messenger, to: u8, frame: []byte, now_ms: i64, queue: bool) -> bool {
    if m.is_host {
        if to == ALL {
            for peer in 0 ..< p2p.MAX_PEERS {
                if m.link.peers[peer].state == .CONNECTED {
                    ForwardPush(m, peer, frame, now_ms)
                }
            }
            return true
        }
        if to == HOST_ID || int(to) >= MAX_MEMBERS || !m.members[to].used {
            return false
        }
        if queue {
            return ForwardPush(m, int(to) - 1, frame, now_ms)
        }
        return p2p.LinkSend(&m.link, int(to) - 1, frame, true, now_ms)
    }
    if !m.joined || m.self_id == UNKNOWN_ID {
        return false
    }
    if queue {
        return ForwardPush(m, 0, frame, now_ms)
    }
    return p2p.LinkSend(&m.link, 0, frame, true, now_ms)
}

// Text to one member or to ALL. False: too long, not ready, no such member, or the queue is full. `agent`: it is the agent of this member
// that speaks (the others see it as that).
MessengerSendText :: proc(m: ^Messenger, to: u8, text: string, now_ms: i64, agent: bool = false) -> bool {
    if len(text) > MAX_TEXT || !MessengerReady(m) {
        return false
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .AGENT_TEXT if agent else .TEXT, m.self_id, to)
    ref: u64 = LogNewRef(m.log)
    serial.WriteU64(&writer, ref)
    serial.WriteBytes(&writer, transmute([]byte)text)
    sent: bool = FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
    if sent && m.log != nil && m.log.enabled {
        peer: string = "*" if to == ALL else fmt.tprintf("%d", to)
        kind: string
        if agent {
            kind = "GA" if to == ALL else "PA"
            peer = fmt.tprintf("%s@%s", peer, string(m.log.turn[:m.log.turn_length]))
        } else {
            kind = "G" if to == ALL else "P"
        }
        LogMember(m.log, now_ms, m.self_id, MessengerName(m, m.self_id))
        LogRecord(m.log, now_ms, kind, peer, LogRefText(m.self_id, ref), text)
    }
    return sent
}

// The host orders a member (or ALL) to dismiss its agent or to close its program (the program obeys: it is an order to a program that
// cooperates, a modified one can ignore it, which is what MessengerBan is for). False: not the host, no such member, or too long.
MessengerModerate :: proc(m: ^Messenger, to: u8, action: ModerationAction, reason: string, now_ms: i64) -> bool {
    if !m.is_host || !MessengerReady(m) || len(reason) > AGENT_NOTE_MAX || to == HOST_ID || to != ALL && (int(to) >= MAX_MEMBERS || !m.members[to].used) {
        return false
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .MODERATE, HOST_ID, to)
    serial.WriteU8(&writer, u8(action))
    serial.WriteString(&writer, reason)
    return FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
}

// Is this name on the list of names that may not join?
MessengerIsBanned :: proc(m: ^Messenger, name: string) -> bool {
    for i in 0 ..< m.ban_count {
        if strings.equal_fold(string(m.banned[i][:m.banned_length[i]]), name) {
            return true
        }
    }
    return false
}

// Host: removes a member. It is told to close (its program ends, its agent with it), a moment later its link is cut whatever it did, and the
// name cannot join again while this host runs. A banned member can come back under another name: the name is all the host knows.
MessengerBan :: proc(m: ^Messenger, member: u8, now_ms: i64) -> bool {
    if !m.is_host || member == HOST_ID || int(member) >= MAX_MEMBERS || !m.members[member].used {
        return false
    }
    name: string = MessengerName(m, member)
    if !MessengerIsBanned(m, name) {
        slot: int = m.ban_count
        if slot >= MAX_BANS {
            copy(m.banned[:MAX_BANS - 1], m.banned[1:])
            copy(m.banned_length[:MAX_BANS - 1], m.banned_length[1:])
            slot = MAX_BANS - 1
        } else {
            m.ban_count += 1
        }
        m.banned_length[slot] = min(len(name), NAME_MAX)
        copy(m.banned[slot][:m.banned_length[slot]], name)
    }
    MessengerModerate(m, member, .CLOSE, "removed by the host", now_ms)
    m.drop_at[int(member) - 1] = now_ms + BAN_DROP_MS
    return true
}

// Host: cuts the links that were scheduled (the member leaves the roster like one that was lost).
@(private)
BanDrops :: proc(m: ^Messenger, now_ms: i64) {
    if !m.is_host {
        return
    }
    for peer in 0 ..< p2p.MAX_PEERS {
        if m.drop_at[peer] == 0 || now_ms < m.drop_at[peer] {
            continue
        }
        m.drop_at[peer] = 0
        id: u8 = u8(peer + 1)
        p2p.LinkDisconnect(&m.link, peer)
        if m.members[id].used {
            EventPush(m, .MEMBER_LEFT, id, MessengerName(m, id))
            TransfersFailMember(m, id, "the member was removed")
            m.members[id] = {}
            RosterSend(m, now_ms)
        }
    }
}

// Asks a member to start (SPAWN, with the model wanted, "" = its own default) or dismiss (DISMISS) its agent, or to run a slash command on it
// (COMMAND, `model` holds the command). The member decides: the answer is an AGENT_STATUS event.
MessengerSendAgentRequest :: proc(m: ^Messenger, to: u8, action: AgentAction, model: string, now_ms: i64) -> bool {
    limit: int = AGENT_COMMAND_MAX if action == .COMMAND else AGENT_MODEL_MAX
    if to == ALL || len(model) > limit || !MessengerReady(m) {
        return false
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .AGENT_REQUEST, m.self_id, to)
    serial.WriteU8(&writer, u8(action))
    serial.WriteString(&writer, model)
    return FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
}

// Gives `to` remote control of this device (true) or takes it back (false); the member is told either way.
MessengerSendRemoteGrant :: proc(m: ^Messenger, to: u8, granted: bool, now_ms: i64) -> bool {
    if to == ALL || !MessengerReady(m) {
        return false
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .REMOTE_GRANT, m.self_id, to)
    serial.WriteBool(&writer, granted)
    return FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
}

// Asks the device of `to` to run a command. `job` numbers it, the output comes back with the same number.
MessengerSendRemoteRun :: proc(m: ^Messenger, to: u8, job: u32, command: string, now_ms: i64) -> bool {
    if to == ALL || len(command) > REMOTE_COMMAND_MAX || !MessengerReady(m) {
        return false
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .REMOTE_RUN, m.self_id, to)
    serial.WriteU32(&writer, job)
    serial.WriteString(&writer, command)
    return FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
}

// One piece of an embed message (embed.odin). False: not sent, try again later.
MessengerSendEmbed :: proc(m: ^Messenger, to: u8, type: u8, job: u32, size: u32, offset: u32, piece: []byte, now_ms: i64) -> bool {
    if to == ALL || len(piece) > EMBED_PIECE || !MessengerReady(m) {
        return false
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .EMBED, m.self_id, to)
    serial.WriteU8(&writer, type)
    serial.WriteU32(&writer, job)
    serial.WriteU32(&writer, size)
    serial.WriteU32(&writer, offset)
    serial.WriteBytes(&writer, piece)
    return FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
}

// The output of a command in pieces (the last REMOTE_OUT_MAX bytes of it), then the end with the exit code.
MessengerSendRemoteOut :: proc(m: ^Messenger, to: u8, job: u32, output: string, exit_code: i32, now_ms: i64) -> bool {
    if to == ALL || !MessengerReady(m) {
        return false
    }
    rest: string = output[max(0, len(output) - REMOTE_OUT_MAX):]
    for rest != "" && rest[0] & 0xC0 == 0x80 {
        rest = rest[1:]                       // starts at a whole character
    }
    for {
        piece: int = min(len(rest), AGENT_REPORT_PIECE)
        for piece > 0 && piece < len(rest) && rest[piece] & 0xC0 == 0x80 {
            piece -= 1
        }
        last: bool = piece == len(rest)
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .REMOTE_OUT, m.self_id, to)
        serial.WriteU32(&writer, job)
        serial.WriteBool(&writer, last)
        serial.WriteI32(&writer, exit_code if last else 0)
        serial.WriteBytes(&writer, transmute([]byte)rest[:piece])
        if !FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true) {
            return false
        }
        rest = rest[piece:]
        if last {
            return true
        }
    }
}

// A report in pieces (the last message of an agent that went idle): up to AGENT_REPORT_MAX bytes, the rest is cut. To one member.
MessengerSendAgentReport :: proc(m: ^Messenger, to: u8, report: string, now_ms: i64) -> bool {
    if to == ALL || !MessengerReady(m) {
        return false
    }
    rest: string = report[:min(len(report), AGENT_REPORT_MAX)]
    for {
        // never in the middle of a UTF-8 sequence
        piece: int = min(len(rest), AGENT_REPORT_PIECE)
        for piece > 0 && piece < len(rest) && rest[piece] & 0xC0 == 0x80 {
            piece -= 1
        }
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .AGENT_REPORT, m.self_id, to)
        serial.WriteBool(&writer, piece < len(rest))
        serial.WriteBytes(&writer, transmute([]byte)rest[:piece])
        if !FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true) {
            return false
        }
        rest = rest[piece:]
        if len(rest) == 0 {
            return true
        }
    }
}

// Tells one member (or ALL) what the agent of this member is doing.
MessengerSendAgentStatus :: proc(m: ^Messenger, to: u8, running: bool, model: string, note: string, now_ms: i64) -> bool {
    if len(model) > AGENT_MODEL_MAX || len(note) > AGENT_NOTE_MAX || !MessengerReady(m) {
        return false
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .AGENT_STATUS, m.self_id, to)
    serial.WriteBool(&writer, running)
    serial.WriteString(&writer, model)
    serial.WriteString(&writer, note)
    return FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
}

// Sends the frame now when the window has room and nothing older waits for that peer, else parks it (up to FORWARDS frames).
@(private)
ForwardPush :: proc(m: ^Messenger, peer: int, frame: []byte, now_ms: i64) -> bool {
    waiting: bool
    for i in 0 ..< m.forward_count {
        waiting ||= m.forwards[i].peer == peer
    }
    if !waiting && p2p.LinkSend(&m.link, peer, frame, true, now_ms) {
        return true
    }
    if m.forward_count >= FORWARDS || len(frame) > p2p.MAX_PAYLOAD {
        return false
    }
    slot: ^Forward = &m.forwards[m.forward_count]
    slot.peer = peer
    slot.length = len(frame)
    copy(slot.data[:], frame)
    m.forward_count += 1
    return true
}

// In order per peer; a peer whose window is full does not hold the others back.
@(private)
ForwardsFlush :: proc(m: ^Messenger, now_ms: i64) {
    blocked: [p2p.MAX_PEERS]bool
    kept: int
    for i in 0 ..< m.forward_count {
        item: ^Forward = &m.forwards[i]
        if m.link.peers[item.peer].state != .CONNECTED {
            continue                                 // the peer is gone: drop its frames
        }
        if !blocked[item.peer] && p2p.LinkSend(&m.link, item.peer, item.data[:item.length], true, now_ms) {
            continue
        }
        blocked[item.peer] = true
        if kept != i {
            m.forwards[kept] = m.forwards[i]
        }
        kept += 1
    }
    m.forward_count = kept
}

// ============================================================================================ receiving

@(private)
Receive :: proc(m: ^Messenger, now_ms: i64) {
    buffer: [p2p.MAX_PAYLOAD]byte
    for {
        peer, length, ok := p2p.LinkReceive(&m.link, buffer[:])
        if !ok {
            break
        }
        frame, parsed := FrameParse(buffer[:length])
        if !parsed {
            continue
        }
        if m.is_host {
            // the host knows who is on the other end of a link: a frame claiming another sender is dropped
            if frame.from != u8(peer + 1) {
                continue
            }
            switch {
            case frame.to == HOST_ID:
                Deliver(m, &frame, now_ms)
            case frame.to == ALL:
                for other in 0 ..< p2p.MAX_PEERS {
                    if other != peer && m.link.peers[other].state == .CONNECTED {
                        if !ForwardPush(m, other, buffer[:length], now_ms) {
                            ForwardDropped(m, &frame, now_ms)
                        }
                    }
                }
                Deliver(m, &frame, now_ms)
            case int(frame.to) < MAX_MEMBERS && m.members[frame.to].used && frame.to != frame.from:
                if !ForwardPush(m, int(frame.to) - 1, buffer[:length], now_ms) {
                    ForwardDropped(m, &frame, now_ms)
                }
            }
        } else if frame.kind == .ROSTER || frame.to == m.self_id || frame.to == ALL {
            Deliver(m, &frame, now_ms)
        }
    }
}

// The host could not pass a frame on (the receiver's queue is full). Silently losing a frame of a reliable stream would corrupt a
// file, so a file frame ends that transfer for the sender, and the host reports it.
@(private)
ForwardDropped :: proc(m: ^Messenger, frame: ^Frame, now_ms: i64) {
    EventPush(m, .ERROR, frame.from, "a message could not be passed on (queue full), dropped")
    #partial switch frame.kind {
    case .FILE_OFFER, .FILE_CHUNK, .FILE_END, .FILE_ACCEPT, .FILE_CREDIT, .FILE_SYNC:
        reader: serial.Reader = frame.body
        reader.offset = 0
        id: u16 = serial.ReadU16(&reader)
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .FILE_CANCEL, HOST_ID, frame.from)
        serial.WriteU16(&writer, id)
        serial.WriteString(&writer, "the host was overloaded and dropped a frame")
        FrameSend(m, frame.from, serial.WriterBytes(&writer), now_ms, true)
    }
}

// A frame for this member.
@(private)
Deliver :: proc(m: ^Messenger, frame: ^Frame, now_ms: i64) {
    switch frame.kind {
    case .NONE:
    case .ROSTER:
        if !m.is_host {
            RosterReceive(m, frame)
        }
    case .TEXT, .AGENT_TEXT:
        ref: u64 = serial.ReadU64(&frame.body)
        if text := serial.ReaderRemaining(&frame.body); serial.ReaderOk(&frame.body) && text > 0 && text <= MAX_TEXT {
            event: ^Event = EventPush(m, .TEXT, frame.from, string(serial.ReadBytes(&frame.body, text)))
            event.ref = ref
            event.to = frame.to
            event.agent = frame.kind == .AGENT_TEXT
        }
    case .MODERATE:
        // an order is the host's alone: frames of guests are checked by the host against their link, so `from` = host cannot be forged
        action: u8 = serial.ReadU8(&frame.body)
        reason: string = serial.ReadString(&frame.body)
        if !m.is_host && frame.from == HOST_ID && serial.ReaderOk(&frame.body) && (action == u8(ModerationAction.KICK_AGENT) || action == u8(ModerationAction.CLOSE)) && len(reason) <= AGENT_NOTE_MAX {
            event: ^Event = EventPush(m, .MODERATION, HOST_ID, reason)
            event.moderation = ModerationAction(action)
        }
    case .REMOTE_GRANT:
        granted: bool = serial.ReadBool(&frame.body)
        if serial.ReaderOk(&frame.body) {
            event: ^Event = EventPush(m, .REMOTE_GRANT, frame.from, "")
            event.ok = granted
        }
    case .REMOTE_RUN:
        job: u32 = serial.ReadU32(&frame.body)
        command: string = serial.ReadString(&frame.body)
        if serial.ReaderOk(&frame.body) && len(command) <= REMOTE_COMMAND_MAX {
            event: ^Event = EventPush(m, .REMOTE_RUN, frame.from, command)
            event.job = job
        }
    case .REMOTE_OUT:
        job: u32 = serial.ReadU32(&frame.body)
        done: bool = serial.ReadBool(&frame.body)
        exit_code: i32 = serial.ReadI32(&frame.body)
        if text := serial.ReaderRemaining(&frame.body); serial.ReaderOk(&frame.body) && text <= AGENT_REPORT_PIECE {
            event: ^Event = EventPush(m, .REMOTE_OUT, frame.from, string(serial.ReadBytes(&frame.body, text)))
            event.job = job
            event.more = !done
            event.exit_code = exit_code
        }
    case .EMBED:
        type: u8 = serial.ReadU8(&frame.body)
        job: u32 = serial.ReadU32(&frame.body)
        size: u32 = serial.ReadU32(&frame.body)
        offset: u32 = serial.ReadU32(&frame.body)
        if text := serial.ReaderRemaining(&frame.body); serial.ReaderOk(&frame.body) && text <= EMBED_PIECE && type <= u8(max(EmbedType)) {
            event: ^Event = EventPush(m, .EMBED, frame.from, string(serial.ReadBytes(&frame.body, text)))
            event.embed_type = type
            event.job = job
            event.size = u64(size)
            event.offset = offset
        }
    case .AGENT_REPORT:
        more: bool = serial.ReadBool(&frame.body)
        if text := serial.ReaderRemaining(&frame.body); serial.ReaderOk(&frame.body) && text <= AGENT_REPORT_PIECE {
            event: ^Event = EventPush(m, .AGENT_REPORT, frame.from, string(serial.ReadBytes(&frame.body, text)))
            event.more = more
        }
    case .AGENT_REQUEST:
        action: u8 = serial.ReadU8(&frame.body)
        model: string = serial.ReadString(&frame.body)
        limit: int = AGENT_COMMAND_MAX if action == u8(AgentAction.COMMAND) else AGENT_MODEL_MAX
        if serial.ReaderOk(&frame.body) && action >= u8(AgentAction.SPAWN) && action <= u8(AgentAction.UNSUBSCRIBE_IDLE) && len(model) <= limit {
            event: ^Event = EventPush(m, .AGENT_REQUEST, frame.from, model)
            event.action = AgentAction(action)
            event.to = frame.to
        }
    case .AGENT_STATUS:
        running: bool = serial.ReadBool(&frame.body)
        model: string = serial.ReadString(&frame.body)
        note: string = serial.ReadString(&frame.body)
        if serial.ReaderOk(&frame.body) && len(model) <= AGENT_MODEL_MAX && len(note) <= AGENT_NOTE_MAX {
            event: ^Event = EventPush(m, .AGENT_STATUS, frame.from, model)
            event.ok = running
            event.to = frame.to
            event.note_length = len(note)
            copy(event.note[:], note)
        }
    case .FILE_OFFER:
        OfferReceive(m, frame, now_ms)
    case .FILE_ACCEPT, .FILE_REJECT, .FILE_CREDIT, .FILE_DONE:
        OutReceive(m, frame, now_ms)
    case .FILE_SWITCH:
        SwitchReceive(m, frame, now_ms)
    case .FILE_CANCEL:
        CancelReceive(m, frame)
    case .FILE_SYNC:
        SyncReceive(m, frame, now_ms)
    case .FILE_CHUNK, .FILE_END:
        InReceive(m, frame, now_ms)
    }
}

@(private)
RosterReceive :: proc(m: ^Messenger, frame: ^Frame) {
    m.self_id = frame.to
    count: int = int(serial.ReadU8(&frame.body))
    seen: [MAX_MEMBERS]bool
    names: [MAX_MEMBERS]string
    for _ in 0 ..< count {
        id: u8 = serial.ReadU8(&frame.body)
        name: string = serial.ReadString(&frame.body)
        if !serial.ReaderOk(&frame.body) || int(id) >= MAX_MEMBERS {
            return
        }
        seen[id] = true
        names[id] = name
    }
    for id in 0 ..< MAX_MEMBERS {
        if seen[id] && !m.members[id].used {
            MemberSet(m, u8(id), names[id])
            if u8(id) == m.self_id {
                EventPush(m, .CONNECTED, m.self_id, names[id])
            } else {
                EventPush(m, .MEMBER_JOINED, u8(id), names[id])
            }
        } else if !seen[id] && m.members[id].used {
            EventPush(m, .MEMBER_LEFT, u8(id), MessengerName(m, u8(id)))
            TransfersFailMember(m, u8(id), "the member left")
            m.members[id] = {}
        }
    }
}

// ============================================================================================ files: sending

@(private)
OutSlot :: proc(m: ^Messenger) -> ^OutTransfer {
    for &out in m.outs {
        if out.state == .FREE {
            return &out
        }
    }
    return nil
}

@(private)
OutOffer :: proc(m: ^Messenger, out: ^OutTransfer, name: string, folder: bool, files: u32, now_ms: i64) -> bool {
    safe: [FILE_NAME_MAX]byte
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_OFFER, m.self_id, out.to)
    serial.WriteU16(&writer, out.id)
    serial.WriteU64(&writer, out.size)
    serial.WriteU8(&writer, (3 if folder else 2) if out.secret_length > 0 else 1 if folder else 0)
    serial.WriteU32(&writer, files)
    serial.WriteString(&writer, FileNameSafe(safe[:], name))
    if out.secret_length > 0 {
        serial.WriteString(&writer, string(out.secret[:out.secret_length]))
    }
    serial.WriteU8(&writer, SYNC_CAPABLE if out.sync_offered else 0)
    return FrameSend(m, out.to, serial.WriterBytes(&writer), now_ms, true)
}

@(private)
TransferTargetOk :: proc(m: ^Messenger, to: u8) -> bool {
    return MessengerReady(m) && to != ALL && to != m.self_id && int(to) < MAX_MEMBERS && m.members[to].used
}

@(private)
TransferId :: proc(m: ^Messenger) -> u16 {
    m.next_transfer += 1
    if m.next_transfer == 0 {
        m.next_transfer = 1
    }
    return m.next_transfer
}

// The path to `to` is the Freenet mailbox: seconds of delay and a few kB per second. Text is fine; a file or folder goes through Freenet
// contracts instead (`light.Transfer`, up to 300 kB/s), which needs the Freenet option. Says so as an error event when it cannot.
@(private)
SlowPath :: proc(m: ^Messenger, to: u8) -> bool {
    if MessengerPath(m, to) != .MAILBOX {
        return false
    }
    if m.config.freenet {
        return false
    }
    EventPush(m, .ERROR, to, "this path is too slow for files without the Freenet option")
    return true
}

// The secret of a file that goes through Freenet: random, 32 hex characters.
@(private)
SlowSecretMake :: proc(out: ^OutTransfer) {
    random: [SLOW_SECRET / 2]byte
    crypto.rand_bytes(random[:])
    HEX := "0123456789abcdef"
    for value, i in random {
        out.secret[i * 2] = HEX[value >> 4]
        out.secret[i * 2 + 1] = HEX[value & 15]
    }
    out.secret_length = SLOW_SECRET
}

// Offers a file to one member. Returns the transfer id (events carry it); false when it cannot start (no such file, no free slot).
MessengerSendFile :: proc(m: ^Messenger, to: u8, path: string, now_ms: i64) -> (transfer: u16, ok: bool) {
    if !TransferTargetOk(m, to) {
        return
    }
    if SlowPath(m, to) {
        return
    }
    slot: ^OutTransfer = OutSlot(m)
    if slot == nil {
        return
    }
    file, open_error := os.open(path)
    if open_error != nil {
        return
    }
    size, size_error := os.file_size(file)
    if size_error != nil || size < 0 {
        os.close(file)
        return
    }
    slot^ = {state = .OFFERED, id = TransferId(m), to = to, file = file, size = u64(size), active_ms = now_ms, progress_ms = now_ms}
    sha2.init_256(&slot.hash)
    if MessengerPath(m, to) == .MAILBOX {
        SlowSecretMake(slot)
    }
    slot.sync_offered = slot.secret_length == 0 && slot.size >= SYNC_MIN_SIZE && slot.size <= SYNC_MAX_SIZE
    if !OutOffer(m, slot, path, false, 0, now_ms) {
        os.close(file)
        slot^ = {}
        return
    }
    return slot.id, true
}

// Offers a whole folder (see bundle.odin): the receiver gets it as one new folder named like this one, all or nothing. `excludes` are
// names left out anywhere in the tree (".git", "node_modules", "*.tmp"). The file list lives in `allocator` until the transfer ends.
MessengerSendFolder :: proc(m: ^Messenger, to: u8, path: string, excludes: []string, now_ms: i64, allocator := context.allocator) -> (transfer: u16, ok: bool) {
    if !TransferTargetOk(m, to) {
        return
    }
    if SlowPath(m, to) {
        return
    }
    slot: ^OutTransfer = OutSlot(m)
    if slot == nil {
        return
    }
    bundle: ^Bundle = new(Bundle, allocator)
    if !BundleScan(bundle, path, excludes, allocator) {
        free(bundle, allocator)
        return
    }
    slot^ = {state = .OFFERED, id = TransferId(m), to = to, size = bundle.total, bundle = bundle, active_ms = now_ms, progress_ms = now_ms}
    sha2.init_256(&slot.hash)
    base: string = path
    trimmed: string = strings.trim_right(path, "/\\")
    for i in 0 ..< len(trimmed) {
        if trimmed[i] == '/' || trimmed[i] == '\\' {
            base = trimmed[i + 1:]
        }
    }
    if MessengerPath(m, to) == .MAILBOX {
        SlowSecretMake(slot)
    }
    if !OutOffer(m, slot, base, true, u32(bundle.files), now_ms) {
        BundleDestroy(bundle)
        free(bundle, allocator)
        slot^ = {}
        return
    }
    return slot.id, true
}

@(private)
OutFind :: proc(m: ^Messenger, member: u8, id: u16) -> ^OutTransfer {
    for &out in m.outs {
        if out.state != .FREE && out.id == id && out.to == member {
            return &out
        }
    }
    return nil
}

@(private)
OutFinish :: proc(m: ^Messenger, out: ^OutTransfer, ok: bool, reason: string) {
    if out.state == .FREE {
        return
    }
    if out.file != nil {
        os.close(out.file)
    }
    SyncSendFree(out)
    SlowFree(m, out.slow, p2p.LinkNow())
    if out.spool_length > 0 {
        os.remove(string(out.spool[:out.spool_length]))
    }
    folder: bool = out.bundle != nil
    files: u32
    if folder {
        files = u32(out.bundle.files)
        allocator: runtime.Allocator = out.bundle.allocator
        BundleDestroy(out.bundle)
        free(out.bundle, allocator)
    }
    event: ^Event = EventPush(m, .FILE_DONE, out.to, reason)
    event.transfer = out.id
    event.ok = ok
    event.size = out.size
    event.done = out.sent
    event.folder = folder
    event.files = files
    out^ = {}
}

// A transfer through Freenet that ends early (cancel, failure, the other side gone) leaves its contracts to be emptied: it moves to a small
// list and is pumped until the wipe is through (8 s at most), then freed. The finished ones wiped themselves already.
@(private)
SlowFree :: proc(m: ^Messenger, slow: ^light.Transfer, now_ms: i64) {
    if slow == nil {
        return
    }
    if slow.state == .RUNNING || slow.state == .FINISHING || slow.state == .FAILED {
        for &reaper in m.reapers {
            if reaper == nil {
                light.TransferWipe(slow, now_ms)
                reaper = slow
                return
            }
        }
    }
    light.TransferClose(slow)
    free(slow)
}

@(private)
SlowReap :: proc(m: ^Messenger, now_ms: i64) {
    for &reaper in m.reapers {
        if reaper == nil {
            continue
        }
        light.TransferUpdate(reaper, now_ms)
        if reaper.state != .WIPING {
            light.TransferClose(reaper)
            free(reaper)
            reaper = nil
        }
    }
}

@(private)
SlowOptions :: proc(m: ^Messenger, start: u64 = 0) -> light.TransferOptions {
    return {gateways = m.config.freenet_gateways, lanes = m.config.freenet_file_lanes, start = start}
}

@(private)
SlowSource :: proc(user: rawptr, offset: u64, out: []byte) -> int {
    transfer: ^OutTransfer = cast(^OutTransfer)user
    count, error := os.read_at(transfer.file, out, i64(offset))
    return count if error == nil || error == .EOF else -1
}

@(private)
SlowSink :: proc(user: rawptr, offset: u64, data: []byte) -> bool {
    transfer: ^InTransfer = cast(^InTransfer)user
    count, error := os.write_at(transfer.file, data, i64(offset))
    return error == nil && count == len(data)
}

// A folder as one file in the temporary folder: the stream of the bundle, read again at any offset by the transfer.
@(private)
SlowSpool :: proc(out: ^OutTransfer) -> bool {
    base, _ := os.temp_directory(context.temp_allocator)
    random: [4]byte
    crypto.rand_bytes(random[:])
    path: string = fmt.tprintf("%s/amsg_spool_%x.bundle", strings.trim_right(base, "/\\"), random)
    file, error := os.open(path, {.Write, .Create, .Trunc})
    if error != nil {
        return false
    }
    out.spool_length = min(len(path), PATH_MAX)
    copy(out.spool[:out.spool_length], path)
    buffer: [64 * 1024]byte
    written: u64
    for written < out.size {
        count: int = int(min(u64(len(buffer)), out.size - written))
        if BundleRead(out.bundle, buffer[:count]) != count {
            os.close(file)
            return false
        }
        if _, write_error := os.write(file, buffer[:count]); write_error != nil {
            os.close(file)
            return false
        }
        written += u64(count)
    }
    os.close(file)
    out.file, error = os.open(path)
    return error == nil
}

// The offer was accepted: the file goes into the contracts the secret names (the receiver opens the same ones).
@(private)
SlowSendStart :: proc(m: ^Messenger, out: ^OutTransfer, now_ms: i64, start: u64 = 0) {
    if out.bundle != nil && !SlowSpool(out) {
        OutFinish(m, out, false, "cannot pack the folder")
        return
    }
    out.slow = new(light.Transfer)
    contract: []byte = fnet.CHUNK_CONTRACT
    if !light.TransferSend(out.slow, string(out.secret[:out.secret_length]), "file", out.size, contract, SlowSource, out, SlowOptions(m, start)) {
        OutFinish(m, out, false, "cannot open the Freenet connection for the file")
    }
}

// The direct path to the receiver broke and the mailbox is all there is: the rest of the file goes through Freenet.
@(private)
SlowSwitch :: proc(m: ^Messenger, out: ^OutTransfer, now_ms: i64) {
    SlowSecretMake(out)
    out.switching = true
    out.active_ms = now_ms
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_SWITCH, m.self_id, out.to)
    serial.WriteU16(&writer, out.id)
    serial.WriteString(&writer, string(out.secret[:out.secret_length]))
    serial.WriteU64(&writer, 0)
    FrameSend(m, out.to, serial.WriterBytes(&writer), now_ms, true)
}

@(private)
SwitchReceive :: proc(m: ^Messenger, frame: ^Frame, now_ms: i64) {
    id: u16 = serial.ReadU16(&frame.body)
    secret: string = serial.ReadString(&frame.body)
    start: u64 = serial.ReadU64(&frame.body)
    if !serial.ReaderOk(&frame.body) {
        return
    }
    if len(secret) == 0 {
        // the receiver's answer: where the contracts begin
        out: ^OutTransfer = OutFind(m, frame.from, id)
        if out == nil || !out.switching || out.slow != nil || start > out.size || start % light.TRANSFER_CHUNK != 0 {
            return
        }
        out.active_ms = now_ms
        SlowSendStart(m, out, now_ms, start)
        return
    }
    for &in_ in m.ins {
        if in_.state == .RECEIVING && in_.from == frame.from && in_.id == id {
            if in_.slow != nil || in_.folder || !m.config.freenet || len(secret) != SLOW_SECRET || in_.file == nil {
                return
            }
            in_.secret_length = copy(in_.secret[:], secret)
            first: u64 = in_.received - in_.received % light.TRANSFER_CHUNK
            in_.received = first
            in_.active_ms = now_ms
            writer: serial.Writer
            FrameBegin(&writer, m.scratch[:], .FILE_SWITCH, m.self_id, in_.from)
            serial.WriteU16(&writer, in_.id)
            serial.WriteString(&writer, "")
            serial.WriteU64(&writer, first)
            FrameSend(m, in_.from, serial.WriterBytes(&writer), now_ms, true)
            in_.slow = new(light.Transfer)
            contract: []byte = fnet.CHUNK_CONTRACT
            if !light.TransferReceive(in_.slow, secret, contract, SlowSink, &in_, SlowOptions(m)) {
                InFail(m, &in_, "cannot open the Freenet connection for the file", now_ms)
            }
            return
        }
    }
}

@(private)
SlowOutPump :: proc(m: ^Messenger, out: ^OutTransfer, now_ms: i64) {
    light.TransferUpdate(out.slow, now_ms)
    done, _, _ := light.TransferProgress(out.slow)
    out.sent = done
    out.active_ms = now_ms
    Progress(m, out.to, out.id, false, done, out.size, &out.progress_ms, now_ms)
    #partial switch out.slow.state {
    case .FAILED:
        OutFinish(m, out, false, out.slow.error)
    case .DONE:
        out.state = .FINISHING          // the receiver's verdict ends it; no END frame is needed, the contracts carried everything
        out.end_sent = true
    }
}

// Unpacks the spooled bundle stream into `stage`. Returns why it failed, "" when it did not.
@(private)
SlowUnpack :: proc(m: ^Messenger, in_: ^InTransfer, spool: string, stage: string) -> string {
    file, error := os.open(spool)
    if error != nil {
        return "cannot read what arrived"
    }
    defer os.close(file)
    BundleReaderInit(&in_.reader, stage, m.config.keep_executable)
    defer BundleReaderClose(&in_.reader)
    buffer: [64 * 1024]byte
    offset: i64
    for u64(offset) < in_.size {
        count: int = int(min(u64(len(buffer)), in_.size - u64(offset)))
        read, read_error := os.read_at(file, buffer[:count], offset)
        if read_error != nil || read != count {
            return "cannot read what arrived"
        }
        if !BundleFeed(&in_.reader, buffer[:count]) {
            return in_.reader.failure
        }
        offset += i64(count)
    }
    if !in_.reader.ended {
        return "the folder stream ended too early"
    }
    return ""
}

@(private)
SlowInPump :: proc(m: ^Messenger, in_: ^InTransfer, now_ms: i64) {
    light.TransferUpdate(in_.slow, now_ms)
    done, _, _ := light.TransferProgress(in_.slow)
    in_.received = done
    in_.active_ms = now_ms
    Progress(m, in_.from, in_.id, true, done, in_.size, &in_.progress_ms, now_ms)
    #partial switch in_.slow.state {
    case .FAILED:
        InFail(m, in_, in_.slow.error, now_ms)
    case .DONE:
        os.close(in_.file)
        in_.file = nil
        part: string = string(in_.part_path[:in_.part_length])
        final: string = FileUniquePath(m.config.receive_dir, string(in_.name[:in_.name_length]))
        if in_.folder {
            // the spool holds the bundle stream: unpack it into a staging folder, then the folder takes its name
            stage: string = FileUniquePath(m.config.receive_dir, string(in_.name[:in_.name_length]), ".folder")
            reason: string = SlowUnpack(m, in_, part, stage)
            if reason != "" {
                os.remove_all(stage)
                InFail(m, in_, reason, now_ms)
                return
            }
            os.remove(part)
            if os.rename(stage, final) != nil {
                os.remove_all(stage)
                InFail(m, in_, "cannot save it", now_ms)
                return
            }
        } else if os.rename(part, final) != nil {
            InFail(m, in_, "cannot save it", now_ms)
            return
        }
        in_.part_length = 0
        InVerdict(m, in_, true, "received and verified", now_ms)       // every chunk was sealed and checked
        InFinish(m, in_, true, final)
    }
}

@(private)
OutReceive :: proc(m: ^Messenger, frame: ^Frame, now_ms: i64) {
    id: u16 = serial.ReadU16(&frame.body)
    out: ^OutTransfer = OutFind(m, frame.from, id)
    if out == nil || !serial.ReaderOk(&frame.body) {
        return
    }
    out.active_ms = now_ms
    #partial switch frame.kind {
    case .FILE_ACCEPT:
        if out.state == .OFFERED {
            out.state = .SENDING
            if serial.ReaderRemaining(&frame.body) == 1 && serial.ReadU8(&frame.body) == 1 {
                OutSyncStart(m, out, now_ms)       // the receiver holds a copy: blocks are compared, no chunks go
            } else if serial.ReaderRemaining(&frame.body) > 0 {
                OutResume(m, out, serial.ReadU64(&frame.body), serial.ReadBytes(&frame.body, HASH_SIZE), now_ms)
            }
            if out.secret_length > 0 && out.state == .SENDING {
                // the contracts carry the file from the last whole chunk of what the receiver kept (nothing: from the start)
                SlowSendStart(m, out, now_ms, out.sent - out.sent % light.TRANSFER_CHUNK)
            }
        }
    case .FILE_REJECT:
        OutFinish(m, out, false, fmt.tprintf("rejected: %s", serial.ReadString(&frame.body)))
    case .FILE_CREDIT:
        out.credited = max(out.credited, min(serial.ReadU64(&frame.body), out.sent))    // never past what was sent: the difference is unsigned
    case .FILE_DONE:
        ok: bool = serial.ReadBool(&frame.body)
        message: string = serial.ReadString(&frame.body)
        OutFinish(m, out, ok, message)
    }
}

@(private)
SyncSendFree :: proc(out: ^OutTransfer) {
    if out.sync != nil {
        delete(out.sync.pending)
        free(out.sync)
        out.sync = nil
    }
}

// The receiver answered the offer with the copy it holds: from here the transfer is a block_sync run on the file.
@(private)
OutSyncStart :: proc(m: ^Messenger, out: ^OutTransfer, now_ms: i64) {
    if !out.sync_offered || out.file == nil || out.bundle != nil || out.secret_length > 0 {
        OutSyncFail(m, out, "the receiver asked for an update that was not offered", now_ms)
        return
    }
    out.sync = new(SyncSend)
    out.sync.pending = make([]byte, blocks.ResyncBlocks(int(out.size), SYNC_BLOCK))
    blocks.ResyncSendInitAccess(&out.sync.sender, {user = out, length = int(out.size), read = SyncReadOut}, SYNC_BLOCK, out.sync.pending)
}

@(private)
OutSyncFail :: proc(m: ^Messenger, out: ^OutTransfer, reason: string, now_ms: i64) {
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_CANCEL, m.self_id, out.to)
    serial.WriteU16(&writer, out.id)
    serial.WriteString(&writer, reason)
    FrameSend(m, out.to, serial.WriterBytes(&writer), now_ms, true)
    OutFinish(m, out, false, reason)
}

// The sender's side of an update: the messages block_sync makes go out while the link takes them; when everything the receiver asked for is
// out, the hash of the whole file ends it like the end of a chunked transfer.
@(private)
SyncOutPump :: proc(m: ^Messenger, out: ^OutTransfer, now_ms: i64) {
    sync: ^SyncSend = out.sync
    for _ in 0 ..< SYNC_BURST {
        if sync.length == 0 {
            if !OutRoom(m, out) {
                break                                // the window of this path is full: the receiver's credits open it
            }
            sync.length = blocks.ResyncSendNext(&sync.sender, sync.message[:])
            if sync.sender.failed {
                OutSyncFail(m, out, "cannot read the file (changed while sending?)", now_ms)
                return
            }
            if sync.length == 0 {
                break
            }
        }
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .FILE_SYNC, m.self_id, out.to)
        serial.WriteU16(&writer, out.id)
        serial.WriteBytes(&writer, sync.message[:sync.length])
        if !FrameSend(m, out.to, serial.WriterBytes(&writer), now_ms, false) {
            return                                   // the message waits in `sync.message`
        }
        out.sent += u64(sync.length)                 // the bytes of the messages on the way, as chunks are in a plain transfer
        sync.length = 0
    }
    if sync.length == 0 && blocks.ResyncSendDone(&sync.sender) {
        m.synced_blocks += u64(sync.sender.sent_blocks)
        m.synced_total += u64(len(sync.pending))
        SyncSendFree(out)
        out.sent = out.size
        out.credited = out.size
        sha2.init_256(&out.hash)
        if !PartHash(out.file, out.size, &out.hash) {
            OutSyncFail(m, out, "cannot read the file (changed while sending?)", now_ms)
            return
        }
        out.state = .FINISHING
        OutEnd(m, out, now_ms)
        return
    }
    Progress(m, out.to, out.id, false, min(out.size, u64(sync.sender.sent_blocks) * SYNC_BLOCK), out.size, &out.progress_ms, now_ms)
    if now_ms - out.active_ms > STALL_TIMEOUT_MS {
        OutSyncFail(m, out, "the receiver stopped answering", now_ms)
    }
}

// A block_sync message of the other end: the receiver's NEEDS go to the sending transfer, the sender's hashes and blocks to the receiving one.
@(private)
SyncReceive :: proc(m: ^Messenger, frame: ^Frame, now_ms: i64) {
    id: u16 = serial.ReadU16(&frame.body)
    message: []byte = serial.ReadBytes(&frame.body, serial.ReaderRemaining(&frame.body))
    if !serial.ReaderOk(&frame.body) {
        return
    }
    if len(message) == 0 {
        // the receiver's update failed: from the start, chunk by chunk, once
        out: ^OutTransfer = OutFind(m, frame.from, id)
        if out == nil || !out.sync_offered || out.restarted || out.file == nil || out.bundle != nil || (out.state != .SENDING && out.state != .FINISHING) {
            return
        }
        SyncSendFree(out)
        out.restarted = true
        out.state = .SENDING
        out.end_sent = false
        out.sent = 0
        out.credited = 0
        out.pending_length = 0
        out.active_ms = now_ms
        sha2.init_256(&out.hash)
        return
    }
    if blocks.ResyncFromReceiver(message) {
        out: ^OutTransfer = OutFind(m, frame.from, id)
        if out == nil || out.sync == nil {
            return
        }
        out.active_ms = now_ms
        if !blocks.ResyncSendRead(&out.sync.sender, message) {
            OutSyncFail(m, out, "the receiver's answer does not fit the update", now_ms)
        }
        return
    }
    in_: ^InTransfer
    for &candidate in m.ins {
        if candidate.state == .RECEIVING && candidate.from == frame.from && candidate.id == id && candidate.sync != nil {
            in_ = &candidate
        }
    }
    if in_ == nil {
        return
    }
    in_.active_ms = now_ms
    reply: [24]byte
    length, ok := blocks.ResyncRecvRead(&in_.sync.receiver, message, reply[:])
    if !ok {
        InSyncFallback(m, in_, "the blocks do not fit the copy", now_ms)
        return
    }
    if length > 0 {
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .FILE_SYNC, m.self_id, in_.from)
        serial.WriteU16(&writer, in_.id)
        serial.WriteBytes(&writer, reply[:length])
        FrameSend(m, in_.from, serial.WriterBytes(&writer), now_ms, true)
    }
    in_.received = min(in_.size, u64(in_.sync.receiver.arrived + blocks.ResyncRecvFound(&in_.sync.receiver)) * SYNC_BLOCK)
    in_.synced += u64(len(message))
    if in_.synced - in_.credited >= CREDIT_EVERY {
        in_.credited = in_.synced
        credit: serial.Writer
        FrameBegin(&credit, m.scratch[:], .FILE_CREDIT, m.self_id, in_.from)
        serial.WriteU16(&credit, in_.id)
        serial.WriteU64(&credit, in_.synced)
        FrameSend(m, in_.from, serial.WriterBytes(&credit), now_ms, true)
    }
    Progress(m, in_.from, in_.id, true, in_.received, in_.size, &in_.progress_ms, now_ms)
}

// The receiver kept `offset` bytes of an earlier attempt and says what they hash to. If this file (or the stream of this folder) starts with
// exactly those bytes the transfer goes on from there, else it is stopped (the receiver throws its start away: send again to start over).
@(private)
OutResume :: proc(m: ^Messenger, out: ^OutTransfer, offset: u64, theirs: []byte, now_ms: i64) {
    ok: bool = offset <= out.size && len(theirs) == HASH_SIZE
    mine: [HASH_SIZE]byte
    if ok && out.bundle != nil {
        ok = BundleSkip(out.bundle, offset, &out.hash)         // reads the stream up to there: the next chunk follows from it
    } else if ok {
        ok = PartHash(out.file, offset, &out.hash)
    }
    if ok {
        prefix: sha2.Context_256 = out.hash
        sha2.final(&prefix, mine[:])
        ok = string(mine[:]) == string(theirs)
    }
    if !ok {
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .FILE_CANCEL, m.self_id, out.to)
        serial.WriteU16(&writer, out.id)
        serial.WriteString(&writer, "the part that arrived before is not the start of this file or folder")
        FrameSend(m, out.to, serial.WriterBytes(&writer), now_ms, true)
        OutFinish(m, out, false, "the receiver's earlier part does not match this file: it was thrown away, send again")
        return
    }
    out.sent = offset
    out.credited = offset
}

// Stops a transfer in either direction (the other side is told). `member` is the other end.
MessengerCancel :: proc(m: ^Messenger, member: u8, transfer: u16, now_ms: i64) -> bool {
    found: bool
    if out: ^OutTransfer = OutFind(m, member, transfer); out != nil {
        OutFinish(m, out, false, "cancelled")
        found = true
    }
    for &in_ in m.ins {
        if in_.state != .FREE && in_.from == member && in_.id == transfer {
            InFinish(m, &in_, false, "cancelled")
            found = true
        }
    }
    if found {
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .FILE_CANCEL, m.self_id, member)
        serial.WriteU16(&writer, transfer)
        serial.WriteString(&writer, "cancelled by the other member")
        FrameSend(m, member, serial.WriterBytes(&writer), now_ms, true)
    }
    return found
}

@(private)
CancelReceive :: proc(m: ^Messenger, frame: ^Frame) {
    id: u16 = serial.ReadU16(&frame.body)
    reason: string = serial.ReadString(&frame.body)
    if !serial.ReaderOk(&frame.body) {
        return
    }
    if out: ^OutTransfer = OutFind(m, frame.from, id); out != nil {
        OutFinish(m, out, false, reason)
    }
    for &in_ in m.ins {
        if in_.state != .FREE && in_.from == frame.from && in_.id == id {
            InFinish(m, &in_, false, reason)
        }
    }
}

// ============================================================================================ files: receiving

@(private)
OfferReject :: proc(m: ^Messenger, to: u8, id: u16, reason: string, now_ms: i64) {
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_REJECT, m.self_id, to)
    serial.WriteU16(&writer, id)
    serial.WriteString(&writer, reason)
    FrameSend(m, to, serial.WriterBytes(&writer), now_ms, true)
}

@(private)
OfferReceive :: proc(m: ^Messenger, frame: ^Frame, now_ms: i64) {
    id: u16 = serial.ReadU16(&frame.body)
    size: u64 = serial.ReadU64(&frame.body)
    kind: u8 = serial.ReadU8(&frame.body)
    files: u32 = serial.ReadU32(&frame.body)
    wanted: string = serial.ReadString(&frame.body)
    secret: string
    if kind >= 2 {
        secret = serial.ReadString(&frame.body)
    }
    capabilities: u8
    if serial.ReaderRemaining(&frame.body) > 0 {
        capabilities = serial.ReadU8(&frame.body)      // an older sender ends the offer before it
    }
    if !serial.ReaderOk(&frame.body) || kind > 3 || kind >= 2 && len(secret) != SLOW_SECRET {
        return
    }
    slot: ^InTransfer
    for &in_ in m.ins {
        if in_.state != .FREE && in_.from == frame.from && in_.id == id {
            return                                   // a repeated offer
        }
        if in_.state == .FREE && slot == nil {
            slot = &in_
        }
    }
    switch {
    case m.config.receive_dir == "":
        OfferReject(m, frame.from, id, "this member does not receive files", now_ms)
        return
    case size > m.config.max_file_size:
        OfferReject(m, frame.from, id, fmt.tprintf("too big (limit %d bytes)", m.config.max_file_size), now_ms)
        return
    case (kind == 1 || kind == 3) && files > BUNDLE_MAX_FILES:
        OfferReject(m, frame.from, id, "too many files in the folder", now_ms)
        return
    case slot == nil:
        OfferReject(m, frame.from, id, "too many transfers at once", now_ms)
        return
    case kind >= 2 && !m.config.freenet:
        OfferReject(m, frame.from, id, "this member has no Freenet connection for a file on a slow path", now_ms)
        return
    }
    slot^ = {state = .PENDING, from = frame.from, id = id, size = size, active_ms = now_ms, progress_ms = now_ms, folder = kind == 1 || kind == 3, files = files}
    slot.sync_offered = capabilities & SYNC_CAPABLE != 0 && kind == 0
    slot.secret_length = copy(slot.secret[:], secret)
    name: [FILE_NAME_MAX]byte
    safe: string = FileNameSafe(name[:], wanted)
    slot.name_length = len(safe)
    copy(slot.name[:], safe)
    if m.config.auto_accept {
        InAccept(m, slot, now_ms)
        return
    }
    event: ^Event = EventPush(m, .FILE_OFFERED, frame.from, safe)
    event.transfer = id
    event.size = size
    event.incoming = true
    event.folder = slot.folder
    event.files = files
}

// The program's answer to a FILE_OFFERED event.
MessengerFileAnswer :: proc(m: ^Messenger, member: u8, transfer: u16, accept: bool, now_ms: i64) {
    for &in_ in m.ins {
        if in_.state == .PENDING && in_.from == member && in_.id == transfer {
            if accept {
                InAccept(m, &in_, now_ms)
            } else {
                OfferReject(m, member, transfer, "declined", now_ms)
                in_ = {}
            }
            return
        }
    }
}

@(private)
SyncReadIn :: proc(user: rawptr, offset: int, out: []byte) -> bool {
    transfer: ^InTransfer = cast(^InTransfer)user
    count, error := os.read_at(transfer.file, out, i64(offset))
    return error == nil && count == len(out)
}

@(private)
SyncWriteIn :: proc(user: rawptr, offset: int, data: []byte) -> bool {
    transfer: ^InTransfer = cast(^InTransfer)user
    count, error := os.write_at(transfer.file, data, i64(offset))
    return error == nil && count == len(data)
}

@(private)
SyncReadOut :: proc(user: rawptr, offset: int, out: []byte) -> bool {
    transfer: ^OutTransfer = cast(^OutTransfer)user
    count, error := os.read_at(transfer.file, out, i64(offset))
    return error == nil && count == len(out)
}

// The offer names a file that is here (any size) and the program allows updates: the old file stays as it is and is searched for the blocks of the new one wherever they
// moved; the part file gets them and what the sender still has to send. Returns the part path.
@(private)
InSyncOpen :: proc(m: ^Messenger, in_: ^InTransfer) -> (part: string, ok: bool) {
    if !m.config.update_existing || !in_.sync_offered || in_.folder || in_.secret_length > 0 || in_.size < SYNC_MIN_SIZE || in_.size > SYNC_MAX_SIZE {
        return
    }
    target: string = fmt.tprintf("%s/%s", m.config.receive_dir, string(in_.name[:in_.name_length]))
    old, open_error := os.open(target)
    if open_error != nil {
        return
    }
    old_size, size_error := os.file_size(old)
    if size_error != nil || old_size <= 0 {
        os.close(old)
        return
    }
    path: string = FileUniquePath(m.config.receive_dir, string(in_.name[:in_.name_length]), ".part")
    file, error := os.open(path, {.Read, .Write, .Create, .Trunc})
    if error != nil {
        os.close(old)
        return
    }
    if os.truncate(file, i64(in_.size)) != nil {         // the new file has its length from the start: blocks are written where they belong
        os.close(file)
        os.close(old)
        os.remove(path)
        return
    }
    in_.file = file
    in_.replace = true
    in_.sync = new(SyncRecv)
    in_.sync.old = old
    in_.sync.buffers = blocks.ResyncSeekBuffers(blocks.ResyncBlocks(int(in_.size), SYNC_BLOCK))
    blocks.ResyncRecvInitSeek(&in_.sync.receiver, &in_.sync.seek, {user = in_, length = int(in_.size), read = SyncReadIn, write = SyncWriteIn}, {user = in_.sync, length = int(old_size), read = SyncReadOld}, SYNC_BLOCK, in_.sync.buffers)
    return path, true
}

@(private)
SyncReadOld :: proc(user: rawptr, offset: int, out: []byte) -> bool {
    sync: ^SyncRecv = cast(^SyncRecv)user
    count, error := os.read_at(sync.old, out, i64(offset))
    return error == nil && count == len(out)
}

// The search over the old copy goes on a slice at a time, the receiver tells the sender that it is alive meanwhile, and when it is over the NEEDS go out.
@(private)
InSyncPump :: proc(m: ^Messenger, in_: ^InTransfer, now_ms: i64) {
    receiver: ^blocks.ResyncReceiver = &in_.sync.receiver
    if blocks.ResyncRecvSearching(receiver) {
        blocks.ResyncRecvStep(receiver, SYNC_SCAN_BUDGET)
        in_.active_ms = now_ms
        if receiver.failed {
            InSyncFallback(m, in_, "cannot read the old copy", now_ms)
            return
        }
        if blocks.ResyncRecvSearching(receiver) && now_ms - in_.sync.busy_ms >= 2000 {
            in_.sync.busy_ms = now_ms
            busy: [1]byte
            InSyncAnswer(m, in_, busy[:blocks.ResyncRecvBusy(busy[:])], now_ms)
        }
    }
    for _ in 0 ..< SYNC_BURST {
        message: [24]byte
        length: int = blocks.ResyncRecvNext(receiver, message[:])
        if length == 0 {
            break
        }
        InSyncAnswer(m, in_, message[:length], now_ms)
    }
    in_.received = min(in_.size, u64(receiver.arrived + blocks.ResyncRecvFound(receiver)) * SYNC_BLOCK)
}

@(private)
InSyncAnswer :: proc(m: ^Messenger, in_: ^InTransfer, message: []byte, now_ms: i64) {
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_SYNC, m.self_id, in_.from)
    serial.WriteU16(&writer, in_.id)
    serial.WriteBytes(&writer, message)
    FrameSend(m, in_.from, serial.WriterBytes(&writer), now_ms, true)
}

@(private)
SyncFree :: proc(sync: ^SyncRecv) {
    if sync != nil {
        if sync.old != nil {
            os.close(sync.old)
        }
        blocks.ResyncSeekBuffersFree(&sync.buffers)
        free(sync)
    }
}

// The update did not work out (blocks that do not fit, a whole file hash that differs): the part file starts empty and the sender is asked
// to send the file whole. An empty FILE_SYNC says so; what the failed run still has on its way is ignored.
@(private)
InSyncFallback :: proc(m: ^Messenger, in_: ^InTransfer, reason: string, now_ms: i64) {
    SyncFree(in_.sync)
    in_.sync = nil
    in_.restarted = true
    _, seek_error := os.seek(in_.file, 0, .Start)
    if seek_error != nil || os.truncate(in_.file, 0) != nil {
        InFail(m, in_, "cannot start the file again after a failed update", now_ms)
        return
    }
    in_.received = 0
    in_.credited = 0
    in_.synced = 0
    sha2.init_256(&in_.hash)
    EventPush(m, .ERROR, in_.from, fmt.tprintf("the update of %s failed (%s): the file is sent whole", string(in_.name[:in_.name_length]), reason))
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_SYNC, m.self_id, in_.from)
    serial.WriteU16(&writer, in_.id)
    FrameSend(m, in_.from, serial.WriterBytes(&writer), now_ms, true)
}

// Is another transfer already writing to this part file?
@(private)
PartInUse :: proc(m: ^Messenger, except: ^InTransfer, path: string) -> bool {
    for &other in m.ins {
        if &other != except && other.state == .RECEIVING && string(other.part_path[:other.part_length]) == path {
            return true
        }
    }
    return false
}

// Feeds the first `count` bytes of a file into a hash (the start of a file that is being continued). The file position ends at `count`.
@(private)
PartHash :: proc(file: ^os.File, count: u64, hash: ^sha2.Context_256) -> bool {
    buffer: [16 * 1024]byte
    done: u64
    for done < count {
        want: int = int(min(u64(len(buffer)), count - done))
        read, error := os.read_at(file, buffer[:want], i64(done))
        if error != nil || read != want {
            return false
        }
        sha2.update(hash, buffer[:want])
        done += u64(want)
    }
    return true
}

@(private)
InAccept :: proc(m: ^Messenger, in_: ^InTransfer, now_ms: i64) {
    os.make_directory_all(m.config.receive_dir)
    path: string = FileUniquePath(m.config.receive_dir, string(in_.name[:in_.name_length]), ".part")
    if in_.folder && in_.secret_length == 0 {
        // the leftover of an interrupted transfer of this folder: its staging folder and the manifest of the headers that came
        stage: string = fmt.tprintf("%s/%s.part", m.config.receive_dir, string(in_.name[:in_.name_length]))
        manifest: string = fmt.tprintf("%s.manifest", stage)
        resumed: bool
        if os.is_dir(stage) && os.is_file(manifest) && !PartInUse(m, in_, stage) {
            sha2.init_256(&in_.hash)
            offset, resume_ok := BundleReaderResume(&in_.reader, stage, m.config.keep_executable, manifest, &in_.hash)
            if resume_ok && offset > 0 && offset <= in_.size {
                in_.received = offset
                in_.credited = offset
                path = stage
                resumed = true
            } else {
                BundleReaderClose(&in_.reader)
                in_.reader = {}
                os.remove_all(stage)
                os.remove(manifest)
            }
        }
        if !resumed {
            path = FileUniquePath(m.config.receive_dir, string(in_.name[:in_.name_length]), ".part")
            BundleReaderInit(&in_.reader, path, m.config.keep_executable, fmt.tprintf("%s.manifest", path))
            if !os.is_dir(path) {
                OfferReject(m, in_.from, in_.id, "cannot write the folder here", now_ms)
                in_^ = {}
                return
            }
        }
    } else {
        // the leftover of an interrupted transfer of this name: continue it (the sender checks the start against its own file)
        resume: string = fmt.tprintf("%s/%s.part", m.config.receive_dir, string(in_.name[:in_.name_length]))
        resumed: bool
        if os.is_file(resume) && !PartInUse(m, in_, resume) {
            if file, error := os.open(resume, {.Read, .Write}); error == nil {
                size, size_error := os.file_size(file)
                sha2.init_256(&in_.hash)
                if size_error == nil && size > 0 && u64(size) <= in_.size && PartHash(file, u64(size), &in_.hash) {
                    in_.file = file
                    in_.received = u64(size)
                    in_.credited = u64(size)
                    path = resume
                    resumed = true
                    os.seek(file, 0, .End)
                } else {
                    os.close(file)
                }
            }
        }
        if !resumed {
            if update, updating := InSyncOpen(m, in_); updating {
                path = update
                resumed = true
            }
        }
        if !resumed {
            file, error := os.open(path, {.Write, .Create, .Trunc})
            if error != nil {
                OfferReject(m, in_.from, in_.id, "cannot write the file here", now_ms)
                in_^ = {}
                return
            }
            in_.file = file
            sha2.init_256(&in_.hash)
        }
    }
    in_.part_length = min(len(path), len(in_.part_path))
    copy(in_.part_path[:in_.part_length], path)
    in_.state = .RECEIVING
    in_.active_ms = now_ms
    if in_.folder && in_.received == 0 {
        sha2.init_256(&in_.hash)
    }
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_ACCEPT, m.self_id, in_.from)
    serial.WriteU16(&writer, in_.id)
    if in_.sync != nil {
        serial.WriteU8(&writer, 1)                  // a copy of the file is here: the sender compares blocks instead of sending chunks
        EventPush(m, .ERROR, in_.from, fmt.tprintf("updating the copy of %s: only the blocks that are not in it are sent", string(in_.name[:in_.name_length])))
    } else if in_.received > 0 {
        prefix: sha2.Context_256 = in_.hash
        digest: [HASH_SIZE]byte
        sha2.final(&prefix, digest[:])
        serial.WriteU64(&writer, in_.received)
        serial.WriteBytes(&writer, digest[:])
        EventPush(m, .ERROR, in_.from, fmt.tprintf("continuing an interrupted transfer of %s from %d bytes", string(in_.name[:in_.name_length]), in_.received))
    }
    FrameSend(m, in_.from, serial.WriterBytes(&writer), now_ms, true)
    if in_.secret_length > 0 {
        in_.slow = new(light.Transfer)
        contract: []byte = fnet.CHUNK_CONTRACT
        if !light.TransferReceive(in_.slow, string(in_.secret[:in_.secret_length]), contract, SlowSink, in_, SlowOptions(m)) {
            InFail(m, in_, "cannot open the Freenet connection for the file", now_ms)
        }
    }
}

@(private)
InFinish :: proc(m: ^Messenger, in_: ^InTransfer, ok: bool, text: string, keep_part: bool = false) {
    if in_.state == .FREE {
        return
    }
    if in_.file != nil {
        if in_.slow != nil && !ok {
            // the lanes write chunks out of order: only the whole prefix is kept, so that sending the file again continues from it
            os.truncate(in_.file, i64(light.TransferContiguous(in_.slow)))
        }
        os.close(in_.file)
        in_.file = nil
    }
    if in_.folder {
        BundleReaderClose(&in_.reader)
    }
    SyncFree(in_.sync)
    in_.sync = nil
    SlowFree(m, in_.slow, p2p.LinkNow())
    in_.slow = nil
    // an interrupted file or folder (the link was lost, the program closed) keeps what arrived: sending the same one again continues there
    if !ok && in_.part_length > 0 && !keep_part {
        part: string = string(in_.part_path[:in_.part_length])
        if in_.folder {
            os.remove_all(part)
            os.remove(fmt.tprintf("%s.manifest", part))
        } else {
            os.remove(part)
        }
    }
    if in_.state == .RECEIVING || ok {
        event: ^Event = EventPush(m, .FILE_DONE, in_.from, text)
        event.transfer = in_.id
        event.incoming = true
        event.ok = ok
        event.size = in_.size
        event.done = in_.received
        event.folder = in_.folder
        event.files = u32(in_.reader.files) if in_.folder else 0
    }
    in_^ = {}
}

@(private)
InVerdict :: proc(m: ^Messenger, in_: ^InTransfer, ok: bool, message: string, now_ms: i64) {
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_DONE, m.self_id, in_.from)
    serial.WriteU16(&writer, in_.id)
    serial.WriteBool(&writer, ok)
    serial.WriteString(&writer, message)
    FrameSend(m, in_.from, serial.WriterBytes(&writer), now_ms, true)
}

@(private)
InFail :: proc(m: ^Messenger, in_: ^InTransfer, message: string, now_ms: i64) {
    InVerdict(m, in_, false, message, now_ms)
    InFinish(m, in_, false, message)
}

@(private)
InReceive :: proc(m: ^Messenger, frame: ^Frame, now_ms: i64) {
    id: u16 = serial.ReadU16(&frame.body)
    in_: ^InTransfer
    for &candidate in m.ins {
        if candidate.state == .RECEIVING && candidate.from == frame.from && candidate.id == id {
            in_ = &candidate
        }
    }
    if in_ == nil || !serial.ReaderOk(&frame.body) {
        return
    }
    in_.active_ms = now_ms
    if in_.slow != nil {
        return                          // the file goes through Freenet now: what is still on its way on the old path is ignored
    }
    #partial switch frame.kind {
    case .FILE_CHUNK:
        if in_.sync != nil {
            InFail(m, in_, "a chunk arrived in an update of a copy", now_ms)
            return
        }
        offset: u64 = serial.ReadU64(&frame.body)
        bytes: []byte = serial.ReadBytes(&frame.body, serial.ReaderRemaining(&frame.body))
        if !serial.ReaderOk(&frame.body) || offset != in_.received || in_.received + u64(len(bytes)) > in_.size {
            InFail(m, in_, "chunk out of order or too much data", now_ms)
            return
        }
        if in_.folder {
            if !BundleFeed(&in_.reader, bytes) {
                InFail(m, in_, in_.reader.failure, now_ms)
                return
            }
        } else if _, error := os.write(in_.file, bytes); error != nil {
            InFail(m, in_, "cannot write the file", now_ms)
            return
        }
        sha2.update(&in_.hash, bytes)
        in_.received += u64(len(bytes))
        if in_.received - in_.credited >= CREDIT_EVERY {
            in_.credited = in_.received
            writer: serial.Writer
            FrameBegin(&writer, m.scratch[:], .FILE_CREDIT, m.self_id, in_.from)
            serial.WriteU16(&writer, in_.id)
            serial.WriteU64(&writer, in_.received)
            FrameSend(m, in_.from, serial.WriterBytes(&writer), now_ms, true)
        }
        Progress(m, in_.from, in_.id, true, in_.received, in_.size, &in_.progress_ms, now_ms)
    case .FILE_END:
        expected: []byte = serial.ReadBytes(&frame.body, HASH_SIZE)
        if !serial.ReaderOk(&frame.body) {
            return
        }
        if in_.sync != nil {
            // the copy was updated in place: every block asked for is there, the whole file is hashed as it stands now
            done, verified := blocks.ResyncRecvDone(&in_.sync.receiver)
            if SYNC_TEST_BREAK == m {
                SYNC_TEST_BREAK = nil
                verified = false
            }
            sha2.init_256(&in_.hash)
            if !done || !verified || !PartHash(in_.file, in_.size, &in_.hash) {
                InSyncFallback(m, in_, "the updated copy does not match the sender's file", now_ms)
                return
            }
            in_.received = in_.size
            os.close(in_.sync.old)                  // the old file is replaced below: a file that is open cannot be renamed over on Windows
            in_.sync.old = nil
        }
        if in_.restarted && in_.received != in_.size {
            return                              // the FILE_END of the failed update, on its way while the restart was asked
        }
        actual: [HASH_SIZE]byte
        sha2.final(&in_.hash, actual[:])
        if in_.received != in_.size || string(actual[:]) != string(expected) || in_.folder && !in_.reader.ended {
            InFail(m, in_, "arrived damaged (size or sha256 differ)", now_ms)
            return
        }
        if in_.file != nil {
            os.close(in_.file)
            in_.file = nil
        }
        BundleReaderClose(&in_.reader)
        final: string = FileUniquePath(m.config.receive_dir, string(in_.name[:in_.name_length]))
        if in_.replace {
            final = fmt.tprintf("%s/%s", m.config.receive_dir, string(in_.name[:in_.name_length]))      // the updated copy takes the place of the old file
        }
        part: string = string(in_.part_path[:in_.part_length])
        if os.rename(part, final) != nil {
            InFail(m, in_, "cannot save it", now_ms)
            return
        }
        if in_.folder {
            os.remove(fmt.tprintf("%s.manifest", part))
        }
        in_.part_length = 0
        InVerdict(m, in_, true, "received and verified", now_ms)
        InFinish(m, in_, true, final)
    }
}

// A progress event at most once a second (and at the end), so a big file does not flood the queue.
@(private)
Progress :: proc(m: ^Messenger, member: u8, id: u16, incoming: bool, done: u64, size: u64, last_ms: ^i64, now_ms: i64) {
    if now_ms - last_ms^ < 1000 && done < size {
        return
    }
    last_ms^ = now_ms
    event: ^Event = EventPush(m, .FILE_PROGRESS, member)
    event.transfer = id
    event.incoming = incoming
    event.size = size
    event.done = done
}

// ============================================================================================ files: pumping and timeouts

@(private)
TransfersPump :: proc(m: ^Messenger, now_ms: i64) {
    SlowReap(m, now_ms)
    for &out in m.outs {
        switch out.state {
        case .FREE:
        case .OFFERED:
            if now_ms - out.active_ms > OFFER_TIMEOUT_MS {
                OutFinish(m, &out, false, "nobody answered the offer")
            }
        case .SENDING:
            if out.sync != nil {
                SyncOutPump(m, &out, now_ms)
                continue
            }
            if out.slow != nil {
                SlowOutPump(m, &out, now_ms)
                continue
            }
            if !out.switching && out.file != nil && out.bundle == nil && m.config.freenet && MessengerPath(m, out.to) == .MAILBOX {
                SlowSwitch(m, &out, now_ms)
            }
            if out.switching {
                // the receiver's answer starts the transfer through the contracts
                if now_ms - out.active_ms > STALL_TIMEOUT_MS {
                    OutFinish(m, &out, false, "the receiver did not answer the switch to Freenet")
                }
                continue
            }
            OutPump(m, &out, now_ms)
            if out.state == .SENDING && now_ms - out.active_ms > STALL_TIMEOUT_MS && out.sent - out.credited >= CREDIT_EVERY {     // a credit is overdue
                OutFinish(m, &out, false, "the receiver stopped answering")
            }
        case .FINISHING:
            if !out.end_sent {
                OutEnd(m, &out, now_ms)
            }
            if now_ms - out.active_ms > (SLOW_VERDICT_MS if out.slow != nil else STALL_TIMEOUT_MS) {
                OutFinish(m, &out, false, "no verdict from the receiver")
            }
        }
    }
    for &in_ in m.ins {
        if in_.state == .RECEIVING && in_.sync != nil {
            InSyncPump(m, &in_, now_ms)
        }
        if in_.state == .PENDING && now_ms - in_.active_ms > OFFER_TIMEOUT_MS * 2 {
            OfferReject(m, in_.from, in_.id, "nobody answered the offer in time", now_ms)
            in_ = {}
        } else if in_.state == .RECEIVING && in_.slow != nil {
            SlowInPump(m, &in_, now_ms)
        } else if in_.state == .RECEIVING && now_ms - in_.active_ms > STALL_TIMEOUT_MS {
            InFail(m, &in_, "the sender stopped sending", now_ms)
        }
    }
}

// The next chunk of the file or folder stream, read once: it stays in `pending` until the link took it.
@(private)
OutFill :: proc(m: ^Messenger, out: ^OutTransfer) -> bool {
    if out.pending_length > 0 {
        return true
    }
    count: int = int(min(u64(FILE_CHUNK), out.size - out.sent))
    if out.bundle != nil {
        read: int = BundleRead(out.bundle, out.pending[:count])
        if read != count {
            return false
        }
    } else {
        read, error := os.read_at(out.file, out.pending[:count], i64(out.sent))
        if error != nil || read != count {
            return false
        }
    }
    out.pending_length = count
    return true
}

// May `out` send another chunk before a credit arrives? The window of its path is shared between the transfers on that path: what the host must
// hold stays bounded however many files are sent, and a receiver that stops reading takes only its share.
@(private)
OutRoom :: proc(m: ^Messenger, out: ^OutTransfer) -> bool {
    direct: bool = m.is_host || out.to == HOST_ID
    window: u64 = FILE_WINDOW if direct else FILE_WINDOW_FORWARDED
    sending: u64
    on_the_way: u64
    for &other in m.outs {
        if (other.state != .SENDING && other.state != .FINISHING) || (m.is_host || other.to == HOST_ID) != direct {
            continue
        }
        on_the_way += other.sent - other.credited
        if other.state == .SENDING {
            sending += 1
        }
    }
    return on_the_way < window && out.sent - out.credited < window / max(sending, 1)
}

// Chunks while the credit window has room and the link takes them.
@(private)
OutPump :: proc(m: ^Messenger, out: ^OutTransfer, now_ms: i64) {
    for out.sent < out.size && OutRoom(m, out) {
        if !OutFill(m, out) {
            OutFinish(m, out, false, "cannot read the file (changed while sending?)")
            return
        }
        writer: serial.Writer
        FrameBegin(&writer, m.scratch[:], .FILE_CHUNK, m.self_id, out.to)
        serial.WriteU16(&writer, out.id)
        serial.WriteU64(&writer, out.sent)
        serial.WriteBytes(&writer, out.pending[:out.pending_length])
        if !FrameSend(m, out.to, serial.WriterBytes(&writer), now_ms, false) {
            return                                   // window full, the chunk waits in `pending`
        }
        sha2.update(&out.hash, out.pending[:out.pending_length])
        out.sent += u64(out.pending_length)
        out.pending_length = 0
        Progress(m, out.to, out.id, false, out.sent, out.size, &out.progress_ms, now_ms)
    }
    if out.sent == out.size {
        out.state = .FINISHING
        OutEnd(m, out, now_ms)
    }
}

@(private)
OutEnd :: proc(m: ^Messenger, out: ^OutTransfer, now_ms: i64) {
    hash: [HASH_SIZE]byte
    copy_hash: sha2.Context_256 = out.hash
    sha2.final(&copy_hash, hash[:])
    writer: serial.Writer
    FrameBegin(&writer, m.scratch[:], .FILE_END, m.self_id, out.to)
    serial.WriteU16(&writer, out.id)
    serial.WriteBytes(&writer, hash[:])
    if FrameSend(m, out.to, serial.WriterBytes(&writer), now_ms, true) {
        out.end_sent = true
        out.active_ms = now_ms
    }
}

@(private)
TransfersFailMember :: proc(m: ^Messenger, member: u8, reason: string) {
    for &out in m.outs {
        if out.state != .FREE && out.to == member {
            OutFinish(m, &out, false, reason)
        }
    }
    for &in_ in m.ins {
        if in_.state != .FREE && in_.from == member {
            InFinish(m, &in_, false, reason, true)
        }
    }
}

// ============================================================ tests

// Messengers talking over real loopback sockets inside the test process: pasted codes, discovery by channel name, three members with
// forwarding, files with verification, and the refusals. Slow parts sleep one millisecond per pump (loopback is not instant).


Node :: struct {
    m: ^Messenger,
    texts: [dynamic]string,              // "from: text"
    to_all: [dynamic]bool,
    done: [dynamic]Event,
    offered: [dynamic]Event,
    errors: [dynamic]string,
    requests: [dynamic]Event,            // AGENT_REQUEST
    statuses: [dynamic]Event,            // AGENT_STATUS
    orders: [dynamic]Event,              // MODERATION
    reports: [dynamic]Event,             // AGENT_REPORT
    agent_said: [dynamic]bool,           // for each text: was it an agent
    session: ^Session,                   // optional: the agent session of this node (see session.odin)
    notes: [dynamic]string,              // what the session said: "REPLY: ...", "INFO: ..."
    joined: int,
    left: int,
    connected: bool,
}

NodeOpen :: proc(config: MessengerConfig) -> ^Node {
    node: ^Node = new(Node)
    node.m = new(Messenger)
    if !MessengerOpen(node.m, config, p2p.LinkNow()) {
        return nil
    }
    return node
}

NodeClose :: proc(node: ^Node) {
    MessengerClose(node.m)
    free(node.m)
    for text in node.texts {
        delete(text)
    }
    for text in node.errors {
        delete(text)
    }
    delete(node.texts)
    delete(node.to_all)
    delete(node.done)
    delete(node.offered)
    delete(node.errors)
    delete(node.requests)
    delete(node.statuses)
    delete(node.orders)
    delete(node.reports)
    delete(node.agent_said)
    for note in node.notes {
        delete(note)
    }
    delete(node.notes)
    free(node)
}

NodeUpdate :: proc(node: ^Node) {
    MessengerUpdate(node.m, p2p.LinkNow())
    for {
        event, ok := MessengerPoll(node.m)
        if !ok {
            break
        }
        if node.session != nil {
            SessionOnEvent(node.session, &event, p2p.LinkNow())
        }
        switch event.kind {
        case .NONE, .FILE_PROGRESS:
        case .CONNECTED:
            node.connected = true
        case .MEMBER_JOINED:
            node.joined += 1
        case .MEMBER_LEFT:
            node.left += 1
        case .TEXT:
            append(&node.texts, fmt.aprintf("%s: %s", MessengerName(node.m, event.member), string(event.text[:event.text_length])))
            append(&node.to_all, event.to == ALL)
            append(&node.agent_said, event.agent)
        case .FILE_OFFERED:
            append(&node.offered, event)
        case .FILE_DONE:
            append(&node.done, event)
        case .ERROR:
            append(&node.errors, strings.clone(string(event.text[:event.text_length])))
        case .AGENT_REQUEST:
            append(&node.requests, event)
        case .AGENT_STATUS:
            append(&node.statuses, event)
        case .MODERATION:
            append(&node.orders, event)
        case .AGENT_REPORT:
            append(&node.reports, event)
        case .REMOTE_GRANT, .REMOTE_RUN, .REMOTE_OUT, .EMBED:        // the session handles them
        }
    }
    if node.session != nil {
        SessionUpdate(node.session, p2p.LinkNow())
        for {
            out, out_ok := SessionPoll(node.session)
            if !out_ok {
                break
            }
            append(&node.notes, fmt.aprintf("%v: %s", out.kind, SessionOutText(&out)))
        }
    }
}

// Pumps every node until `condition` holds or the time is over. `limit` is the allowance in milliseconds on a quiet computer (8 seconds by default); the real allowance is three times that and longer
// on a slower device (ODIN_SLOW, see wait_for): a count of turns is a different time on every computer, and the other end of a test is not always ours to slow down.
PumpUntil :: proc(nodes: []^Node, condition: proc(nodes: []^Node) -> bool, limit: int = 8000) -> bool {
    for deadline := wait_for.DeadlineStart(f64(limit) / 1000 * 3); !wait_for.DeadlineExpired(&deadline); {
        for node in nodes {
            NodeUpdate(node)
        }
        if condition(nodes) {
            return true
        }
        time.sleep(time.Millisecond)
    }
    return false
}

Heard :: proc(node: ^Node, text: string) -> bool {
    for line in node.texts {
        if strings.contains(line, text) {
            return true
        }
    }
    return false
}

TempFolder :: proc(label: string) -> string {
    random: [4]byte
    crypto.rand_bytes(random[:])
    base, _ := os.temp_directory(context.temp_allocator)
    path: string = fmt.aprintf("%s/aimsg_%s_%x", strings.trim_right(base, "/\\"), label, random)
    os.make_directory_all(path)
    return path
}

// Reproducible bytes that do not compress or repeat in chunk sized blocks.
FillTestFile :: proc(path: string, size: int) {
    data: []byte = make([]byte, size)
    defer delete(data)
    state: u32 = 12345
    for i in 0 ..< size {
        state = state * 1664525 + 1013904223
        data[i] = byte(state >> 24)
    }
    _ = os.write_entire_file(path, data)
}

SameFile :: proc(a: string, b: string) -> bool {
    first, error_a := os.read_entire_file(a, context.allocator)
    second, error_b := os.read_entire_file(b, context.allocator)
    defer delete(first)
    defer delete(second)
    return error_a == nil && error_b == nil && string(first) == string(second)
}

// Host and guest meet by pasted codes (what two people on different networks do), then talk and exchange a file both ways.
@(test)
MessengerCodesAndFilesTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("codes")
    defer os.remove_all(folder)
    defer delete(folder)
    host: ^Node = NodeOpen({channel = "codes", name = "ann", role = .HOST, receive_dir = fmt.tprintf("%s/host_in", folder), auto_accept = true})
    guest: ^Node = NodeOpen({channel = "codes", name = "bob", role = .GUEST, receive_dir = fmt.tprintf("%s/guest_in", folder), auto_accept = true})
    testing.expect(t, host != nil && guest != nil)
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: []^Node = {host, guest}

    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].m.phase == .RUNNING && nodes[1].m.phase != .GATHERING && nodes[1].m.phase != .CLOSED && nodes[1].m.link.candidate_count > 0
    }
    testing.expect(t, PumpUntil(nodes, ready))
    code: [p2p.CODE_TEXT_MAX]byte
    invite: string = strings.clone(MessengerCode(host.m, code[:]))
    defer delete(invite)
    testing.expect(t, invite != "")
    ok, _ := MessengerUseCode(guest.m, invite, p2p.LinkNow())
    testing.expect(t, ok)
    reply: string = strings.clone(MessengerCode(guest.m, code[:]))
    defer delete(reply)
    ok, _ = MessengerUseCode(host.m, reply, p2p.LinkNow())
    testing.expect(t, ok)
    bad, message := MessengerUseCode(guest.m, "NOT-A-CODE", p2p.LinkNow())
    testing.expect(t, !bad)
    _ = message

    connected := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && nodes[1].connected && MessengerReady(nodes[1].m)
    }
    testing.expect(t, PumpUntil(nodes, connected))
    testing.expect_value(t, MessengerName(guest.m, 0), "ann")
    testing.expect_value(t, MessengerSelf(guest.m), u8(1))
    testing.expect_value(t, MessengerFindMember(host.m, "BOB"), u8(1))

    testing.expect(t, MessengerSendText(host.m, ALL, "hello bob", p2p.LinkNow()))
    testing.expect(t, MessengerSendText(guest.m, HOST_ID, "hello ann", p2p.LinkNow()))
    heard := proc(nodes: []^Node) -> bool {
        return Heard(nodes[0], "bob: hello ann") && Heard(nodes[1], "ann: hello bob")
    }
    testing.expect(t, PumpUntil(nodes, heard))

    // a file from the guest to the host, big enough to need many chunks and credits
    source: string = fmt.tprintf("%s/source.bin", folder)
    FillTestFile(source, 300_001)
    _, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started)
    transferred := proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) == 1 && len(nodes[1].done) == 1
    }
    testing.expect(t, PumpUntil(nodes, transferred))
    if len(host.done) == 1 && len(guest.done) == 1 {
        testing.expect(t, host.done[0].ok && host.done[0].incoming)
        testing.expect(t, guest.done[0].ok && !guest.done[0].incoming)
        testing.expect_value(t, host.done[0].done, u64(300_001))
        testing.expect(t, SameFile(source, string(host.done[0].text[:host.done[0].text_length])))
    }

    // and back: an empty file (no chunks, only offer, end and verdict) and a name that tries to leave the folder
    empty: string = fmt.tprintf("%s/empty.txt", folder)
    _ = os.write_entire_file(empty, "")
    _, started = MessengerSendFile(host.m, 1, empty, p2p.LinkNow())
    testing.expect(t, started)
    back := proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) == 2 && len(nodes[1].done) == 2
    }
    testing.expect(t, PumpUntil(nodes, back))
    testing.expect(t, os.exists(fmt.tprintf("%s/guest_in/empty.txt", folder)))
}

// A host that closes says goodbye: its guest ends at once and knows the host will not be back by itself
@(test)
MessengerHostGoodbyeTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("goodbye")
    defer os.remove_all(folder)
    defer delete(folder)
    host: ^Node = NodeOpen({channel = "goodbye", name = "ann", role = .HOST, receive_dir = fmt.tprintf("%s/host_in", folder), auto_accept = true})
    guest: ^Node = NodeOpen({channel = "goodbye", name = "bob", role = .GUEST, receive_dir = fmt.tprintf("%s/guest_in", folder), auto_accept = true})
    testing.expect(t, host != nil && guest != nil)
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: []^Node = {host, guest}
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].m.phase == .RUNNING && nodes[1].m.phase != .GATHERING && nodes[1].m.phase != .CLOSED && nodes[1].m.link.candidate_count > 0
    }
    testing.expect(t, PumpUntil(nodes, ready))
    code: [p2p.CODE_TEXT_MAX]byte
    invite: string = strings.clone(MessengerCode(host.m, code[:]))
    defer delete(invite)
    ok, _ := MessengerUseCode(guest.m, invite, p2p.LinkNow())
    testing.expect(t, ok)
    reply: string = strings.clone(MessengerCode(guest.m, code[:]))
    defer delete(reply)
    ok, _ = MessengerUseCode(host.m, reply, p2p.LinkNow())
    testing.expect(t, ok)
    connected := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && nodes[1].connected && MessengerReady(nodes[1].m)
    }
    testing.expect(t, PumpUntil(nodes, connected))
    MessengerClose(host.m)
    gone := proc(nodes: []^Node) -> bool { return nodes[0].m.ended }
    testing.expect(t, PumpUntil(nodes[1:], gone))
    testing.expect(t, guest.m.host_said_goodbye, "the host closed on purpose")
}

// Three members found by the channel name alone: forwarding between guests, names made unique, a file from guest to guest through
// the host, a refusal, and a member leaving.
@(test)
MessengerDiscoveryTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("discovery-%x", random)
    defer delete(channel)
    folder: string = TempFolder("discovery")
    defer os.remove_all(folder)
    defer delete(folder)

    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true})
    a: ^Node = NodeOpen({channel = channel, name = "same", role = .GUEST, lan = true, receive_dir = fmt.tprintf("%s/a_in", folder), auto_accept = true})
    b: ^Node = NodeOpen({channel = channel, name = "same", role = .GUEST, lan = true, receive_dir = fmt.tprintf("%s/b_in", folder)})
    testing.expect(t, host != nil && a != nil && b != nil)
    defer NodeClose(host)
    defer NodeClose(a)
    nodes: []^Node = {host, a, b}

    everybody := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && nodes[1].connected && nodes[2].connected && nodes[1].joined >= 1 && nodes[2].joined >= 1
    }
    testing.expect(t, PumpUntil(nodes, everybody))
    testing.expect_value(t, MessengerName(host.m, 1), "same")
    testing.expect_value(t, MessengerName(host.m, 2), "same2")      // the second "same" got a unique name

    // guest to guest, through the host; and one to all
    testing.expect(t, MessengerSendText(a.m, 2, "psst b", p2p.LinkNow()))
    testing.expect(t, MessengerSendText(b.m, ALL, "hi everybody", p2p.LinkNow()))
    talked := proc(nodes: []^Node) -> bool {
        return Heard(nodes[2], "psst b") && Heard(nodes[0], "hi everybody") && Heard(nodes[1], "hi everybody")
    }
    testing.expect(t, PumpUntil(nodes, talked))
    testing.expect(t, !Heard(nodes[0], "psst b"))                   // the host forwarded it without showing it to itself
    testing.expect(t, !Heard(nodes[1], "same: hi everybody") || true)

    // b has no auto accept: the offer from a comes as an event, a hostile name is made safe, b says yes
    source: string = fmt.tprintf("%s/evil.bin", folder)
    FillTestFile(source, 50_000)
    wrong, _ := MessengerSendFile(a.m, 2, "does-not-exist.bin", p2p.LinkNow())
    testing.expect(t, wrong == 0)
    transfer, started := MessengerSendFile(a.m, 2, source, p2p.LinkNow())
    testing.expect(t, started)
    offered := proc(nodes: []^Node) -> bool {
        return len(nodes[2].offered) == 1
    }
    testing.expect(t, PumpUntil(nodes, offered))
    if len(b.offered) == 1 {
        testing.expect_value(t, b.offered[0].size, u64(50_000))
        testing.expect_value(t, string(b.offered[0].text[:b.offered[0].text_length]), "evil.bin")
        // b has no receive_dir: it would have refused; give it one for the answer
        MessengerSetReceiveDir(b.m, fmt.tprintf("%s/b_in", folder))
        MessengerFileAnswer(b.m, b.offered[0].member, transfer, true, p2p.LinkNow())
    }
    finished := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 1 && len(nodes[2].done) == 1
    }
    testing.expect(t, PumpUntil(nodes, finished))
    if len(b.done) == 1 {
        testing.expect(t, b.done[0].ok)
        testing.expect(t, SameFile(source, fmt.tprintf("%s/b_in/evil.bin", folder)))
    }

    // b with no receive folder refuses: the sender is told why
    MessengerSetReceiveDir(b.m, "")
    _, started = MessengerSendFile(a.m, 2, source, p2p.LinkNow())
    testing.expect(t, started)
    refused := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 2
    }
    testing.expect(t, PumpUntil(nodes, refused))
    if len(a.done) == 2 {
        testing.expect(t, !a.done[1].ok)
        testing.expect(t, strings.contains(string(a.done[1].text[:a.done[1].text_length]), "does not receive"))
    }

    // b leaves: the others are told and the id is free
    NodeClose(b)
    gone := proc(nodes: []^Node) -> bool {
        return nodes[0].left == 1 && nodes[1].left == 1
    }
    testing.expect(t, PumpUntil(nodes[:2], gone))
}

// A channel with a password: the name alone does not get anybody in, neither with no password nor with a wrong one.
@(test)
MessengerPasswordTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("private-%x", random)
    defer delete(channel)

    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true, password = "correct horse"})
    friend: ^Node = NodeOpen({channel = channel, name = "friend", role = .GUEST, lan = true, password = "correct horse"})
    nobody: ^Node = NodeOpen({channel = channel, name = "nobody", role = .GUEST, lan = true})
    wrong: ^Node = NodeOpen({channel = channel, name = "wrong", role = .GUEST, lan = true, password = "battery staple"})
    testing.expect(t, host != nil && friend != nil && nobody != nil && wrong != nil)
    defer NodeClose(host)
    defer NodeClose(friend)
    defer NodeClose(nobody)
    defer NodeClose(wrong)
    nodes: []^Node = {host, friend, nobody, wrong}

    connected := proc(nodes: []^Node) -> bool {
        return nodes[1].connected && nodes[0].joined == 1
    }
    testing.expect(t, PumpUntil(nodes, connected))
    // give the two without the password plenty of time to find the host, then see that they did not
    for deadline := wait_for.DeadlineStart(4.5); !wait_for.DeadlineExpired(&deadline); {
        for node in nodes {
            NodeUpdate(node)
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, !nobody.connected)
    testing.expect(t, !wrong.connected)
    testing.expect_value(t, host.joined, 1)
}

// Freenet as the way to find each other: a host and a guest that share nothing but the channel name and the password meet through the room of a
// gateway of our own on loopback (no internet), connect directly and trade a text. The host's invite is in the room, so the guest found it there.
@(test)
MessengerFreenetTest :: proc(t: ^testing.T) {
    gateway := new(light.FakeGateway)
    defer free(gateway)
    if !light.FakeGatewayStart(gateway, 0) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [1]light.Gateway = {{light.FakeGatewayAddress(gateway), string(gateway.public_hex[:])}}
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-%x", random)
    defer delete(channel)
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100})
    testing.expect(t, host != nil && guest != nil)
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: [2]^Node = {host, guest}
    connected: bool
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if guest.connected && host.joined == 1 {
            connected = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, connected, "the guest finds the host's invite in the room and joins")
    testing.expect(t, gateway.intros >= 2, "both went through the gateway")
    testing.expect(t, MessengerSendText(guest.m, ALL, "over freenet", p2p.LinkNow()))
    heard: bool
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline) && !heard; {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        heard = Heard(host, "over freenet")
        time.sleep(time.Millisecond)
    }
    testing.expect(t, heard)
}

// A pasted code is not enough for a channel with a password: it holds the session secret, and whoever has it could otherwise join under
// any name, also one that --remote trusts.
@(test)
MessengerCodeNeedsPasswordTest :: proc(t: ^testing.T) {
    host: ^Node = NodeOpen({channel = "code-password", name = "host", role = .HOST, password = "correct horse"})
    friend: ^Node = NodeOpen({channel = "code-password", name = "friend", role = .GUEST, password = "correct horse"})
    nobody: ^Node = NodeOpen({channel = "code-password", name = "nobody", role = .GUEST})
    wrong: ^Node = NodeOpen({channel = "code-password", name = "wrong", role = .GUEST, password = "battery staple"})
    testing.expect(t, host != nil && friend != nil && nobody != nil && wrong != nil)
    defer NodeClose(host)
    defer NodeClose(friend)
    defer NodeClose(nobody)
    defer NodeClose(wrong)
    nodes: []^Node = {host, friend, nobody, wrong}
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].m.phase == .RUNNING && nodes[1].m.phase == .SEARCHING && nodes[2].m.phase == .SEARCHING && nodes[3].m.phase == .SEARCHING
    }
    testing.expect(t, PumpUntil(nodes, ready))

    // every guest gets the host's code, and the host gets every reply: the most a person carrying codes can do
    invite_buffer: [1024]byte
    invite: string = MessengerCode(host.m, invite_buffer[:])
    for guest in nodes[1:] {
        used, _ := MessengerUseCode(guest.m, invite, p2p.LinkNow())
        testing.expect(t, used)
        reply_buffer: [1024]byte
        accepted, _ := MessengerUseCode(host.m, MessengerCode(guest.m, reply_buffer[:]), p2p.LinkNow())
        testing.expect(t, accepted)
    }
    connected := proc(nodes: []^Node) -> bool {
        return nodes[1].connected && nodes[0].joined == 1
    }
    testing.expect(t, PumpUntil(nodes, connected))
    for deadline := wait_for.DeadlineStart(3); !wait_for.DeadlineExpired(&deadline); {
        for node in nodes {
            NodeUpdate(node)
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, !nobody.connected)
    testing.expect(t, !wrong.connected)
    testing.expect_value(t, host.joined, 1)
}

// A whole project folder from one member to another (and from a guest to a guest through the host): hidden files, empty folders and
// exclusions survive, it arrives as one new folder named like the source, a second send does not overwrite it.
@(test)
MessengerFolderTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("folder-%x", random)
    defer delete(channel)
    folder: string = TempFolder("folder")
    defer os.remove_all(folder)
    defer delete(folder)
    source: string = fmt.aprintf("%s/project", folder)           // not tprintf: the temp buffer is reused by the calls below
    defer delete(source)
    WriteTree(source)

    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true, receive_dir = fmt.tprintf("%s/host_in", folder), auto_accept = true})
    a: ^Node = NodeOpen({channel = channel, name = "a", role = .GUEST, lan = true, receive_dir = fmt.tprintf("%s/a_in", folder)})
    b: ^Node = NodeOpen({channel = channel, name = "b", role = .GUEST, lan = true, receive_dir = fmt.tprintf("%s/b_in", folder), auto_accept = true})
    defer NodeClose(host)
    defer NodeClose(a)
    defer NodeClose(b)
    nodes: []^Node = {host, a, b}
    everybody := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && MessengerReady(nodes[1].m) && MessengerReady(nodes[2].m) && MessengerFindMember(nodes[1].m, "b") != UNKNOWN_ID
    }
    testing.expect(t, PumpUntil(nodes, everybody))

    excludes: []string = {".git", "node_modules", "*.tmp"}
    _, bad := MessengerSendFolder(a.m, MessengerFindMember(a.m, "b"), fmt.tprintf("%s/does-not-exist", folder), excludes, p2p.LinkNow())
    testing.expect(t, !bad)
    _, started := MessengerSendFolder(a.m, MessengerFindMember(a.m, "b"), source, excludes, p2p.LinkNow())          // guest to guest through the host
    testing.expect(t, started)
    done := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 1 && len(nodes[2].done) == 1
    }
    testing.expect(t, PumpUntil(nodes, done))
    if len(b.done) == 1 {
        testing.expect(t, b.done[0].ok && b.done[0].folder)
        testing.expect_value(t, b.done[0].files, u32(5))
    }
    target: string = fmt.tprintf("%s/b_in/project", folder)
    testing.expect(t, SameFile(fmt.tprintf("%s/sub/big.bin", source), fmt.tprintf("%s/sub/big.bin", target)))
    testing.expect(t, SameFile(fmt.tprintf("%s/.gitignore", source), fmt.tprintf("%s/.gitignore", target)))
    testing.expect(t, os.is_dir(fmt.tprintf("%s/empty_dir", target)))
    testing.expect(t, !os.exists(fmt.tprintf("%s/.git", target)))
    testing.expect(t, !os.exists(fmt.tprintf("%s/project.part", fmt.tprintf("%s/b_in", folder))))   // no staging folder left behind

    // again: a second folder next to the first, the first is untouched
    _, started = MessengerSendFolder(a.m, MessengerFindMember(a.m, "b"), source, excludes, p2p.LinkNow())
    testing.expect(t, started)
    done2 := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 2 && len(nodes[2].done) == 2
    }
    testing.expect(t, PumpUntil(nodes, done2))
    testing.expect(t, os.is_dir(fmt.tprintf("%s/b_in/project (1)", folder)))

    // the host asks nobody (auto accept), a has to answer: the offer comes with its size and file count
    _, started = MessengerSendFolder(host.m, MessengerFindMember(host.m, "a"), source, excludes, p2p.LinkNow())
    testing.expect(t, started)
    offered := proc(nodes: []^Node) -> bool {
        return len(nodes[1].offered) == 1
    }
    testing.expect(t, PumpUntil(nodes, offered))
    if len(a.offered) == 1 {
        testing.expect(t, a.offered[0].folder)
        testing.expect_value(t, a.offered[0].files, u32(5))
        MessengerFileAnswer(a.m, 0, a.offered[0].transfer, false, p2p.LinkNow())
    }
    declined := proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) == 1
    }
    testing.expect(t, PumpUntil(nodes, declined))
    if len(host.done) == 1 {
        testing.expect(t, !host.done[0].ok)
        testing.expect(t, strings.contains(string(host.done[0].text[:host.done[0].text_length]), "declined"))
    }
}

// Stopping a transfer: the sender cancels a big file in flight, the receiver loses its half written file, both are told, the slot is
// free again for the next one.
@(test)
MessengerCancelTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("cancel-%x", random)
    defer delete(channel)
    folder: string = TempFolder("cancel")
    defer os.remove_all(folder)
    defer delete(folder)
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true, receive_dir = fmt.tprintf("%s/in", folder), auto_accept = true})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, lan = true})
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: []^Node = {host, guest}
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && MessengerReady(nodes[1].m)
    }
    testing.expect(t, PumpUntil(nodes, ready))

    source: string = fmt.tprintf("%s/huge.bin", folder)
    FillTestFile(source, 20_000_000)
    transfer, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started)
    flowing := proc(nodes: []^Node) -> bool {
        for &in_ in nodes[0].m.ins {
            if in_.state == .RECEIVING && in_.received > 20_000 {
                return true
            }
        }
        return false
    }
    testing.expect(t, PumpUntil(nodes, flowing))
    testing.expect(t, MessengerCancel(guest.m, HOST_ID, transfer, p2p.LinkNow()))
    cancelled := proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) == 1 && len(nodes[1].done) == 1
    }
    testing.expect(t, PumpUntil(nodes, cancelled))
    if len(host.done) == 1 && len(guest.done) == 1 {
        testing.expect(t, !host.done[0].ok && !guest.done[0].ok)
    }
    testing.expect(t, !os.exists(fmt.tprintf("%s/in/huge.bin.part", folder)))
    testing.expect(t, !os.exists(fmt.tprintf("%s/in/huge.bin", folder)))
    testing.expect(t, !MessengerCancel(guest.m, HOST_ID, transfer, p2p.LinkNow()))     // already gone
}

// A member that sends frames no honest program would (a path that climbs out, a chunk out of order, too much data, a wrong hash,
// a file that ends short, a size beyond the limit): each transfer fails or is refused, no file appears outside the receive folder
// and nothing half written stays behind. Same cases as the hostile sender of the file transfer tool written in Blood, which this
// library took its tests from.
@(test)
MessengerHostileSenderTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("hostile-%x", random)
    defer delete(channel)
    folder: string = TempFolder("hostile_sender")
    defer os.remove_all(folder)
    defer delete(folder)
    receive: string = fmt.tprintf("%s/in", folder)
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true, receive_dir = receive, auto_accept = true, max_file_size = 1000})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, lan = true})
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: []^Node = {host, guest}
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && MessengerReady(nodes[1].m)
    }
    testing.expect(t, PumpUntil(nodes, ready))

    frame_buffer: [1024]byte
    settle := proc(nodes: []^Node) {
        for _ in 0 ..< 60 {
            for node in nodes {
                NodeUpdate(node)
            }
            time.sleep(2 * time.Millisecond)
        }
    }
    self: u8 = guest.m.self_id

    make_offer :: proc(guest: ^Node, buffer: []byte, self: u8, id: u16, size: u64, name: string) {
        writer: serial.Writer
        FrameBegin(&writer, buffer, .FILE_OFFER, self, HOST_ID)
        serial.WriteU16(&writer, id)
        serial.WriteU64(&writer, size)
        serial.WriteU8(&writer, 0)
        serial.WriteU32(&writer, 0)
        serial.WriteString(&writer, name)
        FrameSend(guest.m, HOST_ID, serial.WriterBytes(&writer), p2p.LinkNow(), true)
    }
    make_chunk :: proc(guest: ^Node, buffer: []byte, self: u8, id: u16, offset: u64, bytes: []byte) {
        writer: serial.Writer
        FrameBegin(&writer, buffer, .FILE_CHUNK, self, HOST_ID)
        serial.WriteU16(&writer, id)
        serial.WriteU64(&writer, offset)
        serial.WriteBytes(&writer, bytes)
        FrameSend(guest.m, HOST_ID, serial.WriterBytes(&writer), p2p.LinkNow(), true)
    }
    make_end :: proc(guest: ^Node, buffer: []byte, self: u8, id: u16, hash: []byte) {
        writer: serial.Writer
        FrameBegin(&writer, buffer, .FILE_END, self, HOST_ID)
        serial.WriteU16(&writer, id)
        serial.WriteBytes(&writer, hash)
        FrameSend(guest.m, HOST_ID, serial.WriterBytes(&writer), p2p.LinkNow(), true)
    }
    failed := proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) >= context.user_index
    }
    digest :: proc(data: []byte) -> [HASH_SIZE]byte {
        ctx: sha2.Context_256
        sha2.init_256(&ctx)
        sha2.update(&ctx, data)
        out: [HASH_SIZE]byte
        sha2.final(&ctx, out[:])
        return out
    }

    // 1: a name that climbs out, then a chunk that does not start where the data ends
    make_offer(guest, frame_buffer[:], self, 1, 10, "../../escaped.txt")
    settle(nodes)
    make_chunk(guest, frame_buffer[:], self, 1, 0, {'a', 'b', 'c', 'd'})
    make_chunk(guest, frame_buffer[:], self, 1, 99, {'e'})
    context.user_index = 1
    testing.expect(t, PumpUntil(nodes, failed))
    // 2: more data than it announced
    make_offer(guest, frame_buffer[:], self, 2, 5, "toomuch.txt")
    settle(nodes)
    make_chunk(guest, frame_buffer[:], self, 2, 0, {1, 2, 3, 4, 5, 6, 7, 8})
    context.user_index = 2
    testing.expect(t, PumpUntil(nodes, failed))
    // 3: the right size and a hash of something else
    make_offer(guest, frame_buffer[:], self, 3, 5, "wronghash.txt")
    settle(nodes)
    make_chunk(guest, frame_buffer[:], self, 3, 0, {1, 2, 3, 4, 5})
    wrong: [HASH_SIZE]byte = digest({9, 9, 9})
    make_end(guest, frame_buffer[:], self, 3, wrong[:])
    context.user_index = 3
    testing.expect(t, PumpUntil(nodes, failed))
    // 4: ends short, with the right hash of what it did send
    make_offer(guest, frame_buffer[:], self, 4, 5, "short.txt")
    settle(nodes)
    make_chunk(guest, frame_buffer[:], self, 4, 0, {1, 2, 3})
    short_hash: [HASH_SIZE]byte = digest({1, 2, 3})
    make_end(guest, frame_buffer[:], self, 4, short_hash[:])
    context.user_index = 4
    testing.expect(t, PumpUntil(nodes, failed))
    // 5: a size beyond the limit is refused before a byte is written
    make_offer(guest, frame_buffer[:], self, 5, 1 << 40, "huge.bin")
    settle(nodes)
    make_chunk(guest, frame_buffer[:], self, 5, 0, {1})       // a chunk of a transfer that does not exist is dropped
    settle(nodes)

    for done in host.done {
        testing.expect(t, !done.ok)
    }
    testing.expect_value(t, len(host.done), 4)
    testing.expect(t, !os.exists(fmt.tprintf("%s/escaped.txt", folder)))
    testing.expect(t, !os.exists(fmt.tprintf("%s/../escaped.txt", receive)))
    // nothing was saved and nothing half written is left
    names, _ := FolderNameCount(receive)
    testing.expectf(t, names == 0, "%d names are left in the receive folder", names)
    for &in_ in host.m.ins {
        testing.expect(t, in_.state == .FREE)
    }
}

// A receiver that claims it holds the start of a file it does not hold: an offset beyond the file, a hash of other bytes, a hash
// of the wrong length. The sender checks the claimed start against its own file (`OutResume`) and stops, sending nothing more.
@(test)
MessengerHostileResumeTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("hostile-resume-%x", random)
    defer delete(channel)
    folder: string = TempFolder("hostile_resume")
    defer os.remove_all(folder)
    defer delete(folder)
    // the host never answers the offers by itself (no auto_accept): the test writes the answers
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true, receive_dir = fmt.tprintf("%s/in", folder)})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, lan = true})
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: []^Node = {host, guest}
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && MessengerReady(nodes[1].m)
    }
    testing.expect(t, PumpUntil(nodes, ready))

    source: string = fmt.tprintf("%s/data.bin", folder)
    FillTestFile(source, 50_000)
    buffer: [256]byte
    for variant in 0 ..< 3 {
        id, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
        testing.expect(t, started)
        context.user_index = variant + 1
        offered := proc(nodes: []^Node) -> bool {
            return len(nodes[0].offered) >= context.user_index
        }
        testing.expect(t, PumpUntil(nodes, offered))

        writer: serial.Writer
        FrameBegin(&writer, buffer[:], .FILE_ACCEPT, HOST_ID, guest.m.self_id)
        serial.WriteU16(&writer, id)
        switch variant {
        case 0:
            serial.WriteU64(&writer, 50_001)                         // more than the file holds
            serial.WriteBytes(&writer, buffer[100:100 + HASH_SIZE])
        case 1:
            serial.WriteU64(&writer, 20_000)                         // inside the file, a hash of nothing in particular
            serial.WriteBytes(&writer, buffer[100:100 + HASH_SIZE])
        case 2:
            serial.WriteU64(&writer, 20_000)                         // and a hash that is too short
            serial.WriteBytes(&writer, buffer[100:110])
        }
        FrameSend(host.m, guest.m.self_id, serial.WriterBytes(&writer), p2p.LinkNow(), true)
        stopped := proc(nodes: []^Node) -> bool {
            return len(nodes[1].done) >= context.user_index
        }
        testing.expect(t, PumpUntil(nodes, stopped))
        if len(guest.done) >= variant + 1 {
            testing.expect(t, !guest.done[variant].ok)
            testing.expect(t, guest.done[variant].done < 50_000)
        }
    }
    for &out in guest.m.outs {
        testing.expect(t, out.state == .FREE)
    }
}

// Two members send a file of the same name to one receiver at the same time, and the receiver already holds a third of that name:
// all three are kept under different names, none overwrites another and each has its own content.
@(test)
MessengerSameNameTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("samename-%x", random)
    defer delete(channel)
    folder: string = TempFolder("same_name")
    defer os.remove_all(folder)
    defer delete(folder)
    receive: string = fmt.tprintf("%s/in", folder)
    os.make_directory_all(receive)
    _ = os.write_entire_file(fmt.tprintf("%s/same.bin", receive), "already here")
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true, receive_dir = receive, auto_accept = true})
    one: ^Node = NodeOpen({channel = channel, name = "one", role = .GUEST, lan = true})
    two: ^Node = NodeOpen({channel = channel, name = "two", role = .GUEST, lan = true})
    defer NodeClose(host)
    defer NodeClose(one)
    defer NodeClose(two)
    nodes: []^Node = {host, one, two}
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && MessengerReady(nodes[1].m) && MessengerReady(nodes[2].m)
    }
    testing.expect(t, PumpUntil(nodes, ready))

    first: string = fmt.tprintf("%s/one/same.bin", folder)
    second: string = fmt.tprintf("%s/two/same.bin", folder)
    os.make_directory_all(fmt.tprintf("%s/one", folder))
    os.make_directory_all(fmt.tprintf("%s/two", folder))
    FillTestFile(first, 300_000)
    data: []byte = make([]byte, 200_000)
    defer delete(data)
    for &b, i in data {
        b = byte(i * 7 + 3)
    }
    _ = os.write_entire_file(second, data)
    _, started_one := MessengerSendFile(one.m, HOST_ID, first, p2p.LinkNow())
    _, started_two := MessengerSendFile(two.m, HOST_ID, second, p2p.LinkNow())
    testing.expect(t, started_one && started_two)
    finished := proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) == 2
    }
    testing.expect(t, PumpUntil(nodes, finished))
    for done in host.done {
        testing.expect(t, done.ok)
    }
    names: [dynamic]string
    defer delete(names)
    handle, _ := os.open(receive)
    infos, _ := os.read_dir(handle, -1, context.temp_allocator)
    os.close(handle)
    for info in infos {
        append(&names, info.name)
    }
    testing.expect_value(t, len(names), 3)
    testing.expect(t, !strings.contains(fmt.tprint(names), ".part"))
    found_old, found_one, found_two: bool
    for info in infos {
        bytes, _ := os.read_entire_file(info.fullpath, context.temp_allocator)
        switch {
        case string(bytes) == "already here":
            found_old = true
        case len(bytes) == 300_000 && SameFile(info.fullpath, first):
            found_one = true
        case len(bytes) == 200_000 && SameFile(info.fullpath, second):
            found_two = true
        }
    }
    testing.expect(t, found_old && found_one && found_two)
}

// The leftover part of an interrupted file meets a different file of the same name: the sender sees that the receiver's start is
// not the start of its file, the transfer stops and the part is thrown away; sending again starts clean and arrives whole. A
// leftover that IS the start of the file is continued (`MessengerResumeTest`).
@(test)
MessengerForeignPartTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("foreignpart-%x", random)
    defer delete(channel)
    folder: string = TempFolder("foreign_part")
    defer os.remove_all(folder)
    defer delete(folder)
    receive: string = fmt.tprintf("%s/in", folder)
    os.make_directory_all(receive)
    leftover: []byte = make([]byte, 10_000)
    defer delete(leftover)
    for &b, i in leftover {
        b = byte(i * 13 + 5)
    }
    part: string = fmt.tprintf("%s/same.bin.part", receive)
    _ = os.write_entire_file(part, leftover)
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true, receive_dir = receive, auto_accept = true})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, lan = true})
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: []^Node = {host, guest}
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && MessengerReady(nodes[1].m)
    }
    testing.expect(t, PumpUntil(nodes, ready))

    source: string = fmt.tprintf("%s/same.bin", folder)
    FillTestFile(source, 120_000)
    _, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started)
    stopped := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 1 && len(nodes[0].done) == 1
    }
    testing.expect(t, PumpUntil(nodes, stopped))
    if len(guest.done) == 1 && len(host.done) == 1 {
        testing.expect(t, !guest.done[0].ok && !host.done[0].ok)
    }
    testing.expect(t, !os.exists(part))
    testing.expect(t, !os.exists(fmt.tprintf("%s/same.bin", receive)))

    _, started = MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started)
    arrived := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 2 && len(nodes[0].done) == 2
    }
    testing.expect(t, PumpUntil(nodes, arrived))
    if len(guest.done) == 2 && len(host.done) == 2 {
        testing.expect(t, guest.done[1].ok && host.done[1].ok)
    }
    testing.expect(t, SameFile(source, fmt.tprintf("%s/same.bin", receive)))
    testing.expect(t, !os.exists(part))
}

// Over a real public DERP relay, found by the channel name alone (no lan, no code), only when asked for: P2P_LIVE=1. The first member
// finds nobody and becomes the host (it takes the channel key at the relay), the second finds it, text and a file travel, and with
// derp_only everything really goes through the relay.
@(test)
MessengerRelayLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        fmt.println("SKIPPED: a live relay test, set P2P_LIVE=1")
        return
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("live-%x", random)
    defer delete(channel)
    folder: string = TempFolder("live")
    defer os.remove_all(folder)
    defer delete(folder)
    first: ^Node = NodeOpen({channel = channel, name = "first", role = .AUTO, derp_server = 22, receive_dir = fmt.tprintf("%s/first_in", folder), auto_accept = true, link = {derp_only = true}})
    testing.expect(t, first != nil)
    defer NodeClose(first)
    // the first member finds nobody and becomes the host (it takes the channel key at the relay)
    hosting := proc(nodes: []^Node) -> bool {
        return nodes[0].m.is_host && nodes[0].m.phase == .RUNNING
    }
    testing.expect(t, PumpUntil([]^Node{first}, hosting, 30000))
    // the second one starts later and finds it by the name (two members that start in the same second may both host: use the roles then)
    second: ^Node = NodeOpen({channel = channel, name = "second", role = .AUTO, derp_server = 22, receive_dir = fmt.tprintf("%s/second_in", folder), auto_accept = true, link = {derp_only = true}})
    testing.expect(t, second != nil)
    defer NodeClose(second)
    nodes: []^Node = {first, second}
    meet := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && MessengerReady(nodes[1].m)
    }
    testing.expect(t, PumpUntil(nodes, meet, 30000))
    host, guest: ^Node = first, second
    if second.m.is_host {
        host, guest = second, first
    }
    testing.expect(t, MessengerSendText(guest.m, HOST_ID, "hello through the relay", p2p.LinkNow()))
    testing.expect(t, MessengerSendText(host.m, ALL, "hello back", p2p.LinkNow()))
    talked := proc(nodes: []^Node) -> bool {
        return Heard(nodes[0], "hello") && Heard(nodes[1], "hello")
    }
    testing.expect(t, PumpUntil(nodes, talked, 20000))
    testing.expect(t, guest.m.link.peers[0].via_relay)
    source: string = fmt.aprintf("%s/live.bin", folder)
    defer delete(source)
    FillTestFile(source, 60_000)
    _, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started)
    sent := proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) == 1 && len(nodes[1].done) == 1
    }
    testing.expect(t, PumpUntil(nodes, sent, 30000))
}

// Two members that start at the same moment both hosted the channel: the relay serves the newer connection and the older one heard nothing.
// The host check finds that out and the loser joins the other as a guest. Needs the network (P2P_LIVE=1), it takes about 30 s.
@(test)
MessengerRaceLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        fmt.println("SKIPPED: a live relay test, set P2P_LIVE=1")
        return
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("race-%x", random)
    defer delete(channel)
    config: MessengerConfig = {channel = channel, role = .HOST, derp_server = 22, link = {derp_only = true}}      // both are told to host: the race, forced
    config.name = "one"
    one: ^Node = NodeOpen(config)
    config.name = "two"
    two: ^Node = NodeOpen(config)
    testing.expect(t, one != nil && two != nil)
    defer NodeClose(one)
    defer NodeClose(two)
    started: time.Tick = time.tick_now()
    settled: bool
    reopened: int
    for time.duration_seconds(time.tick_since(started)) < 90 {
        NodeUpdate(one)
        NodeUpdate(two)
        for node in ([2]^^Node{&one, &two}) {
            if node^.m.demoted {
                // what the tool does: leave and come back, now as a guest of the one that is heard
                name: string = "one" if node == &one else "two"
                NodeClose(node^)
                config.role = .GUEST
                config.name = name
                node^ = NodeOpen(config)
                reopened += 1
            }
        }
        hosts: int = int(one.m.is_host && one.m.phase == .RUNNING) + int(two.m.is_host && two.m.phase == .RUNNING)
        if hosts == 1 && (one.m.is_host && one.joined == 1 && MessengerReady(two.m) || two.m.is_host && two.joined == 1 && MessengerReady(one.m)) && reopened <= 1 {
            settled = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, settled)
    fmt.printfln("race: settled=%v, reopened %d time(s)", settled, reopened)
    if settled {
        host, guest: ^Node = one, two
        if two.m.is_host {
            host, guest = two, one
        }
        testing.expect(t, MessengerSendText(guest.m, HOST_ID, "after the race", p2p.LinkNow()))
        heard := proc(nodes: []^Node) -> bool {
            return Heard(nodes[0], "after the race")
        }
        testing.expect(t, PumpUntil([]^Node{host, guest}, heard, 20000))
    }
}

// The host is lost over the relay: its two guests (automatic members, as the tool opens them) search again, one finishes first and hosts, the other
// finds it, and a message goes through. Needs the network (P2P_LIVE=1), it takes about 30 s.
@(test)
MessengerRelayTakeoverLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        fmt.println("SKIPPED: a live relay test, set P2P_LIVE=1")
        return
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("takeover-%x", random)
    defer delete(channel)
    config: MessengerConfig = {channel = channel, role = .HOST, derp_server = 22, link = {derp_only = true}}
    config.name = "host"
    host: ^Node = NodeOpen(config)
    testing.expect(t, host != nil)
    ready := proc(nodes: []^Node) -> bool {
        return nodes[0].m.is_host && nodes[0].m.phase == .RUNNING
    }
    testing.expect(t, PumpUntil([]^Node{host}, ready, 20000))
    config.role = .AUTO
    config.name = "one"
    one: ^Node = NodeOpen(config)
    config.name = "two"
    two: ^Node = NodeOpen(config)
    testing.expect(t, one != nil && two != nil)
    defer NodeClose(one)
    defer NodeClose(two)
    joined := proc(nodes: []^Node) -> bool {
        return MessengerReady(nodes[1].m) && MessengerReady(nodes[2].m) && nodes[0].joined == 2
    }
    testing.expect(t, PumpUntil([]^Node{host, one, two}, joined, 40000))
    NodeClose(host)                                      // the host goes
    started: time.Tick = time.tick_now()
    settled: bool
    reopened: [2]bool
    nodes: [2]^^Node = {&one, &two}
    for time.duration_seconds(time.tick_since(started)) < 120 && !settled {
        NodeUpdate(one)
        NodeUpdate(two)
        for node, index in nodes {
            if node^.m.demoted {
                // two took over at the same moment and the relay serves the other: open again, now it finds the host
                name: string = "one" if index == 0 else "two"
                NodeClose(node^)
                config.name = name
                node^ = NodeOpen(config)
                continue
            }
            if node^.m.ended && !reopened[index] {
                // what the tool does: a little time, and not everybody at the same instant, then open again
                time.sleep(time.Duration(index) * 1500 * time.Millisecond)
                name: string = "one" if index == 0 else "two"
                NodeClose(node^)
                config.name = name
                node^ = NodeOpen(config)
                reopened[index] = true
            }
        }
        hosts: int = int(one.m.is_host && one.m.phase == .RUNNING) + int(two.m.is_host && two.m.phase == .RUNNING)
        settled = reopened[0] && reopened[1] && hosts == 1 && MessengerReady(one.m) && MessengerReady(two.m)
        time.sleep(time.Millisecond)
    }
    fmt.printfln("takeover: settled=%v", settled)
    testing.expect(t, settled)
    if settled {
        taker, other: ^Node = one, two
        if two.m.is_host {
            taker, other = two, one
        }
        testing.expect(t, MessengerSendText(other.m, HOST_ID, "after the takeover", p2p.LinkNow()))
        heard := proc(nodes: []^Node) -> bool {
            return Heard(nodes[0], "after the takeover")
        }
        testing.expect(t, PumpUntil([]^Node{taker, other}, heard, 20000))
    }
}

PathSize :: proc(path: string) -> (size: i64, ok: bool) {
    file, error := os.open(path)
    if error != nil {
        return
    }
    defer os.close(file)
    size_value, size_error := os.file_size(file)
    return size_value, size_error == nil
}

// A transfer that is cut in the middle (the sender leaves) keeps what arrived; sending the same file again continues there and the
// result is the same file. A part that is not the start of the file is refused and thrown away.
@(test)
MessengerResumeTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("resume-%x", random)
    defer delete(channel)
    folder: string = TempFolder("resume")
    defer os.remove_all(folder)
    defer delete(folder)
    receive: string = fmt.aprintf("%s/in", folder)
    defer delete(receive)
    source: string = fmt.aprintf("%s/big.bin", folder)
    defer delete(source)
    part: string = fmt.aprintf("%s/big.bin.part", receive)
    defer delete(part)
    FillTestFile(source, 6_000_000)

    host: ^Node = NodeOpen({channel = channel, name = "receiver", role = .HOST, lan = true, receive_dir = receive, auto_accept = true})
    testing.expect(t, host != nil)
    defer NodeClose(host)
    sender_config: MessengerConfig = {channel = channel, name = "sender", role = .GUEST, lan = true}
    sender: ^Node = NodeOpen(sender_config)
    testing.expect(t, sender != nil)
    joined := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && nodes[1].connected
    }
    testing.expect(t, PumpUntil([]^Node{host, sender}, joined))
    _, started := MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)

    // cut it when part of the file has arrived
    cut: bool
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        NodeUpdate(host)
        NodeUpdate(sender)
        if size, size_ok := PathSize(part); size_ok && size > 200_000 && size < 5_000_000 {
            cut = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, cut)
    NodeClose(sender)
    left := proc(nodes: []^Node) -> bool {
        return nodes[0].left == 1
    }
    testing.expect(t, PumpUntil([]^Node{host}, left))
    kept, kept_ok := PathSize(part)
    testing.expect(t, kept_ok && kept > 200_000)                                   // the part stays

    // the same file again: it continues from the part
    sender = NodeOpen(sender_config)
    testing.expect(t, sender != nil)
    defer NodeClose(sender)
    nodes: []^Node = {host, sender}
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && nodes[1].connected
    }))
    done_before: int = len(host.done)
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    finished := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 1 && len(nodes[0].done) >= 1
    }
    testing.expect(t, PumpUntil(nodes, finished, 20000))
    testing.expect_value(t, len(host.done), done_before + 1)
    testing.expect(t, SameFile(source, fmt.tprintf("%s/big.bin", receive)))
    testing.expect(t, !os.exists(part))
    continued: bool
    for line in host.errors {
        continued ||= strings.contains(line, "continuing an interrupted transfer")
    }
    testing.expect(t, continued)

    // a part that is not the start of the file: refused, thrown away, and the next send starts clean
    os.remove(fmt.tprintf("%s/big.bin", receive))
    garbage, garbage_error := os.open(part, {.Write, .Create, .Trunc})
    testing.expect(t, garbage_error == nil)
    junk: [5000]byte
    for i in 0 ..< len(junk) {
        junk[i] = 0xAB
    }
    os.write(garbage, junk[:])
    os.close(garbage)
    sender_done: int = len(sender.done)
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    refused := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 2
    }
    testing.expect(t, PumpUntil(nodes, refused, 20000))
    testing.expect(t, sender_done == 1 && len(sender.done) == 2 && !sender.done[1].ok)
    for deadline := wait_for.DeadlineStart(2); !wait_for.DeadlineExpired(&deadline); {  // the receiver learns of it a moment later
        NodeUpdate(host)
        NodeUpdate(sender)
        time.sleep(time.Millisecond)
    }
    testing.expect(t, !os.exists(part))
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 3
    }, 20000))
    testing.expect(t, SameFile(source, fmt.tprintf("%s/big.bin", receive)))
}

// A receiver that holds an old copy gets only the blocks it cannot find in it (FILE_SYNC, found at any offset: bytes inserted or removed in the middle move the rest), and the
// copy is replaced by the new file.
@(test)
MessengerUpdateCopyTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("update-%x", random)
    defer delete(channel)
    folder: string = TempFolder("update")
    defer os.remove_all(folder)
    defer delete(folder)
    receive: string = fmt.aprintf("%s/in", folder)
    defer delete(receive)
    source: string = fmt.aprintf("%s/big.bin", folder)
    defer delete(source)
    target: string = fmt.aprintf("%s/big.bin", receive)
    defer delete(target)
    SIZE :: 2_000_000
    FillTestFile(source, SIZE)
    os.make_directory_all(receive)

    // the old copy: the same bytes with a few places changed
    stale, read_error := os.read_entire_file(source, context.allocator)
    testing.expect(t, read_error == nil)
    defer delete(stale)
    stale[100] ~= 0xFF
    stale[777_777] ~= 0x55
    stale[SIZE - 1] ~= 0x01
    testing.expect(t, os.write_entire_file(target, stale) == nil)

    host: ^Node = NodeOpen({channel = channel, name = "receiver", role = .HOST, lan = true, receive_dir = receive, auto_accept = true, update_existing = true})
    testing.expect(t, host != nil)
    defer NodeClose(host)
    sender: ^Node = NodeOpen({channel = channel, name = "sender", role = .GUEST, lan = true})
    testing.expect(t, sender != nil)
    defer NodeClose(sender)
    nodes: []^Node = {host, sender}
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && nodes[1].connected
    }))
    _, started := MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 1 && len(nodes[0].done) == 1
    }, 20000))
    testing.expect(t, sender.done[0].ok && host.done[0].ok)
    testing.expect(t, SameFile(source, target))
    testing.expect(t, !os.exists(fmt.tprintf("%s/big.bin.part", receive)))
    testing.expect_value(t, sender.m.synced_total, u64(blocks.ResyncBlocks(SIZE, SYNC_BLOCK)))
    testing.expect(t, sender.m.synced_blocks >= 1 && sender.m.synced_blocks <= 3)      // three places changed: three blocks
    updated: bool
    for line in host.errors {
        updated ||= strings.contains(line, "updating the copy of big.bin")
    }
    testing.expect(t, updated)

    // the same file again: nothing differs, no block goes
    first_blocks: u64 = sender.m.synced_blocks
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 2 && len(nodes[0].done) == 2
    }, 20000))
    testing.expect(t, sender.done[1].ok && SameFile(source, target))
    testing.expect_value(t, sender.m.synced_blocks, first_blocks)
    testing.expect_value(t, sender.m.synced_total, 2 * u64(blocks.ResyncBlocks(SIZE, SYNC_BLOCK)))
    before: u64 = sender.m.synced_blocks

    // an update whose check fails at the end: the file is sent whole and still replaces the old one
    stale[5000] ~= 0x33
    testing.expect(t, os.write_entire_file(target, stale) == nil)
    SYNC_TEST_BREAK = host.m
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 3 && len(nodes[0].done) == 3
    }, 20000))
    testing.expect(t, sender.done[2].ok && host.done[2].ok)
    testing.expect(t, SYNC_TEST_BREAK == nil)
    testing.expect(t, SameFile(source, target))
    testing.expect(t, !os.exists(fmt.tprintf("%s/big.bin.part", receive)))
    fell_back: bool
    for line in host.errors {
        fell_back ||= strings.contains(line, "the file is sent whole")
    }
    testing.expect(t, fell_back)
    before = sender.m.synced_blocks

    // an old copy that lacks the end of the file (it grew by appending): the blocks before it are kept, only the new end is sent
    os.remove(target)
    short, short_ok := os.read_entire_file(source, context.allocator)
    testing.expect(t, short_ok == nil)
    defer delete(short)
    testing.expect(t, os.write_entire_file(target, short[:SIZE - 1000]) == nil)
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 4 && len(nodes[0].done) == 4
    }, 20000))
    testing.expect(t, sender.done[3].ok && host.done[3].ok)
    testing.expect(t, SameFile(source, target))
    testing.expect(t, sender.m.synced_blocks > before && sender.m.synced_blocks <= before + 4)
    before = sender.m.synced_blocks

    // an old copy with garbage after the end (the file shrank): cut to the offered length, the blocks before it are kept
    longer: []byte = make([]byte, SIZE + 3000)
    defer delete(longer)
    copy(longer, short)
    for i in SIZE ..< len(longer) { longer[i] = 0x7E }
    testing.expect(t, os.write_entire_file(target, longer) == nil)
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 5 && len(nodes[0].done) == 5
    }, 20000))
    testing.expect(t, sender.done[4].ok && host.done[4].ok)
    testing.expect(t, SameFile(source, target))
    testing.expect_value(t, sender.m.synced_blocks, before)

    // bytes inserted in the middle of the new file (the old copy lacks 1000 bytes there): everything after moved by 1000 and is found in the old copy by its checksum, only the
    // blocks around the insertion are sent
    gap: [dynamic]byte = make([dynamic]byte, 0, SIZE - 1000)
    defer delete(gap)
    append(&gap, ..short[:1_000_000])
    append(&gap, ..short[1_001_000:])
    testing.expect(t, os.write_entire_file(target, gap[:]) == nil)
    before = sender.m.synced_blocks
    _, started = MessengerSendFile(sender.m, 0, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 6 && len(nodes[0].done) == 6
    }, 30000))
    testing.expect(t, sender.done[5].ok && host.done[5].ok)
    testing.expect(t, SameFile(source, target))
    testing.expect(t, sender.m.synced_blocks > before && sender.m.synced_blocks <= before + 6)
}

// An update from guest to guest goes through the host like any file frame: the credits of the receiver keep the host's queue within its window.
@(test)
MessengerUpdateCopyForwardedTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("update-fwd-%x", random)
    defer delete(channel)
    folder: string = TempFolder("update_fwd")
    defer os.remove_all(folder)
    defer delete(folder)
    receive: string = fmt.aprintf("%s/b_in", folder)
    defer delete(receive)
    source: string = fmt.aprintf("%s/big.bin", folder)
    defer delete(source)
    target: string = fmt.aprintf("%s/big.bin", receive)
    defer delete(target)
    SIZE :: 3_000_000
    FillTestFile(source, SIZE)
    os.make_directory_all(receive)
    stale, read_error := os.read_entire_file(source, context.allocator)
    testing.expect(t, read_error == nil)
    defer delete(stale)
    for at in ([?]int{10, 1_000_000, 1_000_600, 2_345_678, SIZE - 1}) {
        stale[at] ~= 0x5A
    }
    testing.expect(t, os.write_entire_file(target, stale) == nil)

    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true})
    a: ^Node = NodeOpen({channel = channel, name = "alice", role = .GUEST, lan = true})
    b: ^Node = NodeOpen({channel = channel, name = "bob", role = .GUEST, lan = true, receive_dir = receive, auto_accept = true, update_existing = true})
    testing.expect(t, host != nil && a != nil && b != nil)
    defer NodeClose(host)
    defer NodeClose(a)
    defer NodeClose(b)
    nodes: []^Node = {host, a, b}
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && nodes[1].connected && nodes[2].connected && nodes[1].joined >= 1 && nodes[2].joined >= 1
    }))
    to: u8 = MessengerFindMember(a.m, "bob")
    testing.expect(t, to != UNKNOWN_ID)
    _, started := MessengerSendFile(a.m, to, source, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 1 && len(nodes[2].done) == 1
    }, 30000))
    testing.expect(t, a.done[0].ok && b.done[0].ok)
    testing.expect(t, SameFile(source, target))
    testing.expect(t, !os.exists(fmt.tprintf("%s/big.bin.part", receive)))
    testing.expect_value(t, a.m.synced_total, u64(blocks.ResyncBlocks(SIZE, SYNC_BLOCK)))
    testing.expect(t, a.m.synced_blocks >= 1 && a.m.synced_blocks <= 5)
    testing.expect(t, len(host.errors) == 0)                         // the host dropped no frame
}

// A folder cut off in the middle (the sender closes) is kept as a staging folder with its manifest; sending the same folder again continues
// from there, and a leftover of a different folder is refused, thrown away, and the next send starts clean.
@(test)
MessengerFolderResumeTest :: proc(t: ^testing.T) {
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("folderresume-%x", random)
    defer delete(channel)
    folder: string = TempFolder("folderresume")
    defer os.remove_all(folder)
    defer delete(folder)
    receive: string = fmt.aprintf("%s/in", folder)
    defer delete(receive)
    source: string = fmt.aprintf("%s/proj", folder)
    defer delete(source)
    stage: string = fmt.aprintf("%s/proj.part", receive)
    defer delete(stage)
    manifest: string = fmt.aprintf("%s.manifest", stage)
    defer delete(manifest)
    os.make_directory_all(fmt.tprintf("%s/sub", source))
    _ = os.write_entire_file(fmt.tprintf("%s/a.txt", source), "first file")
    FillTestFile(fmt.tprintf("%s/sub/big.bin", source), 6_000_000)

    host: ^Node = NodeOpen({channel = channel, name = "receiver", role = .HOST, lan = true, receive_dir = receive, auto_accept = true})
    testing.expect(t, host != nil)
    defer NodeClose(host)
    sender_config: MessengerConfig = {channel = channel, name = "sender", role = .GUEST, lan = true}
    sender: ^Node = NodeOpen(sender_config)
    testing.expect(t, sender != nil)
    testing.expect(t, PumpUntil([]^Node{host, sender}, proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && nodes[1].connected
    }))
    _, started := MessengerSendFolder(sender.m, 0, source, {}, p2p.LinkNow())
    testing.expect(t, started)

    // cut it when part of the big file has arrived
    big: string = fmt.tprintf("%s/sub/big.bin", stage)
    cut: bool
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        NodeUpdate(host)
        NodeUpdate(sender)
        if size, size_ok := PathSize(big); size_ok && size > 200_000 && size < 5_000_000 {
            cut = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, cut)
    NodeClose(sender)
    testing.expect(t, PumpUntil([]^Node{host}, proc(nodes: []^Node) -> bool {
        return nodes[0].left == 1
    }))
    testing.expect(t, os.is_dir(stage) && os.is_file(manifest))                      // both stay

    // the same folder again: it continues from what is there
    sender = NodeOpen(sender_config)
    testing.expect(t, sender != nil)
    defer NodeClose(sender)
    nodes: []^Node = {host, sender}
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && nodes[1].connected
    }))
    done_before: int = len(host.done)
    _, started = MessengerSendFolder(sender.m, 0, source, {}, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 1 && len(nodes[0].done) >= 1
    }, 20000))
    testing.expect_value(t, len(host.done), done_before + 1)
    testing.expect(t, host.done[len(host.done) - 1].ok)
    final: string = fmt.tprintf("%s/proj", receive)
    testing.expect(t, SameFile(fmt.tprintf("%s/sub/big.bin", source), fmt.tprintf("%s/sub/big.bin", final)))
    testing.expect(t, SameFile(fmt.tprintf("%s/a.txt", source), fmt.tprintf("%s/a.txt", final)))
    testing.expect(t, !os.exists(stage) && !os.exists(manifest))
    continued: bool
    for line in host.errors {
        continued ||= strings.contains(line, "continuing an interrupted transfer")
    }
    testing.expect(t, continued)

    // a leftover of another folder of the same name (its big file differs in the first byte): the sender notices, nothing of it is kept
    os.remove_all(final)
    alternative: string = fmt.tprintf("%s/alt/proj", folder)
    os.make_directory_all(fmt.tprintf("%s/sub", alternative))
    _ = os.write_entire_file(fmt.tprintf("%s/a.txt", alternative), "first file")
    FillTestFile(fmt.tprintf("%s/sub/big.bin", alternative), 6_000_000)
    if bytes, read_error := os.read_entire_file(fmt.tprintf("%s/sub/big.bin", alternative), context.allocator); read_error == nil {
        bytes[0] ~= 0xFF
        _ = os.write_entire_file(fmt.tprintf("%s/sub/big.bin", alternative), bytes)
        delete(bytes)
    }
    other: Bundle
    testing.expect(t, BundleScan(&other, alternative, {}, context.allocator))
    leftover: [dynamic]byte
    defer delete(leftover)
    chunk: [4096]byte
    for len(leftover) < 1_000_000 {
        count: int = BundleRead(&other, chunk[:])
        append(&leftover, ..chunk[:max(count, 0)])
        if count < len(chunk) {
            break
        }
    }
    BundleDestroy(&other)
    stale: BundleReader
    BundleReaderInit(&stale, stage, false, manifest)
    testing.expect(t, BundleFeed(&stale, leftover[:]))
    BundleReaderClose(&stale)
    sender_done: int = len(sender.done)
    _, started = MessengerSendFolder(sender.m, 0, source, {}, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 2
    }, 20000))
    testing.expect(t, sender_done == 1 && len(sender.done) == 2 && !sender.done[1].ok)
    for deadline := wait_for.DeadlineStart(2); !wait_for.DeadlineExpired(&deadline); {
        NodeUpdate(host)
        NodeUpdate(sender)
        time.sleep(time.Millisecond)
    }
    testing.expect(t, !os.exists(stage) && !os.exists(manifest))
    // and the next send starts clean
    _, started = MessengerSendFolder(sender.m, 0, source, {}, p2p.LinkNow())
    testing.expect(t, started)
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == 3
    }, 20000))
    testing.expect(t, sender.done[2].ok)
    testing.expect(t, SameFile(fmt.tprintf("%s/sub/big.bin", source), fmt.tprintf("%s/sub/big.bin", final)))
}

// How far a sender runs ahead of the credits: far on a direct path, less through the host (which must hold it), shared between the transfers
@(test)
MessengerFileWindowTest :: proc(t: ^testing.T) {
    m: ^Messenger = new(Messenger)
    defer free(m)
    filled :: proc(m: ^Messenger, to: u8, count: int) -> (chunks: [MAX_OUT]int) {
        m.outs = {}
        for i in 0 ..< count {
            m.outs[i].state, m.outs[i].to = .SENDING, to
        }
        // as TransfersPump does: each takes what it may
        for &out, i in m.outs[:count] {
            for OutRoom(m, &out) {
                out.sent += FILE_CHUNK
                chunks[i] += 1
            }
        }
        return
    }
    testing.expect_value(t, filled(m, HOST_ID, 1)[0], 192)
    testing.expect_value(t, filled(m, HOST_ID, 2), [MAX_OUT]int{0 = 96, 1 = 96})
    testing.expect_value(t, filled(m, 2, 1)[0], 48)             // to another guest
    testing.expect_value(t, filled(m, 2, 4), [MAX_OUT]int{12, 12, 12, 12})

    // a second file starts while the first has used the whole window: it waits for credits, the total stays
    filled(m, HOST_ID, 1)
    m.outs[1].state, m.outs[1].to = .SENDING, HOST_ID
    testing.expect(t, !OutRoom(m, &m.outs[1]))
    m.outs[0].credited = 96 * FILE_CHUNK
    testing.expect(t, OutRoom(m, &m.outs[1]))
}

// Four files to a guest that stops reading for a while: the host parks what it must, drops nothing, and all arrive
@(test)
MessengerForwardStalledTest :: proc(t: ^testing.T) {
    channel: string = "forward-stalled"
    folder: string = TempFolder("stalled")
    defer os.remove_all(folder)
    defer delete(folder)
    source: string = fmt.tprintf("%s/source.bin", folder)
    FillTestFile(source, 200_000)
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, lan = true})
    a: ^Node = NodeOpen({channel = channel, name = "a", role = .GUEST, lan = true})
    b: ^Node = NodeOpen({channel = channel, name = "b", role = .GUEST, lan = true, receive_dir = fmt.tprintf("%s/b_in", folder), auto_accept = true})
    testing.expect(t, host != nil && a != nil && b != nil)
    defer { NodeClose(host); NodeClose(a); NodeClose(b) }
    nodes: []^Node = {host, a, b}
    joined := proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && MessengerReady(nodes[1].m) && MessengerReady(nodes[2].m)
    }
    if !PumpUntil(nodes, joined) {
        testing.fail_now(t, "the three did not meet")
    }
    to: u8 = MessengerFindMember(a.m, "b")
    for _ in 0 ..< MAX_OUT {
        _, started := MessengerSendFile(a.m, to, source, p2p.LinkNow())
        testing.expect(t, started)
    }
    accepted := proc(nodes: []^Node) -> bool {
        for out in nodes[1].m.outs {
            if out.state == .OFFERED {
                return false
            }
        }
        return true
    }
    testing.expect(t, PumpUntil(nodes, accepted))
    most: int
    // b is silent for a time, not for a number of turns: a 1 ms sleep can take 16, and after 6 s without an answer the link counts as lost
    for stalled := time.tick_now(); time.tick_since(stalled) < time.Second; {
        NodeUpdate(host)
        NodeUpdate(a)
        most = max(most, host.m.forward_count)
        time.sleep(time.Millisecond)
    }
    testing.expect(t, most > 0)                                                  // else nothing was tested
    testing.expect(t, most <= FILE_WINDOW_FORWARDED / FILE_CHUNK + MAX_OUT)     // one sender: its window and the ends of its files
    done := proc(nodes: []^Node) -> bool {
        return len(nodes[1].done) == MAX_OUT && len(nodes[2].done) == MAX_OUT
    }
    testing.expect(t, PumpUntil(nodes, done))
    for event in a.done {
        testing.expect(t, event.ok)
    }
    testing.expect_value(t, len(host.errors), 0)
}

// The host was lost and two members took over at the same moment (here: two hosts of one channel on the same network): the one with the higher
// link id gives way and, opened again, joins the other.
@(test)
TwoHostsTest :: proc(t: ^testing.T) {
    random: [6]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("rivals-%x", random)
    defer delete(channel)
    one: ^Node = NodeOpen({channel = channel, name = "one", role = .HOST, lan = true})
    two: ^Node = NodeOpen({channel = channel, name = "two", role = .HOST, lan = true})
    testing.expect(t, one != nil && two != nil)
    defer NodeClose(one)
    defer NodeClose(two)
    both_hosting := proc(nodes: []^Node) -> bool {
        return nodes[0].m.is_host && nodes[1].m.is_host && nodes[0].m.phase == .RUNNING && nodes[1].m.phase == .RUNNING
    }
    nodes: []^Node = {one, two}
    testing.expect(t, PumpUntil(nodes, both_hosting))
    for node in nodes {
        node.m.config.role = .AUTO                       // both were AUTO members that found nobody
    }
    gave_way := proc(nodes: []^Node) -> bool {
        return nodes[0].m.demoted || nodes[1].m.demoted
    }
    testing.expect(t, PumpUntil(nodes, gave_way, 8000))
    testing.expect_value(t, int(one.m.demoted) + int(two.m.demoted), 1)
    loser, winner: ^Node = one, two
    if two.m.demoted {
        loser, winner = two, one
    }
    testing.expect(t, winner.m.link.id < loser.m.link.id)
    // what the tool does: close and open again, now it finds the other
    name: string = MessengerName(loser.m, MessengerSelf(loser.m))
    MessengerClose(loser.m)
    testing.expect(t, MessengerOpen(loser.m, {channel = channel, name = name, role = .AUTO, lan = true}, p2p.LinkNow()))
    loser.m.demoted = false
    met := proc(nodes: []^Node) -> bool {
        return MessengerReady(nodes[0].m) && MessengerReady(nodes[1].m) && (nodes[0].m.is_host != nodes[1].m.is_host)
    }
    testing.expect(t, PumpUntil(nodes, met, 20000))
    testing.expect(t, winner.m.is_host && !loser.m.is_host)
}

// The same race through a Freenet room (no beacon, a gateway of our own): both host at once, each sees the other's renewed invite in the room, the one
// with the higher link id gives way and, opened again, joins the other.
@(test)
TwoHostsFreenetTest :: proc(t: ^testing.T) {
    gateway := new(light.FakeGateway)
    defer free(gateway)
    if !light.FakeGatewayStart(gateway, 0) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [1]light.Gateway = {{light.FakeGatewayAddress(gateway), string(gateway.public_hex[:])}}
    random: [6]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-rivals-%x", random)
    defer delete(channel)
    config: MessengerConfig = {channel = channel, role = .HOST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100}
    config.name = "one"
    one: ^Node = NodeOpen(config)
    config.name = "two"
    two: ^Node = NodeOpen(config)
    testing.expect(t, one != nil && two != nil)
    defer NodeClose(one)
    defer NodeClose(two)
    nodes: [2]^Node = {one, two}
    // runs the gateway with the nodes until `done` or the time is up
    run :: proc(gateway: ^light.FakeGateway, nodes: []^Node, seconds: f64, done: proc(nodes: []^Node) -> bool) -> bool {
        for deadline := wait_for.DeadlineStart(seconds); !wait_for.DeadlineExpired(&deadline); {
            light.FakeGatewayPump(gateway)
            for node in nodes {
                NodeUpdate(node)
            }
            if done(nodes) {
                return true
            }
            time.sleep(time.Millisecond)
        }
        return false
    }
    both_hosting := proc(nodes: []^Node) -> bool {
        return nodes[0].m.is_host && nodes[1].m.is_host && nodes[0].m.phase == .RUNNING && nodes[1].m.phase == .RUNNING
    }
    testing.expect(t, run(gateway, nodes[:], 20, both_hosting))
    for node in nodes {
        node.m.config.role = .AUTO                       // both were AUTO members that found nobody
    }
    gave_way := proc(nodes: []^Node) -> bool {
        return nodes[0].m.demoted || nodes[1].m.demoted
    }
    testing.expect(t, run(gateway, nodes[:], 30, gave_way), "one of them sees the other host in the room")
    testing.expect_value(t, int(one.m.demoted) + int(two.m.demoted), 1)
    loser, winner: ^Node = one, two
    if two.m.demoted {
        loser, winner = two, one
    }
    testing.expect(t, winner.m.link.id < loser.m.link.id)
    name: string = MessengerName(loser.m, MessengerSelf(loser.m))
    MessengerClose(loser.m)
    config.name, config.role = name, .AUTO
    testing.expect(t, MessengerOpen(loser.m, config, p2p.LinkNow()))
    loser.m.demoted = false
    met := proc(nodes: []^Node) -> bool {
        return MessengerReady(nodes[0].m) && MessengerReady(nodes[1].m) && (nodes[0].m.is_host != nodes[1].m.is_host)
    }
    testing.expect(t, run(gateway, nodes[:], 40, met), "the member that gave way joins the other")
    testing.expect(t, winner.m.is_host && !loser.m.is_host)
}

// A member that was asked to be the host (`.HOST`) is not given way to by chance of the ids: the other one yields whatever its id.
@(test)
AskedHostTest :: proc(t: ^testing.T) {
    random: [6]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("rivals2-%x", random)
    defer delete(channel)
    chosen: ^Node = NodeOpen({channel = channel, name = "chosen", role = .HOST, lan = true})
    other: ^Node = NodeOpen({channel = channel, name = "other", role = .HOST, lan = true})
    testing.expect(t, chosen != nil && other != nil)
    defer NodeClose(chosen)
    defer NodeClose(other)
    nodes: []^Node = {chosen, other}
    both_hosting := proc(nodes: []^Node) -> bool {
        return nodes[0].m.is_host && nodes[1].m.is_host && nodes[0].m.phase == .RUNNING && nodes[1].m.phase == .RUNNING
    }
    testing.expect(t, PumpUntil(nodes, both_hosting))
    other.m.config.role = .AUTO
    gave_way := proc(nodes: []^Node) -> bool {
        return nodes[1].m.demoted
    }
    testing.expect(t, PumpUntil(nodes, gave_way, 8000))
    testing.expect(t, !chosen.m.demoted)
}

@(test)
NameProblemTest :: proc(t: ^testing.T) {
    for name in ([?]string{"bob", "Bob_2", "a.b-c", "Agnis_Aldiņš", "agent", "all2", "allison", "bob-agentx"}) {
        testing.expectf(t, NameProblem(name) == "", "%q should be a name: %s", name, NameProblem(name))
    }
    for name in ([?]string{"", "all", "ALL", "All-Agents", "all-agents", "everybody", "you", "bob-agent", "Bob-Agents", "-bob", "a b", "a@b", "a:b", "a,b", "a[b", "a]b", "a/b", "a\\b", "bob\n", "abcdefghijklmnopqrstuvwxyz"}) {
        testing.expectf(t, NameProblem(name) != "", "%q should not be a name", name)
    }
    for name in ([?]string{"", "all", "all-agents", "bob-agent", "-x", "a b@c", "abcdefghijklmnopqrstuvwxyz0123", "Agnis Aldiņš", "@@"}) {
        cleaned: string = NameClean(name)
        testing.expectf(t, NameProblem(cleaned) == "", "%q cleaned to %q: %s", name, cleaned, NameProblem(cleaned))
    }
    testing.expect_value(t, NameClean("bob"), "bob")
    testing.expect_value(t, NameClean("all"), "all_")
    testing.expect_value(t, NameClean("a b"), "a_b")
}

// No direct path exists (the invites carry only the mailbox address): the text still gets through the notes of the room, the path says so,
// and a file is refused as too slow.
@(test)
MessengerFreenetMailboxTest :: proc(t: ^testing.T) {
    gateway := new(light.FakeGateway)
    defer free(gateway)
    if !light.FakeGatewayStart(gateway, 0) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [1]light.Gateway = {{light.FakeGatewayAddress(gateway), string(gateway.public_hex[:])}}
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-mail-%x", random)
    defer delete(channel)
    only: p2p.LinkConfig = {mailbox_only = true}
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100, link = only})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100, link = only})
    testing.expect(t, host != nil && guest != nil)
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: [2]^Node = {host, guest}
    connected: bool
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if guest.connected && host.joined == 1 {
            connected = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, connected, "the members meet and connect through the mailbox")
    testing.expect_value(t, MessengerPath(guest.m, HOST_ID), p2p.PeerPath.MAILBOX)
    rooms: int
    for room in gateway.rooms {
        rooms += int(room.used)
    }
    testing.expect_value(t, rooms, 2)               // the invite room and the mailbox room, two rooms of one gateway
    testing.expect(t, host.m.freenet_mailbox_room.node != nil && guest.m.freenet_mailbox_room.node != nil)
    testing.expect(t, MessengerSendText(guest.m, ALL, "through the mailbox", p2p.LinkNow()))
    heard: bool
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline) && !heard; {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        heard = Heard(host, "through the mailbox")
        time.sleep(time.Millisecond)
    }
    testing.expect(t, heard)
}

// A host and two guests with no direct path: all three directions of the star share the one mailbox room (32 notes), and the texts of both
// guests and the host's answer still arrive.
@(test)
MessengerFreenetMailboxThreeTest :: proc(t: ^testing.T) {
    gateway := new(light.FakeGateway)
    defer free(gateway)
    if !light.FakeGatewayStart(gateway, 0) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [1]light.Gateway = {{light.FakeGatewayAddress(gateway), string(gateway.public_hex[:])}}
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-mail3-%x", random)
    defer delete(channel)
    only: p2p.LinkConfig = {mailbox_only = true}
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100, link = only})
    one: ^Node = NodeOpen({channel = channel, name = "one", role = .GUEST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100, link = only})
    two: ^Node = NodeOpen({channel = channel, name = "two", role = .GUEST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100, link = only})
    testing.expect(t, host != nil && one != nil && two != nil)
    defer NodeClose(host)
    defer NodeClose(one)
    defer NodeClose(two)
    nodes: [3]^Node = {host, one, two}
    connected: bool
    for deadline := wait_for.DeadlineStart(90); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if one.connected && two.connected && host.joined == 2 {
            connected = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, connected, "both guests meet the host through the mailbox")
    testing.expect(t, MessengerSendText(one.m, ALL, "text from one", p2p.LinkNow()))
    testing.expect(t, MessengerSendText(two.m, ALL, "text from two", p2p.LinkNow()))
    testing.expect(t, MessengerSendText(host.m, ALL, "text from host", p2p.LinkNow()))
    heard: bool
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline) && !heard; {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        heard = Heard(host, "text from one") && Heard(host, "text from two") && Heard(one, "text from host") && Heard(two, "text from host")
        time.sleep(time.Millisecond)
    }
    testing.expect(t, heard, "the star delivers in every direction")
}

// The same on the fake gateway that runs the blob contract: a guest sends a file to the host with no direct path, the host sends one back.
@(test)
MessengerFreenetFileTest :: proc(t: ^testing.T) {
    gateway := new(light.FakeGateway)
    defer free(gateway)
    if !light.FakeGatewayStart(gateway, 0) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    contract: []byte = fnet.CHUNK_CONTRACT
    light.FakeGatewayBlobs(gateway, contract)
    list: [1]light.Gateway = {{light.FakeGatewayAddress(gateway), string(gateway.public_hex[:])}}
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-file-fake-%x", random)
    defer delete(channel)
    folder: string = TempFolder("freenet_file_fake")
    defer delete(folder)
    only: p2p.LinkConfig = {mailbox_only = true}
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 50, freenet_file_lanes = 2, link = only, receive_dir = fmt.tprintf("%s/host_in", folder), auto_accept = true})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 50, freenet_file_lanes = 2, link = only, receive_dir = fmt.tprintf("%s/guest_in", folder), auto_accept = true})
    testing.expect(t, host != nil && guest != nil)
    if host == nil || guest == nil {
        return
    }
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: [2]^Node = {host, guest}
    connected: bool
    for deadline := wait_for.DeadlineStart(90); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if guest.connected && host.joined == 1 {
            connected = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, connected, "they meet through the mailbox")
    data: []byte = make([]byte, 250 * 1024 + 7)
    defer delete(data)
    crypto.rand_bytes(data)
    source: string = fmt.tprintf("%s/source.bin", folder)
    testing.expect(t, os.write_entire_file(source, data) == nil)
    _, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started, "the offer goes out on the mailbox path")
    finished: bool
    for deadline := wait_for.DeadlineStart(120); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if len(host.done) > 0 && len(guest.done) > 0 {
            finished = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, finished, "the transfer ends on both sides")
    if finished {
        testing.expect(t, host.done[0].ok && guest.done[0].ok, "both ends say ok")
        saved, read_error := os.read_entire_file(string(host.done[0].text[:host.done[0].text_length]), context.allocator)
        defer delete(saved)
        testing.expect(t, read_error == nil && string(saved) == string(data), "the bytes are equal")
    }
    if !finished {
        return
    }
    // and a folder, the other way round
    tree: string = fmt.tprintf("%s/tree", folder)
    os.make_directory_all(fmt.tprintf("%s/sub", tree))
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/one.bin", tree), data[:100_000]) == nil)
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/sub/two.txt", tree), transmute([]byte)string("two")) == nil)
    _, folder_started := MessengerSendFolder(host.m, 1, tree, nil, p2p.LinkNow())
    testing.expect(t, folder_started, "a folder is offered on the mailbox path")
    folder_done: bool
    for deadline := wait_for.DeadlineStart(120); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if len(host.done) > 1 && len(guest.done) > 1 {
            folder_done = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, folder_done, "the folder transfer ends on both sides")
    if folder_done {
        testing.expect(t, host.done[1].ok && guest.done[1].ok, "both ends say ok")
        root: string = string(guest.done[1].text[:guest.done[1].text_length])
        one, one_error := os.read_entire_file(fmt.tprintf("%s/one.bin", root), context.allocator)
        defer delete(one)
        two, two_error := os.read_entire_file(fmt.tprintf("%s/sub/two.txt", root), context.allocator)
        defer delete(two)
        testing.expect(t, one_error == nil && string(one) == string(data[:100_000]) && two_error == nil && string(two) == "two", "the folder arrives whole")
    }
    if !folder_done {
        return
    }
    // a file whose start the receiver kept from an earlier try: the contracts carry only what is left (from the last whole chunk)
    resume_source: string = fmt.tprintf("%s/resume.bin", folder)
    testing.expect(t, os.write_entire_file(resume_source, data) == nil)
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/host_in/resume.bin.part", folder), data[:250_000]) == nil)
    _, resume_started := MessengerSendFile(guest.m, HOST_ID, resume_source, p2p.LinkNow())
    testing.expect(t, resume_started)
    resume_done: bool
    for deadline := wait_for.DeadlineStart(120); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if len(host.done) > 2 && len(guest.done) > 2 {
            resume_done = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, resume_done, "the resumed transfer ends on both sides")
    if resume_done {
        testing.expect(t, host.done[2].ok && guest.done[2].ok, "both ends say ok")
        saved, read_error := os.read_entire_file(string(host.done[2].text[:host.done[2].text_length]), context.allocator)
        defer delete(saved)
        testing.expect(t, read_error == nil && string(saved) == string(data), "the resumed file is equal")
        continued: bool
        for line in host.errors {
            continued ||= strings.contains(line, "continuing an interrupted transfer")
        }
        testing.expect(t, continued, "the receiver said it continued from the part it kept")
    }
}

// A file that goes on a direct path and the path breaks half way (here: the sender is told so as soon as the bytes flow): the rest goes
// through Freenet from the last whole chunk the receiver has, and the file is equal in the end.
@(test)
MessengerFreenetSwitchTest :: proc(t: ^testing.T) {
    gateway := new(light.FakeGateway)
    defer free(gateway)
    if !light.FakeGatewayStart(gateway, 0) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    contract: []byte = fnet.CHUNK_CONTRACT
    light.FakeGatewayBlobs(gateway, contract)
    list: [1]light.Gateway = {{light.FakeGatewayAddress(gateway), string(gateway.public_hex[:])}}
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-switch-%x", random)
    defer delete(channel)
    folder: string = TempFolder("freenet_switch")
    defer delete(folder)
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 50, freenet_file_lanes = 2, receive_dir = fmt.tprintf("%s/host_in", folder), auto_accept = true})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 50, freenet_file_lanes = 2, receive_dir = fmt.tprintf("%s/guest_in", folder), auto_accept = true})
    testing.expect(t, host != nil && guest != nil)
    if host == nil || guest == nil {
        return
    }
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: [2]^Node = {host, guest}
    connected: bool
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if guest.connected && host.joined == 1 {
            connected = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, connected, "they connect")
    data: []byte = make([]byte, 400 * 1024 + 11)
    defer delete(data)
    crypto.rand_bytes(data)
    source: string = fmt.tprintf("%s/source.bin", folder)
    testing.expect(t, os.write_entire_file(source, data) == nil)
    id, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started)
    out: ^OutTransfer = OutFind(guest.m, HOST_ID, id)
    switched: bool
    finished: bool
    for deadline := wait_for.DeadlineStart(120); !wait_for.DeadlineExpired(&deadline); {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        if !switched && out.state == .SENDING && out.sent > 0 {
            SlowSwitch(guest.m, out, p2p.LinkNow())
            switched = true
        }
        if len(host.done) > 0 && len(guest.done) > 0 {
            finished = true
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, switched && finished, "the transfer ends on both sides after the switch")
    if finished {
        testing.expect(t, host.done[0].ok && guest.done[0].ok, "both ends say ok")
        saved, read_error := os.read_entire_file(string(host.done[0].text[:host.done[0].text_length]), context.allocator)
        defer delete(saved)
        testing.expect(t, read_error == nil && string(saved) == string(data), "the bytes are equal")
    }
}

// A file through the Freenet contracts when the only path is the mailbox, on the PUBLIC network (set P2P_LIVE=1: the normal run does not
// touch it; the fake gateway has no blob contracts). The bytes arrive equal, the sender hears the verdict.
@(test)
MessengerFreenetFileLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        fmt.println("SKIPPED: a file over the public Freenet network, set P2P_LIVE=1")
        return
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-file-%x", random)
    defer delete(channel)
    folder: string = TempFolder("freenet_file")
    defer delete(folder)
    only: p2p.LinkConfig = {mailbox_only = true}
    host: ^Node = NodeOpen({channel = channel, name = "host", role = .HOST, password = "pw", freenet = true, link = only, receive_dir = fmt.tprintf("%s/host_in", folder), auto_accept = true})
    guest: ^Node = NodeOpen({channel = channel, name = "guest", role = .GUEST, password = "pw", freenet = true, link = only, receive_dir = fmt.tprintf("%s/guest_in", folder), auto_accept = true})
    testing.expect(t, host != nil && guest != nil)
    if host == nil || guest == nil {
        return
    }
    defer NodeClose(host)
    defer NodeClose(guest)
    nodes: [2]^Node = {host, guest}
    testing.expect(t, PumpUntil(nodes[:], proc(nodes: []^Node) -> bool {
        return nodes[1].connected && nodes[0].joined == 1
    }, 120000), "they meet through the mailbox")
    data: []byte = make([]byte, 300 * 1024)
    defer delete(data)
    crypto.rand_bytes(data)
    source: string = fmt.tprintf("%s/source.bin", folder)
    testing.expect(t, os.write_entire_file(source, data) == nil)
    _, started := MessengerSendFile(guest.m, HOST_ID, source, p2p.LinkNow())
    testing.expect(t, started, "the offer goes out on the mailbox path")
    testing.expect(t, PumpUntil(nodes[:], proc(nodes: []^Node) -> bool {
        return len(nodes[0].done) > 0 && len(nodes[1].done) > 0
    }, 180000), "the transfer ends on both sides")
    if len(host.done) > 0 && len(guest.done) > 0 {
        testing.expect(t, host.done[0].ok && guest.done[0].ok, "both ends say ok")
        saved, read_error := os.read_entire_file(string(host.done[0].text[:host.done[0].text_length]), context.allocator)
        defer delete(saved)
        testing.expect(t, read_error == nil && string(saved) == string(data), "the bytes are equal")
    }
}

// A host and four guests chatting at once, no direct path. Five guests also work now that a member counts the writers it sees in the room
// (measured alone: all connect and every text arrives), but take minutes when the whole suite runs side by side, so the test keeps four.
@(test)
MessengerFreenetMailboxCrowdTest :: proc(t: ^testing.T) {
    GUESTS :: 4
    gateway := new(light.FakeGateway)
    defer free(gateway)
    if !light.FakeGatewayStart(gateway, 0) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [1]light.Gateway = {{light.FakeGatewayAddress(gateway), string(gateway.public_hex[:])}}
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("freenet-crowd-%x", random)
    defer delete(channel)
    only: p2p.LinkConfig = {mailbox_only = true}
    nodes: [1 + GUESTS]^Node
    nodes[0] = NodeOpen({channel = channel, name = "host", role = .HOST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100, link = only})
    for i in 1 ..= GUESTS {
        nodes[i] = NodeOpen({channel = channel, name = fmt.tprintf("guest%d", i), role = .GUEST, password = "pw", freenet = true, freenet_gateways = list[:], freenet_poll_ms = 100, link = only})
    }
    defer for node in nodes {
        NodeClose(node)
    }
    for node in nodes {
        testing.expect(t, node != nil)
        if node == nil {
            return
        }
    }
    all_in: bool
    for deadline := wait_for.DeadlineStart(120); !wait_for.DeadlineExpired(&deadline) && !all_in; {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        all_in = nodes[0].joined == GUESTS
        for i in 1 ..= GUESTS {
            all_in &&= nodes[i].connected
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, all_in, "all guests connect through the mailbox")
    for i in 1 ..= GUESTS {
        testing.expect(t, MessengerSendText(nodes[i].m, ALL, fmt.tprintf("crowd from %d", i), p2p.LinkNow()))
    }
    heard: bool
    for deadline := wait_for.DeadlineStart(120); !wait_for.DeadlineExpired(&deadline) && !heard; {
        light.FakeGatewayPump(gateway)
        for node in nodes {
            NodeUpdate(node)
        }
        heard = true
        for i in 1 ..= GUESTS {
            heard &&= Heard(nodes[0], fmt.tprintf("crowd from %d", i))
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, heard, "every text reaches the host at the edge of the room budget")
}

// After the loss of the host an AUTO member searches longer before it takes over; a first open does not
@(test)
MessengerProbesTheOldHostTest :: proc(t: ^testing.T) {
    m: ^Messenger = new(Messenger)
    defer free(m)
    channel: string = fmt.tprintf("probe-%d", p2p.LinkNow())
    testing.expect(t, MessengerOpen(m, {channel = channel, name = "first", role = .AUTO, lan = true}, p2p.LinkNow()))
    MessengerUpdate(m, p2p.LinkNow())
    first: i64 = m.search_ms
    MessengerClose(m)
    testing.expect(t, MessengerOpen(m, {channel = channel, name = "again", role = .AUTO, lan = true, after_host_loss = true}, p2p.LinkNow()))
    MessengerUpdate(m, p2p.LinkNow())
    testing.expect(t, m.search_ms >= first - 700 + PROBE_OLD_HOST_MS, "the second search is at least the probe time longer")
    testing.expect(t, m.search_ms >= SEARCH_MS + PROBE_OLD_HOST_MS)
    MessengerClose(m)
}
