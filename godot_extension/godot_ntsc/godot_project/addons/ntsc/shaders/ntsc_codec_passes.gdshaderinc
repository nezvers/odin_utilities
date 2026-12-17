// The block codec of the exact effect as five small passes of SubViewports (the Compatibility renderer has no compute and no shared memory), the transform done one direction at a time:
// FEED the picture the codec is given (the camera's, in 8 bits, the colour averaged over its cells), ROWS the transform along the rows, DOWN along the columns with the quantiser, UP back along the
// columns, COLUMNS back along the rows and the colours again. Every pass is one texture of the capture picture's size in half floats: the channels are the luma and the two colour
// planes in code values, the colour planes on a grid of cells (a cell holds one value for all its pixels, so a pass reads the same value from any pixel of a cell).
// One coding, blocks of up to 16, the quantiser steps of the look as they are (a rate control is not searched); smoothed colour (UPSAMPLE) and deblocking (DEBLOCK, one pass for each axis) come after COLUMNS; generations repeat the chain (NTSC_FEED_PREV reads the picture before) with the grid of each coding in `cdc[1].zw`; no loss, datamosh or bit errors.
// The front end declares `cdc[3]` ([0] block size, colour cell columns and rows, the deblocking threshold; [1] the capture size and where the block grid starts; [2].x the deblocking strength, [2].yz the border), `tables` (the transform and the quantiser steps, see NTSC_BASIS), `prev` (the pass before; FEED has `source_texture` with mipmaps and, with the camera first, `cam[6]`, NTSC_RAW and NTSC_CODEC_CAMERA).

// the transform and the steps in one texture of 16 columns: rows 0 .. 15 the transform (row: the frequency), 16 .. 31 the luma steps, 32 .. 47 the colour steps
// a block of the grid may start left of the picture or end past it, and its coefficients are stored at the places of its samples: the textures have `cdc[2].yz` extra pixels on every side, the
// pass is called with the place in the picture (negative in the border) and reads add the border back
// the data of the look in one float texture (`cdata`, 2048 wide): the header, the lost blocks and the list of bit errors, as the compute passes read them from `c`
#define NTSC_C(i) texelFetch(cdata, ivec2((i) % 2048, (i) / 2048), 0).r
#define NTSC_PAD ivec2(cdc[2].yz)
#define NTSC_AT(x, y) texelFetch(prev, ivec2(x, y) + NTSC_PAD, 0)
#define NTSC_BASIS(frequency, sample) texelFetch(tables, ivec2(sample, frequency), 0).r
#define NTSC_STEP(plane, v, u) texelFetch(tables, ivec2(u, (plane) * 16 + 16 + (v)), 0).r

vec3 ntsc_x_yiq(vec3 v) {
	return vec3(dot(v, vec3(0.299, 0.587, 0.114)), dot(v, vec3(0.5959, -0.2746, -0.3213)), dot(v, vec3(0.2115, -0.5227, 0.3112)));
}

float ntsc_x_round(float v) {
	return sign(v) * floor(abs(v) + 0.5);
}

// the stride of each channel in pixels: the luma one, the colours a cell
vec2 ntsc_x_stride(int channel) {
	return channel == 0 ? vec2(1.0) : cdc[0].yz;
}

// where the block of a pixel starts along one axis, and which of its samples this pixel is
float ntsc_x_origin(float at, float stride, float shift) {
	float period = cdc[0].x * stride;
	return floor((at - shift) / period) * period + shift;
}

