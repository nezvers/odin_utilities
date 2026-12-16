// The block codec of the effect (openfx/example_ntsc compression.odin, video1.odin) as compute passes of the compositor, with the same arithmetic. The compositor builds one shader for each of
// CODEC_BLOCKS (the DCT blocks), CODEC_COLORS (block colours, Video 1), CODEC_ERRORS (the bit errors, on the decoded blocks of the first coding), CODEC_UPSAMPLE (the colour interpolated back) and CODEC_DEBLOCK.
// For a fixed bitrate or a bitrate limit three passes run before the coding: CODEC_DETAIL (how much there is to code), CODEC_COUNT (with CODEC_BLOCKS: the sizes of the transformed values,
// only for the limit) and CODEC_SOLVE (one group: how much coarser the steps get).
// The buffer of the limit (rate.odin, when c[67] > 0) is walked a source frame at a time: CODEC_COUNT of the difference from the source last sent (CODEC_DIFF, not on a keyframe), CODEC_WALK
// (one group: is the frame sent, and the debt after it) and CODEC_KEEP (the source the decoder shows from now on).
// It works on the small capture picture when the look downscales (ntsc_camera.gdshaderinc makes it). Pictures are encoded RGB, left unclamped between passes.
// `c` is the data of ProcessorCompression (its layout: ntsc.CompGpuData).

layout(set = 0, binding = 0) uniform sampler2D source_texture;
#if !defined(CODEC_DETAIL) && !defined(CODEC_COUNT) && !defined(CODEC_SOLVE) && !defined(CODEC_WALK)
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D target_image;
#endif
layout(set = 0, binding = 2, std430) restrict readonly buffer Codec { float c[]; };
// Errors carried from frame to frame (mosh.odin, when c[64] > 0): MOSH_SEARCH finds the vector of every block of 16 against the source of the step before, MOSH_CARRY moves the error of the
// decoder's picture along (the compositor runs both once for each new source frame), CODEC_MOSH adds it to the decoded blocks.
#if defined(MOSH_SEARCH) || defined(MOSH_CARRY) || defined(CODEC_DIFF)
layout(set = 0, binding = 4) uniform sampler2D before_texture;      // the source of the step before (CODEC_DIFF: the last one sent)
#endif
#if defined(MOSH_CARRY) || defined(CODEC_MOSH)
layout(set = 0, binding = 5) uniform sampler2D error_texture;       // YIQ
#endif
#if defined(MOSH_CARRY)
layout(set = 0, binding = 6) uniform sampler2D vector_texture;
layout(rgba16f, set = 0, binding = 7) uniform restrict writeonly image2D keep_image;       // the source of this step
layout(set = 0, binding = 9) uniform sampler2D base_texture;       // mode 4: the picture a hold starts from
#endif
#if defined(CODEC_MOSH)
layout(set = 0, binding = 8) uniform sampler2D kept_texture;        // the source of the last step
#endif
// `axis`: of the deblocking; for the blocks: 1 when the texture written to still holds the picture of the frame before; of MOSH_CARRY: 0 no frame before, 1 the errors are carried,
// 2 keyframes were thrown away, 3 a keyframe came through before this frame, 4 the decoder's picture is `base_texture` (a hold begun from a picture of the screen); of CODEC_WALK: 1 a keyframe
#if !defined(CODEC_UPSAMPLE) && !defined(CODEC_ERRORS) && !defined(MOSH_SEARCH) && !defined(MOSH_CARRY) && !defined(CODEC_MOSH)
// the detail of the picture in quarters of a code value, the transformed values by their size against their step, and what the steps are multiplied by
// (the last three stay from frame to frame: the debt of the buffer, what it was before this frame, 1 when this frame is not sent)
layout(set = 0, binding = 3, std430) restrict buffer Rate { uint detail; uint bins[224]; float coarse; float fill; float fill_before; uint skip; };
#endif
layout(push_constant, std430) uniform Push { vec2 size; float coding; float axis; } push;

#if defined(CODEC_SOLVE) || defined(CODEC_WALK)
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;   // the candidates of codec_fit, a thread each
#elif defined(MOSH_SEARCH)
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;
#else
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
#endif

vec3 codec_yiq(vec3 v) {
	return vec3(dot(v, vec3(0.299, 0.587, 0.114)), dot(v, vec3(0.5959, -0.2746, -0.3213)), dot(v, vec3(0.2115, -0.5227, 0.3112)));
}

