package main

// A module with one thing wrong with it, chosen by -define:FLAW=...: publishing it has to be refused with a text that says what (module_flawed_test.odin builds and publishes it).

import module "../../module"

FLAW :: #config(FLAW, "word")

Position :: struct {
    x, y: f32,
}

// `int` is 4 bytes in a module and 8 in a client: no column can hold it
Uncountable :: struct {
    steps: int,
}

Unit :: struct {
    id: u64             `st:"key,auto"`,
    at: Position,
}

Misspelled :: struct {
    id: u64             `st:"kye"`,
}

Walker :: struct {
    id: u64             `st:"key"`,
    walked: Uncountable,
}

units :: proc(ctx: ^module.ViewContext) {
}

@(export)
__preinit__10_define :: proc "c" () {
    module.Define(define)
}

define :: proc(m: ^module.Module) {
    module.TableAddOf(m, "unit", Unit)
    when FLAW == "word" {
        module.TableAddOf(m, "misspelled", Misspelled)
    } else when FLAW == "type" {
        module.TableAddOf(m, "walker", Walker)
    } else when FLAW == "column" {
        module.TableAdd(m, "point", {{"x", .F32, nil}}, options = {indexes = {{columns = {1}}}})
    } else when FLAW == "key" {
        module.ViewAddOf(m, "units", Unit, units, key = "name")
    }
}
