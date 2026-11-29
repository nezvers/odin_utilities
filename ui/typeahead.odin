package ui

// Type-ahead: the letters typed in quick succession make a prefix, and the list that has the focus (dropdown, menu, list box, virtual list, table) moves to the entry that
// starts with it. One letter typed again and again cycles through the entries with that letter; a longer prefix stays on the focused entry while it still matches.
// The prefix is collected once per frame in UiBegin, the widgets only ask whether a text matches it.

TYPE_AHEAD_MAX :: 24                // letters kept: a longer prefix stops growing
TYPE_AHEAD_TIMEOUT :: 1.0           // seconds without a letter after which the next one starts a new prefix

// Add the letters typed in this frame to the prefix (lower case ASCII; other bytes as they are), or start a new prefix when the last letter was typed more than the timeout ago
@(private)
typeAheadUpdate :: proc(ctx: ^Context) {
    ctx.type_fresh = false
    ctx.type_idle += ctx.delta_time
    if ctx.input.text_count == 0 { return }
    if ctx.type_idle > TYPE_AHEAD_TIMEOUT { ctx.type_length = 0 }
    for i in 0 ..< int(ctx.input.text_count) {
        if ctx.type_length < TYPE_AHEAD_MAX {
            ctx.type_buffer[ctx.type_length] = lowerAscii(ctx.input.text[i])
            ctx.type_length += 1
        }
    }
    ctx.type_idle = 0
    ctx.type_fresh = true
}

// True while the prefix is one letter repeated (also a single letter): the list cycles through the entries that start with it, beginning after the focused one
@(private)
typeAheadCycles :: proc(ctx: ^Context) -> bool {
    for i in 1 ..< ctx.type_length {
        if ctx.type_buffer[i] != ctx.type_buffer[0] { return false }
    }
    return true
}

// The first entry to try: 1 (after the focused one) when cycling, else 0 (the focused one itself: it may already match a longer prefix)
@(private)
typeAheadStart :: proc(ctx: ^Context) -> int {
    return 1 if typeAheadCycles(ctx) else 0
}

// Does the text of an entry start with the prefix? (a cycling prefix compares its letter only)
@(private)
typeAheadMatch :: proc(ctx: ^Context, text: string) -> bool {
    if ctx.type_length == 0 { return false }
    if typeAheadCycles(ctx) { return len(text) > 0 && lowerAscii(text[0]) == ctx.type_buffer[0] }
    if len(text) < ctx.type_length { return false }
    for i in 0 ..< ctx.type_length {
        if lowerAscii(text[i]) != ctx.type_buffer[i] { return false }
    }
    return true
}