vec3 codec_rgb(vec3 y) {
	return vec3(y.x + 0.956 * y.y + 0.619 * y.z, y.x - 0.272 * y.y - 0.647 * y.z, y.x - 1.106 * y.y + 1.703 * y.z);
}

vec3 codec_pick(ivec2 at) {
	vec3 rgb = texelFetch(source_texture, clamp(at, ivec2(0), ivec2(push.size) - 1), 0).rgb;
#if defined(CODEC_BLOCKS) || defined(CODEC_COLORS) || defined(CODEC_DETAIL)
	// the codec is fed 8 bit pictures, as the exact effect is: a flat colour can sit on a rounding of the quantiser
	if (push.coding == 0.0) {
		rgb = floor(rgb * 255.0 + 0.5) / 255.0;
	}
#endif
	return codec_yiq(rgb);
}

#ifdef CODEC_DIFF
vec3 codec_sent(ivec2 at) {
	return codec_yiq(floor(texelFetch(before_texture, clamp(at, ivec2(0), ivec2(push.size) - 1), 0).rgb * 255.0 + 0.5) / 255.0);
}
#endif

float codec_round(float v) {
	return sign(v) * floor(abs(v) + 0.5);
}

#if defined(CODEC_BLOCKS) || defined(CODEC_COLORS)
// where the first block of the grid of this coding starts: at or left of the picture
ivec2 codec_first(ivec2 period) {
	int k = 16 + 2 * int(push.coding);
	ivec2 offset = ivec2(int(c[k]), int(c[k + 1]));
	return ivec2(offset.x > 0 ? offset.x - period.x : 0, offset.y > 0 ? offset.y - period.y : 0);
}

#ifndef CODEC_COUNT
// A pixel of the decoded picture, unless its block of the stream was lost (in the first coding)
void codec_store(ivec2 pixel, vec3 yiq) {
	int cols = int(c[9]);
	if (cols > 0 && push.coding == 0.0) {
		int side = int(c[10]);
		int n = int(c[1]);
		ivec2 block = pixel / side;
		float lost = c[68 + 3 * n * n + block.y * cols + block.x];
		if (lost > 0.0) {
			int shows = int(c[8]);
			if (shows == 0 && push.axis > 0.5) {
				return; // the picture before is still there
			}
			if (shows == 1) {
				yiq = vec3(0.5, 0.0, 0.0);
			} else if (shows == 2) {
				yiq = vec3(c[12], c[13], c[14]);
			} else if (shows == 3) {
				// the row above the run of lost blocks carried down (taken before the coding)
				int top = int(lost) - 1;
				if (top > 0) {
					yiq = codec_pick(ivec2(pixel.x, top * side - 1));
				} else if (block.y > 0) {
					yiq = codec_pick(ivec2(pixel.x, side - 1));
				}
			}
		}
	}
	imageStore(target_image, pixel, vec4(codec_rgb(yiq), 1.0));
}
#endif
#endif

#ifdef CODEC_BLOCKS
// one group is a macroblock: the luma blocks of one colour sample's size and a block for each colour (at most 4 + 2 blocks of 16 x 16)
// the compositor says how much a macroblock needs ((luma blocks + 2) x n x n values, n x n for the transform): the most is 1536 and 256, but a group that asks for 12 KB lets fewer of them run at once
#ifndef CODEC_SHARED
#define CODEC_SHARED 1536
#define CODEC_BASIS 256
#endif
shared float first[CODEC_SHARED];
shared float second[CODEC_SHARED];
shared float basis[CODEC_BASIS];   // the transform, once from the storage buffer
#ifdef CODEC_COUNT
shared uint counted[224];
// Counting every STRIDE-th group of a checkerboard (2: half of the macroblocks) and multiplying what it found: a picture with thousands of them gives the same histogram within its noise
#ifndef CODEC_STRIDE
#define CODEC_STRIDE 1
#endif
#endif

void codec_wait() {
	memoryBarrierShared();
	barrier();
}

