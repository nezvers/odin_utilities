package main

import "core:fmt"
import "core:strings"

import ai "../.."
import p2p "../../../peer_to_peer"

// `--pair host` makes a short code and prints it, `--pair CODE` types the code of the other side. Both run the key exchange through the public
// Freenet network (peer_to_peer PairRun); what comes out is a group name and a password made from the key, and the group is found over Freenet
// as with --freenet. A code works once: a wrong one ends the pairing for both sides.
PairStart :: proc(config: ^ai.MessengerConfig, text: string, words: int) {
    secret: p2p.PairSecret
    state: p2p.PairRoomState
    log :: proc(line: string) { Println(line) }
    if text == "host" {
        Println("pairing: looking for a free number in Freenet...")
        state = p2p.PairHost("amsg", &secret, log, proc(code: string) {
            Println("code:", code, "    (tell it to the other side, it works once)")
        }, 0, words)
    } else {
        code_buffer: [p2p.PAIR_CODE_MAX]byte
        code: string = p2p.PairCodeClean(code_buffer[:], text)
        if _, ok, bad := p2p.PairCodeParse(code); !ok {
            suggestion_buffer: [p2p.PAIR_CODE_MAX]byte
            if fixed, found := p2p.PairCodeSuggest(suggestion_buffer[:], code); found {
                fmt.eprintfln("%q is not a code. Did you mean %s ?", bad, fixed)
            } else {
                fmt.eprintfln("%q is not a code: a number, then two words of the list (7-acorn-nest)", code)
            }
            Exit(2)
        }
        parts, _, _ := p2p.PairCodeParse(code)
        Println("pairing: waiting for the other side through Freenet...")
        state = p2p.PairRun(parts, code, "amsg", &secret, log)
    }
    switch state {
    case .DONE:
        Println("pairing: done, the code was right")
        Println("check words:", p2p.PairSecretCheck(&secret), "  (read them to each other: they must be the same on both sides)")
        config.channel = strings.clone(fmt.tprintf("paired-%s", string(secret.room[:])))
        config.password = strings.clone(string(secret.password[:]))
        if secret.payload_length > 0 {
            // an invitation (`--invite` of a running member): the group of that member, sent sealed with the key
            if channel, password, ok := InvitePayloadParse(secret.payload[:secret.payload_length]); ok {
                config.channel = strings.clone(channel)
                config.password = strings.clone(password)
                Println("joining the group of the member who invited you")
            }
        }
        config.freenet = true
        return
    case .WRONG_CODE:
        fmt.eprintln("pairing: the other side did not know this code (or somebody is in between). It is used up: make a new one.")
    case .ROOM_FULL, .TAKEN:
        fmt.eprintln("pairing: that number is busy with other people. Try again.")
    case .BROKEN:
        fmt.eprintln("pairing: damaged notes in the room, or no Freenet.")
    case .IDLE, .WAITING_MESSAGE, .WAITING_SEALED:
        fmt.eprintln("pairing: nobody came within 5 minutes")
    }
    Exit(3)
}
