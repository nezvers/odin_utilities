package main

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

import p2p "../../../peer_to_peer"

// `--invite` (typed in a running amsg): somebody new joins THIS group by a short code, the way `--pair` starts one. A pairing runs on a
// thread of its own (it waits for the other person, minutes) and carries the name and password of the group to them sealed with the key;
// the screen is only written from the main loop, which looks at the job once a frame (InvitePoll).
InvitePhase :: enum i32 {
    NONE,
    LOOKING,                            // the thread looks for a free number
    SAID,                               // the code is ready to be shown
    ENDED,                              // the pairing is over: result and check words are ready
}

InviteJob :: struct {
    thread: ^thread.Thread,
    phase: InvitePhase,                 // written by the thread (atomic), read by the main loop
    code: [p2p.PAIR_CODE_MAX]byte,
    code_length: int,
    secret: p2p.PairSecret,
    result: p2p.PairRoomState,
    payload: [p2p.PAIR_PAYLOAD_MAX]byte,
    payload_length: int,
    shown: InvitePhase,                 // what the main loop has told the person already
}

invite_job: InviteJob

// The group in the form the newcomer reads: "channel\npassword".
InvitePayload :: proc(channel: string, password: string, out: []byte) -> int {
    text: string = fmt.tprintf("%s\n%s", channel, password)
    if len(text) > len(out) {
        return 0
    }
    copy(out, text)
    return len(text)
}

// The newcomer's side: the payload of a pairing as group and password; false when it is not one.
InvitePayloadParse :: proc(payload: []byte) -> (channel: string, password: string, ok: bool) {
    text: string = string(payload)
    at: int = strings.index_byte(text, '\n')
    if at <= 0 {
        return "", "", false
    }
    return text[:at], text[at + 1:], true
}

InviteStart :: proc(channel: string, password: string, on_freenet: bool) {
    if channel == "" {
        Info("--invite needs a group: join or make one first (--group, or start with --pair)")
        return
    }
    if !on_freenet {
        Info("--invite works for a group that is found over Freenet (start amsg with --freenet, a group made by --pair is)")
        return
    }
    if sync.atomic_load(&invite_job.phase) != .NONE {
        Info("an invitation is waiting already (its code was shown above)")
        return
    }
    invite_job = {}
    invite_job.payload_length = InvitePayload(channel, password, invite_job.payload[:])
    if invite_job.payload_length == 0 {
        Info("the name and the password of this group are too long to send in an invitation")
        return
    }
    sync.atomic_store(&invite_job.phase, InvitePhase.LOOKING)
    invite_job.thread = thread.create_and_start(InviteWork)
    Info("looking for a free number in Freenet, the code comes in a few seconds...")
}

@(private = "file")
InviteSaid :: proc(code: string) {
    invite_job.code_length = copy(invite_job.code[:], code)
    sync.atomic_store(&invite_job.phase, InvitePhase.SAID)
}

@(private = "file")
InviteWork :: proc() {
    invite_job.result = p2p.PairHost("amsg", &invite_job.secret, nil, InviteSaid, 0, 2, invite_job.payload[:invite_job.payload_length])
    sync.atomic_store(&invite_job.phase, InvitePhase.ENDED)
}

// Once a frame from the main loop: tells the person what the thread has reached.
InvitePoll :: proc() {
    phase: InvitePhase = sync.atomic_load(&invite_job.phase)
    if phase == .NONE || phase == invite_job.shown {
        return
    }
    if phase >= .SAID && invite_job.shown < .SAID {
        invite_job.shown = .SAID
        Info(fmt.tprintf("code for the new member: %s   (it works once; they start amsg with --pair %s)", string(invite_job.code[:invite_job.code_length]), string(invite_job.code[:invite_job.code_length])))
    }
    if phase == .ENDED {
        switch invite_job.result {
        case .DONE:
            Info(fmt.tprintf("invitation done. check words: %s   (read them to each other: they must be the same on both sides)", p2p.PairSecretCheck(&invite_job.secret)))
        case .WRONG_CODE:
            Info("the new member did not know the code (or somebody is in between). It is used up: --invite again")
        case .ROOM_FULL, .TAKEN:
            Info("that number is busy with other people: --invite again")
        case .BROKEN:
            Info("the invitation failed: damaged notes in the room, or no Freenet")
        case .IDLE, .WAITING_MESSAGE, .WAITING_SEALED:
            Info("nobody came within 5 minutes: --invite again")
        }
        thread.join(invite_job.thread)
        thread.destroy(invite_job.thread)
        sync.atomic_store(&invite_job.phase, InvitePhase.NONE)
        invite_job.shown = .NONE
    }
}

@(test)
InvitePayloadTest :: proc(t: ^testing.T) {
    buffer: [p2p.PAIR_PAYLOAD_MAX]byte
    length: int = InvitePayload("paired-0123456789abcdef0123456789abcdef", "pass word", buffer[:])
    testing.expect(t, length > 0)
    channel, password, ok := InvitePayloadParse(buffer[:length])
    testing.expect(t, ok)
    testing.expect_value(t, channel, "paired-0123456789abcdef0123456789abcdef")
    testing.expect_value(t, password, "pass word")
    _, _, empty_ok := InvitePayloadParse(transmute([]byte)string("no newline"))
    testing.expect(t, !empty_ok, "a payload without a group is not one")
    _, empty_password, group_ok := InvitePayloadParse(transmute([]byte)string("group\n"))
    testing.expect(t, group_ok && empty_password == "", "a group with no password")
    long: [p2p.PAIR_PAYLOAD_MAX]byte
    testing.expect_value(t, InvitePayload(string(long[:]), "x", buffer[:]), 0)
}