void main() {
#if defined(CODEC_COUNT) && CODEC_STRIDE > 1
	// the whole group leaves together, before any barrier
	if (((gl_WorkGroupID.x + gl_WorkGroupID.y) % uint(CODEC_STRIDE)) != 0u) {
		return;
	}
#endif
	int n = int(c[1]);
	ivec2 cell = ivec2(int(c[2]), int(c[3]));
	ivec2 period = n * cell;
	ivec2 origin = codec_first(period) + ivec2(gl_WorkGroupID.xy) * period;
	int lumas = cell.x * cell.y;
	int area = n * n;
	int count = (lumas + 2) * area;
	int me = int(gl_LocalInvocationIndex);
	for (int e = me; e < area; e += 64) {
		basis[e] = c[68 + e];
	}
	// the samples, in code values around the middle grey
	for (int e = me; e < count; e += 64) {
		int j = e / area;
		ivec2 s = ivec2(e % n, (e % area) / n);
		if (j < lumas) {
			ivec2 at = origin + ivec2(j % cell.x, j / cell.x) * n + s;
#ifdef CODEC_DIFF
			first[e] = (codec_pick(at).x - codec_sent(at).x) * 255.0;
#else
			first[e] = (codec_pick(at).x - 0.5) * 255.0;
#endif
		} else {
			float sum = 0.0;
			for (int y = 0; y < cell.y; y++) {
				for (int x = 0; x < cell.x; x++) {
					vec3 yiq = codec_pick(origin + s * cell + ivec2(x, y));
#ifdef CODEC_DIFF
					yiq -= codec_sent(origin + s * cell + ivec2(x, y));
#endif
					sum += j == lumas ? yiq.y : yiq.z;
				}
			}
			first[e] = sum / float(cell.x * cell.y) * 255.0;
		}
	}
	codec_wait();
	// the transform along the rows, then down the columns with the quantiser
	for (int e = me; e < count; e += 64) {
		int u = e % n;
		int row = e - u;
		float sum = 0.0;
		for (int x = 0; x < n; x++) {
			sum += basis[u * n + x] * first[row + x];
		}
		second[e] = sum;
	}
	codec_wait();
#ifdef CODEC_COUNT
	// how large every value is against its step: 16 bins an octave from 1/8 up, as compCount does
	for (int e = me; e < 224; e += 64) {
		counted[e] = 0u;
	}
	codec_wait();
	for (int e = me; e < count; e += 64) {
		int k = e % area;
		int j = e / area;
		int u = k % n;
		int v = k / n;
		// a luma block of the macroblock that is outside of the picture is not coded
		if (j < lumas) {
			ivec2 at = origin + ivec2(j % cell.x, j / cell.x) * n;
			if (any(greaterThanEqual(at, ivec2(push.size))) || any(lessThanEqual(at + n, ivec2(0)))) {
				continue;
			}
		}
		float sum = 0.0;
		for (int y = 0; y < n; y++) {
			sum += basis[v * n + y] * second[e - k + y * n + u];
		}
		float ratio = abs(sum) / max(1.0, floor(c[68 + (j < lumas ? area : 2 * area) + k] + 0.5));
		if (ratio >= 0.125) {
			uint bits = floatBitsToUint(ratio);
			atomicAdd(counted[min((int(bits >> 23) - 124) * 16 + int((bits >> 19) & 15u), 223)], 1u);
		}
	}
	codec_wait();
	for (int e = me; e < 224; e += 64) {
		if (counted[e] > 0u) {
			atomicAdd(bins[e], counted[e] * uint(CODEC_STRIDE));
		}
	}
#else
	for (int e = me; e < count; e += 64) {
		int k = e % area;
		int block = e - k;
		int u = k % n;
		int v = k / n;
		float sum = 0.0;
		for (int y = 0; y < n; y++) {
			sum += basis[v * n + y] * second[block + y * n + u];
		}
		float quant = max(1.0, floor(c[68 + (block / area < lumas ? area : 2 * area) + k] * coarse + 0.5));
		first[e] = codec_round(sum / quant) * quant;
	}
	codec_wait();
	// and back
	for (int e = me; e < count; e += 64) {
		int k = e % area;
		int block = e - k;
		int u = k % n;
		int y = k / n;
		float sum = 0.0;
		for (int v = 0; v < n; v++) {
			sum += basis[v * n + y] * first[block + v * n + u];
		}
		second[e] = sum;
	}
	codec_wait();
	for (int e = me; e < count; e += 64) {
		int x = e % n;
		int row = e - x;
		float sum = 0.0;
		for (int u = 0; u < n; u++) {
			sum += basis[u * n + x] * second[row + u];
		}
		first[e] = sum;
	}
	codec_wait();
	for (int e = me; e < period.x * period.y; e += 64) {
		ivec2 p = ivec2(e % period.x, e / period.x);
		ivec2 pixel = origin + p;
		if (pixel.x < 0 || pixel.y < 0 || pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
			continue;
		}
		ivec2 luma = p / n;
		int chroma = (p.y / cell.y) * n + p.x / cell.x;
		vec3 yiq = vec3(first[(luma.y * cell.x + luma.x) * area + (p.y % n) * n + p.x % n] / 255.0 + 0.5, first[lumas * area + chroma] / 255.0, first[(lumas + 1) * area + chroma] / 255.0);
		codec_store(pixel, yiq);
	}
#endif
}
#endif

