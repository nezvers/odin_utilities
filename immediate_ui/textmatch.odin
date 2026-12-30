package ui

// Case blind matching of ASCII text, for the lists that filter by what is typed (completion, picker, tree, inspector, shortcut editor)

@(private)
completeLower :: proc "contextless" (character: u8) -> u8 {
    return character + 32 if character >= 'A' && character <= 'Z' else character
}

// Where `part` is in `text`, whatever the case of the letters (ASCII): the first place, -1 when it is not there
@(private)
completeFind :: proc "contextless" (text: string, part: string) -> int {
    if len(part) == 0 { return 0 }
    if len(part) > len(text) { return -1 }
    for start in 0 ..= len(text) - len(part) {
        same: bool = true
        for i in 0 ..< len(part) {
            if completeLower(text[start + i]) != completeLower(part[i]) {
                same = false
                break
            }
        }
        if same { return start }
    }
    return -1
}

// `text` has `part` in it
@(private)
completeContains :: proc "contextless" (text: string, part: string) -> bool {
    return completeFind(text, part) >= 0
}

// How well an item matches, the best first: 0 it starts with the word, 1 the word starts a part of it (after a dot, a dash, a slash, a space, an underscore, or at a
// capital after a small letter), 2 it is somewhere inside. -1: it does not match.
@(private)
completeTier :: proc "contextless" (text: string, part: string) -> int {
    at: int = completeFind(text, part)
    if at < 0 { return -1 }
    if at == 0 { return 0 }
    before, character: u8 = text[at - 1], text[at]
    alphanumeric :: proc "contextless" (c: u8) -> bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') }
    if !alphanumeric(before) || (before >= 'a' && before <= 'z' && character >= 'A' && character <= 'Z') { return 1 }
    return 2
}
