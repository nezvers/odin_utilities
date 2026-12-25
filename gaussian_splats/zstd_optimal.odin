package splats

// The optimal parse of the zstd encoder (`ZstdEncoder.best`): instead of taking matches greedily, a price for every byte position is found by dynamic
// programming (cheapest way to reach it by one more literal or by a match that ends there), with prices in bits taken from a first quick parse of
// the same block (the literal histogram and the length, match and offset code histograms). The repeat offsets are not part of the search (a repeat is
// priced as the plain offset it is); they are applied when the chosen matches are written out, so a repeat can only make a block smaller.

import "core:math"

// A match longer than this is taken at once; positions inside it are not searched.
ZSTD_SUFFICIENT :: 128
ZSTD_OPTIMAL_DEPTH :: 32

ZstdStep :: struct {
    length: u32, // 0: reached by a literal
    offset: u32,
}

@(private = "file")
zstdPriceOf :: proc(count, total, kinds: u32) -> f32 {
    return f32(math.log2(f64(total + kinds) / f64(count + 1)))
}

// Prices from the sequences and literals of the first parse.
@(private = "file")
zstdPrices :: proc(e: ^ZstdEncoder, count, literals: int) {
    lit_hist: [256]u32
    for b in e.literals[:literals] { lit_hist[b] += 1 }
    for b in 0 ..< 256 { e.lit_price[b] = zstdPriceOf(lit_hist[b], u32(literals), 256) }
    hist_length: [ZSTD_LL_MAX + 1]u32
    hist_offset: [ZSTD_OF_MAX + 1]u32
    hist_match: [ZSTD_ML_MAX + 1]u32
    for i in 0 ..< count {
        s: ^ZstdSequence = &e.sequences[i]
        hist_length[zstdCodeOf(e.ll_base[:], s.literals)] += 1
        hist_match[zstdCodeOf(e.ml_base[:], s.length)] += 1
        hist_offset[zstdHighBit(s.value)] += 1
    }
    for c in 0 ..< ZSTD_OF_MAX + 1 { e.of_price[c] = zstdPriceOf(hist_offset[c], u32(count), ZSTD_OF_MAX + 1) + f32(c) }
    for c in 0 ..< ZSTD_LL_MAX + 1 {
        price: f32 = zstdPriceOf(hist_length[c], u32(count), ZSTD_LL_MAX + 1) + f32(LL_BITS[c])
        low: int = int(e.ll_base[c])
        for v in low ..< min(low + 1 << LL_BITS[c], len(e.ll_price)) { e.ll_price[v] = price }
    }
    for c in 0 ..< ZSTD_ML_MAX + 1 {
        price: f32 = zstdPriceOf(hist_match[c], u32(count), ZSTD_ML_MAX + 1) + f32(ML_BITS[c])
        low: int = int(e.ml_base[c])
        for v in low ..< min(low + 1 << ML_BITS[c], len(e.ml_price)) { e.ml_price[v] = price }
    }
}

// Prices the ways a match at `i` with this offset can end, from `low` up to its length `length`, and keeps the cheaper ones.
@(private = "file")
zstdPriceMatch :: proc(e: ^ZstdEncoder, i, offset, low, length: int) {
    run: int = int(e.run[i])
    reps: [3]int = {int(e.rep_path[i][0]), int(e.rep_path[i][1]), int(e.rep_path[i][2])}
    value, next := zstdOffsetValue(offset, run, reps)
    base: f32 = e.price[i] + e.ll_price[run] + e.of_price[zstdHighBit(u32(value))]
    for l in low ..= length {
        // every length is a way to end, but a very long match is sampled: its prices differ by little
        if length - low > 24 && l > low + 12 && l != length { continue }
        total: f32 = base + e.ml_price[l]
        if total < e.price[i + l] {
            e.price[i + l] = total
            e.run[i + l] = 0
            e.back[i + l] = {length = u32(l), offset = u32(offset)}
            e.rep_path[i + l] = {u32(next[0]), u32(next[1]), u32(next[2])}
        }
    }
}