#ifdef NTSC_PASS_FEED
#ifdef NTSC_FEED_PREV
// a later coding is given the picture the one before made, as it is (not rounded to 8 bits)
vec3 ntsc_x_pixel(vec2 at, vec2 small, float lod, vec4 solved, float grain, float sensor) {
	return ntsc_x_yiq(NTSC_AT(int(clamp(at.x, 0.0, small.x - 1.0)), int(clamp(at.y, 0.0, small.y - 1.0))).rgb);
}
#else
vec3 ntsc_x_pixel(vec2 at, vec2 small, float lod, vec4 solved, float grain, float sensor) {
	vec2 uv = (clamp(at, vec2(0.0), small - 1.0) + 0.5) / small;
	vec3 rgb = textureLod(source_texture, uv, lod).rgb;
#ifdef NTSC_CODEC_CAMERA
	rgb = ntsc_cam_apply_solved(rgb, uv, solved, grain, sensor);
#endif
	return ntsc_x_yiq(floor(clamp(rgb, 0.0, 1.0) * 255.0 + 0.5) / 255.0);
}
#endif

vec3 ntsc_pass_rgb(vec2 pixel) {
	vec2 small = cdc[1].xy;
	vec2 shift = cdc[1].zw;
	vec2 cell = cdc[0].yz;
	float lod = 0.0;
	vec4 solved = vec4(1.0, 1.0, 1.0, 0.0);
	float grain = 0.0;
	float sensor = 1.0;
#ifndef NTSC_FEED_PREV
	vec2 texels = vec2(textureSize(source_texture, 0));
	lod = max(0.0, log2(max(texels.x / small.x, texels.y / small.y)));
#endif
#ifdef NTSC_CODEC_CAMERA
	solved = ntsc_cam_solve_n(grain, sensor);
#endif
	float luma = (ntsc_x_pixel(pixel, small, lod, solved, grain, sensor).x - 0.5) * 255.0;
	vec2 corner = floor((pixel - shift) / cell) * cell + shift;
	vec2 sum = vec2(0.0);
	for (int y = 0; y < int(cell.y); y++) {
		for (int x = 0; x < int(cell.x); x++) {
			sum += ntsc_x_pixel(corner + vec2(float(x), float(y)), small, lod, solved, grain, sensor).yz;
		}
	}
	return vec3(luma, sum / (cell.x * cell.y) * 255.0);
}
#endif

#ifdef NTSC_PASS_ROWS
vec3 ntsc_pass_rgb(vec2 pixel) {
	vec2 small = cdc[1].xy;
	int n = int(cdc[0].x);
	vec3 out_ = vec3(0.0);
	for (int c = 0; c < 3; c++) {
		float s = ntsc_x_stride(c).x;
		float start = ntsc_x_origin(pixel.x, s, cdc[1].z);
		int u = int(floor((pixel.x - start) / s));
		float sum = 0.0;
		for (int k = 0; k < n; k++) {
			float at = clamp(start + float(k) * s, -cdc[2].y, small.x - 1.0 + cdc[2].y);
			sum += NTSC_BASIS(u, k) * NTSC_AT(int(at), int(pixel.y))[c];
		}
		out_[c] = sum;
	}
	return out_;
}
#endif

#if defined(NTSC_PASS_DOWN) || defined(NTSC_PASS_SAMPLES)
// the transformed value of a channel at a pixel, before the quantiser, and the step the look gives it
float ntsc_x_coef(vec2 pixel, int c, out float base) {
	vec2 small = cdc[1].xy;
	int n = int(cdc[0].x);
	vec2 s = ntsc_x_stride(c);
	int u = int(floor((pixel.x - ntsc_x_origin(pixel.x, s.x, cdc[1].z)) / s.x));
	float start = ntsc_x_origin(pixel.y, s.y, cdc[1].w);
	int v = int(floor((pixel.y - start) / s.y));
	float sum = 0.0;
	for (int k = 0; k < n; k++) {
		float at = clamp(start + float(k) * s.y, -cdc[2].z, small.y - 1.0 + cdc[2].z);
		sum += NTSC_BASIS(v, k) * NTSC_AT(int(pixel.x), int(at))[c];
	}
	base = NTSC_STEP(c == 0 ? 0 : 1, v, u);
	return sum;
}
#endif