#ifdef CODEC_COLORS
// 4 x 4 pixels become one, two or eight colours of 5 bits a channel. A group is 2 x 2 blocks: each block's 16 invocations share the work on it, once.
shared vec3 loaded[64];
shared vec3 fills[4];
shared float fill_errors[4];
shared vec3 twos[64];
shared vec3 eights[64];
shared float two_errors[4];
shared float eight_errors[16]; // of the four quarters of each block
vec3 pixels[16];

void codec_wait() {
	memoryBarrierShared();
	barrier();
}

vec3 codec_555(vec3 v) {
	return floor(clamp(v, 0.0, 255.0) * 31.0 / 255.0 + 0.5) * 255.0 / 31.0;
}

float codec_distance(vec3 a, vec3 b) {
	vec3 d = a - b;
	return dot(d, d);
}

// two colours for the pixels of `members` (bits): split at the mean brightness, then every pixel moves to the nearer one. Returns the squared error, `chosen` the colour of each member.
float codec_two(int members, out vec3 chosen[16]) {
	float mean = 0.0;
	int count = 0;
	for (int k = 0; k < 16; k++) {
		if ((members & (1 << k)) != 0) {
			mean += dot(pixels[k], vec3(0.299, 0.587, 0.114));
			count++;
		}
	}
	mean /= float(count);
	int high = 0;
	for (int k = 0; k < 16; k++) {
		if ((members & (1 << k)) != 0 && dot(pixels[k], vec3(0.299, 0.587, 0.114)) > mean) {
			high |= 1 << k;
		}
	}
	vec3 a = vec3(0.0);
	vec3 b = vec3(0.0);
	for (int turn = 0; turn < 2; turn++) {
		vec3 sum_a = vec3(0.0);
		vec3 sum_b = vec3(0.0);
		float na = 0.0;
		float nb = 0.0;
		for (int k = 0; k < 16; k++) {
			if ((members & (1 << k)) == 0) {
				continue;
			}
			if ((high & (1 << k)) != 0) {
				sum_b += pixels[k];
				nb += 1.0;
			} else {
				sum_a += pixels[k];
				na += 1.0;
			}
		}
		if (na == 0.0 || nb == 0.0) {
			if (turn == 1) {
				break;
			}
			// all one brightness: one colour
			vec3 one = codec_555((sum_a + sum_b) / float(count));
			float error = 0.0;
			for (int k = 0; k < 16; k++) {
				if ((members & (1 << k)) != 0) {
					error += codec_distance(pixels[k], one);
				}
			}
			for (int k = 0; k < 16; k++) {
				chosen[k] = one;
			}
			return error;
		}
		a = sum_a / na;
		b = sum_b / nb;
		high = 0;
		for (int k = 0; k < 16; k++) {
			if (codec_distance(pixels[k], b) < codec_distance(pixels[k], a)) {
				high |= 1 << k;
			}
		}
	}
	vec3 qa = codec_555(a);
	vec3 qb = codec_555(b);
	float error = 0.0;
	for (int k = 0; k < 16; k++) {
		if ((members & (1 << k)) == 0) {
			continue;
		}
		chosen[k] = codec_distance(pixels[k], qb) < codec_distance(pixels[k], qa) ? qb : qa;
		error += codec_distance(pixels[k], chosen[k]);
	}
	return error;
}