// The matches of the block `p[base:]` by the cheapest path (they may reach back into `p[:base]`); fills `e.sequences` and `e.literals` like
// `zstdFindSequences` and updates `reps`. Positions of the block are `i` here, `base + i` in `p`.
@(private)
zstdOptimalSequences :: proc(e: ^ZstdEncoder, p: []u8, base: int, reps: ^[3]int, first_count, first_literals: int) -> (found, literals: int) {
    n: int = len(p) - base
    zstdPrices(e, first_count, first_literals)
    for i in 1 ..= n { e.price[i] = math.INF_F32 }
    e.price[0] = 0
    e.run[0] = 0
    e.rep_path[0] = {u32(reps[0]), u32(reps[1]), u32(reps[2])}
    skip: int = 0 // positions below this are inside a long match: no search there
    for i in 0 ..< n {
        if e.price[i] == math.INF_F32 { continue } // cannot happen: a literal reaches every position
        at: int = base + i
        literal: f32 = e.price[i] + e.lit_price[p[at]]
        if literal < e.price[i + 1] {
            e.price[i + 1] = literal
            e.run[i + 1] = e.run[i] + 1
            e.back[i + 1] = {}
            e.rep_path[i + 1] = e.rep_path[i]
        }
        if i + 3 > n { continue }
        hash: u32 = ((u32(p[at]) | u32(p[at + 1]) << 8 | u32(p[at + 2]) << 16) * 2654435761) >> (32 - ZSTD_HASH_BITS)
        candidate: u32 = e.head[hash]
        longest: int = 2
        if i >= skip {
            // the repeat offsets of the best path to here
            for k in 0 ..< 3 {
                offset: int = int(e.rep_path[i][k])
                if offset > at { continue }
                length: int = zstdMatchLength(p, at, offset)
                if length < 3 { continue }
                zstdPriceMatch(e, i, offset, 3, length)
                longest = max(longest, length)
                if length >= ZSTD_SUFFICIENT { skip = i + length }
            }
            for _ in 0 ..< ZSTD_OPTIMAL_DEPTH {
                if candidate == 0 || skip > i { break }
                position: int = int(candidate) - 1
                if at - position > ZSTD_WINDOW { break }
                if i + longest + 1 <= n && p[at + longest] == p[position + longest] {
                    length: int = zstdMatchLength(p, at, at - position)
                    if length > longest {
                        zstdPriceMatch(e, i, at - position, longest + 1, length)
                        longest = length
                        if length >= ZSTD_SUFFICIENT {
                            skip = i + length
                            break
                        }
                    }
                }
                candidate = zstdChainNext(e, position)
            }
        }
        e.chain[at & (ZSTD_WINDOW - 1)] = e.head[hash]
        e.head[hash] = u32(at + 1)
    }
    // the path, from the end back to the start (`literals` holds the start of the match for now)
    j: int = n
    for j > 0 {
        step: ZstdStep = e.back[j]
        if step.length > 0 {
            j -= int(step.length)
            e.sequences[found] = {literals = u32(j), length = step.length, offset = step.offset}
            found += 1
        } else {
            j -= 1
        }
    }
    for k in 0 ..< found / 2 { e.sequences[k], e.sequences[found - 1 - k] = e.sequences[found - 1 - k], e.sequences[k] }
    // in order: the literals in front of each match, its offset word and the repeat offsets after it
    cursor: int = 0
    for k in 0 ..< found {
        s: ^ZstdSequence = &e.sequences[k]
        start: int = int(s.literals)
        run: int = start - cursor
        value, next := zstdOffsetValue(int(s.offset), run, reps^)
        reps^ = next
        s.literals, s.value = u32(run), u32(value)
        copy(e.literals[literals:][:run], p[base + cursor:][:run])
        literals += run
        cursor = start + int(s.length)
    }
    copy(e.literals[literals:][:n - cursor], p[base + cursor:])
    literals += n - cursor
    return found, literals
}