#ifdef NTSC_PASS_DOWN
vec3 ntsc_pass_rgb(vec2 pixel) {
	vec3 out_ = vec3(0.0);
#ifdef NTSC_RATE
	float coarse = texelFetch(rate, ivec2(0), 0).r;
#else
	float coarse = 1.0;
#endif
	for (int c = 0; c < 3; c++) {
		float base;
		float sum = ntsc_x_coef(pixel, c, base);
		float step = max(1.0, floor(base * coarse + 0.5));
		out_[c] = ntsc_x_round(sum / step) * step;
	}
	return out_;
}
#endif

#ifdef NTSC_PASS_UP
vec3 ntsc_pass_rgb(vec2 pixel) {
	vec2 small = cdc[1].xy;
	int n = int(cdc[0].x);
	vec3 out_ = vec3(0.0);
	for (int c = 0; c < 3; c++) {
		float s = ntsc_x_stride(c).y;
		float start = ntsc_x_origin(pixel.y, s, cdc[1].w);
		int at_y = int(floor((pixel.y - start) / s));
		float sum = 0.0;
		for (int v = 0; v < n; v++) {
			float row = clamp(start + float(v) * s, -cdc[2].z, small.y - 1.0 + cdc[2].z);
			sum += NTSC_BASIS(v, at_y) * NTSC_AT(int(pixel.x), int(row))[c];
		}
		out_[c] = sum;
	}
	return out_;
}
#endif

#ifdef NTSC_PASS_COLUMNS
vec3 ntsc_pass_rgb(vec2 pixel) {
	vec2 small = cdc[1].xy;
	int n = int(cdc[0].x);
	vec3 out_ = vec3(0.0);
	for (int c = 0; c < 3; c++) {
		float s = ntsc_x_stride(c).x;
		float start = ntsc_x_origin(pixel.x, s, cdc[1].z);
		int at_x = int(floor((pixel.x - start) / s));
		float sum = 0.0;
		for (int u = 0; u < n; u++) {
			float column = clamp(start + float(u) * s, -cdc[2].y, small.x - 1.0 + cdc[2].y);
			sum += NTSC_BASIS(u, at_x) * NTSC_AT(int(column), int(pixel.y))[c];
		}
		out_[c] = sum;
	}
	vec3 yiq = vec3(out_.x / 255.0 + 0.5, out_.yz / 255.0);
	vec3 rgb = vec3(yiq.x + 0.956 * yiq.y + 0.619 * yiq.z, yiq.x - 0.272 * yiq.y - 0.647 * yiq.z, yiq.x - 1.106 * yiq.y + 1.703 * yiq.z);
#ifdef NTSC_UNCLAMPED
	return rgb;
#else
	return clamp(rgb, 0.0, 1.0);
#endif
}
#endif

#ifndef NTSC_PASS_FEED
vec3 ntsc_x_pick(ivec2 at) {
	return ntsc_x_yiq(NTSC_AT(clamp(at, ivec2(0), ivec2(cdc[1].xy) - 1).x, clamp(at, ivec2(0), ivec2(cdc[1].xy) - 1).y).rgb);
}

vec3 ntsc_x_rgb(vec3 yiq) {
	return vec3(yiq.x + 0.956 * yiq.y + 0.619 * yiq.z, yiq.x - 0.272 * yiq.y - 0.647 * yiq.z, yiq.x - 1.106 * yiq.y + 1.703 * yiq.z);
}

#endif

// the colour put back from its samples by interpolation (a sample's value is in all of its pixels)
#ifdef NTSC_PASS_UPSAMPLE
vec3 ntsc_pass_rgb(vec2 pixel_) {
	ivec2 pixel = ivec2(pixel_);
	ivec2 size = ivec2(cdc[1].xy);
	ivec2 cell = ivec2(cdc[0].yz);
	vec2 f = (vec2(pixel) + 0.5) / vec2(cell) - 0.5;
	ivec2 base = ivec2(floor(f));
	vec2 share = f - vec2(base);
	ivec2 most = (size - 1) / cell;
	ivec2 low = clamp(base, ivec2(0), most) * cell;
	ivec2 high = clamp(base + 1, ivec2(0), most) * cell;
	vec2 top = mix(ntsc_x_pick(low).yz, ntsc_x_pick(ivec2(high.x, low.y)).yz, share.x);
	vec2 bottom = mix(ntsc_x_pick(ivec2(low.x, high.y)).yz, ntsc_x_pick(high).yz, share.x);
	return ntsc_x_rgb(vec3(ntsc_x_pick(pixel).x, mix(top, bottom, share.y)));
}
#endif

