package mux

import "core:strings"
import "core:testing"

// `wait-for [-L|-S|-U] channel`, after `cmd-wait-for.c` of tmux: scripts wait for each other, `-S` wakes who waits, `-L`/`-U` are a lock of one name.
// Nothing blocks: the commands behind a waiting `wait-for` are kept with it and run by whoever runs the client, when `ServerWaitEnded` hands them back.
// Not here: `-F`/`-E` (events), `-l` and `-w`.

WAIT_CHANNELS_MAX :: 64
WAITERS_MAX :: 64

WaitChannel :: struct {
    name: string,                                        // "": the place is free
    woken: bool,                                         // signalled while nobody waited: the next to wait goes on at once
    locked: bool,
}

Waiter :: struct {
    channel: int,                                        // -1 once its time came, the channel may be gone then
    lock: bool,                                          // it waits for the lock, not for a signal
    slot: int,                                           // the client that waits
    shell: bool,                                         // a command typed in a shell: it is still to be answered
    rest: string,                                        // the commands behind the `wait-for`
    payload: []byte,                                     // a shell's: who asked (folder, environment), kept by the server
}

Waits :: struct {
    channels: [WAIT_CHANNELS_MAX]WaitChannel,
    list: [WAITERS_MAX]Waiter,                           // in the order they came
    count: int,
}

// A channel nobody waits on and that has nothing to remember is gone.
@(private)
WaitChannelTidy :: proc(sv: ^Server, channel: int) {
    wc: ^WaitChannel = &sv.waits.channels[channel]
    if wc.locked || wc.woken {
        return
    }
    for waiter in sv.waits.list[:sv.waits.count] {
        if waiter.channel == channel {
            return
        }
    }
    delete(wc.name, sv.allocator)
    wc^ = {}
}

@(private)
CmdWaitFor :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("LSU", args)
    if !ok {
        c.message = reason
        return false
    }
    if len(a.positional) != 1 {
        c.message = "wait-for: usage: wait-for [-L|-S|-U] channel"
        return false
    }
    sv: ^Server = c.session.server if c.session != nil else c.server
    if sv == nil {
        c.message = "no server"
        return false
    }
    name: string = a.positional[0]
    channel, free_place := -1, -1
    for wc, i in sv.waits.channels {
        if wc.name == name && name != "" {
            channel = i
        } else if wc.name == "" && free_place < 0 {
            free_place = i
        }
    }
    if a.present['U'] {
        if channel < 0 || !sv.waits.channels[channel].locked {
            c.message = strings.concatenate({"channel ", name, " not locked"}, context.temp_allocator)
            return false
        }
        for &waiter in sv.waits.list[:sv.waits.count] {
            if waiter.channel == channel && waiter.lock {
                waiter.channel = -1                      // the lock is its own now
                return true
            }
        }
        sv.waits.channels[channel].locked = false
        WaitChannelTidy(sv, channel)
        return true
    }
    signal, lock := a.present['S'], a.present['L'] && !a.present['S']
    // who can be made to wait: a client with a screen or a shell, not the configuration
    if !signal && !c.attached && !c.outside {
        c.message = "not able to lock" if lock else "not able to wait"
        return false
    }
    if channel < 0 {
        if name == "" || free_place < 0 {
            c.message = "wait-for: no channel name" if name == "" else "wait-for: too many channels"
            return false
        }
        channel = free_place
        sv.waits.channels[channel] = {name = strings.clone(name, sv.allocator)}
    }
    wc: ^WaitChannel = &sv.waits.channels[channel]
    if signal {
        woke: bool
        for &waiter in sv.waits.list[:sv.waits.count] {
            if waiter.channel == channel && !waiter.lock {
                waiter.channel, woke = -1, true
            }
        }
        // without a waiter the signal is kept, and a second one takes it back
        if !woke {
            wc.woken = !wc.woken
        }
        WaitChannelTidy(sv, channel)
        return true
    }
    if !lock && wc.woken {
        wc.woken = false
        WaitChannelTidy(sv, channel)
        return true
    }
    if lock && !wc.locked {
        wc.locked = true
        return true
    }
    if sv.waits.count == WAITERS_MAX {
        c.message = "wait-for: too many are waiting"
        WaitChannelTidy(sv, channel)
        return false
    }
    sv.waits.list[sv.waits.count] = {channel = channel, lock = lock, slot = c.slot, shell = c.outside}
    sv.waits.count += 1
    c.waiting = sv.waits.count                           // `CommandRunText` gives it what is left to do
    return true
}

