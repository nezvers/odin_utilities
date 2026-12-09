package widgets

import "core:testing"
import "core:unicode"
import "core:unicode/utf8"

// Scores of FuzzyScore: every matched character earns FUZZY_MATCH, more at the start of a word or right after the previous match, and each
// character skipped between two matches costs FUZZY_GAP.
FUZZY_MATCH :: 16
FUZZY_START :: 12                                        // the first character of the text
FUZZY_WORD_START :: 10                                   // after a space or - _ / . : \, or a lower to upper case step
FUZZY_CONSECUTIVE :: 8                                   // right after the previous matched character
FUZZY_GAP :: 1

// The table of the search lives on the stack, so its size is fixed: the first FUZZY_TEXT_MAX characters of a text and the first
// FUZZY_QUERY_MAX characters of a query count, the rest is ignored (a text can match only inside its first FUZZY_TEXT_MAX characters).
FUZZY_TEXT_MAX :: 128
FUZZY_QUERY_MAX :: 32

@(private)
FUZZY_NONE :: min(i32) / 2

@(private)
FuzzyChar :: struct {
    at: int,                                             // byte offset in the text
    character: rune,                                     // lower case
    bonus: i32,
}

// Matches `query` as a subsequence of `text`, ignoring case: its characters in order, anywhere. Characters are the graphemes of `text`,
// compared by their first rune. Among the ways to match the best scoring one is taken, so "gc" in "git commit" lands on the word starts.
// `ok` is false when there is no match; an empty query matches with score 0.
//
// With `positions` the byte offsets in `text` of the matched graphemes are written to it, in order, to highlight them; `matched` is how
// many were written (at most `len(positions)`, and FUZZY_QUERY_MAX).
//
//   positions: [FUZZY_QUERY_MAX]int
//   score, matched, ok := FuzzyScore("Open Recent File", "orf", positions[:])   // ok, high: three word starts
FuzzyScore :: proc(text: string, query: string, positions: []int = nil) -> (score: int, matched: int, ok: bool) {
    if query == "" {
        return 0, 0, true
    }
    chars: [FUZZY_TEXT_MAX]FuzzyChar
    count: int
    previous: rune
    rest: string = text
    for len(rest) > 0 && count < FUZZY_TEXT_MAX {
        bytes, _ := TextCluster(rest)
        if bytes == 0 {
            bytes = 1                                    // a zero width start: step over it
        }
        character, _ := utf8.decode_rune_in_string(rest)
        bonus: i32
        switch {
        case count == 0:
            bonus = FUZZY_START
        case FuzzySeparator(previous) && !FuzzySeparator(character),
             unicode.is_upper(character) && unicode.is_lower(previous),
             unicode.is_digit(character) && !unicode.is_digit(previous) && !FuzzySeparator(previous):
            bonus = FUZZY_WORD_START
        }
        chars[count] = {len(text) - len(rest), unicode.to_lower(character), bonus}
        count += 1
        previous = character
        rest = rest[bytes:]
    }
    wanted: [FUZZY_QUERY_MAX]rune
    length: int
    for character in query {
        if length == FUZZY_QUERY_MAX {
            break
        }
        wanted[length] = unicode.to_lower(character)
        length += 1
    }
    if length > count {
        return 0, 0, false
    }

    // best[j * FUZZY_TEXT_MAX + i]: the best score with wanted[:j + 1] matched and wanted[j] at chars[i].
    best: [FUZZY_QUERY_MAX * FUZZY_TEXT_MAX]i32
    for j in 0 ..< length {
        // `run`: the best of row j - 1 at least two characters back, less the gap from there to i.
        run: i32 = FUZZY_NONE
        for i in 0 ..< count {
            cell: i32 = FUZZY_NONE
            if chars[i].character == wanted[j] {
                base: i32 = FUZZY_MATCH + chars[i].bonus
                if j == 0 {
                    cell = base
                } else {
                    if i > 0 && best[(j - 1) * FUZZY_TEXT_MAX + i - 1] > FUZZY_NONE {
                        cell = best[(j - 1) * FUZZY_TEXT_MAX + i - 1] + base + FUZZY_CONSECUTIVE
                    }
                    if run > FUZZY_NONE {
                        cell = max(cell, run + base)
                    }
                }
            }
            best[j * FUZZY_TEXT_MAX + i] = cell
            if j > 0 {
                run = max(run - FUZZY_GAP, FUZZY_NONE)
                if i >= 1 && best[(j - 1) * FUZZY_TEXT_MAX + i - 1] > FUZZY_NONE {
                    run = max(run, best[(j - 1) * FUZZY_TEXT_MAX + i - 1] - FUZZY_GAP)
                }
            }
        }
    }

    end: int = -1
    top: i32 = FUZZY_NONE
    for i in 0 ..< count {
        if value: i32 = best[(length - 1) * FUZZY_TEXT_MAX + i]; value > top {
            top, end = value, i
        }
    }
    if end < 0 {
        return 0, 0, false
    }
    if len(positions) > 0 {
        // Walk back from the end taking at each step a predecessor that gives the score found.
        at: [FUZZY_QUERY_MAX]int
        i: int = end
        for j: int = length - 1; j >= 0; j -= 1 {
            at[j] = chars[i].at
            if j == 0 {
                break
            }
            value: i32 = best[j * FUZZY_TEXT_MAX + i]
            base: i32 = FUZZY_MATCH + chars[i].bonus
            if i > 0 && best[(j - 1) * FUZZY_TEXT_MAX + i - 1] > FUZZY_NONE && best[(j - 1) * FUZZY_TEXT_MAX + i - 1] + base + FUZZY_CONSECUTIVE == value {
                i -= 1
                continue
            }
            for k: int = i - 2; k >= 0; k -= 1 {
                if previous_score: i32 = best[(j - 1) * FUZZY_TEXT_MAX + k]; previous_score > FUZZY_NONE && previous_score - FUZZY_GAP * i32(i - k - 1) + base == value {
                    i = k
                    break
                }
            }
        }
        matched = min(length, len(positions))
        copy(positions[:matched], at[:matched])
    }
    return int(top), matched, true
}