// the two pixels at each side of a block edge move towards each other when the step is the quantiser's and not the picture's (NTSC_AXIS 0 across the columns, 1 across the rows)
#ifdef NTSC_PASS_DEBLOCK
vec3 ntsc_x_edge(ivec2 pixel, int plane) {
	int period = int(cdc[0].x) * (plane > 0 ? int(NTSC_AXIS == 0 ? cdc[0].y : cdc[0].z) : 1);
	int offset = int(NTSC_AXIS == 0 ? cdc[1].z : cdc[1].w);
	int at = NTSC_AXIS == 0 ? pixel.x : pixel.y;
	int length_ = int(NTSC_AXIS == 0 ? cdc[1].x : cdc[1].y);
	int phase = ((at - offset) % period + period) % period;
	int edge = -1;
	float share = 0.0;
	if (phase == 0) {
		edge = at;
		share = -0.375;
	} else if (phase == 1) {
		edge = at - 1;
		share = -0.125;
	} else if (phase == period - 1) {
		edge = at + 1;
		share = 0.375;
	} else if (phase == period - 2) {
		edge = at + 2;
		share = 0.125;
	}
	if (period < 4 || edge < 2 || edge + 1 >= length_) {
		return vec3(0.0);
	}
	ivec2 step_ = NTSC_AXIS == 0 ? ivec2(1, 0) : ivec2(0, 1);
	ivec2 q = pixel + step_ * (edge - at);
	vec3 p1 = ntsc_x_pick(q - 2 * step_);
	vec3 p0 = ntsc_x_pick(q - step_);
	vec3 q0 = ntsc_x_pick(q);
	vec3 q1 = ntsc_x_pick(q + step_);
	vec3 delta = q0 - p0;
	float threshold = cdc[0].w;
#ifdef NTSC_RATE
	// a rate controlled picture has coarser (or finer) steps, and its filter follows them
	threshold = NTSC_C(7) * (4.0 + 0.9 * max(1.0, 16.0 * NTSC_C(63) * texelFetch(rate, ivec2(0), 0).r * sqrt(NTSC_C(1) / 8.0))) / 255.0;
#endif
	vec3 smooth_ = vec3(lessThan(abs(delta), vec3(threshold))) * vec3(lessThan(abs(p1 - p0), vec3(threshold / 2.0))) * vec3(lessThan(abs(q1 - q0), vec3(threshold / 2.0)));
	return delta * smooth_ * share * cdc[2].x;
}

vec3 ntsc_pass_rgb(vec2 pixel_) {
	ivec2 pixel = ivec2(pixel_);
	vec3 yiq = ntsc_x_pick(pixel);
	vec3 luma = ntsc_x_edge(pixel, 0);
	vec3 chroma = ntsc_x_edge(pixel, 1);
	return ntsc_x_rgb(yiq + vec3(luma.x, chroma.yz));
}
#endif


// A lost block that is not written keeps what the texture held: the picture of the frame before (`cdc[2].w` says it is the first frame: nothing is held yet)
#ifdef NTSC_LOSS
// The map of lost blocks holds 1 + the block row the stretch comes from (the top of the run of lost blocks) for the stretched concealment, else 1 + the block's own row
float ntsc_x_lost_value(ivec2 pixel) {
	int n = int(NTSC_C(1));
	int side = int(NTSC_C(10));
	int cols = int(NTSC_C(9));
	if (pixel.x < 0 || pixel.y < 0 || cols <= 0) {
		return 0.0;
	}
	ivec2 block = pixel / side;
	return NTSC_C(68 + 3 * n * n + block.y * cols + block.x);
}