void main() {
	ivec2 local = ivec2(gl_LocalInvocationID.xy);
	ivec2 within = local % 4;
	ivec2 which = local / 4;
	int block = which.y * 2 + which.x;
	int me = within.y * 4 + within.x;
	ivec2 origin = codec_first(ivec2(4)) + ivec2(gl_WorkGroupID.xy) * 8 + which * 4;
	loaded[block * 16 + me] = codec_rgb(codec_pick(origin + within)) * 255.0;
	codec_wait();
	float limit = c[11] * coarse * coarse;
	if (me < 5) {
		for (int k = 0; k < 16; k++) {
			pixels[k] = loaded[block * 16 + k];
		}
	}
	// one colour for the whole block
	if (me == 0) {
		vec3 sum = vec3(0.0);
		for (int k = 0; k < 16; k++) {
			sum += pixels[k];
		}
		vec3 fill = codec_555(sum / 16.0);
		float error = 0.0;
		for (int k = 0; k < 16; k++) {
			error += codec_distance(pixels[k], fill);
		}
		fills[block] = fill;
		fill_errors[block] = error;
	}
	codec_wait();
	// when that is not close enough: two colours (the first of the block), and two for each quarter (the four after it)
	if (me < 5 && fill_errors[block] > limit) {
		int members = me == 0 ? 0xFFFF : (me == 1 ? 0x0033 : (me == 2 ? 0x00CC : (me == 3 ? 0x3300 : 0xCC00)));
		vec3 chosen[16];
		float error = codec_two(members, chosen);
		for (int k = 0; k < 16; k++) {
			if ((members & (1 << k)) == 0) {
				continue;
			}
			if (me == 0) {
				twos[block * 16 + k] = chosen[k];
			} else {
				eights[block * 16 + k] = chosen[k];
			}
		}
		if (me == 0) {
			two_errors[block] = error;
		} else {
			eight_errors[block * 4 + me - 1] = error;
		}
	}
	codec_wait();
	ivec2 pixel = origin + within;
	if (pixel.x < 0 || pixel.y < 0 || pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	vec3 coded = fills[block];
	float fill_error = fill_errors[block];
	if (fill_error > limit) {
		float eight_error = eight_errors[block * 4] + eight_errors[block * 4 + 1] + eight_errors[block * 4 + 2] + eight_errors[block * 4 + 3];
		float good = max(limit, eight_error * 1.05 + 0.001);
		if (fill_error > good) {
			coded = two_errors[block] <= good ? twos[block * 16 + me] : eights[block * 16 + me];
		}
	}
	codec_store(pixel, codec_yiq(coded / 255.0));
}
#endif

#ifdef CODEC_UPSAMPLE
// the colour put back from its samples by interpolation (a sample's value is in all of its pixels)
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(push.size);
	if (pixel.x >= size.x || pixel.y >= size.y) {
		return;
	}
	ivec2 cell = ivec2(int(c[2]), int(c[3]));
	vec2 f = (vec2(pixel) + 0.5) / vec2(cell) - 0.5;
	ivec2 base = ivec2(floor(f));
	vec2 share = f - vec2(base);
	ivec2 most = (size - 1) / cell;
	ivec2 low = clamp(base, ivec2(0), most) * cell;
	ivec2 high = clamp(base + 1, ivec2(0), most) * cell;
	vec2 top = mix(codec_pick(low).yz, codec_pick(ivec2(high.x, low.y)).yz, share.x);
	vec2 bottom = mix(codec_pick(ivec2(low.x, high.y)).yz, codec_pick(high).yz, share.x);
	imageStore(target_image, pixel, vec4(codec_rgb(vec3(codec_pick(pixel).x, mix(top, bottom, share.y))), 1.0));
}
#endif

#ifdef CODEC_DEBLOCK
// the two pixels at each side of a block edge move towards each other when the step is the quantiser's and not the picture's; `push.axis` 0 across the columns, 1 across the rows
vec3 codec_edge(ivec2 pixel, int plane) {
	int axis = int(push.axis);
	int period = int(c[1]) * (plane > 0 ? int(c[2 + axis]) : 1);
	int offset = int(c[16 + 2 * int(push.coding) + axis]);
	int at = axis == 0 ? pixel.x : pixel.y;
	int length_ = int(axis == 0 ? push.size.x : push.size.y);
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
	ivec2 step_ = axis == 0 ? ivec2(1, 0) : ivec2(0, 1);
	ivec2 q = pixel + step_ * (edge - at);
	vec3 p1 = codec_pick(q - 2 * step_);
	vec3 p0 = codec_pick(q - step_);
	vec3 q0 = codec_pick(q);
	vec3 q1 = codec_pick(q + step_);
	vec3 delta = q0 - p0;
	// a rate controlled picture has coarser (or finer) steps, and its filter follows them
	float threshold = c[6];
	if (c[60] > 0.0 || c[61] > 0.0) {
		threshold = c[7] * (4.0 + 0.9 * max(1.0, 16.0 * c[63] * coarse * sqrt(c[1] / 8.0))) / 255.0;
	}
	vec3 smooth_ = vec3(lessThan(abs(delta), vec3(threshold))) * vec3(lessThan(abs(p1 - p0), vec3(threshold / 2.0))) * vec3(lessThan(abs(q1 - q0), vec3(threshold / 2.0)));
	return delta * smooth_ * share * c[7];
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	vec3 yiq = codec_pick(pixel);
	vec3 luma = codec_edge(pixel, 0);
	vec3 chroma = codec_edge(pixel, 1);
	imageStore(target_image, pixel, vec4(codec_rgb(yiq + vec3(luma.x, chroma.yz)), 1.0));
}
#endif

