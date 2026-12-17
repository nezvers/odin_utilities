package noise

// Editing a tree that was built: what an editor needs besides `NoiseNew` and the setters.

// True when the node `a` is, or is fed by, the node `b` (so `b` can not take `a` as a source: that would be a loop). `limit` stops a tree that already has a loop.
NoiseDepends :: proc(noise: ^Noise, a, b: i32, limit: int = 64) -> bool {
    if a == b { return true }
    if a == NONE || limit == 0 { return false }
    node: ^Node = &noise.nodes[a]
    info: ^NodeInfo = &NODE_INFO[node.kind]
    for i in 0 ..< len(info.lookups) { if NoiseDepends(noise, node.lookups[i], b, limit - 1) { return true } }
    for i in 0 ..< len(info.hybrids) { if NoiseDepends(noise, node.hybrids[i].node, b, limit - 1) { return true } }
    return false
}

// Makes `source` the source of lookup `lookup` of `node`; false (and nothing changed) when that would make a loop or the source is the node itself
NoiseConnectLookup :: proc(noise: ^Noise, node: i32, lookup: int, source: i32) -> bool {
    if NoiseDepends(noise, source, node) { return false }
    NoiseSetLookup(noise, node, lookup, source)
    return true
}

NoiseConnectHybrid :: proc(noise: ^Noise, node: i32, hybrid: int, source: i32) -> bool {
    if NoiseDepends(noise, source, node) { return false }
    NoiseSetHybridNode(noise, node, hybrid, source)
    return true
}

// Takes the node out: the nodes after it move down one place (the caller's own per node arrays have to do the same), the sources that were the node become unconnected (a hybrid keeps its constant)
NoiseRemove :: proc(noise: ^Noise, node: i32) {
    assert(node >= 0 && int(node) < noise.count)
    for i in 0 ..< noise.count {
        if i32(i) == node { continue }
        n: ^Node = &noise.nodes[i]
        for l in 0 ..< MAX_LOOKUPS {
            if n.lookups[l] == node { n.lookups[l] = NONE } else if n.lookups[l] > node { n.lookups[l] -= 1 }
        }
        for h in 0 ..< MAX_HYBRIDS {
            if n.hybrids[h].node == node { n.hybrids[h].node = NONE } else if n.hybrids[h].node > node { n.hybrids[h].node -= 1 }
        }
    }
    for i in int(node) ..< noise.count - 1 { noise.nodes[i] = noise.nodes[i + 1] }
    noise.count -= 1
    for i in 0 ..< noise.count { noiseDerive(&noise.nodes[i]) }
}