bool ntsc_x_lost(ivec2 pixel) {
	return ntsc_x_lost_value(pixel) > 0.0;
}
#endif

#ifdef NTSC_PASS_ERRORS
// The changes of the row of macroblocks a pixel is in, walked from the last to the first: a moved row sends the pixel to where it came from, and what was added there before it moved comes along.
vec3 ntsc_pass_errors(vec2 pixel_) {
	ivec2 pixel = ivec2(pixel_);
	ivec2 size = ivec2(cdc[1].xy);
	if (any(lessThan(pixel, ivec2(0))) || any(greaterThanEqual(pixel, size))) {
		return vec3(0.0);
	}
	int n = int(NTSC_C(1));
	ivec2 cell = ivec2(int(cdc[0].y), int(cdc[0].z));
	int side = int(NTSC_C(10));
	int start = int(NTSC_C(15));
	int rows = (int(NTSC_C(59)) + side - 1) / side;
	int row = pixel.y / side;
	int cols = int(NTSC_C(9));
	bool lost = false;
	if (cols > 0) {
		ivec2 block = pixel / side;
		lost = NTSC_C(68 + 3 * n * n + block.y * cols + block.x) > 0.0;
	}
	int x = pixel.x;
	vec3 delta = vec3(0.0);
	int from = lost ? 0 : int(NTSC_C(start + row));
	int to = lost ? 0 : int(NTSC_C(start + row + 1));
	for (int i = to - 1; i >= from; i--) {
		int at = start + rows + 1 + i * 8;
		int kind = int(NTSC_C(at));
		int left = int(NTSC_C(at + 1));
		if (kind == 2) {
			if (x >= left) {
				x -= int(NTSC_C(at + 7));
			}
			continue;
		}
		int plane = int(NTSC_C(at + 4));
		float value = 0.0;
		if (kind == 1) {
			value = x >= left ? NTSC_C(at + 3) : 0.0;
		} else {
			ivec2 size_of = plane > 0 ? cell : ivec2(1);
			ivec2 d = ivec2(x - left, pixel.y - int(NTSC_C(at + 2)));
			if (d.x >= 0 && d.y >= 0 && d.x < n * size_of.x && d.y < n * size_of.y) {
				value = NTSC_C(68 + int(NTSC_C(at + 6)) * n + d.y / size_of.y) * NTSC_C(68 + int(NTSC_C(at + 5)) * n + d.x / size_of.x) * NTSC_C(at + 3);
			}
		}
		delta += vec3(plane == 0 ? value : 0.0, plane == 1 ? value : 0.0, plane == 2 ? value : 0.0);
	}
	vec3 rgb = NTSC_AT(clamp(x, 0, size.x - 1), pixel.y).rgb;
	if (delta != vec3(0.0)) {
		vec3 yiq = ntsc_x_yiq(rgb);
		yiq.x = delta.x != 0.0 ? clamp(yiq.x + delta.x / 255.0, 0.0, 1.0) : yiq.x;
		// the colour planes of the codec are Cb and Cr
		float db = 1.772 * delta.y / 255.0;
		float dr = 1.402 * delta.z / 255.0;
		float dg = -(0.299 * dr + 0.114 * db) / 0.587;
		yiq.yz += ntsc_x_yiq(vec3(dr, dg, db)).yz;
		rgb = ntsc_x_rgb(yiq);
	}
	return rgb;
}
#endif

// The rate control, three small passes after ROWS (what the exact effect does with atomics in compute): SAMPLES takes 128 x 128 places of the picture and writes the size of the transformed
// value there against its step (luma, the two colours) and the gradient of the luma (what compDetail adds up); BITS has a pixel for each of 128 steps from the finest to the coarsest and
// adds what the samples would cost at it (compBits, a sample standing for its share of the values); FIT takes the first that fits the budget (compSqueeze, compFit).
#if defined(NTSC_PASS_SAMPLES) || defined(NTSC_PASS_GRAD0)
float ntsc_x_feed_luma(ivec2 at) {
	ivec2 size = ivec2(cdc[1].xy);
	return texelFetch(feed, clamp(at, ivec2(0), size - 1) + NTSC_PAD, 0).r;
}
#endif