#ifdef CODEC_DETAIL
// the gradient of the luma, right and down (compDetail), summed a group at a time
shared uint group_detail;

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(push.size);
	if (gl_LocalInvocationIndex == 0u) {
		group_detail = 0u;
	}
	memoryBarrierShared();
	barrier();
	if (pixel.x < size.x - 1 && pixel.y < size.y) {
		float here = codec_pick(pixel).x;
		float gradient = abs(codec_pick(pixel + ivec2(1, 0)).x - here) + abs(codec_pick(pixel + ivec2(0, 1)).x - here);
		atomicAdd(group_detail, uint(gradient * 255.0 * 4.0 + 0.5));
	}
	memoryBarrierShared();
	barrier();
	if (gl_LocalInvocationIndex == 0u) {
		atomicAdd(detail, group_detail);
	}
}
#endif

#if defined(CODEC_SOLVE) || defined(CODEC_WALK)
// the bits the counted values take with the steps multiplied by `by` (compBits)
float codec_bits(float by) {
	float total = 0.0;
	for (int bin = 0; bin < 224; bin++) {
		if (bins[bin] == 0u) {
			continue;
		}
		float ratio = exp2(float(bin / 16 - 3)) * (1.0 + (float(bin % 16) + 0.5) / 16.0);
		int level = int(ratio / by + 0.5);
		if (level > 0) {
			total += float(bins[bin]) * float(2 + 2 * (findMSB(level) + 1));
		}
	}
	return total;
}

shared float fit_bits[65];

// compFit: how coarse the steps get to fit a budget, between `finest` and `coarsest`. The exact effect halves the range of the logarithm ten times; here the group tries the 1024 steps of
// that grid in two rounds (every 16th, then the 15 between), which finds the same one and does not leave one thread to walk the bins twelve times. Every thread of the group calls it.
float codec_fit(float finest, float coarsest, float budget) {
	int me = int(gl_LocalInvocationIndex);
	float low = log(finest);
	float high = log(coarsest);
	// candidate 0 is the finest, 1 the coarsest, 2 to 64 the grid at 16, 32, ... 1008
	for (int e = me; e < 65; e += 64) {
		float by = e == 0 ? finest : e == 1 ? coarsest : exp(low + (high - low) * float(16 * (e - 1)) / 1024.0);
		fit_bits[e] = codec_bits(by);
	}
	barrier();
	if (fit_bits[0] <= budget) {
		return finest;
	}
	if (fit_bits[1] > budget) {
		return coarsest;
	}
	int first = 64;
	for (int e = 2; e < 65; e++) {
		if (fit_bits[e] <= budget) {
			first = e - 1;
			break;
		}
	}
	int start = 16 * (first - 1);
	barrier();
	if (me >= 1 && me <= 15) {
		fit_bits[me] = codec_bits(exp(low + (high - low) * float(start + me) / 1024.0));
	}
	barrier();
	int found = first == 64 ? 1024 : 16 * first;
	for (int k = 1; k <= 15; k++) {
		if (fit_bits[k] <= budget) {
			found = start + k;
			break;
		}
	}
	barrier();
	return found >= 1024 ? coarsest : exp(low + (high - low) * float(found) / 1024.0);
}
#endif

#ifdef CODEC_SOLVE
void main() {
	// compSqueeze, then compFit
	float finest = 1.0;
	if (c[60] > 0.0) {
		float mean = float(detail) / 4.0 / (push.size.x * push.size.y);
		finest = clamp(pow(max(0.05, mean / 14.0), c[60]), 0.5, 6.0);
	}
	float found = finest;
	float budget = c[61];
	if (budget > 0.0) {
		// what the buffer has left is for this frame too
		budget += max(0.0, c[67] - (c[67] > 0.0 ? fill_before : 0.0));
		found = codec_fit(finest, max(c[62], finest), budget);
	}
	if (gl_LocalInvocationIndex == 0u) {
		coarse = found;
	}
}
#endif

