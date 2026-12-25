package p2p

// Short pairing codes: `<number>-<word>-<word>`, made and read here. The number says which room to meet in (public, see PairRoom),
// the words are the password: two words of 8 bits are 16 bits, which is enough only because the room allows ONE wrong attempt
// (pair_room.odin: a wrong code ends the pairing and the number is not used again). `--words N` style longer codes are possible:
// PairCodeMake takes any count from 2 to PAIR_CODE_WORDS_MAX.

PAIR_CODE_WORDS_MAX :: 6
PAIR_CODE_MAX :: 8 + PAIR_CODE_WORDS_MAX * 12
PAIR_NUMBER_MAX :: 99_999_999

// The code for `number` and the words picked by `entropy` (one random byte a word, caller's). Written into `out` (PAIR_CODE_MAX).
PairCodeMake :: proc(out: []byte, number: u32, entropy: []byte) -> string {
    assert(len(out) >= PAIR_CODE_MAX && len(entropy) >= 2 && len(entropy) <= PAIR_CODE_WORDS_MAX && number > 0 && number <= PAIR_NUMBER_MAX)
    words := PAIR_WORDS
    length: int
    digits: [10]byte
    count: int
    for n: u32 = number; n > 0; n /= 10 {
        digits[count] = byte('0' + n % 10)
        count += 1
    }
    for i := count - 1; i >= 0; i -= 1 {
        out[length] = digits[i]
        length += 1
    }
    for byte_value in entropy {
        out[length] = '-'
        length += 1
        length += copy(out[length:], words[byte_value])
    }
    return string(out[:length])
}

// What a person typed, made into the code: lower case, spaces and runs of dashes become one dash, the ends are trimmed. Written into
// `out` (PAIR_CODE_MAX); the same text as typed when it was right already.
PairCodeClean :: proc(out: []byte, text: string) -> string {
    length: int
    pending: bool
    for i in 0 ..< len(text) {
        c: byte = text[i]
        switch c {
        case '-', ' ', '\t', '_', '.', ',', '\r', '\n':
            pending = length > 0
            continue
        case 'A' ..= 'Z':
            c += 'a' - 'A'
        }
        if pending {
            if length >= len(out) {
                return ""
            }
            out[length] = '-'
            length += 1
            pending = false
        }
        if length >= len(out) {
            return ""
        }
        out[length] = c
        length += 1
    }
    return string(out[:length])
}

PairCodeParts :: struct {
    number: string,             // the digits, a view of the code
    words: [PAIR_CODE_WORDS_MAX]u8,
    count: int,
}

// Reads a cleaned code: a number, then at least two words of the list. `bad` is the first part that is not a word of the list (or the
// number, as "" when only that is wrong) so the caller can offer `PairCodeSuggest`.
PairCodeParse :: proc(code: string) -> (parts: PairCodeParts, ok: bool, bad: string) {
    words := PAIR_WORDS
    rest: string = code
    first: bool = true
    for len(rest) > 0 {
        piece: string = rest
        cut: int
        for cut < len(rest) && rest[cut] != '-' {
            cut += 1
        }
        piece, rest = rest[:cut], rest[min(cut + 1, len(rest)):]
        if first {
            first = false
            if len(piece) == 0 || len(piece) > 8 {
                return {}, false, piece
            }
            for c in transmute([]byte)piece {
                if c < '0' || c > '9' {
                    return {}, false, piece
                }
            }
            if piece[0] == '0' {
                return {}, false, piece
            }
            parts.number = piece
            continue
        }
        found: bool
        for word, i in words {
            if word == piece {
                if parts.count == PAIR_CODE_WORDS_MAX {
                    return {}, false, piece
                }
                parts.words[parts.count] = u8(i)
                parts.count += 1
                found = true
                break
            }
        }
        if !found {
            return {}, false, piece
        }
    }
    return parts, parts.count >= 2, ""
}

// A code with a word that is not on the list, and the code with each such word replaced by the nearest word of the list when that is
// at most two edits away. A word further from every entry is not a slip but another word, and nothing is suggested. Written into
// `out` (PAIR_CODE_MAX); `ok` only when the suggestion differs from the text.
PairCodeSuggest :: proc(out: []byte, code: string) -> (fixed: string, ok: bool) {
    words := PAIR_WORDS
    length: int
    rest: string = code
    first: bool = true
    changed: bool
    for len(rest) > 0 {
        cut: int
        for cut < len(rest) && rest[cut] != '-' {
            cut += 1
        }
        piece: string = rest[:cut]
        rest = rest[min(cut + 1, len(rest)):]
        if !first {
            if length + 1 > len(out) {
                return
            }
            out[length] = '-'
            length += 1
        }
        replacement: string = piece
        if !first {
            best: int = 3
            for word in words {
                distance: int = PairWordDistance(word, piece)
                if distance == 0 {
                    best = 0
                    replacement = word
                    break
                }
                if distance < best {
                    best = distance
                    replacement = word
                }
            }
            if best == 3 {
                return                      // not close to any word: nothing to suggest
            }
            changed |= best > 0
        }
        if length + len(replacement) > len(out) {
            return
        }
        length += copy(out[length:], replacement)
        first = false
    }
    return string(out[:length]), changed
}

// Edits (insert, delete, change) between two short words; anything over 8 bytes counts as far.
@(private)
PairWordDistance :: proc(a: string, b: string) -> int {
    if len(a) > 16 || len(b) > 16 {
        return 99
    }
    previous, current: [17]int
    for j in 0 ..= len(b) {
        previous[j] = j
    }
    for i in 1 ..= len(a) {
        current[0] = i
        for j in 1 ..= len(b) {
            cost: int = 0 if a[i - 1] == b[j - 1] else 1
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
        }
        previous = current
    }
    return previous[len(b)]
}