#ifdef NTSC_PASS_SAMPLES
float ntsc_x_hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

vec4 ntsc_pass_rate(vec2 pixel) {
	int n = int(cdc[0].x);
	// every frequency of the transform gets the same share of the samples (its coefficients are few and large, the first ones decide the bits), the block is at random
	int k = (int(pixel.y) * 128 + int(pixel.x)) % (n * n);
	vec2 frequency = vec2(float(k % n), float(k / n));
	vec2 place = floor(vec2(ntsc_x_hash(pixel), ntsc_x_hash(pixel + vec2(17.3, 5.1))) * cdc[1].xy);
	vec2 luma_origin = vec2(ntsc_x_origin(place.x, 1.0, cdc[1].z), ntsc_x_origin(place.y, 1.0, cdc[1].w));
	vec2 colour_origin = vec2(ntsc_x_origin(place.x, cdc[0].y, cdc[1].z), ntsc_x_origin(place.y, cdc[0].z, cdc[1].w));
	vec3 ratios = vec3(0.0);
	for (int c = 0; c < 3; c++) {
		float base;
		vec2 at = c == 0 ? luma_origin + frequency : colour_origin + frequency * cdc[0].yz;
		float sum = ntsc_x_coef(at, c, base);
		ratios[c] = abs(sum) / max(1.0, floor(base + 0.5));
	}
	return vec4(ratios, 0.0);
}
#endif

// What there is to code (compDetail), exactly: the gradient of the luma summed over tiles of 8 x 8 pixels, then of 8 x 8 tiles (means, a half float holds no more than 65504)
#ifdef NTSC_PASS_GRAD0
vec4 ntsc_pass_rate(vec2 pixel) {
	float sum = 0.0;
	for (int j = 0; j < 8; j++) {
		for (int i = 0; i < 8; i++) {
			ivec2 at = ivec2(pixel) * 8 + ivec2(i, j);
			if (all(lessThan(at, ivec2(cdc[1].xy)))) {
				float luma = ntsc_x_feed_luma(at);
				sum += abs(ntsc_x_feed_luma(at + ivec2(1, 0)) - luma) + abs(ntsc_x_feed_luma(at + ivec2(0, 1)) - luma);
			}
		}
	}
	return vec4(sum / 64.0, 0.0, 0.0, 0.0);
}
#endif

#ifdef NTSC_PASS_GRAD1
vec4 ntsc_pass_rate(vec2 pixel) {
	ivec2 size = textureSize(prev, 0);
	float sum = 0.0;
	for (int j = 0; j < 8; j++) {
		for (int i = 0; i < 8; i++) {
			ivec2 at = ivec2(pixel) * 8 + ivec2(i, j);
			if (at.x < size.x && at.y < size.y) {
				sum += texelFetch(prev, at, 0).r;
			}
		}
	}
	return vec4(sum / 64.0, 0.0, 0.0, 0.0);
}
#endif

#ifdef NTSC_PASS_BITS
float ntsc_x_bits(float ratio, float by) {
	if (ratio < 0.125) {
		return 0.0;
	}
	int level = int(ratio / by + 0.5);
	return level > 0 ? 2.0 + 2.0 * (floor(log2(float(level)) + 0.0001) + 1.0) : 0.0;
}