#ifdef CODEC_WALK
// a source frame of RateReplay: what it takes of the buffer, or that it is not sent at all
void main() {
	bool key = push.axis > 0.5;
	float share = c[61];
	float capacity = c[67];
	float debt = key ? 0.0 : min(fill, capacity);
	float coarsest = max(c[62], 1.0);
	float room = share + max(0.0, capacity - debt);
	float fitted = codec_fit(1.0, coarsest, room);
	if (gl_LocalInvocationIndex != 0u) {
		return;
	}
	float bits = codec_bits(fitted);
	fill_before = debt;
	if (!key && debt > 0.0 && bits > room) {
		fill = max(0.0, debt - share);
		skip = 1u;
	} else {
		fill = min(capacity, max(0.0, debt + bits - share));
		skip = 0u;
	}
}
#endif

#ifdef CODEC_KEEP
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (skip != 0u || pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	imageStore(target_image, pixel, texelFetch(source_texture, pixel, 0));
}
#endif

#ifdef CODEC_ERRORS
// The changes of the row of macroblocks a pixel is in, walked from the last to the first: a moved row sends the pixel to where it came from, and what was added there before it moved comes along.
// (The exact effect clips the brightness after every change, here once at the end.)
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	int n = int(c[1]);
	ivec2 cell = ivec2(int(c[2]), int(c[3]));
	int side = int(c[10]);
	int start = int(c[15]);
	int rows = (int(c[59]) + side - 1) / side;
	int row = pixel.y / side;
	int cols = int(c[9]);
	// a lost block shows what the decoder shows instead, errors or none
	bool lost = false;
	if (cols > 0) {
		ivec2 block = pixel / side;
		lost = c[68 + 3 * n * n + block.y * cols + block.x] > 0.0;
	}
	int x = pixel.x;
	vec3 delta = vec3(0.0);
	int from = lost ? 0 : int(c[start + row]);
	int to = lost ? 0 : int(c[start + row + 1]);
	for (int i = to - 1; i >= from; i--) {
		int at = start + rows + 1 + i * 8;
		int kind = int(c[at]);
		int left = int(c[at + 1]);
		if (kind == 2) {
			if (x >= left) {
				x -= int(c[at + 7]);
			}
			continue;
		}
		int plane = int(c[at + 4]);
		float value = 0.0;
		if (kind == 1) {
			value = x >= left ? c[at + 3] : 0.0;
		} else {
			ivec2 size_of = plane > 0 ? cell : ivec2(1);
			ivec2 d = ivec2(x - left, pixel.y - int(c[at + 2]));
			if (d.x >= 0 && d.y >= 0 && d.x < n * size_of.x && d.y < n * size_of.y) {
				value = c[68 + int(c[at + 6]) * n + d.y / size_of.y] * c[68 + int(c[at + 5]) * n + d.x / size_of.x] * c[at + 3];
			}
		}
		delta += vec3(plane == 0 ? value : 0.0, plane == 1 ? value : 0.0, plane == 2 ? value : 0.0);
	}
	vec3 rgb = texelFetch(source_texture, ivec2(x, pixel.y), 0).rgb;
	if (delta != vec3(0.0)) {
		vec3 yiq = codec_yiq(rgb);
		yiq.x = delta.x != 0.0 ? clamp(yiq.x + delta.x / 255.0, 0.0, 1.0) : yiq.x;
		// the colour planes of the codec are Cb and Cr
		float db = 1.772 * delta.y / 255.0;
		float dr = 1.402 * delta.z / 255.0;
		float dg = -(0.299 * dr + 0.114 * db) / 0.587;
		yiq.yz += codec_yiq(vec3(dr, dg, db)).yz;
		rgb = codec_rgb(yiq);
	}
	imageStore(target_image, pixel, vec4(rgb, 1.0));
}
#endif

#ifdef MOSH_SEARCH
float mosh_luma(sampler2D from, ivec2 at) {
	return codec_yiq(texelFetch(from, at, 0).rgb).x;
}

// the difference of a block of this source and the block of the one before moved by v, every second sample of every second row
float mosh_cost(ivec2 block, ivec2 v, float bias, float limit) {
	if (abs(v.x) > 16 || abs(v.y) > 16) {
		return 1e30;
	}
	ivec2 size = ivec2(push.size);
	float sum = 0.0;
	for (int y = block.y; y < min(block.y + 16, size.y); y += 2) {
		for (int x = block.x; x < min(block.x + 16, size.x); x += 2) {
			sum += abs(mosh_luma(source_texture, ivec2(x, y)) - mosh_luma(before_texture, clamp(ivec2(x, y) + v, ivec2(0), size - 1)));
		}
		if (sum + bias >= limit) {
			break;
		}
	}
	return sum + bias;
}

