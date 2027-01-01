package main

// `odin run tool/elf_version -- <program> [GLIBC_2.44 [GLIBC_2.2.5]]`: rewrites a version that an ELF program needs from `libm.so.6` into an
// older one, in place. The prebuilt wgpu-native for Linux (v29.0.1.1) was linked on a glibc newer than the Steam Deck's (2.43) and asks for
// `cosh` and `sinh` at `GLIBC_2.44`; those two exist at `GLIBC_2.2.5` on the Deck, with the same meaning, so the program starts after this.
// A patch of a binary, used until wgpu-native is built from source there; it refuses anything it does not recognise.

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:testing"

SHT_GNU_VERNEED :: 0x6ffffffe

main :: proc() {
    if len(os.args) < 2 {
        fmt.eprintln("usage: elf_version <program> [from [to]]")
        os.exit(2)
    }
    from := len(os.args) > 2 ? os.args[2] : "GLIBC_2.44"
    to := len(os.args) > 3 ? os.args[3] : "GLIBC_2.2.5"
    data, err := os.read_entire_file(os.args[1], context.allocator)
    if err != nil {
        fmt.eprintln("cannot read", os.args[1])
        os.exit(1)
    }
    count := patch(data, from, to)
    if count < 0 { os.exit(1) }
    if count == 0 {
        fmt.println("nothing to patch")
        return
    }
    if os.write_entire_file(os.args[1], data) != nil {
        fmt.eprintln("cannot write", os.args[1])
        os.exit(1)
    }
    fmt.printfln("patched %d version need(s): %s -> %s", count, from, to)
}

u16le :: proc(b: []byte, o: int) -> int { v, _ := endian.get_u16(b[o:], .Little); return int(v) }
u32le :: proc(b: []byte, o: int) -> int { v, _ := endian.get_u32(b[o:], .Little); return int(v) }
u64le :: proc(b: []byte, o: int) -> int { v, _ := endian.get_u64(b[o:], .Little); return int(v) }

// The zero terminated string at `o` in `b`.
cstr :: proc(b: []byte, o: int) -> string {
    end := o
    for b[end] != 0 { end += 1 }
    return string(b[o:end])
}

// Returns how many needs were rewritten, or -1 for a file that is not what this expects.
patch :: proc(b: []byte, from, to: string) -> int {
    if len(b) < 64 || b[0] != 0x7f || b[1] != 'E' || b[4] != 2 || b[5] != 1 {
        fmt.eprintln("not a little endian 64 bit ELF file")
        return -1
    }
    shoff := u64le(b, 0x28)
    shentsize := u16le(b, 0x3A)
    shnum := u16le(b, 0x3C)
    for i in 0 ..< shnum {
        section := shoff + i * shentsize
        if u32le(b, section + 4) != SHT_GNU_VERNEED { continue }
        offset := u64le(b, section + 0x18)
        info := u32le(b, section + 0x2C) // the number of entries
        strings_section := shoff + u32le(b, section + 0x28) * shentsize
        strings := u64le(b, strings_section + 0x18)
        count := 0
        need := offset
        for _ in 0 ..< info {
            file, aux_count, aux_offset, next := u32le(b, need + 4), u16le(b, need + 2), u32le(b, need + 8), u32le(b, need + 12)
            if cstr(b, strings + file) == "libm.so.6" {
                // Find both names first: the new version must be among the needs of the file, the old one is the one to rewrite.
                target, source := -1, -1
                aux := need + aux_offset
                for _ in 0 ..< aux_count {
                    name := cstr(b, strings + u32le(b, aux + 8))
                    if name == to { target = aux }
                    if name == from { source = aux }
                    aux += u32le(b, aux + 12)
                }
                if source >= 0 && target >= 0 {
                    copy(b[source:source + 4], b[target:target + 4])         // the hash of the version
                    copy(b[source + 8:source + 12], b[target + 8:target + 12]) // the name of the version
                    count += 1
                }
            }
            need += next
        }
        return count
    }
    fmt.eprintln("no version needs in this file")
    return -1
}


// A minimal ELF file: the header, three section headers (null, version needs, strings) and one need of libm.so.6 with two versions.
@(test)
test_patch_rewrites_only_the_named_version :: proc(t: ^testing.T) {
    strings_bytes := "\x00libm.so.6\x00GLIBC_2.44\x00GLIBC_2.2.5\x00"
    b := make([]byte, 64 + 3 * 64 + 16 + 2 * 16 + len(strings_bytes))
    defer delete(b)
    b[0], b[1], b[2], b[3], b[4], b[5] = 0x7f, 'E', 'L', 'F', 2, 1
    put16 :: proc(b: []byte, o, v: int) { _ = endian.put_u16(b[o:], .Little, u16(v)) }
    put32 :: proc(b: []byte, o, v: int) { _ = endian.put_u32(b[o:], .Little, u32(v)) }
    put64 :: proc(b: []byte, o, v: int) { _ = endian.put_u64(b[o:], .Little, u64(v)) }
    put64(b, 0x28, 64)   // section headers follow the header
    put16(b, 0x3A, 64)
    put16(b, 0x3C, 3)
    need_offset := 64 + 3 * 64
    strings_offset := need_offset + 16 + 2 * 16
    section1 := 64 + 64
    put32(b, section1 + 4, SHT_GNU_VERNEED)
    put64(b, section1 + 0x18, need_offset)
    put32(b, section1 + 0x28, 2) // link: the string section
    put32(b, section1 + 0x2C, 1) // one need
    section2 := 64 + 128
    put64(b, section2 + 0x18, strings_offset)
    copy(b[strings_offset:], strings_bytes)
    // The need: file name at 1, two aux entries of 16 bytes right after it.
    put16(b, need_offset + 2, 2)
    put32(b, need_offset + 4, 1)
    put32(b, need_offset + 8, 16)
    put32(b, need_offset + 12, 0)
    aux1 := need_offset + 16
    put32(b, aux1, 0x069691a4)  // hash of GLIBC_2.44 (any value: it is compared by copy)
    put32(b, aux1 + 8, 11)
    put32(b, aux1 + 12, 16)
    aux2 := aux1 + 16
    put32(b, aux2, 0x09691a75)
    put32(b, aux2 + 8, 22)

    testing.expect_value(t, patch(b, "GLIBC_2.44", "GLIBC_2.2.5"), 1)
    testing.expect_value(t, u32le(b, aux1), 0x09691a75)
    testing.expect_value(t, u32le(b, aux1 + 8), 22)
    testing.expect_value(t, patch(b, "GLIBC_2.99", "GLIBC_2.2.5"), 0)
    b[1] = 'X'
    testing.expect_value(t, patch(b, "GLIBC_2.44", "GLIBC_2.2.5"), -1)
}
