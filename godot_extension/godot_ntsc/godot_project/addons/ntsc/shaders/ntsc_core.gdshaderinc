// The real time version of the effect, written once for both front ends (a compute shader of the compositor and a canvas_item shader). It uses only what both languages understand.
// The front end gives: `p[26]` (vec4, ProcessorGpuParameters), the sampler `tape_table` (4 texels a row: 3 of the tape, 1 of the television, ProcessorTapeRows) and the macro NTSC_FETCH(uv): the picture there, sRGB.
// Stages are compiled in by NTSC_SIGNAL, NTSC_TAPE, NTSC_TV, NTSC_RESOLUTION, NTSC_CRT and NTSC_GLOW: a stage that is off costs nothing.
// (NTSC_CAMERA and NTSC_COMPRESSION are passes of their own in the compositor: ntsc_camera.gdshaderinc, ntsc_codec.gdshaderinc.)
//
// p0: low resolution columns, rows, frame, cassette
// p1: colour streaks of the tape, the mean of the mask when the glow comes after the beam and the mask (0: it comes before them), luma noise, chroma noise
// p2: cells of the luma noise across the picture, Q leaking into I, snow, I leaking into Q (the chain turns the hue)
// p3: tape blur (share of the width), scanline shape, 1 for the one line smooth beam, cells of the colour noise
// p4: input gamma, output gamma, boost, scanlines
// p5: beam size dark, bright, mask kind, mask dark
// p6: mask light, warp x, warp y, corner size
// p7: glow, glow radius (share of the width), corner sharpness, mask pixel size
// p8: hue jitter of a line, hue error (turns), position of the beam in its scanline, 1: a row the television shifts wraps around
// p9: edge wave (share of the width), its frequency, its speed, rows of the head switch (share of the height)
// p10: shift of the head switch, rows of the tracking noise, its wave, its noise
// p11 .. p16: the filters of the signal on the luma, two samples a vector (pixels to the left, weight)
// p17 .. p22: the same for the colour, one sample a vector (pixels to the left, weight of I, weight of Q)
// p17.w .. p21.w: from row to row, shares of the height: the colour comes from this far above; how much further up the colour is read (blend, comb), and the luma (comb);
// half the distance of the two reads of a two line comb (0: one read); the chance that a row loses its colour
// p23: the ghost of the aerial: pixels to the left, its share of the luma, what is left of the picture itself (1: no ghost); pixels the deck averages the colour over
// p24: the ghost's colour: I from I, I from Q, Q from I, Q from Q
// p25: anisotropy of the snow, the snow of the tracking noise and its anisotropy, the off screen share of the head switch

float ntsc_hash(float a, float b, float c) {
    uvec3 v = uvec3(uint(int(a) + 32768), uint(int(b) + 32768), uint(int(c) + 32768));
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    v ^= v >> uvec3(16u);
    v.x += v.y * v.z;
    return float(v.x >> 8u) / 16777216.0;
}

// a smooth noise along x, one of its own for every `row` and `layer`: 0 .. 1
float ntsc_noise(float x, float row, float layer) {
    float cell = floor(x);
    float f = x - cell;
    f = f * f * (3.0 - 2.0 * f);
    return mix(ntsc_hash(cell, row, layer), ntsc_hash(cell + 1.0, row, layer), f);
}

vec3 ntsc_yiq(vec3 c) {
    return vec3(dot(c, vec3(0.299, 0.587, 0.114)), dot(c, vec3(0.5959, -0.2746, -0.3213)), dot(c, vec3(0.2115, -0.5227, 0.3112)));
}

vec3 ntsc_rgb(vec3 y) {
    return vec3(y.x + 0.956 * y.y + 0.619 * y.z, y.x - 0.272 * y.y - 0.647 * y.z, y.x - 1.106 * y.y + 1.703 * y.z);
}

vec2 ntsc_snap(vec2 uv) {
#ifdef NTSC_RESOLUTION
    if (p[0].x > 0.0) {
        return (floor(uv * p[0].xy) + 0.5) / p[0].xy;
    }
#endif
    return uv;
}

vec3 ntsc_pick(vec2 uv) {
    return ntsc_yiq(NTSC_FETCH(ntsc_snap(clamp(uv, vec2(0.0), vec2(1.0)))));
}

// without the low resolution grid, for the samples of the signal's filters
vec3 ntsc_read(vec2 uv) {
    return ntsc_yiq(NTSC_FETCH(clamp(uv, vec2(0.0), vec2(1.0))));
}

