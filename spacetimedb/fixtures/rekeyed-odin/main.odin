package main

// A view that gets its key with -define:KEYED=true: publishing that over the module without it breaks the clients of the database (the test of DatabasePublish in rest.odin).

import module "../../module"

KEYED :: #config(KEYED, false)

Entry :: struct {
    id: u64             `st:"key,auto"`,
}

@(export)
__preinit__10_define :: proc "c" () {
    module.Define(define)
}

define :: proc(m: ^module.Module) {
    module.TableAddOf(m, "entry", Entry, public = true)
    module.ViewAddOf(m, "entries", Entry, entries, anonymous = true, key = "id" if KEYED else "")
}

entries :: proc(ctx: ^module.ViewContext) {
}
