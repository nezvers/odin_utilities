package ui

// Extensions: what a widget package keeps in a context (and in a style) without the core knowing the package.
//
// A widget that needs memory between its calls or work at the start and the end of a frame (the timeline's canvases of the frame, the text
// area's row cache, the inspector's snapshot) asks for a state of its own type:
//
//     State :: struct { frames: [8]Frame, frame_count: int }
//     state := ui.UiExtension(ctx, State, {begin = stateBegin, after_layout = stateAfterLayout})
//
// The first call carves `size_of(State)` out of a fixed pool of the context (zeroed, then `hooks.init`) and remembers the hooks; every
// later call finds the state by its type. The pool has a size fixed at compile time (`UI_EXTENSION_BYTES`, a program that uses more
// widget families than it holds raises it with `-define:UI_EXTENSION_BYTES=...`): it fails with a message instead of growing, as the
// rest of the library does. The hooks of the states run by their `order`, equal ones in the order the states were made.
//
// A style carries the same for the tables of procs and numbers of a widget family (`StyleExtension`): `style.graph` of old is
// `ui_graph.GraphStyleOf(&style)` now, and a widget finds it with `StyleExtensionFind`, nil while nobody set anything.

UI_EXTENSIONS :: 8
UI_EXTENSION_BYTES :: #config(UI_EXTENSION_BYTES, 368 * 1024)
UI_STYLE_EXTENSIONS :: 8
UI_STYLE_EXTENSION_BYTES :: #config(UI_STYLE_EXTENSION_BYTES, 512)

// The work a state does in the frame. All are optional.
ExtensionHooks :: struct {
    init: proc(ctx: ^Context, state: rawptr),           // once, when the state is made (it is all zero before)
    begin: proc(ctx: ^Context, state: rawptr),          // UiBegin: the input is stored, nothing of the frame is declared yet
    after_layout: proc(ctx: ^Context, state: rawptr),   // UiEnd: the layout of the frame is calculated, the commands are made
    order: int,                                         // hooks run by rising order, equal ones in the order the states were made (the inspector, which looks at what the others made, is last)
}

ExtensionSlot :: struct {
    type: typeid,
    offset: int,
    hooks: ExtensionHooks,
}

// The states of a context. `#align(16)` keeps the pool aligned for any state (SIMD types included).
Extensions :: struct #align(16) {
    slots: [UI_EXTENSIONS]ExtensionSlot,
    count: int,
    used: int,
    pool: [UI_EXTENSION_BYTES]u8,
}

// The state of type T of this context, made on the first call. Asserts when the pool or the slots are full.
UiExtension :: proc(ctx: ^Context, $T: typeid, hooks: ExtensionHooks = {}) -> ^T {
    extensions: ^Extensions = &ctx.extensions
    for i in 0 ..< extensions.count {
        if extensions.slots[i].type == T { return cast(^T)&extensions.pool[extensions.slots[i].offset] }
    }
    offset: int = (extensions.used + 15) &~ 15
    assert(extensions.count < UI_EXTENSIONS, "ui: too many extension states, raise UI_EXTENSIONS")
    assert(offset + size_of(T) <= UI_EXTENSION_BYTES, "ui: the extension pool is full, raise UI_EXTENSION_BYTES (-define:UI_EXTENSION_BYTES=...)")
    at: int = extensions.count
    for at > 0 && extensions.slots[at - 1].hooks.order > hooks.order {
        extensions.slots[at] = extensions.slots[at - 1]
        at -= 1
    }
    extensions.slots[at] = {type = T, offset = offset, hooks = hooks}
    extensions.count += 1
    extensions.used = offset + size_of(T)
    state: ^T = cast(^T)&extensions.pool[offset]
    state^ = {}
    if hooks.init != nil { hooks.init(ctx, state) }
    return state
}

@(private)
extensionsBegin :: proc(ctx: ^Context) {
    for i in 0 ..< ctx.extensions.count {
        slot: ^ExtensionSlot = &ctx.extensions.slots[i]
        if slot.hooks.begin != nil { slot.hooks.begin(ctx, &ctx.extensions.pool[slot.offset]) }
    }
}

@(private)
extensionsAfterLayout :: proc(ctx: ^Context) {
    for i in 0 ..< ctx.extensions.count {
        slot: ^ExtensionSlot = &ctx.extensions.slots[i]
        if slot.hooks.after_layout != nil { slot.hooks.after_layout(ctx, &ctx.extensions.pool[slot.offset]) }
    }
}

StyleExtensionSlot :: struct {
    type: typeid,
    offset: int,
}

// The tables of widget families in a style, made by the family's own package.
StyleExtensions :: struct #align(16) {
    slots: [UI_STYLE_EXTENSIONS]StyleExtensionSlot,
    count: int,
    used: int,
    pool: [UI_STYLE_EXTENSION_BYTES]u8,
}

// The table of type T of this style for a program (or a style) that sets it, made zeroed on the first call.
StyleExtension :: proc(style: ^Style, $T: typeid) -> ^T {
    found: ^T = StyleExtensionFind(style, T)
    if found != nil { return found }
    extensions: ^StyleExtensions = &style.extensions
    offset: int = (extensions.used + 15) &~ 15
    assert(extensions.count < UI_STYLE_EXTENSIONS, "ui: too many style extensions, raise UI_STYLE_EXTENSIONS")
    assert(offset + size_of(T) <= UI_STYLE_EXTENSION_BYTES, "ui: the style extension pool is full, raise UI_STYLE_EXTENSION_BYTES")
    extensions.slots[extensions.count] = {type = T, offset = offset}
    extensions.count += 1
    extensions.used = offset + size_of(T)
    found = cast(^T)&extensions.pool[offset]
    found^ = {}
    return found
}

// The table of type T of this style, nil when nothing set it: a widget then uses its defaults.
StyleExtensionFind :: proc(style: ^Style, $T: typeid) -> ^T {
    extensions: ^StyleExtensions = &style.extensions
    for i in 0 ..< extensions.count {
        if extensions.slots[i].type == T { return cast(^T)&extensions.pool[extensions.slots[i].offset] }
    }
    return nil
}