#ifdef NTSC_TV
// The television is last: where in the picture the light that arrives at uv comes from, false where none does. `tv` gets the row's numbers (gain, turn of the colour).
bool ntsc_tv(inout vec2 uv, out vec4 tv) {
    int rows = textureSize(tape_table, 0).y;
    tv = texelFetch(tape_table, ivec2(3, clamp(int(uv.y * float(rows)), 0, rows - 1)), 0);
    if (tv.y < 0.0) {
        return false;
    }
    if (tv.w > 0.0) {
        uv.y = fract(uv.y - tv.w);
    }
    uv.x -= tv.x;
    if (p[8].w > 0.5) {
        uv.x = fract(uv.x);
    }
    return uv.x >= 0.0 && uv.x <= 1.0;
}
#endif

#ifdef NTSC_SIGNAL
// what the filters of the signal do along the row: the same weights the CPU filters give a spike
vec3 ntsc_filtered(vec2 luma_at, vec2 color_at, float pixel) {
    vec3 yiq = vec3(0.0);
    for (int k = 0; k < 6; k++) {
        vec4 two = p[11 + k];
        if (two.y != 0.0) {
            yiq.x += two.y * ntsc_read(luma_at - vec2(two.x * pixel, 0.0)).x;
        }
        if (two.w != 0.0) {
            yiq.x += two.w * ntsc_read(luma_at - vec2(two.z * pixel, 0.0)).x;
        }
        vec4 color = p[17 + k];
        if (color.y != 0.0 || color.z != 0.0) {
            yiq.yz += color.yz * ntsc_read(color_at - vec2(color.x * pixel, 0.0)).yz;
        }
    }
    return yiq;
}
#endif

// The snow of the signal as `rowSpeckles` of noise.odin makes it: bursts that start along a row, each with its own length and a ripple that fades. A burst may start up to 64 samples before the
// sample, so the 16 slots of 4 samples before it are asked (one start in a slot, where it lies in it is hashed): the starts are as dense as the CPU's, not at the same places.
float ntsc_snow(float x, float line, float frame, float intensity, float anisotropy) {
    float chance = min(intensity * 0.01, 0.99);
    float spread = chance * (1.0 - chance) * max(1.0 - anisotropy, 0.0001);
    // from a flat chance to a row full of snow or empty with the anisotropy
    float factor = exp(clamp((ntsc_hash(line, frame, 211.0) - chance) / spread, -30.0, 30.0));
    float row = clamp((anisotropy / (1.0 + factor) + chance * (1.0 - anisotropy)) * 0.125, 0.0, 0.99);
    if (row <= 0.0) {
        return 0.0;
    }
    float start_chance = 1.0 - pow(1.0 - row, 4.0);
    float sample_at = floor(x);
    float added = 0.0;
    for (int k = 0; k < 16; k++) {
        float slot = floor(sample_at / 4.0) - float(k);
        if (ntsc_hash(slot, line, frame + 223.0) >= start_chance) {
            continue;
        }
        float start = slot * 4.0 + floor(ntsc_hash(slot, line, frame + 227.0) * 4.0);
        float length = 8.0 + 56.0 * ntsc_hash(slot, line, frame + 229.0);
        float along = sample_at - start;
        if (along < 0.0 || along >= length) {
            continue;
        }
        float frequency = length * (3.0 + 2.0 * ntsc_hash(slot, line, frame + 233.0));
        float fade = 1.0 - along / length;
        added += 0.8 * cos(along * 3.14159265 / frequency) * fade * fade * (3.0 * ntsc_hash(sample_at, line, frame + 239.0 + slot) - 1.0);
    }
    return added;
}