vec4 ntsc_pass_rate(vec2 pixel) {
	int e = int(pixel.y) * 16 + int(pixel.x);
	float finest = 1.0;
#ifdef NTSC_SQUEEZE
	if (NTSC_C(60) > 0.0) {
		ivec2 tiles = textureSize(grad, 0);
		float total = 0.0;
		for (int y = 0; y < tiles.y; y++) {
			for (int x = 0; x < tiles.x; x++) {
				total += texelFetch(grad, ivec2(x, y), 0).r;
			}
		}
		// every tile holds a 64th of a 64th of its pixels' sum
		finest = clamp(pow(max(0.05, total * 4096.0 / (cdc[1].x * cdc[1].y) / 14.0), NTSC_C(60)), 0.5, 6.0);
	}
#endif
	float coarsest = max(NTSC_C(62), finest);
	float by = exp(log(finest) + (log(coarsest) - log(finest)) * float(e) / 127.0);
	float luma_share = cdc[1].x * cdc[1].y / 16384.0;
	float colour_share = luma_share / (cdc[0].y * cdc[0].z);
	float bits = 0.0;
	if (NTSC_C(61) > 0.0) {
		for (int i = 0; i < 16384; i++) {
			vec3 r = texelFetch(prev, ivec2(i % 128, i / 128), 0).rgb;
			bits += luma_share * ntsc_x_bits(r.x, by) + colour_share * (ntsc_x_bits(r.y, by) + ntsc_x_bits(r.z, by));
		}
	}
	// in units of 65536 bits: a half float holds no more than 65504
	return vec4(bits / 65536.0, finest, coarsest, by);
}
#endif

#ifdef NTSC_PASS_FIT
vec4 ntsc_pass_rate(vec2 pixel) {
	vec4 first = texelFetch(prev, ivec2(0), 0);
	float budget = NTSC_C(61);
	if (budget <= 0.0) {
		return vec4(first.y);
	}
	float found = first.z;
	for (int e = 0; e < 128; e++) {
		vec4 v = texelFetch(prev, ivec2(e % 16, e / 16), 0);
		if (v.x <= budget / 65536.0) {
			found = v.w;
			break;
		}
	}
	return vec4(found);
}
#endif

// What a pass writes; alpha 0 leaves the pixel as it was
vec4 ntsc_pass(vec2 pixel) {
#if defined(NTSC_PASS_SAMPLES) || defined(NTSC_PASS_BITS) || defined(NTSC_PASS_FIT) || defined(NTSC_PASS_GRAD0) || defined(NTSC_PASS_GRAD1)
	return ntsc_pass_rate(pixel);
#else
#ifdef NTSC_PASS_ERRORS
	return vec4(ntsc_pass_errors(pixel), 1.0);
#else
#ifdef NTSC_LOSS
#ifdef NTSC_PASS_COLUMNS
	if (ntsc_x_lost(ivec2(pixel))) {
		int shows = int(NTSC_C(8));
		if (shows == 3) {
			// stretched: the row of the picture just above the run of lost blocks goes down over it; a run that starts at the top keeps the picture before, one that
			// starts at the first block row takes the last row of that block row from this picture (the exact effect takes it from the picture before)
			int side = int(NTSC_C(10));
			int top = int(ntsc_x_lost_value(ivec2(pixel))) - 1;
			if (top > 0) {
				return vec4(ntsc_pass_rgb(vec2(pixel.x, float(top * side - 1) + 0.5)), 1.0);
			} else if (int(pixel.y) / side > 0) {
				return vec4(ntsc_pass_rgb(vec2(pixel.x, float(side - 1) + 0.5)), 1.0);
			} else if (cdc[2].w < 0.5) {
				return vec4(0.0);
			}
		} else if (shows == 0 && cdc[2].w < 0.5) {
			return vec4(0.0);
		} else if (shows == 1) {
			return vec4(ntsc_x_rgb(vec3(0.5, 0.0, 0.0)), 1.0);
		} else if (shows == 2) {
			return vec4(ntsc_x_rgb(vec3(NTSC_C(12), NTSC_C(13), NTSC_C(14))), 1.0);
		}
	}
#endif
#endif
	return vec4(ntsc_pass_rgb(pixel), 1.0);
#endif
#endif
}
