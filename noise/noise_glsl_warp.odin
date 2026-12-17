package noise

import "core:fmt"
import "core:strings"

// GLSL for the domain warps (the CPU code is noise_warp.odin). `GLSL_WARP` is added to the shader before the node functions: per warp kind and axis count one function that moves
// the position `q` by the warp at the (frequency scaled) position `x` and returns the squared length of the offset, which the fractal warps weight their octaves with. All names
// start with `nzWarp`. A hash is a signed int here because the reference shifts it arithmetically; the products wrap in uint.

GLSL_WARP :: `
const float NZW_ROOT3 = 1.73205078;
const float NZW_ROOT2 = 1.41421354;
const float NZW_SKEW4 = 0.309017003;
const float NZW_OFF0[5] = float[5](0.0, -0.138196602, -0.276393205, -0.414589792, -0.55278641);
const float NZW_OFF1[5] = float[5](0.0, 0.861803412, 0.723606825, 0.585410178, 0.44721359);
float nzWarpFlip(float v, bool flip) { return flip ? -v : v; }
uint nzWarpPrime(float fl, int i) { return uint(int(fl)) * NZ_PRIMES[i]; }
int nzWarpHash(uint seed, uvec4 pr, int dims) {
    uint h = seed;
    for (int i = 0; i < dims; i++) { h ^= pr[i]; }
    h *= NZ_MULT;
    int hi = int(h);
    return (hi >> 15) ^ hi;
}
float nzWarpPow4(float f) { float s = f * f; return s * s; }
void nzWarpConsider(inout float max_score, inout int bits, float score, int set) {
    if (score > max_score) { bits = set; }
    max_score = max(max_score, score);
}

void nzWarpOuter2(inout vec4 v, int hash, vec4 f, float mult) {
    uint shifted = uint(hash) >> 1;
    int ig = int(shifted * 3u);
    int io = int((shifted * 0xAAAAAAABu) & 0xC0000003u);
    bool use_y = (ig & (1 << 29)) != 0;
    float u = use_y ? f.y : f.x;
    float w = use_y ? f.x : f.y;
    float a = u * (ig < 0 ? 2.0 : NZW_ROOT3);
    float b = nzWarpFlip(w, (ig & (1 << 30)) != 0);
    float sum = ig >= 0 ? a + b : a;
    float m = mult * nzWarpFlip(sum, ((ig & (1 << 28)) != 0) != ((io & 1) != 0));
    float a2 = m * (io < 0 ? 2.0 : NZW_ROOT3);
    float b2 = nzWarpFlip(io >= 0 ? m : 0.0, (io & (1 << 30)) != 0);
    if ((io & 2) != 0) { v.x += b2; v.y += a2; } else { v.x += a2; v.y += b2; }
}
void nzWarpOrtho2(inout vec4 v, int hash, vec4 f, float mult) {
    int index = int((uint(hash) >> 1) * 3u);
    uint of_three = uint(index) >> 30;
    float masked = index >= 0 ? 0.366025418 : 0.0;
    float gx = nzWarpFlip(of_three != 0u ? masked + 1.0 : masked, (index & (1 << 28)) != 0);
    float gy = nzWarpFlip(of_three != 1u ? masked + 1.0 : masked, (index & (1 << 29)) != 0);
    v.x = mult * (f.y * gy + f.x * gx) + v.x;
    float m = nzWarpFlip(mult, (hash & 1) != 0);
    v.y = m * (f.y * gx - f.x * gy) + v.y;
}
void nzWarpOuter3(inout vec4 v, int hash, vec4 f, float mult) {
    uint shifted = uint(hash) >> 1;
    int ig = int((shifted * 3u) >> 28);
    int io = int((shifted * 0xAAAAAAABu) & 0xC0000003u);
    io |= io >> 28;
    float u = ig >= 8 ? f.y : f.x;
    float w = ig >= 4 ? f.z : f.y;
    float m = mult * (nzWarpFlip(u, (ig & 1) != 0) + nzWarpFlip(w, ((ig >> 1) & 1) != 0));
    io &= 0xF;
    float signed0 = nzWarpFlip(m, (io & 1) != 0);
    float signed1 = nzWarpFlip(m, ((io >> 1) & 1) != 0);
    bool not_yz = io < 8;
    bool not_xy = io >= 4;
    if (not_yz) { v.x += signed0; }
    if (not_xy) { v.z += signed1; }
    if (!(not_yz && not_xy)) { v.y += not_xy ? signed0 : signed1; }
}
vec4 nzWarpComponents4(int index) {
    int ia = index & (3 << 27);
    int ib = (index >> 2) & (7 << 27);
    ib ^= ia;
    bool extra = ib >= (4 << 27);
    bool equal = ia == ib;
    if (equal) { ia = -1; }
    float neutral = 0.0;
    if (equal || extra) { neutral = extra ? -NZW_SKEW4 : NZW_SKEW4; }
    vec4 g = vec4(0.0);
    for (int i = 0; i < 4; i++) {
        g[i] = neutral;
        if (ia == (i << 27)) { g[i] -= 1.0; }
        if (ib == (i << 27)) { g[i] += 1.0; }
    }
    return g;
}
void nzWarpOuter4(inout vec4 v, int hash, vec4 f, float mult) {
    uint shifted = uint(hash) >> 2;
    int ig = int(shifted * 5u);
    uint o = (shifted * 0xCCCCCCCDu) & 0xE0000003u;
    int io = int(o * 134217731u);
    vec4 gg = nzWarpComponents4(ig);
    vec4 go = nzWarpComponents4(io);
    float m = mult * (gg[3] * f[3] + (gg[2] * f[2] + (gg[1] * f[1] + gg[0] * f[0])));
    for (int i = 0; i < 4; i++) { v[i] = m * go[i] + v[i]; }
}
float nzWarpOrthoGrad3(vec4 f, float c0, float c1, float c2, bool sign0, bool sign1, bool not_yz, bool not_xy) {
    bool not_any = not_yz || not_xy;
    float gx = not_yz ? c2 : nzWarpFlip(c0, sign0);
    float gy = not_any ? (not_xy ? nzWarpFlip(c1, sign1) : nzWarpFlip(c0, sign0)) : c2;
    float gz = not_xy ? c2 : nzWarpFlip(c1, sign1);
    return gz * f.z + (f.y * gy + f.x * gx);
}
void nzWarpOrtho3(inout vec4 v, int hash, vec4 f, float mult) {
    const float CA = 2.22474480;
    const float CB = -0.224744871;
    uint shifted = uint(hash) >> 1;
    uint fb = shifted * 0xAAAAAAABu;
    bool perm2_high = (fb & 4u) != 0u;
    uint perm3 = (shifted * 3u) >> 30;
    bool sign0 = (fb & 1u) != 0u;
    bool sign1 = (fb & 2u) != 0u;
    bool not_yz = (fb & 0x80000000u) != 0u;
    bool not_xy = (fb & 0x40000000u) != 0u;
    float va = nzWarpOrthoGrad3(f, CA, CB, -1.0, sign0, sign1, not_yz, not_xy);
    float vb = nzWarpOrthoGrad3(f, CB, CA, -1.0, sign0, sign1, not_yz, not_xy);
    float vc = nzWarpOrthoGrad3(f, 1.0, 1.0, 2.0, sign0, sign1, not_yz, not_xy);
    float vab = perm2_high ? vb : va;
    float vba = perm2_high ? va : vb;
    float m = nzWarpFlip(mult, (hash & 1) != 0);
    v.x = m * (perm3 == 0u ? vc : vab) + v.x;
    v.y = m * (perm3 == 1u ? vc : (perm3 == 2u ? vba : vab)) + v.y;
    v.z = m * (perm3 == 2u ? vc : vba) + v.z;
}
float nzWarpPick(int index, float a, float b, float c, float d) {
    if ((index & 1) != 0) { return (index & 2) != 0 ? d : b; }
    return (index & 2) != 0 ? c : a;
}
void nzWarpOrtho4(inout vec4 v, int hash, vec4 f, float mult) {
    const float NEG_AB = -0.375999676691291;
    const float FILL_AB = 0.222726847849776;
    const float POS_D = -0.309017003;
    const float UN_D = 0.309017003;
    const float D_SINGLE_AB = -0.124000323308709;
    const float D_SINGLE_D = 0.190983005625053;
    const float D_EXTRA = 0.309017003;
    const float D_AB_TO_C = 0.437016024448821;
    const float D_DIAGONAL = -1.41421354;
    uint shifted = uint(hash) >> 2;
    int basis = int(shifted * 5u);
    int perm3 = int(shifted * 0xD5555556u) >> 29;
    int perm8 = basis >> 24;
    int pos = basis & (3 << 27);
    int ng = ((basis >> 2) & (3 << 27)) ^ pos;
    bool extra_case = basis < 0;
    bool single_case = pos == ng;
    if (single_case && !extra_case) { pos = -1; }
    float single_ab = extra_case ? D_SINGLE_AB + D_EXTRA : D_SINGLE_AB;
    float idx_neg_ab = single_case ? NEG_AB + single_ab : NEG_AB;
    float fill_ab = single_case ? FILL_AB + single_ab : FILL_AB;
    float idx_neg_c = single_case ? idx_neg_ab : idx_neg_ab + D_AB_TO_C;
    float fill_c = single_case ? fill_ab : fill_ab + D_AB_TO_C;
    float single_d = extra_case ? D_SINGLE_D + D_EXTRA : D_SINGLE_D;
    float idx_pos_d = single_case ? POS_D + single_d : POS_D;
    float un_d = single_case ? UN_D + single_d : UN_D;
    vec4 ga = vec4(0.0), gb = vec4(0.0), gc = vec4(0.0), gd = vec4(0.0);
    int counter = -1;
    for (int k = 0; k < 4; k++) {
        bool indexed_positive = pos == (k << 27);
        bool indexed = indexed_positive || ng == (k << 27);
        float idx_ab = indexed_positive ? idx_neg_ab + 1.0 : idx_neg_ab;
        float idx_c = indexed_positive ? idx_neg_c + 1.0 : idx_neg_c;
        float idx_d = indexed_positive ? idx_pos_d : idx_pos_d - 1.0;
        float un_a = fill_ab, un_b = fill_ab, un_c = fill_c;
        if (k == 0) {
            un_a = fill_ab + D_DIAGONAL;
        } else if (k == 1) {
            un_a = counter == -2 ? fill_ab + D_DIAGONAL : fill_ab;
            un_b = counter == -1 ? fill_ab + D_DIAGONAL : fill_ab;
        } else if (k == 2) {
            un_a = counter == -3 ? fill_ab + D_DIAGONAL : fill_ab;
            un_b = counter == -2 ? fill_ab + D_DIAGONAL : fill_ab;
            un_c = counter == -1 ? fill_c + D_DIAGONAL : fill_c;
        } else {
            un_b = counter == -3 ? fill_ab + D_DIAGONAL : fill_ab;
            un_c = counter == -2 ? fill_c + D_DIAGONAL : fill_c;
        }
        ga[k] = indexed ? idx_ab : un_a;
        gb[k] = indexed ? idx_ab : un_b;
        gc[k] = indexed ? idx_c : un_c;
        gd[k] = indexed ? idx_d : un_d;
        if (indexed) { counter -= 1; }
    }
    float va = ga[0] * f[0], vb = gb[0] * f[0], vc = gc[0] * f[0], vd = gd[0] * f[0];
    for (int k = 1; k < 4; k++) {
        va = ga[k] * f[k] + va;
        vb = gb[k] * f[k] + vb;
        vc = gc[k] * f[k] + vc;
        vd = gd[k] * f[k] + vd;
    }
    int ix = perm8 >> 1;
    int iy = (ix + 1) + perm3;
    int iz0 = perm8 & 1;
    int iz = (ix + 1) + (iz0 >= perm3 ? iz0 + 1 : iz0);
    int isum = ix + iy + iz;
    float m = nzWarpFlip(mult, (hash & 1) != 0);
    v.x = m * nzWarpPick(ix, va, vb, vc, vd) + v.x;
    v.y = m * nzWarpPick(iy, va, vb, vc, vd) + v.y;
    v.z = m * nzWarpPick(iz, va, vb, vc, vd) + v.z;
    v.w = m * nzWarpPick(isum, vc, vb, va, vd) + v.w;
}
// The contribution of a vertex to the vector value
void nzWarpContribution(int dims, bool outr, int hash, vec4 f, float mult, inout vec4 v) {
    if (dims == 2) {
        if (outr) { nzWarpOuter2(v, hash, f, mult); } else { nzWarpOrtho2(v, hash, f, mult); }
    } else if (dims == 3) {
        if (outr) { nzWarpOuter3(v, hash, f, mult); } else { nzWarpOrtho3(v, hash, f, mult); }
    } else {
        if (outr) { nzWarpOuter4(v, hash, f, mult); } else { nzWarpOrtho4(v, hash, f, mult); }
    }
}
// Scale the vector value, add it to the position; the squared length of the offset summed from the last axis in
float nzWarpFinish(int dims, vec4 value, float bounding, vec4 axis, float amp, inout vec4 q) {
    vec4 s = vec4(0.0);
    for (int i = 0; i < dims; i++) {
        s[i] = value[i] * (bounding * axis[i]);
        q[i] = s[i] * amp + q[i];
    }
    float sum = s[dims - 1] * s[dims - 1];
    for (int i = 1; i < dims; i++) { sum = s[dims - 1 - i] * s[dims - 1 - i] + sum; }
    return sum;
}

float nzWarpGradient(int dims, uint seed, float amp, vec4 x, vec4 axis, inout vec4 q) {
    uvec4 c0 = uvec4(0u), c1 = uvec4(0u);
    vec4 s0 = vec4(0.0), s1 = vec4(0.0);
    for (int i = 0; i < dims; i++) {
        float fl = floor(x[i]);
        c0[i] = uint(int(fl)) * NZ_PRIMES[i];
        c1[i] = c0[i] + NZ_PRIMES[i];
        float t = x[i] - fl;
        s1[i] = t * t * (3.0 - t * 2.0);
        s0[i] = 1.0 - s1[i];
    }
    float normalise = dims == 2 ? 3.05180438e-05 : (dims == 3 ? 0.00195503421 : 0.00784313772);
    vec4 w = vec4(0.0);
    int n = 1 << dims;
    for (int k = 0; k < n; k++) {
        uint h = seed;
        float contrib = 1.0;
        for (int i = 0; i < dims; i++) {
            bool far = ((k >> i) & 1) != 0;
            h ^= far ? c1[i] : c0[i];
            float wt = far ? s1[i] : s0[i];
            contrib = i == 0 ? wt : contrib * wt;
        }
        h *= NZ_MULT;
        vec4 bits = vec4(0.0);
        if (dims == 2) {
            bits = vec4(float(h & 0xffffu), float(h >> 16), 0.0, 0.0);
        } else if (dims == 3) {
            bits = vec4(float(h & 0x3ffu), float((h >> 11) & 0x3ffu), float(h >> 22), 0.0);
        } else {
            bits = vec4(float(h & 0xffu), float((h >> 8) & 0xffu), float((h >> 16) & 0xffu), float(h >> 24));
        }
        for (int i = 0; i < dims; i++) { w[i] = contrib * bits[i] + w[i]; }
    }
    for (int i = 0; i < dims; i++) {
        w[i] = w[i] * normalise - 1.0;
        q[i] = w[i] * (amp * axis[i]) + q[i];
    }
    float sum = w[dims - 1] * w[dims - 1];
    for (int i = 1; i < dims; i++) { sum = w[dims - 1 - i] * w[dims - 1 - i] + sum; }
    return sum;
}

float nzWarpSimplex2(bool outr, uint seed, float amp, vec4 x, vec4 axis, inout vec4 q) {
    float skew_delta = 0.366025418 * (x.x + x.y);
    float xs = x.x + skew_delta, ys = x.y + skew_delta;
    float xb = floor(xs), yb = floor(ys);
    float dxs = xs - xb, dys = ys - yb;
    uint xp = nzWarpPrime(xb, 0), yp = nzWarpPrime(yb, 1);
    bool x_ge_y = dxs >= dys;
    float unskew_delta = -0.211324871 * (dxs + dys);
    float dx0 = dxs + unskew_delta, dy0 = dys + unskew_delta;
    float dx1 = (x_ge_y ? dx0 : dx0 + 1.0) - 0.788675129;
    float dy1 = (x_ge_y ? dy0 + 1.0 : dy0) - 0.788675129;
    float dx2 = dx0 - 0.577350259, dy2 = dy0 - 0.577350259;
    float falloff0 = (0.5 - dy0 * dy0) - dx0 * dx0;
    float falloff1 = (0.5 - dy1 * dy1) - dx1 * dx1;
    float falloff2 = falloff0 + (unskew_delta * -3.15470052 + -0.666666687);
    falloff0 = nzWarpPow4(max(falloff0, 0.0));
    falloff1 = nzWarpPow4(max(falloff1, 0.0));
    falloff2 = nzWarpPow4(max(falloff2, 0.0));
    vec4 value = vec4(0.0);
    nzWarpContribution(2, outr, nzWarpHash(seed, uvec4(xp, yp, 0u, 0u), 2), vec4(dx0, dy0, 0.0, 0.0), falloff0, value);
    nzWarpContribution(2, outr, nzWarpHash(seed, uvec4(x_ge_y ? xp + NZ_PRIMES[0] : xp, x_ge_y ? yp : yp + NZ_PRIMES[1], 0u, 0u), 2), vec4(dx1, dy1, 0.0, 0.0), falloff1, value);
    nzWarpContribution(2, outr, nzWarpHash(seed, uvec4(xp + NZ_PRIMES[0], yp + NZ_PRIMES[1], 0u, 0u), 2), vec4(dx2, dy2, 0.0, 0.0), falloff2, value);
    return nzWarpFinish(2, value, outr ? 24.9592133 : 70.148056, axis, amp, q);
}

float nzWarpSimplex3(bool outr, uint seed, float amp, vec4 x, vec4 axis, inout vec4 q) {
    float skew_delta = 0.333333343 * (x.x + x.y + x.z);
    float xs = x.x + skew_delta, ys = x.y + skew_delta, zs = x.z + skew_delta;
    float xb = floor(xs), yb = floor(ys), zb = floor(zs);
    float dxs = xs - xb, dys = ys - yb, dzs = zs - zb;
    uint xp = nzWarpPrime(xb, 0), yp = nzWarpPrime(yb, 1), zp = nzWarpPrime(zb, 2);
    bool x_ge_y = dxs >= dys, y_ge_z = dys >= dzs, x_ge_z = dxs >= dzs;
    float unskew_delta = -0.5 * (dxs + dys + dzs);
    float dx0 = dxs + unskew_delta, dy0 = dys + unskew_delta, dz0 = dzs + unskew_delta;
    bool mask_x1 = x_ge_y && x_ge_z;
    bool mask_y1 = y_ge_z && !x_ge_y;
    bool mask_z1 = x_ge_z || y_ge_z;
    bool nmask_x2 = x_ge_y || x_ge_z;
    bool nmask_y2 = x_ge_y && !y_ge_z;
    bool nmask_z2 = x_ge_z && y_ge_z;
    float dx3 = dx0 - -0.5, dy3 = dy0 - -0.5, dz3 = dz0 - -0.5;
    float dx1 = mask_x1 ? dx3 - 1.0 : dx3;
    float dy1 = mask_y1 ? dy3 - 1.0 : dy3;
    float dz1 = mask_z1 ? dz3 : dz3 - 1.0;
    float dx2 = nmask_x2 ? dx0 : dx0 + 1.0;
    float dy2 = nmask_y2 ? dy0 + 1.0 : dy0;
    float dz2 = nmask_z2 ? dz0 + 1.0 : dz0;
    float falloff0 = ((0.6 - dx0 * dx0) - dy0 * dy0) - dz0 * dz0;
    float falloff1 = ((0.6 - dx1 * dx1) - dy1 * dy1) - dz1 * dz1;
    float falloff2 = ((0.6 - dx2 * dx2) - dy2 * dy2) - dz2 * dz2;
    float falloff3 = falloff0 - (unskew_delta + 0.75);
    falloff0 = nzWarpPow4(max(falloff0, 0.0));
    falloff1 = nzWarpPow4(max(falloff1, 0.0));
    falloff2 = nzWarpPow4(max(falloff2, 0.0));
    falloff3 = nzWarpPow4(max(falloff3, 0.0));
    uint px = NZ_PRIMES[0], py = NZ_PRIMES[1], pz = NZ_PRIMES[2];
    vec4 value = vec4(0.0);
    nzWarpContribution(3, outr, nzWarpHash(seed, uvec4(xp, yp, zp, 0u), 3), vec4(dx0, dy0, dz0, 0.0), falloff0, value);
    nzWarpContribution(3, outr, nzWarpHash(seed, uvec4(mask_x1 ? xp + px : xp, mask_y1 ? yp + py : yp, mask_z1 ? zp : zp + pz, 0u), 3), vec4(dx1, dy1, dz1, 0.0), falloff1, value);
    nzWarpContribution(3, outr, nzWarpHash(seed, uvec4(nmask_x2 ? xp + px : xp, nmask_y2 ? yp : yp + py, nmask_z2 ? zp : zp + pz, 0u), 3), vec4(dx2, dy2, dz2, 0.0), falloff2, value);
    nzWarpContribution(3, outr, nzWarpHash(seed, uvec4(xp + px, yp + py, zp + pz, 0u), 3), vec4(dx3, dy3, dz3, 0.0), falloff3, value);
    if (outr) {
        float delta = -1.0 * (value.x + value.y + value.z);
        value.xyz += delta;
    }
    return nzWarpFinish(3, value, outr ? 23.1183491 : 16.2816315, axis, amp, q);
}

float nzWarpSimplex4(bool outr, uint seed, float amp, vec4 x, vec4 axis, inout vec4 q) {
    float skew_delta = 0.309017003 * (x.x + x.y + x.z + x.w);
    vec4 skewed = x + skew_delta;
    vec4 base = floor(skewed);
    vec4 fr = skewed - base;
    uvec4 primed = uvec4(0u);
    for (int i = 0; i < 4; i++) { primed[i] = nzWarpPrime(base[i], i); }
    float unskew_delta = -0.138196602 * (fr.x + fr.y + fr.z + fr.w);
    vec4 d0 = fr + unskew_delta;
    int rank[4] = int[4](0, 0, 0, 0);
    for (int i = 0; i < 4; i++) {
        for (int j = i + 1; j < 4; j++) {
            if (d0[i] >= d0[j]) { rank[i] += 1; } else { rank[j] += 1; }
        }
    }
    vec4 d[5];
    bool masks[12];
    d[0] = d0;
    for (int k = 0; k < 3; k++) {
        float off = k == 0 ? -0.138196602 : (k == 1 ? -0.276393205 : -0.414589792);
        for (int i = 0; i < 4; i++) {
            bool m = rank[i] > 2 - k;
            masks[k * 4 + i] = m;
            d[k + 1][i] = (m ? d0[i] - 1.0 : d0[i]) - off;
        }
    }
    d[4] = d0 - 0.44721359;
    float falloff[5];
    for (int k = 0; k < 4; k++) {
        falloff[k] = ((((0.6 - d[k].x * d[k].x) - d[k].y * d[k].y) - d[k].z * d[k].z) - d[k].w * d[k].w);
    }
    falloff[4] = falloff[0] + (unskew_delta * -2.8944273 + -0.800000012);
    for (int k = 0; k < 5; k++) { falloff[k] = nzWarpPow4(max(falloff[k], 0.0)); }
    vec4 value = vec4(0.0);
    nzWarpContribution(4, outr, nzWarpHash(seed, primed, 4), d[0], falloff[0], value);
    for (int k = 0; k < 3; k++) {
        uvec4 stepped = primed;
        for (int i = 0; i < 4; i++) { if (masks[k * 4 + i]) { stepped[i] = primed[i] + NZ_PRIMES[i]; } }
        nzWarpContribution(4, outr, nzWarpHash(seed, stepped, 4), d[k + 1], falloff[k + 1], value);
    }
    uvec4 far = primed;
    for (int i = 0; i < 4; i++) { far[i] = primed[i] + NZ_PRIMES[i]; }
    nzWarpContribution(4, outr, nzWarpHash(seed, far, 4), d[4], falloff[4], value);
    return nzWarpFinish(4, value, outr ? 23.7963524 : 30.8816185, axis, amp, q);
}

float nzWarpSuper2(bool outr, uint seed, float amp, vec4 x, vec4 axis, inout vec4 q) {
    const float R = 0.666666687;
    float skew_delta = 0.366025418 * (x.x + x.y);
    float xs = x.x + skew_delta, ys = x.y + skew_delta;
    float xb = floor(xs), yb = floor(ys);
    float dxs = xs - xb, dys = ys - yb;
    uint xp = nzWarpPrime(xb, 0), yp = nzWarpPrime(yb, 1);
    uint px = NZ_PRIMES[0], py = NZ_PRIMES[1];
    uint px2 = px + px, py2 = py + py;
    bool forward_xy = dxs + dys > 1.0;
    float boundary = forward_xy ? -1.0 : 0.0;
    bool forward_x = (dxs * -2.0 + dys) < boundary;
    bool forward_y = (dys * -2.0 + dxs) < boundary;
    float unskew_delta = -0.211324871 * (dxs + dys);
    float dx_base = dxs + unskew_delta, dy_base = dys + unskew_delta;
    vec4 value = vec4(0.0);
    float falloff_base0 = (R - dy_base * dy_base) - dx_base * dx_base;
    nzWarpContribution(2, outr, nzWarpHash(seed, uvec4(xp, yp, 0u, 0u), 2), vec4(dx_base, dy_base, 0.0, 0.0), nzWarpPow4(falloff_base0), value);
    {
        float f = unskew_delta * -3.15470052 + (falloff_base0 - R);
        nzWarpContribution(2, outr, nzWarpHash(seed, uvec4(xp + px, yp + py, 0u, 0u), 2), vec4(dx_base - 0.577350259, dy_base - 0.577350259, 0.0, 0.0), nzWarpPow4(f), value);
    }
    float xy_delta = forward_xy ? 0.788675129 : 0.211324871;
    dx_base -= xy_delta;
    dy_base -= xy_delta;
    {
        uint xh = forward_x ? xp + px2 : xp;
        xh = forward_xy ? xh : xh - px;
        uint yh = forward_xy ? yp + py : yp;
        float dx = dx_base - (forward_x ? 0.577350259 : -1.0);
        float dy = forward_x ? dy_base - -0.422649741 : dy_base;
        float f = max((R - dy * dy) - dx * dx, 0.0);
        nzWarpContribution(2, outr, nzWarpHash(seed, uvec4(xh, yh, 0u, 0u), 2), vec4(dx, dy, 0.0, 0.0), nzWarpPow4(f), value);
    }
    {
        uint xh = forward_xy ? xp + px : xp;
        uint yh = forward_y ? yp + py2 : yp;
        yh = forward_xy ? yh : yh - py;
        float dx = forward_y ? dx_base - -0.422649741 : dx_base;
        float dy = dy_base - (forward_y ? 0.577350259 : -1.0);
        float f = max((R - dy * dy) - dx * dx, 0.0);
        nzWarpContribution(2, outr, nzWarpHash(seed, uvec4(xh, yh, 0u, 0u), 2), vec4(dx, dy, 0.0, 0.0), nzWarpPow4(f), value);
    }
    return nzWarpFinish(2, value, outr ? 4.64496851 : 12.8144531, axis, amp, q);
}

float nzWarpSuper3(bool outr, uint seed, float amp, vec4 x, vec4 axis, inout vec4 q) {
    float skew_delta = 0.333333343 * (x.x + x.y + x.z);
    vec4 skewed = x + skew_delta;
    vec4 base = floor(skewed);
    vec4 fr = skewed - base;
    {
        float twice_delta = -0.25 * (fr.x + fr.y + fr.z);
        float nx = fr.x + twice_delta, ny = fr.y + twice_delta, nz = fr.z + twice_delta;
        float nxyz = -twice_delta;
        float max_score = 0.375;
        int bits = nxyz > max_score ? -1 : 0;
        max_score = max(max_score, nxyz);
        nzWarpConsider(max_score, bits, nx, 1);
        nzWarpConsider(max_score, bits, ny, 2);
        nzWarpConsider(max_score, bits, nz, 4);
        max_score += 0.125 - nxyz;
        nzWarpConsider(max_score, bits, -nz, 3);
        nzWarpConsider(max_score, bits, -ny, 5);
        nzWarpConsider(max_score, bits, -nx, 6);
        for (int i = 0; i < 3; i++) {
            if ((bits & (1 << i)) != 0) { base[i] += 1.0; fr[i] -= 1.0; }
        }
    }
    uvec4 primed = uvec4(0u);
    for (int i = 0; i < 3; i++) { primed[i] = nzWarpPrime(base[i], i); }
    float skewed_sum = fr.x + fr.y + fr.z;
    float twice_delta = -0.25 * skewed_sum;
    vec4 normal = fr + twice_delta;
    float nxyz = -twice_delta;
    float unskew_delta = -0.5 * skewed_sum;
    vec4 db = fr + unskew_delta;
    float coordinate_sum = -0.5 * skewed_sum;
    vec4 value = vec4(0.0);
    float fb0 = (((0.75 - db.x * db.x) - db.y * db.y) - db.z * db.z) * 0.5;
    float stem_a = fb0 - 0.375;
    float stem_b = fb0 - 0.5;
    nzWarpContribution(3, outr, nzWarpHash(seed, primed, 3), db, (fb0 * fb0) * (fb0 * fb0), value);
    {
        bool ng = nxyz < 0.0;
        uvec4 moved = primed;
        for (int i = 0; i < 3; i++) { moved[i] = ng ? primed[i] - NZ_PRIMES[i] : primed[i] + NZ_PRIMES[i]; }
        float offset = ng ? 0.5 : -0.5;
        float fb = max(offset * coordinate_sum + stem_a, 0.0);
        vec4 d = vec4(db.x - offset, db.y - offset, db.z - offset, 0.0);
        nzWarpContribution(3, outr, nzWarpHash(seed, moved, 3), d, (fb * fb) * (fb * fb), value);
    }
    for (int k = 0; k < 3; k++) {
        bool ng = nxyz < normal[k];
        uvec4 moved = primed;
        for (int i = 0; i < 3; i++) {
            if (i != k) { moved[i] = ng ? primed[i] - NZ_PRIMES[i] : primed[i] + NZ_PRIMES[i]; }
        }
        float offset0 = ng ? 1.0 : -1.0;
        float fb = min(nzWarpFlip(db[k], ng) - stem_b, 0.0);
        vec4 d = db;
        d[k] = db[k] - offset0;
        nzWarpContribution(3, outr, nzWarpHash(seed, moved, 3), d, (fb * fb) * (fb * fb), value);
    }
    for (int k = 0; k < 3; k++) {
        bool ng = normal[k] < 0.0;
        uvec4 moved = primed;
        moved[k] = ng ? primed[k] - NZ_PRIMES[k] : primed[k] + NZ_PRIMES[k];
        float offset0 = ng ? 0.5 : -0.5;
        float fb = max((offset0 * coordinate_sum + stem_a) + nzWarpFlip(db[k], ng), 0.0);
        vec4 d = vec4(0.0);
        for (int i = 0; i < 3; i++) { d[i] = i == k ? db[i] + offset0 : db[i] - offset0; }
        nzWarpContribution(3, outr, nzWarpHash(seed, moved, 3), d, (fb * fb) * (fb * fb), value);
    }
    if (outr) {
        float delta = -0.666666687 * (value.x + value.y + value.z);
        value.xyz += delta;
    }
    return nzWarpFinish(3, value, outr ? 102.344109 : 37.6369858, axis, amp, q);
}

// One vertex of the 4D SuperSimplex: the axes of the bits of moved step by the sign of ng
void nzWarpSuper4Vertex(bool outr, uint seed, int moved, bool ng, uvec4 primed, vec4 db, float cs, float stem_a, float stem_b, inout vec4 value) {
    int count = 0;
    for (int i = 0; i < 4; i++) { if (((moved >> i) & 1) != 0) { count += 1; } }
    uvec4 stepped = primed;
    for (int i = 0; i < 4; i++) {
        if (((moved >> i) & 1) != 0) { stepped[i] = ng ? primed[i] - NZ_PRIMES[i] : primed[i] + NZ_PRIMES[i]; }
    }
    float off1 = nzWarpFlip(NZW_OFF1[count], ng);
    float off0 = nzWarpFlip(NZW_OFF0[count], ng);
    float fb = 0.0;
    if (count == 4) {
        fb = max(off1 * cs + stem_a, 0.0);
    } else if (count == 3) {
        int unmoved = 0;
        for (int i = 0; i < 4; i++) { if (((moved >> i) & 1) == 0) { unmoved = i; } }
        fb = max((off1 * cs + stem_b) - nzWarpFlip(db[unmoved], ng), 0.0);
    } else if (count == 2) {
        float sum = 0.0;
        bool first = true;
        for (int i = 0; i < 4; i++) {
            if (((moved >> i) & 1) == 0) { continue; }
            sum = first ? db[i] : sum + db[i];
            first = false;
        }
        fb = max((off0 * cs + stem_b) + nzWarpFlip(sum, ng), 0.0);
    } else {
        int ax = 0;
        for (int i = 0; i < 4; i++) { if (((moved >> i) & 1) != 0) { ax = i; } }
        fb = max((off0 * cs + stem_a) + nzWarpFlip(db[ax], ng), 0.0);
    }
    vec4 d = vec4(0.0);
    for (int i = 0; i < 4; i++) { d[i] = db[i] - (((moved >> i) & 1) != 0 ? off1 : off0); }
    nzWarpContribution(4, outr, nzWarpHash(seed, stepped, 4), d, (fb * fb) * (fb * fb), value);
}

float nzWarpSuper4(bool outr, uint seed, float amp, vec4 x, vec4 axis, inout vec4 q) {
    float skew_delta = 0.309017003 * (x.x + x.y + x.z + x.w);
    vec4 skewed = x + skew_delta;
    vec4 base = floor(skewed);
    vec4 fr = skewed - base;
    {
        float twice_delta = -0.200000003 * (fr.x + fr.y + fr.z + fr.w);
        float nx = fr.x + twice_delta, ny = fr.y + twice_delta, nz = fr.z + twice_delta, nw = fr.w + twice_delta;
        float nxyzw = -twice_delta;
        float max_score = 0.6 - nxyzw;
        int bits = 0.2 > max_score ? -1 : 0;
        max_score = max(max_score, 0.2);
        nzWarpConsider(max_score, bits, -nw, 7);
        nzWarpConsider(max_score, bits, -nz, 11);
        nzWarpConsider(max_score, bits, -ny, 13);
        nzWarpConsider(max_score, bits, -nx, 14);
        max_score += nxyzw - 0.2;
        nzWarpConsider(max_score, bits, nx, 1);
        nzWarpConsider(max_score, bits, ny, 2);
        nzWarpConsider(max_score, bits, nz, 4);
        nzWarpConsider(max_score, bits, nw, 8);
        max_score += 0.2 - nx;
        nzWarpConsider(max_score, bits, ny, 3);
        nzWarpConsider(max_score, bits, nz, 5);
        nzWarpConsider(max_score, bits, nw, 9);
        max_score += nx;
        nzWarpConsider(max_score, bits, ny + nz, 6);
        max_score -= nw;
        nzWarpConsider(max_score, bits, ny, 10);
        nzWarpConsider(max_score, bits, nz, 12);
        for (int i = 0; i < 4; i++) {
            if ((bits & (1 << i)) != 0) { base[i] += 1.0; fr[i] -= 1.0; }
        }
    }
    uvec4 primed = uvec4(0u);
    for (int i = 0; i < 4; i++) { primed[i] = nzWarpPrime(base[i], i); }
    float skewed_sum = fr.x + fr.y + fr.z + fr.w;
    float twice_delta = -0.200000003 * skewed_sum;
    vec4 normal = fr + twice_delta;
    float nxyzw = -twice_delta;
    float unskew_delta = -0.138196602 * skewed_sum;
    vec4 db = fr + unskew_delta;
    float cs = 0.44721359 * skewed_sum;
    vec4 value = vec4(0.0);
    float fb0 = ((((0.800000012 - db.x * db.x) - db.y * db.y) - db.z * db.z) - db.w * db.w) * 0.5;
    float stem_a = fb0 - 0.4;
    float stem_b = fb0 - 0.6;
    nzWarpContribution(4, outr, nzWarpHash(seed, primed, 4), db, (fb0 * fb0) * (fb0 * fb0), value);
    nzWarpSuper4Vertex(outr, seed, 15, nxyzw < 0.0, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 7, nxyzw < normal.w, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 11, nxyzw < normal.z, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 13, nxyzw < normal.y, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 14, nxyzw < normal.x, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 1, normal.x < 0.0, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 3, normal.x < -normal.y, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 5, normal.x < -normal.z, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 9, normal.x < -normal.w, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 2, normal.y < 0.0, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 6, normal.y < -normal.z, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 10, normal.y < -normal.w, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 4, normal.z < 0.0, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 12, normal.z < -normal.w, primed, db, cs, stem_a, stem_b, value);
    nzWarpSuper4Vertex(outr, seed, 8, normal.w < 0.0, primed, db, cs, stem_a, stem_b, value);
    return nzWarpFinish(4, value, outr ? 81.470192 : 48.8005829, axis, amp, q);
}
`