// Puts the commands behind the running `wait-for` with its waiter (those of an outer command list after those of an inner one).
@(private)
WaitKeepRest :: proc(c: ^CommandContext, words: []string, commands: []CommandRange) {
    sv: ^Server = c.session.server if c.session != nil else c.server
    waiter: ^Waiter = &sv.waits.list[c.waiting - 1]
    rest: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_string(&rest, waiter.rest)
    for range in commands {
        if strings.builder_len(rest) > 0 {
            strings.write_string(&rest, " ; ")
        }
        for word, i in words[range.first:range.first + range.count] {
            if i > 0 {
                strings.write_byte(&rest, ' ')
            }
            strings.write_string(&rest, QuoteWord(word))
        }
    }
    delete(waiter.rest, sv.allocator)
    waiter.rest = strings.clone(strings.to_string(rest), sv.allocator)
}

@(private)
WaitRemove :: proc(sv: ^Server, at: int) {
    copy(sv.waits.list[at:], sv.waits.list[at + 1:sv.waits.count])
    sv.waits.count -= 1
    sv.waits.list[sv.waits.count] = {}
}

// The next waiter whose time came, which is the caller's now: run `rest`, then `WaiterDestroy`.
ServerWaitEnded :: proc(sv: ^Server) -> (waiter: Waiter, ok: bool) {
    for i in 0 ..< sv.waits.count {
        if sv.waits.list[i].channel < 0 {
            waiter = sv.waits.list[i]
            WaitRemove(sv, i)
            return waiter, true
        }
    }
    return
}

WaiterDestroy :: proc(sv: ^Server, waiter: ^Waiter) {
    delete(waiter.rest, sv.allocator)
    delete(waiter.payload, sv.allocator)
    waiter^ = {}
}

// A client that is gone waits for nothing.
ServerWaitsDrop :: proc(sv: ^Server, slot: int) {
    for i := sv.waits.count - 1; i >= 0; i -= 1 {
        if sv.waits.list[i].slot != slot {
            continue
        }
        waiter: Waiter = sv.waits.list[i]
        WaitRemove(sv, i)
        if waiter.channel >= 0 {
            WaitChannelTidy(sv, waiter.channel)
        }
        WaiterDestroy(sv, &waiter)
    }
}

@(private)
WaitsDestroy :: proc(sv: ^Server) {
    for &waiter in sv.waits.list[:sv.waits.count] {
        WaiterDestroy(sv, &waiter)
    }
    for &wc in sv.waits.channels {
        delete(wc.name, sv.allocator)
    }
    sv.waits = {}
}

// Signals, locks and what is left to do, after tmux 3.6.
@(test)
WaitForTest :: proc(t: ^testing.T) {
    sv: Server
    ServerInit(&sv, context.allocator)
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv, outside = true, slot = 3}
    Run :: proc(t: ^testing.T, c: ^CommandContext, line: string) {
        testing.expect(t, CommandRunText(c, line), c.message)
    }
    Ended :: proc(t: ^testing.T, sv: ^Server, rest: string) {
        waiter, ok := ServerWaitEnded(sv)
        testing.expect(t, ok)
        testing.expect_value(t, waiter.rest, rest)
        WaiterDestroy(sv, &waiter)
    }
    // a signal nobody waited for is kept for one, and a second takes it back
    Run(t, &c, "wait-for -S a ; wait-for a ; set -g @went yes")
    testing.expect_value(t, sv.waits.count, 0)
    Run(t, &c, "wait-for -S a ; wait-for -S a ; wait-for a ; set -g @went 'a b'")
    testing.expect_value(t, c.waiting, 1)
    testing.expect_value(t, OptionText(&sv.global, "@went"), "yes")
    _, early := ServerWaitEnded(&sv)
    testing.expect(t, !early)
    Run(t, &c, "wait-for -S a")
    testing.expect_value(t, c.waiting, 0)
    Ended(t, &sv, `set -g @went "a b"`)

    // the lock goes to who asked first
    Run(t, &c, "wait-for -L k")
    testing.expect_value(t, sv.waits.count, 0)
    Run(t, &c, "wait-for -L k ; set -g @n 1")
    Run(t, &c, "wait-for -L k ; set -g @n 2")
    Run(t, &c, "wait-for -S k")                          // a signal does not open a lock
    _, early = ServerWaitEnded(&sv)
    testing.expect(t, !early)
    Run(t, &c, "wait-for -U k")
    Ended(t, &sv, "set -g @n 1")
    Run(t, &c, "wait-for -U k")
    Ended(t, &sv, "set -g @n 2")
    Run(t, &c, "wait-for -U k")
    testing.expect(t, !CommandRunText(&c, "wait-for -U k"))
    testing.expect_value(t, c.message, "channel k not locked")

    // a client that left waits no more; the configuration cannot wait
    Run(t, &c, "wait-for b")
    ServerWaitsDrop(&sv, 3)
    testing.expect_value(t, sv.waits.count, 0)
    c.outside = false
    testing.expect(t, !CommandRunText(&c, "wait-for b"))
    testing.expect_value(t, c.message, "not able to wait")
}