// The picture at uv after the signal, the tape and the television
vec3 ntsc_source(vec2 uv, float pixel) {
#ifdef NTSC_TV
    vec4 tv;
    if (!ntsc_tv(uv, tv)) {
        return vec3(0.0);
    }
#endif
#ifdef NTSC_TAPE
    int rows = textureSize(tape_table, 0).y;
    int row = clamp(int(uv.y * float(rows)), 0, rows - 1);
    vec4 t0 = texelFetch(tape_table, ivec2(0, row), 0);
    vec4 t1 = texelFetch(tape_table, ivec2(1, row), 0);
    vec4 t2 = texelFetch(tape_table, ivec2(2, row), 0);
    uv.x -= t0.x;
    if (uv.x < 0.0 || uv.x > 1.0) {
        return vec3(0.0);
    }
    float line = float(row);
#endif
#ifdef NTSC_SIGNAL
    // the CPU makes the low resolution picture out of the signal: here the signal is worked out at the centre of each of its pixels
    uv = ntsc_snap(uv);
#endif
#ifndef NTSC_TAPE
    float line = floor(uv.y * 480.0);
#endif
    float frame = p[0].z + p[0].w * 7.0;
    float tracking = 0.0;
#ifdef NTSC_SIGNAL
    // whole rows moved sideways: the edge wave of a tape, the bottom lines that the head switch and the tracking pull away
    float below = 1.0 - uv.y;
    if (p[9].x > 0.0) {
        float along = line * p[9].y + p[0].z * p[9].z * 0.1;
        uv.x -= p[9].x * 2.0 * (ntsc_noise(along, 5.0, p[0].w) - 0.5);
    }
    if (below < p[9].w) {
        // the shift is strongest at the top of the rows and falls toward the bottom (index / height to the 1.5, the off screen part counted in)
        float depth = p[25].w + (1.0 - p[25].w) * below / p[9].w;
        uv.x -= p[10].x * pow(depth, 1.5);
    }
    if (below < p[10].y) {
        tracking = 1.0 - below / p[10].y;
        uv.x -= p[10].z * tracking * sin(line * 0.35 + p[0].z * 1.7);
    }
#endif
#ifdef NTSC_SIGNAL
    // what the filters of the signal do along the row: the same weights the CPU filters give a spike
    // nothing is above the first row to take the colour from
    float from_row = uv.y - p[17].w;
    float colored = (from_row < 0.0 || from_row > 1.0 || (p[21].w > 0.0 && ntsc_hash(line, frame, 111.0) < p[21].w)) ? 0.0 : 1.0;
    vec2 luma_at = vec2(uv.x, uv.y - p[19].w);
    vec2 color_at = vec2(uv.x, from_row - p[18].w);
    vec3 yiq;
    if (p[20].w > 0.0) {
        // a two line comb: half of the rows half a row up, half of them down
        vec2 half_row = vec2(0.0, p[20].w);
        yiq = 0.5 * (ntsc_filtered(luma_at - half_row, color_at - half_row, pixel) + ntsc_filtered(luma_at + half_row, color_at + half_row, pixel));
    } else {
        yiq = ntsc_filtered(luma_at, color_at, pixel);
    }
    yiq.yz *= colored;
    yiq.yz += vec2(p[2].y * yiq.z, p[2].w * yiq.y);
    if (p[23].z < 1.0) {
        // nothing arrived before the picture starts
        float from = uv.x - p[23].x * pixel;
        vec3 ghost = from < 0.0 ? vec3(0.0) : ntsc_read(vec2(from, uv.y));
        yiq.x = yiq.x * p[23].z + p[23].y * ghost.x;
        yiq.yz = yiq.yz * p[23].z + vec2(dot(p[24].xy, ghost.yz), dot(p[24].zw, ghost.yz));
    }
    float grain = ntsc_noise(uv.x * p[2].x, line, frame) - 0.5;
    yiq.x += (p[1].z + 2.26 * p[10].w * tracking * tracking) * grain;       // the noise of the last rows grows with the square of the way down
    if (tracking > 0.0 && p[25].y > 0.0) {
        // the snow of the last rows grows with the square of the way down (its chance is the intensity itself, ntsc_snow takes a hundredth of what it is given)
        yiq.x += 1.25 * ntsc_snow(uv.x / pixel, line, frame + 313.0, p[25].y * tracking * tracking * 100.0, p[25].z);
    }
    yiq.y += p[1].w * (ntsc_noise(uv.x * p[3].w, line, frame + 31.0) - 0.5);
    yiq.z += p[1].w * (ntsc_noise(uv.x * p[3].w, line, frame + 67.0) - 0.5);
    float turn = 6.2831853 * (p[8].y + p[8].x * 2.0 * (ntsc_hash(line, frame, 91.0) - 0.5));
    yiq.yz = vec2(yiq.y * cos(turn) - yiq.z * sin(turn), yiq.y * sin(turn) + yiq.z * cos(turn));
    if (p[2].z > 0.0) {
        yiq.x += ntsc_snow(uv.x / pixel, line, frame, p[2].z, p[25].x);
    }
#else
    vec3 yiq = ntsc_pick(uv);
#ifdef NTSC_TAPE
    if (p[3].x > 0.0) {
        yiq.x = (ntsc_pick(uv - vec2(p[3].x, 0.0)).x + 2.0 * yiq.x + ntsc_pick(uv + vec2(p[3].x, 0.0)).x) * 0.25;
    }
    // the deck's running mean of the colour: up to six samples, spread over the pixels it covers (between two pixels one read is their mean)
    if (p[23].w > 1.0) {
        int taps = min(int(p[23].w), 6);
        float step_ = p[23].w / float(taps);
        float first = -floor(p[23].w * 0.5) - 0.5;
        vec2 color = vec2(0.0);
        for (int k = 0; k < taps; k++) {
            color += ntsc_pick(uv + vec2((first + (float(k) + 0.5) * step_) * pixel, 0.0)).yz;
        }
        yiq.yz = color / float(taps);
    }
#endif
#endif
#ifdef NTSC_TAPE
    // what the deck adds, as it does: grain of every pixel, a ripple along the row, slow streaks of colour noise shared by two rows
    float column = floor(uv.x / pixel);
    float speck = (ntsc_hash(column, line, frame + 41.0) - 0.5) * 3.464 * t2.z;
    // the ripple: one smooth noise minus itself half a cell on, 192 cells across (fitted to the resonator of the deck)
    // (each row starts at a phase of its own: the cells of one row must not stand over those of the next, or they show as columns)
    float x = uv.x * 192.0 + ntsc_hash(line, frame, 61.0) * 8.0;
    float ripple = ntsc_noise(x, line, frame + 7.0) - ntsc_noise(x + 0.5, line, frame + 7.0);
    yiq.x += speck + t0.y * 4.88 * ripple;
    float streak = uv.x * 47.6 + ntsc_hash(line, frame, 67.0) * 8.0;
    yiq.y += p[1].x * (ntsc_noise(streak, line, frame + 43.0) + ntsc_noise(streak, line - 1.0, frame + 43.0) - 1.0) * 0.7071;
    yiq.z += p[1].x * (ntsc_noise(streak, line, frame + 47.0) + ntsc_noise(streak, line - 1.0, frame + 47.0) - 1.0) * 0.7071;
    yiq.yz += 0.2 * t2.z * 3.464 * (vec2(ntsc_hash(column, line, frame + 53.0), ntsc_hash(column, line, frame + 59.0)) - 0.5);
    yiq.x *= t0.z;
    yiq.yz *= t0.w * t2.x;
    // the damage of the four quarters of the row, joined smoothly
    float at = clamp(uv.x * 4.0 - 0.5, 0.0, 3.0);
    int quarter = min(int(at), 2);
    float extra = mix(t1[quarter], t1[quarter + 1], at - float(quarter));
    if (extra > 0.0) {
        yiq.x += extra * 4.88 * (ntsc_noise(x, line, frame + 13.0) - ntsc_noise(x + 0.5, line, frame + 13.0));
    }
    if (t2.w > 0.0) {
        // a damaged stretch of a weak signal: broad blobs, one pattern over the rows
        float band = float(row) / float(rows) * 40.0;
        float blob = mix(ntsc_noise(uv.x * 12.0, floor(band), frame), ntsc_noise(uv.x * 12.0, floor(band) + 1.0, frame), fract(band));
        yiq.x += t2.w * clamp(3.0 * blob - 1.5, -1.0, 1.0);
    }
    // the demodulator loses the carrier: short black and white dashes
    float cell = floor(uv.x * 62.0 + ntsc_hash(line, frame, 3.0));
    if (ntsc_hash(cell, line, frame + 17.0) < t2.y / 62.0) {
        yiq = vec3(ntsc_hash(cell, line, frame + 19.0) < 0.28 ? 1.0 : 0.0, 0.0, 0.0);
    }
#endif
#ifdef NTSC_TV
    yiq.x *= tv.y;
    if (tv.z != 0.0) {
        float lost = 6.2831853 * tv.z;
        yiq.yz = vec2(yiq.y * cos(lost) - yiq.z * sin(lost), yiq.y * sin(lost) + yiq.z * cos(lost));
    }
#endif
    return clamp(ntsc_rgb(yiq), vec3(0.0), vec3(1.0));
}