// The statement that moves `q` by the warp node `warp` (the position `x` is already multiplied by its frequency); the offset's squared length goes to `strength` when given
@(private = "file")
warpStepCode :: proc(warp: ^Node, dims: int, seed, amp, x: string, strength: string) -> (code: string, ok: bool) {
    v: ^[MAX_VARS]Var = &warp.vars
    axis: [4]f32
    for i in 0 ..< dims { axis[i] = v[2 + i].f }
    axis_code: string = fmt.tprintf("vec4(%s, %s, %s, %s)", lit(axis[0]), lit(axis[1]), lit(axis[2]), lit(axis[3]))
    seeded: string = fmt.tprintf("%s + uint(%d)", seed, v[1].i)
    outer: string = "true" if v[6].i == 1 else "false"
    call: string
    #partial switch warp.kind {
    case .DomainWarpGradient: call = fmt.tprintf("nzWarpGradient(%d, %s, %s, %s, %s, q)", dims, seeded, amp, x, axis_code)
    case .DomainWarpSimplex: call = fmt.tprintf("nzWarpSimplex%d(%s, %s, %s, %s, %s, q)", dims, outer, seeded, amp, x, axis_code)
    case .DomainWarpSuperSimplex: call = fmt.tprintf("nzWarpSuper%d(%s, %s, %s, %s, %s, q)", dims, outer, seeded, amp, x, axis_code)
    case: return "", false
    }
    if len(strength) > 0 { return fmt.tprintf("%s = %s;", strength, call), true }
    return fmt.tprintf("%s;", call), true
}