// Whether `query` matches `text` (see FuzzyScore).
FuzzyMatch :: proc(text: string, query: string) -> bool {
    _, _, ok := FuzzyScore(text, query)
    return ok
}

@(private)
FuzzySeparator :: proc(character: rune) -> bool {
    switch character {
    case ' ', '\t', '-', '_', '/', '\\', '.', ':', ',', '(', ')', '[', ']':
        return true
    }
    return false
}

@(test)
FuzzyTest :: proc(t: ^testing.T) {
    score, matched, ok := FuzzyScore("anything", "")
    testing.expect(t, ok && score == 0 && matched == 0)
    _, _, ok = FuzzyScore("abc", "abcd")
    testing.expect(t, !ok)
    _, _, ok = FuzzyScore("abc", "cb")
    testing.expect(t, !ok)
    _, _, ok = FuzzyScore("", "a")
    testing.expect(t, !ok)

    positions: [FUZZY_QUERY_MAX]int
    // the word starts win over the earlier letters
    score, matched, ok = FuzzyScore("git commit", "gc", positions[:])
    testing.expect(t, ok)
    testing.expect_value(t, matched, 2)
    testing.expect_value(t, positions[0], 0)
    testing.expect_value(t, positions[1], 4)
    testing.expect_value(t, score, 2 * FUZZY_MATCH + FUZZY_START + FUZZY_WORD_START - 3 * FUZZY_GAP)

    // case is ignored; a camel case step is a word start
    _, matched, ok = FuzzyScore("OpenRecentFile", "ORF", positions[:])
    testing.expect(t, ok)
    testing.expect_value(t, matched, 3)
    testing.expect_value(t, positions[1], 4)
    testing.expect_value(t, positions[2], 10)

    // consecutive characters score better than scattered ones
    together, _, _ := FuzzyScore("xxabxx", "ab")
    apart, _, _ := FuzzyScore("xaxxbx", "ab")
    testing.expect(t, together > apart)

    // wide characters are one character each; the positions are bytes
    _, matched, ok = FuzzyScore("a世界b", "界b", positions[:])
    testing.expect(t, ok)
    testing.expect_value(t, matched, 2)
    testing.expect_value(t, positions[0], 4)
    testing.expect_value(t, positions[1], 7)

    // a short positions slice gets what fits; no slice is fine
    short: [1]int
    _, matched, ok = FuzzyScore("hello", "hlo", short[:])
    testing.expect(t, ok)
    testing.expect_value(t, matched, 1)
    testing.expect(t, FuzzyMatch("hello", "hlo"))

    // a text longer than the table matches in its first characters only
    long: [FUZZY_TEXT_MAX + 10]u8
    for &byte in long {
        byte = 'x'
    }
    long[FUZZY_TEXT_MAX + 5] = 'z'
    testing.expect(t, !FuzzyMatch(string(long[:]), "z"))
    testing.expect(t, FuzzyMatch(string(long[:]), "xx"))
}
