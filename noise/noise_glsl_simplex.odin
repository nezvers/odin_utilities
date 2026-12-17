package noise

import "core:fmt"
import "core:strings"

// GLSL for simplex and super simplex: the code of noise_simplex.odin one lane at a time. `GLSL_SIMPLEX` is added to the shader before the node functions; the node function scales the position and the output
// range like the CPU does. The constants are the f32 values the CPU rounds its f64 expressions to (written out, GLSL has no f64 on every GPU). The gradients are the ones of the shader prelude (nzGradient2/3/4).

GLSL_SIMPLEX :: `
const float NZS2_SKEW = 0.366025418;
const float NZS2_U = -0.211324871;
const float NZS2_U1 = 0.788675129;
const float NZS2_U21 = 0.577350259;
const float NZS2_C = -3.15470052;
const float NZS2_2U = -0.422649741;
const float NZS4_SKEW = 0.309017003;
const float NZS4_U = -0.138196602;
const float NZS4_U2 = -0.276393205;
const float NZS4_U3 = -0.414589792;
const float NZS4_U41 = 0.44721359;
const float NZS4_C = -2.8944273;
const float NZS4_3U1 = 0.585410178;
const float NZS4_U1 = 0.861803412;
const float NZS4_2U1 = 0.723606825;
const float NZS4_2U = -0.276393205;
const float NZS4_DA = 0.800000012;
const float NZS4_DAH = 0.400000006;
const float NZS4_DBH = 0.600000024;
const float NZS4_F = 0.600000024;
const float NZSS2_F = 0.666666687;
float nzSimplexSign(float v, bool m) { return m ? -v : v; }
uint nzSimplexStep(bool m, uint prime) { return m ? 0u - prime : prime; }
uint nzSimplexBase(float v, uint prime) { return uint(int(v)) * prime; }
float nzSimplexFall(float v) { return (v * v) * (v * v); }
uint nzSimplexHash(uint s, uint a, uint b) { uint h = (s ^ a ^ b) * NZ_MULT; return (h >> 15) ^ h; }
uint nzSimplexHash(uint s, uint a, uint b, uint c) { uint h = (s ^ a ^ b ^ c) * NZ_MULT; return (h >> 15) ^ h; }
uint nzSimplexHash(uint s, uint a, uint b, uint c, uint d) { uint h = (s ^ a ^ b ^ c ^ d) * NZ_MULT; return (h >> 15) ^ h; }
void nzSimplexConsider(inout float maxScore, inout int bits, float score, int b) {
    if (score > maxScore) { bits = b; }
    maxScore = max(maxScore, score);
}

float nzSimplex2(vec4 q, uint seed) {
    float skewDelta = NZS2_SKEW * (q.x + q.y);
    float xs = q.x + skewDelta, ys = q.y + skewDelta;
    float xb = floor(xs), yb = floor(ys);
    float dxs = xs - xb, dys = ys - yb;
    uint xp = nzSimplexBase(xb, NZ_PRIMES[0]), yp = nzSimplexBase(yb, NZ_PRIMES[1]);
    bool xGeY = dxs >= dys;
    float unskew = NZS2_U * (dxs + dys);
    float dx0 = dxs + unskew, dy0 = dys + unskew;
    float dx1 = (xGeY ? dx0 : dx0 + 1.0) - NZS2_U1;
    float dy1 = (xGeY ? dy0 + 1.0 : dy0) - NZS2_U1;
    float dx2 = dx0 - NZS2_U21, dy2 = dy0 - NZS2_U21;
    float f0 = 0.5 - dy0 * dy0 - dx0 * dx0;
    float f1 = 0.5 - dy1 * dy1 - dx1 * dx1;
    float f2 = f0 + (unskew * NZS2_C + -0.666666687);
    f0 = nzSimplexFall(max(f0, 0.0));
    f1 = nzSimplexFall(max(f1, 0.0));
    f2 = nzSimplexFall(max(f2, 0.0));
    float g0 = nzGradient2(nzSimplexHash(seed, xp, yp), dx0, dy0);
    float g1 = nzGradient2(nzSimplexHash(seed, xGeY ? xp + NZ_PRIMES[0] : xp, xGeY ? yp : yp + NZ_PRIMES[1]), dx1, dy1);
    float g2 = nzGradient2(nzSimplexHash(seed, xp + NZ_PRIMES[0], yp + NZ_PRIMES[1]), dx2, dy2);
    return g0 * f0 + (g1 * f1 + g2 * f2);
}

float nzSimplex3(vec4 q, uint seed) {
    float skewDelta = 0.333333343 * (q.x + q.y + q.z);
    float xs = q.x + skewDelta, ys = q.y + skewDelta, zs = q.z + skewDelta;
    float xb = floor(xs), yb = floor(ys), zb = floor(zs);
    float dxs = xs - xb, dys = ys - yb, dzs = zs - zb;
    uint xp = nzSimplexBase(xb, NZ_PRIMES[0]), yp = nzSimplexBase(yb, NZ_PRIMES[1]), zp = nzSimplexBase(zb, NZ_PRIMES[2]);
    bool xGeY = dxs >= dys, yGeZ = dys >= dzs, xGeZ = dxs >= dzs;
    float unskew = -0.5 * (dxs + dys + dzs);
    float dx0 = dxs + unskew, dy0 = dys + unskew, dz0 = dzs + unskew;
    bool maskX1 = xGeY && xGeZ, maskY1 = yGeZ && !xGeY, maskZ1 = xGeZ || yGeZ;
    bool nMaskX2 = xGeY || xGeZ, nMaskY2 = xGeY && !yGeZ, nMaskZ2 = xGeZ && yGeZ;
    float dx3 = dx0 - -0.5, dy3 = dy0 - -0.5, dz3 = dz0 - -0.5;
    float dx1 = maskX1 ? dx3 - 1.0 : dx3;
    float dy1 = maskY1 ? dy3 - 1.0 : dy3;
    float dz1 = maskZ1 ? dz3 : dz3 - 1.0;
    float dx2 = nMaskX2 ? dx0 : dx0 + 1.0;
    float dy2 = nMaskY2 ? dy0 + 1.0 : dy0;
    float dz2 = nMaskZ2 ? dz0 + 1.0 : dz0;
    float f0 = 0.600000024 - dx0 * dx0 - dy0 * dy0 - dz0 * dz0;
    float f1 = 0.600000024 - dx1 * dx1 - dy1 * dy1 - dz1 * dz1;
    float f2 = 0.600000024 - dx2 * dx2 - dy2 * dy2 - dz2 * dz2;
    float f3 = f0 - (unskew + 0.75);
    f0 = nzSimplexFall(max(f0, 0.0));
    f1 = nzSimplexFall(max(f1, 0.0));
    f2 = nzSimplexFall(max(f2, 0.0));
    f3 = nzSimplexFall(max(f3, 0.0));
    uint px = NZ_PRIMES[0], py = NZ_PRIMES[1], pz = NZ_PRIMES[2];
    float g0 = nzGradient3(nzSimplexHash(seed, xp, yp, zp), dx0, dy0, dz0);
    float g1 = nzGradient3(nzSimplexHash(seed, maskX1 ? xp + px : xp, maskY1 ? yp + py : yp, maskZ1 ? zp : zp + pz), dx1, dy1, dz1);
    float g2 = nzGradient3(nzSimplexHash(seed, nMaskX2 ? xp + px : xp, nMaskY2 ? yp : yp + py, nMaskZ2 ? zp : zp + pz), dx2, dy2, dz2);
    float g3 = nzGradient3(nzSimplexHash(seed, xp + px, yp + py, zp + pz), dx3, dy3, dz3);
    return g3 * f3 + (g2 * f2 + (g1 * f1 + g0 * f0));
}

float nzSimplex4(vec4 q, uint seed) {
    float skewDelta = NZS4_SKEW * (q.x + q.y + q.z + q.w);
    float xs = q.x + skewDelta, ys = q.y + skewDelta, zs = q.z + skewDelta, ws = q.w + skewDelta;
    float xb = floor(xs), yb = floor(ys), zb = floor(zs), wb = floor(ws);
    float dxs = xs - xb, dys = ys - yb, dzs = zs - zb, dws = ws - wb;
    uint xp = nzSimplexBase(xb, NZ_PRIMES[0]), yp = nzSimplexBase(yb, NZ_PRIMES[1]), zp = nzSimplexBase(zb, NZ_PRIMES[2]), wp = nzSimplexBase(wb, NZ_PRIMES[3]);
    float unskew = NZS4_U * (dxs + dys + dzs + dws);
    float dx0 = dxs + unskew, dy0 = dys + unskew, dz0 = dzs + unskew, dw0 = dws + unskew;
    int rx = 0, ry = 0, rz = 0, rw = 0;
    if (dx0 >= dy0) { rx++; } else { ry++; }
    if (dx0 >= dz0) { rx++; } else { rz++; }
    if (dx0 >= dw0) { rx++; } else { rw++; }
    if (dy0 >= dz0) { ry++; } else { rz++; }
    if (dy0 >= dw0) { ry++; } else { rw++; }
    if (dz0 >= dw0) { rz++; } else { rw++; }
    bool mx1 = rx > 2, my1 = ry > 2, mz1 = rz > 2, mw1 = rw > 2;
    bool mx2 = rx > 1, my2 = ry > 1, mz2 = rz > 1, mw2 = rw > 1;
    bool mx3 = rx > 0, my3 = ry > 0, mz3 = rz > 0, mw3 = rw > 0;
    float dx1 = (mx1 ? dx0 - 1.0 : dx0) - NZS4_U, dy1 = (my1 ? dy0 - 1.0 : dy0) - NZS4_U, dz1 = (mz1 ? dz0 - 1.0 : dz0) - NZS4_U, dw1 = (mw1 ? dw0 - 1.0 : dw0) - NZS4_U;
    float dx2 = (mx2 ? dx0 - 1.0 : dx0) - NZS4_U2, dy2 = (my2 ? dy0 - 1.0 : dy0) - NZS4_U2, dz2 = (mz2 ? dz0 - 1.0 : dz0) - NZS4_U2, dw2 = (mw2 ? dw0 - 1.0 : dw0) - NZS4_U2;
    float dx3 = (mx3 ? dx0 - 1.0 : dx0) - NZS4_U3, dy3 = (my3 ? dy0 - 1.0 : dy0) - NZS4_U3, dz3 = (mz3 ? dz0 - 1.0 : dz0) - NZS4_U3, dw3 = (mw3 ? dw0 - 1.0 : dw0) - NZS4_U3;
    float dx4 = dx0 - NZS4_U41, dy4 = dy0 - NZS4_U41, dz4 = dz0 - NZS4_U41, dw4 = dw0 - NZS4_U41;
    float r = NZS4_F;
    float f0 = r - dx0 * dx0 - dy0 * dy0 - dz0 * dz0 - dw0 * dw0;
    float f1 = r - dx1 * dx1 - dy1 * dy1 - dz1 * dz1 - dw1 * dw1;
    float f2 = r - dx2 * dx2 - dy2 * dy2 - dz2 * dz2 - dw2 * dw2;
    float f3 = r - dx3 * dx3 - dy3 * dy3 - dz3 * dz3 - dw3 * dw3;
    float f4 = f0 + (unskew * NZS4_C + -0.800000012);
    f0 = nzSimplexFall(max(f0, 0.0));
    f1 = nzSimplexFall(max(f1, 0.0));
    f2 = nzSimplexFall(max(f2, 0.0));
    f3 = nzSimplexFall(max(f3, 0.0));
    f4 = nzSimplexFall(max(f4, 0.0));
    uint px = NZ_PRIMES[0], py = NZ_PRIMES[1], pz = NZ_PRIMES[2], pw = NZ_PRIMES[3];
    float g0 = nzGradient4(nzSimplexHash(seed, xp, yp, zp, wp), dx0, dy0, dz0, dw0);
    float g1 = nzGradient4(nzSimplexHash(seed, mx1 ? xp + px : xp, my1 ? yp + py : yp, mz1 ? zp + pz : zp, mw1 ? wp + pw : wp), dx1, dy1, dz1, dw1);
    float g2 = nzGradient4(nzSimplexHash(seed, mx2 ? xp + px : xp, my2 ? yp + py : yp, mz2 ? zp + pz : zp, mw2 ? wp + pw : wp), dx2, dy2, dz2, dw2);
    float g3 = nzGradient4(nzSimplexHash(seed, mx3 ? xp + px : xp, my3 ? yp + py : yp, mz3 ? zp + pz : zp, mw3 ? wp + pw : wp), dx3, dy3, dz3, dw3);
    float g4 = nzGradient4(nzSimplexHash(seed, xp + px, yp + py, zp + pz, wp + pw), dx4, dy4, dz4, dw4);
    return g0 * f0 + (g1 * f1 + (g2 * f2 + (g3 * f3 + g4 * f4)));
}

float nzSuperSimplex2(vec4 q, uint seed) {
    float skewDelta = NZS2_SKEW * (q.x + q.y);
    float xs = q.x + skewDelta, ys = q.y + skewDelta;
    float xb = floor(xs), yb = floor(ys);
    float dxs = xs - xb, dys = ys - yb;
    uint xp = nzSimplexBase(xb, NZ_PRIMES[0]), yp = nzSimplexBase(yb, NZ_PRIMES[1]);
    uint px = NZ_PRIMES[0], py = NZ_PRIMES[1];
    bool forwardXY = (dxs + dys) > 1.0;
    float boundary = forwardXY ? -1.0 : 0.0;
    bool forwardX = (dxs * -2.0 + dys) < boundary;
    bool forwardY = (dys * -2.0 + dxs) < boundary;
    float unskew = NZS2_U * (dxs + dys);
    float dxB = dxs + unskew, dyB = dys + unskew;
    float value;
    float fb0 = NZSS2_F - dyB * dyB - dxB * dxB;
    value = nzSimplexFall(fb0) * nzGradient2(nzSimplexHash(seed, xp, yp), dxB, dyB);
    {
        float g = nzGradient2(nzSimplexHash(seed, xp + px, yp + py), dxB - NZS2_U21, dyB - NZS2_U21);
        float f = unskew * NZS2_C + (fb0 - NZSS2_F);
        value = nzSimplexFall(f) * g + value;
    }
    float xyDelta = forwardXY ? NZS2_U1 : 0.211324871;
    dxB -= xyDelta;
    dyB -= xyDelta;
    {
        uint a = forwardX ? xp + 2u * px : xp;
        uint hx = forwardXY ? a : a - px;
        uint hy = forwardXY ? yp + py : yp;
        float dx = dxB - (forwardX ? NZS2_U21 : -1.0);
        float dy = forwardX ? dyB - NZS2_2U : dyB;
        float g = nzGradient2(nzSimplexHash(seed, hx, hy), dx, dy);
        float f = max(NZSS2_F - dy * dy - dx * dx, 0.0);
        value = nzSimplexFall(f) * g + value;
    }
    {
        uint a = forwardY ? yp + 2u * py : yp;
        uint hy = forwardXY ? a : a - py;
        uint hx = forwardXY ? xp + px : xp;
        float dx = forwardY ? dxB - NZS2_2U : dxB;
        float dy = dyB - (forwardY ? NZS2_U21 : -1.0);
        float g = nzGradient2(nzSimplexHash(seed, hx, hy), dx, dy);
        float f = max(NZSS2_F - dy * dy - dx * dx, 0.0);
        value = nzSimplexFall(f) * g + value;
    }
    return value;
}

float nzSuperSimplex3(vec4 q, uint seed) {
    float skewDelta = 0.333333343 * (q.x + q.y + q.z);
    float xs = q.x + skewDelta, ys = q.y + skewDelta, zs = q.z + skewDelta;
    float xb = floor(xs), yb = floor(ys), zb = floor(zs);
    float dxs = xs - xb, dys = ys - yb, dzs = zs - zb;
    {
        float tw = -0.25 * (dxs + dys + dzs);
        float xn = dxs + tw, yn = dys + tw, zn = dzs + tw, xyzn = -tw;
        float maxScore = 0.375;
        int bits = xyzn > maxScore ? -1 : 0;
        maxScore = max(maxScore, xyzn);
        nzSimplexConsider(maxScore, bits, xn, 1);
        nzSimplexConsider(maxScore, bits, yn, 2);
        nzSimplexConsider(maxScore, bits, zn, 4);
        maxScore += 0.125 - xyzn;
        nzSimplexConsider(maxScore, bits, -zn, 3);
        nzSimplexConsider(maxScore, bits, -yn, 5);
        nzSimplexConsider(maxScore, bits, -xn, 6);
        bool mx = (bits & 1) != 0, my = (bits & 2) != 0, mz = (bits & 4) != 0;
        if (mx) { xb += 1.0; dxs -= 1.0; }
        if (my) { yb += 1.0; dys -= 1.0; }
        if (mz) { zb += 1.0; dzs -= 1.0; }
    }
    uint xp = nzSimplexBase(xb, NZ_PRIMES[0]), yp = nzSimplexBase(yb, NZ_PRIMES[1]), zp = nzSimplexBase(zb, NZ_PRIMES[2]);
    uint px = NZ_PRIMES[0], py = NZ_PRIMES[1], pz = NZ_PRIMES[2];
    float skewedSum = dxs + dys + dzs;
    float tw = -0.25 * skewedSum;
    float xn = dxs + tw, yn = dys + tw, zn = dzs + tw, xyzn = -tw;
    float unskew = -0.5 * skewedSum;
    float dxB = dxs + unskew, dyB = dys + unskew, dzB = dzs + unskew;
    float coordSum = -0.5 * skewedSum;
    float value, stemA, stemB;
    {
        float g = nzGradient3(nzSimplexHash(seed, xp, yp, zp), dxB, dyB, dzB);
        float fb = (0.75 - dxB * dxB - dyB * dyB - dzB * dzB) * 0.5;
        stemA = fb - 0.375;
        stemB = fb - 0.5;
        value = (fb * fb) * (fb * fb) * g;
    }
    {
        bool m = xyzn < 0.0;
        float offset = nzSimplexSign(-0.5, m);
        float g = nzGradient3(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp + nzSimplexStep(m, py), zp + nzSimplexStep(m, pz)), dxB - offset, dyB - offset, dzB - offset);
        float fb = max(offset * coordSum + stemA, 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xyzn < zn;
        float o0 = nzSimplexSign(-1.0, m);
        float g = nzGradient3(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp + nzSimplexStep(m, py), zp), dxB, dyB, dzB - o0);
        float fb = min(nzSimplexSign(dzB, m) - stemB, 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xyzn < yn;
        float o0 = nzSimplexSign(-1.0, m);
        float g = nzGradient3(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp, zp + nzSimplexStep(m, pz)), dxB, dyB - o0, dzB);
        float fb = min(nzSimplexSign(dyB, m) - stemB, 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xyzn < xn;
        float o0 = nzSimplexSign(-1.0, m);
        float g = nzGradient3(nzSimplexHash(seed, xp, yp + nzSimplexStep(m, py), zp + nzSimplexStep(m, pz)), dxB - o0, dyB, dzB);
        float fb = min(nzSimplexSign(dxB, m) - stemB, 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xn < 0.0;
        float o0 = nzSimplexSign(-0.5, m);
        float g = nzGradient3(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp, zp), dxB + o0, dyB - o0, dzB - o0);
        float fb = max((o0 * coordSum + stemA) + nzSimplexSign(dxB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = yn < 0.0;
        float o0 = nzSimplexSign(-0.5, m);
        float g = nzGradient3(nzSimplexHash(seed, xp, yp + nzSimplexStep(m, py), zp), dxB - o0, dyB + o0, dzB - o0);
        float fb = max((o0 * coordSum + stemA) + nzSimplexSign(dyB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = zn < 0.0;
        float o0 = nzSimplexSign(-0.5, m);
        float g = nzGradient3(nzSimplexHash(seed, xp, yp, zp + nzSimplexStep(m, pz)), dxB - o0, dyB - o0, dzB + o0);
        float fb = max((o0 * coordSum + stemA) + nzSimplexSign(dzB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    return value;
}

float nzSuperSimplex4(vec4 q, uint seed) {
    float skewDelta = NZS4_SKEW * (q.x + q.y + q.z + q.w);
    float xs = q.x + skewDelta, ys = q.y + skewDelta, zs = q.z + skewDelta, ws = q.w + skewDelta;
    float xb = floor(xs), yb = floor(ys), zb = floor(zs), wb = floor(ws);
    float dxs = xs - xb, dys = ys - yb, dzs = zs - zb, dws = ws - wb;
    {
        float tw = -0.200000003 * (dxs + dys + dzs + dws);
        float xn = dxs + tw, yn = dys + tw, zn = dzs + tw, wn = dws + tw, xyzwn = -tw;
        float maxScore = 0.600000024 - xyzwn;
        int bits = 0.2 > maxScore ? -1 : 0;
        maxScore = max(maxScore, 0.2);
        nzSimplexConsider(maxScore, bits, -wn, 7);
        nzSimplexConsider(maxScore, bits, -zn, 11);
        nzSimplexConsider(maxScore, bits, -yn, 13);
        nzSimplexConsider(maxScore, bits, -xn, 14);
        maxScore += xyzwn - 0.2;
        nzSimplexConsider(maxScore, bits, xn, 1);
        nzSimplexConsider(maxScore, bits, yn, 2);
        nzSimplexConsider(maxScore, bits, zn, 4);
        nzSimplexConsider(maxScore, bits, wn, 8);
        maxScore += 0.2 - xn;
        nzSimplexConsider(maxScore, bits, yn, 3);
        nzSimplexConsider(maxScore, bits, zn, 5);
        nzSimplexConsider(maxScore, bits, wn, 9);
        maxScore += xn;
        nzSimplexConsider(maxScore, bits, yn + zn, 6);
        maxScore -= wn;
        nzSimplexConsider(maxScore, bits, yn, 10);
        nzSimplexConsider(maxScore, bits, zn, 12);
        if ((bits & 1) != 0) { xb += 1.0; dxs -= 1.0; }
        if ((bits & 2) != 0) { yb += 1.0; dys -= 1.0; }
        if ((bits & 4) != 0) { zb += 1.0; dzs -= 1.0; }
        if ((bits & 8) != 0) { wb += 1.0; dws -= 1.0; }
    }
    uint xp = nzSimplexBase(xb, NZ_PRIMES[0]), yp = nzSimplexBase(yb, NZ_PRIMES[1]), zp = nzSimplexBase(zb, NZ_PRIMES[2]), wp = nzSimplexBase(wb, NZ_PRIMES[3]);
    uint px = NZ_PRIMES[0], py = NZ_PRIMES[1], pz = NZ_PRIMES[2], pw = NZ_PRIMES[3];
    float skewedSum = dxs + dys + dzs + dws;
    float tw = -0.200000003 * skewedSum;
    float xn = dxs + tw, yn = dys + tw, zn = dzs + tw, wn = dws + tw, xyzwn = -tw;
    float unskew = NZS4_U * skewedSum;
    float dxB = dxs + unskew, dyB = dys + unskew, dzB = dzs + unskew, dwB = dws + unskew;
    float coordSum = NZS4_U41 * skewedSum;
    float value, stemA, stemB;
    {
        float g = nzGradient4(nzSimplexHash(seed, xp, yp, zp, wp), dxB, dyB, dzB, dwB);
        float fb = (NZS4_DA - dxB * dxB - dyB * dyB - dzB * dzB - dwB * dwB) * 0.5;
        stemA = fb - NZS4_DAH;
        stemB = fb - NZS4_DBH;
        value = (fb * fb) * (fb * fb) * g;
    }
    {
        bool m = xyzwn < 0.0;
        float o = nzSimplexSign(NZS4_U41, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp + nzSimplexStep(m, py), zp + nzSimplexStep(m, pz), wp + nzSimplexStep(m, pw)), dxB - o, dyB - o, dzB - o, dwB - o);
        float fb = max(o * coordSum + stemA, 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xyzwn < wn;
        float o1 = nzSimplexSign(NZS4_3U1, m), o0 = nzSimplexSign(-0.414589792, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp + nzSimplexStep(m, py), zp + nzSimplexStep(m, pz), wp), dxB - o1, dyB - o1, dzB - o1, dwB - o0);
        float fb = max((o1 * coordSum + stemB) - nzSimplexSign(dwB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xyzwn < zn;
        float o1 = nzSimplexSign(NZS4_3U1, m), o0 = nzSimplexSign(-0.414589792, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp + nzSimplexStep(m, py), zp, wp + nzSimplexStep(m, pw)), dxB - o1, dyB - o1, dzB - o0, dwB - o1);
        float fb = max((o1 * coordSum + stemB) - nzSimplexSign(dzB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xyzwn < yn;
        float o1 = nzSimplexSign(NZS4_3U1, m), o0 = nzSimplexSign(-0.414589792, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp, zp + nzSimplexStep(m, pz), wp + nzSimplexStep(m, pw)), dxB - o1, dyB - o0, dzB - o1, dwB - o1);
        float fb = max((o1 * coordSum + stemB) - nzSimplexSign(dyB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xyzwn < xn;
        float o1 = nzSimplexSign(NZS4_3U1, m), o0 = nzSimplexSign(-0.414589792, m);
        float g = nzGradient4(nzSimplexHash(seed, xp, yp + nzSimplexStep(m, py), zp + nzSimplexStep(m, pz), wp + nzSimplexStep(m, pw)), dxB - o0, dyB - o1, dzB - o1, dwB - o1);
        float fb = max((o1 * coordSum + stemB) - nzSimplexSign(dxB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xn < 0.0;
        float o1 = nzSimplexSign(NZS4_U1, m), o0 = nzSimplexSign(NZS4_U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp, zp, wp), dxB - o1, dyB - o0, dzB - o0, dwB - o0);
        float fb = max((o0 * coordSum + stemA) + nzSimplexSign(dxB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xn < -yn;
        float o1 = nzSimplexSign(NZS4_2U1, m), o0 = nzSimplexSign(NZS4_2U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp + nzSimplexStep(m, py), zp, wp), dxB - o1, dyB - o1, dzB - o0, dwB - o0);
        float fb = max((o0 * coordSum + stemB) + nzSimplexSign(dxB + dyB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xn < -zn;
        float o1 = nzSimplexSign(NZS4_2U1, m), o0 = nzSimplexSign(NZS4_2U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp, zp + nzSimplexStep(m, pz), wp), dxB - o1, dyB - o0, dzB - o1, dwB - o0);
        float fb = max((o0 * coordSum + stemB) + nzSimplexSign(dxB + dzB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = xn < -wn;
        float o1 = nzSimplexSign(NZS4_2U1, m), o0 = nzSimplexSign(NZS4_2U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp + nzSimplexStep(m, px), yp, zp, wp + nzSimplexStep(m, pw)), dxB - o1, dyB - o0, dzB - o0, dwB - o1);
        float fb = max((o0 * coordSum + stemB) + nzSimplexSign(dxB + dwB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = yn < 0.0;
        float o1 = nzSimplexSign(NZS4_U1, m), o0 = nzSimplexSign(NZS4_U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp, yp + nzSimplexStep(m, py), zp, wp), dxB - o0, dyB - o1, dzB - o0, dwB - o0);
        float fb = max((o0 * coordSum + stemA) + nzSimplexSign(dyB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = yn < -zn;
        float o1 = nzSimplexSign(NZS4_2U1, m), o0 = nzSimplexSign(NZS4_2U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp, yp + nzSimplexStep(m, py), zp + nzSimplexStep(m, pz), wp), dxB - o0, dyB - o1, dzB - o1, dwB - o0);
        float fb = max((o0 * coordSum + stemB) + nzSimplexSign(dyB + dzB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = yn < -wn;
        float o1 = nzSimplexSign(NZS4_2U1, m), o0 = nzSimplexSign(NZS4_2U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp, yp + nzSimplexStep(m, py), zp, wp + nzSimplexStep(m, pw)), dxB - o0, dyB - o1, dzB - o0, dwB - o1);
        float fb = max((o0 * coordSum + stemB) + nzSimplexSign(dyB + dwB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = zn < 0.0;
        float o1 = nzSimplexSign(NZS4_U1, m), o0 = nzSimplexSign(NZS4_U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp, yp, zp + nzSimplexStep(m, pz), wp), dxB - o0, dyB - o0, dzB - o1, dwB - o0);
        float fb = max((o0 * coordSum + stemA) + nzSimplexSign(dzB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = zn < -wn;
        float o1 = nzSimplexSign(NZS4_2U1, m), o0 = nzSimplexSign(NZS4_2U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp, yp, zp + nzSimplexStep(m, pz), wp + nzSimplexStep(m, pw)), dxB - o0, dyB - o0, dzB - o1, dwB - o1);
        float fb = max((o0 * coordSum + stemB) + nzSimplexSign(dzB + dwB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    {
        bool m = wn < 0.0;
        float o1 = nzSimplexSign(NZS4_U1, m), o0 = nzSimplexSign(NZS4_U, m);
        float g = nzGradient4(nzSimplexHash(seed, xp, yp, zp, wp + nzSimplexStep(m, pw)), dxB - o0, dyB - o0, dzB - o0, dwB - o1);
        float fb = max((o0 * coordSum + stemA) + nzSimplexSign(dwB, m), 0.0);
        value = nzSimplexFall(fb) * g + value;
    }
    return value;
}
`

// The node function: the position scaled by the frequency, the raw value mapped from the native range of the dimension onto the range of the node (the seed offset is vars[1])
glslSimplex :: proc(g: ^Generator, node: ^Node, dims: int, b: ^strings.Builder) {
    super: bool = node.kind == .SuperSimplex
    bound: f32
    if super {
        bound = 0.14084912836551666259765625 if dims == 2 else (0.0069091119803488254547119140625 if dims == 3 else 0.011310013942420482635498046875)
    } else {
        bound = 0.0261208079755306243896484375 if dims == 2 else (0.030586399137973785400390625 if dims == 3 else 0.036730043590068817138671875)
    }
    fmt.sbprintf(b, "    return nzScaleOutput(%s%d(p * %s, seed + uint(%d)), %s, %s, %s, %s);\n",
        "nzSuperSimplex" if super else "nzSimplex", dims, lit(node.derived[0]), node.vars[1].i, lit(-bound), lit(bound), lit(node.vars[2].f), lit(node.vars[3].f))
}