// one invocation a block: from zero (favoured, so a still block stays still) a shrinking diamond. The exact effect also starts from the vector of the block to the left.
void main() {
	ivec2 block = ivec2(gl_GlobalInvocationID.xy) * 16;
	if (block.x >= int(push.size.x) || block.y >= int(push.size.y)) {
		return;
	}
	ivec2 best = ivec2(0);
	float best_cost = mosh_cost(block, best, -12.0, 1e30);
	const ivec2 ways[4] = ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
	for (int step_size = 8; step_size >= 1; step_size /= 2) {
		bool moved = true;
		for (int guard = 0; moved && guard < 8; guard++) {
			moved = false;
			for (int k = 0; k < 4; k++) {
				ivec2 v = best + ways[k] * step_size;
				float cost = mosh_cost(block, v, 0.0, best_cost);
				if (cost < best_cost) {
					best_cost = cost;
					best = v;
					moved = true;
				}
			}
		}
	}
	imageStore(target_image, ivec2(gl_GlobalInvocationID.xy), vec4(vec2(best), 0.0, 0.0));
}
#endif

#if defined(MOSH_CARRY) || defined(CODEC_MOSH)
// whether the block of the stream that holds a pixel was lost
bool mosh_lost(ivec2 pixel) {
	int cols = int(c[9]);
	if (cols == 0) {
		return false;
	}
	int n = int(c[1]);
	ivec2 block = pixel / int(c[10]);
	return c[68 + 3 * n * n + block.y * cols + block.x] > 0.0;
}
#endif

#ifdef MOSH_CARRY
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(push.size);
	if (pixel.x >= size.x || pixel.y >= size.y) {
		return;
	}
	vec3 rgb = texelFetch(source_texture, pixel, 0).rgb;
	imageStore(keep_image, pixel, vec4(rgb, 1.0));
	int mode = int(push.axis);
	vec3 error = vec3(0.0);
	if (mode == 4) {
		error = codec_yiq(texture(base_texture, (vec2(pixel) + 0.5) / vec2(size)).rgb) - codec_yiq(rgb);
	} else if (mode != 0) {
		ivec2 v = ivec2(0);
		bool replace = mode == 2;
		if (mode != 3) {
			v = ivec2(texelFetch(vector_texture, pixel / 16, 0).xy);
			int added = int(c[66]);
			if (added > 0) {
				int across = (size.x + 15) / 16;
				int at = added + 2 * (pixel.y / 16 * across + pixel.x / 16);
				v += ivec2(int(c[at]), int(c[at + 1]));
				replace = true;
			}
		}
		// the decoder repeats its last picture where it lost the block (when that is how it conceals)
		if (int(c[8]) == 0 && mosh_lost(pixel)) {
			v = ivec2(0);
			replace = true;
		}
		ivec2 from = clamp(pixel + v, ivec2(0), size - 1);
		if (mode != 3) {
			error = texelFetch(error_texture, from, 0).rgb;
		}
		if (replace) {
			error += codec_yiq(texelFetch(before_texture, from, 0).rgb) - codec_yiq(rgb);
		}
	}
	imageStore(target_image, pixel, vec4(error, 0.0));
}
#endif

#ifdef CODEC_MOSH
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	// the colour of a picture with subsampled chroma is one sample for a cell of pixels: the error of the cell's first pixel is what that sample carries
	ivec2 cell = ivec2(int(c[2]), int(c[3]));
	ivec2 first = pixel / cell * cell;
	vec3 error = vec3(texelFetch(error_texture, pixel, 0).x, texelFetch(error_texture, first, 0).yz);
	vec3 rgb = texelFetch(source_texture, pixel, 0).rgb;
	if (mosh_lost(pixel)) {
		int shows = int(c[8]);
		if (shows == 0) {
			// the last picture, with what was wrong with it
			rgb = codec_rgb(codec_yiq(texelFetch(kept_texture, pixel, 0).rgb) + texelFetch(error_texture, pixel, 0).rgb);
		}
	} else {
		rgb += codec_rgb(error);
	}
	imageStore(target_image, pixel, vec4(rgb, 1.0));
}
#endif