glslWarp :: proc(g: ^Generator, node: ^Node, dims: int, b: ^strings.Builder) {
    #partial switch node.kind {
    case .DomainWarpSimplex, .DomainWarpSuperSimplex, .DomainWarpGradient:
        amp: string = hybridCode(g, node, 0, dims)
        step, ok := warpStepCode(node, dims, "seed", "amp", "x", "")
        if !ok { g.failed = true; return }
        fmt.sbprintf(b, "    float amp = %s;\n    vec4 q = p;\n    vec4 x = p * %s;\n    %s\n", amp, lit(node.derived[0]), step)
        fmt.sbprintf(b, "    return %s;\n", lookupCode(g, node, 0, dims, "q"))
    case .DomainWarpFractalProgressive, .DomainWarpFractalIndependent:
        warp_id: i32 = node.lookups[0]
        if warp_id == NONE {
            fmt.sbprintf(b, "    return 0.0;\n")
            return
        }
        warp: ^Node = &g.noise.nodes[warp_id]
        step, ok := warpStepCode(warp, dims, "seeded", "amp", "x", "strength")
        if !ok { g.failed = true; return }
        amp: string = hybridCode(g, warp, 0, dims)
        weighted: string = hybridCode(g, node, 1, dims)
        gain: string = hybridCode(g, node, 0, dims)
        fmt.sbprintf(b, "    float amp = %s, weighted = %s, gain = %s;\n", amp, weighted, gain)
        fmt.sbprintf(b, "    float freq = %s;\n    uint seeded = seed;\n    vec4 q = p;\n    float strength = 0.0;\n", lit(warp.derived[0]))
        fmt.sbprintf(b, "    for (int octave = 0; octave < %d; octave++) {{\n", node.vars[0].i)
        fmt.sbprintf(b, "        if (octave > 0) {{\n            strength = sqrt(strength);\n            seeded += 1u;\n            freq *= %s;\n", lit(node.vars[1].f))
        fmt.sbprintf(b, "            amp *= 1.0 + weighted * ((1.0 - strength) - 1.0);\n            amp *= gain;\n        }}\n")
        fmt.sbprintf(b, "        vec4 x = %s * freq;\n        %s\n    }}\n", "q" if node.kind == .DomainWarpFractalProgressive else "p", step)
        fmt.sbprintf(b, "    return %s;\n", lookupCode(g, warp, 0, dims, "q"))
    }
}