#ifdef NTSC_CRT
// the two line beam of the CRT looks: how much of a line reaches a row `d` away
float ntsc_beam(float d) {
    if (p[3].y < 1.0) {
        float s = clamp(d / 0.5, 0.0, 1.0);
        return 1.0 - s * s * (3.0 - 2.0 * s);
    }
    return exp(-16.0 * d * d);
}

vec3 ntsc_mask(vec2 pixel, float width) {
    int kind = int(p[5].z);
    float dark = p[5].w;
    float light = p[6].x;
    int size = max(int(p[7].w), 1);
    int column = int(pixel.x) / size;
    if (kind == 0) {
        return vec3(1.0);
    }
    if (kind == 8) {
        // stripes one internal pixel wide (1920 across the picture), averaged over the output pixel
        float from = floor(pixel.x) * 1920.0 / width;
        float span = 1920.0 / width;
        vec3 share;
        for (int c = 0; c < 3; c++) {
            float low = floor(from / 3.0) + clamp(mod(from, 3.0) - float(c), 0.0, 1.0);
            float high = floor((from + span) / 3.0) + clamp(mod(from + span, 3.0) - float(c), 0.0, 1.0);
            share[c] = (high - low) / span;
        }
        return mix(vec3(dark), vec3(light), share);
    }
    if (kind == 5) {
        return column % 2 == 0 ? vec3(light, dark, light) : vec3(dark, light, dark);
    }
    if (kind == 6) {
        return column % 2 == 0 ? vec3(light, dark, dark) : vec3(dark, dark, light);
    }
    if (kind == 2) {
        if (int(pixel.y) % (4 * size) >= 3 * size) {
            return vec3(dark);
        }
        column += ((int(pixel.y) / (4 * size)) % 2) * 2;
    }
    if (kind == 3) {
        column += ((int(pixel.y) / size) % 2) * 2;
    }
    int lit = column % 3;
    return vec3(lit == 0 ? light : dark, lit == 1 ? light : dark, lit == 2 ? light : dark);
}
#endif

#ifdef NTSC_CRT
// The picture on scanline `k`, which sits `offset` of a line below the middle of its place. NTSC_LINES: a pass of the compositor has worked the lines out into `ntsc_lines`
// (a row of that texture is a line, the first one line -1), so a line is done once and not for every pixel row it lights.
vec3 ntsc_scanline(float x, float k, float offset, float lines, float pixel) {
#ifdef NTSC_LINES
    return textureLod(ntsc_lines, vec2(x, (k + 1.5) / float(textureSize(ntsc_lines, 0).y)), 0.0).rgb;
#else
    return ntsc_source(vec2(x, (k + 0.5 + offset) / lines), pixel);
#endif
}
#endif

// The whole effect for the pixel at uv of a picture of `size` pixels
vec3 ntsc_effect(vec2 uv, vec2 size) {
#ifdef NTSC_CRT
    vec2 glass = uv;
    float edge = 1.0;
    if (p[6].y != 0.0 || p[6].z != 0.0) {
        vec2 c = uv * 2.0 - 1.0;
        vec2 bent = vec2(c.x * (1.0 + c.y * c.y * p[6].y) / (1.0 + p[6].y), c.y * (1.0 + c.x * c.x * p[6].z) / (1.0 + p[6].z));
        glass = (bent + 1.0) * 0.5;
        vec2 q = max(abs(c) - vec2(1.0 - p[6].w), vec2(0.0));
        edge = clamp((p[6].w - length(q)) * p[7].z, 0.0, 1.0);
        if (glass.x < 0.0 || glass.x > 1.0 || glass.y < 0.0 || glass.y > 1.0) {
            return vec3(0.0);
        }
    }
    float lines = max(p[4].w, 1.0);
    vec3 gamma = vec3(p[4].x);
    // the glow: the light around, four samples. As the exact effect: before the beam it joins the light of the scanlines (which the beam and the mask then take their part of), a late one
    // is the glow of the finished picture, so it is added after them, as strong as they leave the light on average
    vec3 around = vec3(0.0);
    float shine = 0.0;
#ifdef NTSC_GLOW
    shine = p[7].x;
    vec2 away = vec2(p[7].y * 1.5, p[7].y * 1.5 * size.x / size.y);
#ifdef NTSC_LINES
    // from the scanlines, so the glow has the colours the signal and the tape left (the television is in them already)
    if (shine > 0.0) {
        float rows_ = float(textureSize(ntsc_lines, 0).y);
        float row_ = (glass.y * lines + 1.0) / rows_;
        float down = away.y * lines / rows_;
        around = 0.25 * (pow(textureLod(ntsc_lines, vec2(glass.x + away.x, row_), 0.0).rgb, gamma) + pow(textureLod(ntsc_lines, vec2(glass.x - away.x, row_), 0.0).rgb, gamma)
                + pow(textureLod(ntsc_lines, vec2(glass.x, row_ + down), 0.0).rgb, gamma) + pow(textureLod(ntsc_lines, vec2(glass.x, row_ - down), 0.0).rgb, gamma));
    }
#else
    vec2 lit = glass;
#ifdef NTSC_TV
    vec4 set_row;
    shine *= ntsc_tv(lit, set_row) ? set_row.y : 0.0;
#endif
    if (shine > 0.0) {
        around = 0.25 * (pow(NTSC_FETCH(ntsc_snap(lit + vec2(away.x, 0.0))), gamma) + pow(NTSC_FETCH(ntsc_snap(lit - vec2(away.x, 0.0))), gamma)
                + pow(NTSC_FETCH(ntsc_snap(lit + vec2(0.0, away.y))), gamma) + pow(NTSC_FETCH(ntsc_snap(lit - vec2(0.0, away.y))), gamma));
    }
#endif
#endif
    vec3 early = p[1].y > 0.0 ? vec3(0.0) : shine * around;
    vec3 sum = vec3(0.0);
    if (p[3].z > 0.5) {
        // one line: a smoothstep beam whose width follows the colour, averaged over the height of the pixel (its mean is a half whatever the width)
        float v = glass.y * lines - p[8].z;
        vec3 color = pow(ntsc_scanline(glass.x, floor(v), p[8].z, lines, 1.0 / size.x), gamma) + early;
        vec3 wide = max(vec3(p[5].x) + (p[5].y - p[5].x) * pow(color, vec3(1.0 / max(p[3].y, 0.05))), vec3(0.05));
        for (int s = 0; s < 4; s++) {
            float d = abs(fract(v + ((float(s) + 0.5) / 4.0 - 0.5) * lines / size.y) - 0.5);
            vec3 t = clamp(vec3(1.0) - 2.0 * d / wide, vec3(0.0), vec3(1.0));
            sum += 0.25 * color * t * t * (vec3(3.0) - 2.0 * t) / wide;
        }
    } else {
        float v = glass.y * lines - 0.5 - p[8].z;
        float first = floor(v);
        float fp = v - first;
        vec3 c0 = pow(ntsc_scanline(glass.x, clamp(first, 0.0, lines - 1.0), 0.0, lines, 1.0 / size.x), gamma) + early;
        vec3 c1 = pow(ntsc_scanline(glass.x, clamp(first + 1.0, 0.0, lines - 1.0), 0.0, lines, 1.0 / size.x), gamma) + early;
        float low = p[5].x * 1.44;
        float high = p[5].y / 1.5;
        vec3 width0 = vec3(low) + (high - low) * c0;
        vec3 width1 = vec3(low) + (high - low) * c1;
        // the beam averaged over the height of the pixel (two places): lines near one pixel tall keep their brightness
        // (the distance is not clamped: with a line to every pixel row the middle of the row sits on the peak, and clamping there made the picture a third too bright)
        for (int s = 0; s < 4; s++) {
            float place = fp + ((float(s) + 0.5) / 4.0 - 0.5) * lines / size.y;
            for (int k = 0; k < 3; k++) {
                // a place past one of the two lines has that line and the next one beyond it nearest (their colour is taken as the other's): without this the light of such places is lost
                float d0 = place > 1.0 ? 2.0 - place : abs(place);
                float d1 = place < 0.0 ? 1.0 + place : abs(1.0 - place);
                float w0 = ntsc_beam(0.56 * d0 / (width0[k] * width0[k] + 0.0000001));
                float w1 = ntsc_beam(0.56 * d1 / (width1[k] * width1[k] + 0.0000001));
                sum[k] += 0.25 * (c0[k] * w0 + c1[k] * w1);
            }
        }
    }
    sum *= ntsc_mask(uv * size, size.x);
    if (p[1].y > 0.0) {
        // the mean over a scanline of what a beam lets through: half for the one line beam, for the two line one it grows with the square of its width
        vec3 through = vec3(0.5);
        if (p[3].z <= 0.5) {
            vec3 width = vec3(p[5].x * 1.44) + (p[5].y / 1.5 - p[5].x * 1.44) * around;
            through = (p[3].y < 1.0 ? 0.893 : 0.791) * width * width;
        }
        sum += shine * around * through * p[1].y;
    }
    sum *= p[4].z * edge;
    return clamp(pow(max(sum, vec3(0.0)), vec3(1.0 / p[4].y)), vec3(0.0), vec3(1.0));
#else
    return ntsc_source(uv, 1.0 / size.x);
#endif
}
