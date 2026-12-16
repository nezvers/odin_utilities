// The block codec of the exact effect as five small passes of SubViewports (the Compatibility renderer has no compute and no shared memory), the transform done one direction at a time:
// FEED the picture the codec is given (the camera's, in 8 bits, the colour averaged over its cells), ROWS the transform along the rows, DOWN along the columns with the quantiser, UP back along the
// columns, COLUMNS back along the rows and the colours again. Every pass is one texture of the capture picture's size in half floats: the channels are the luma and the two colour
// planes in code values, the colour planes on a grid of cells (a cell holds one value for all its pixels, so a pass reads the same value from any pixel of a cell).
// One coding, blocks of up to 16, the quantiser steps of the look as they are (a rate control is not searched); smoothed colour (UPSAMPLE) and deblocking (DEBLOCK, one pass for each axis) come after COLUMNS; generations repeat the chain (NTSC_FEED_PREV reads the picture before) with the grid of each coding in `cdc[1].zw`; no loss, datamosh or bit errors.
// The front end declares `cdc[3]` ([0] block size, colour cell columns and rows, the deblocking threshold; [1] the capture size and where the block grid starts; [2].x the deblocking strength, [2].yz the border), `tables` (the transform and the quantiser steps, see NTSC_BASIS), `prev` (the pass before; FEED has `source_texture` with mipmaps and, with the camera first, `cam[6]`, NTSC_RAW and NTSC_CODEC_CAMERA).

// the transform and the steps in one texture of 16 columns: rows 0 .. 15 the transform (row: the frequency), 16 .. 31 the luma steps, 32 .. 47 the colour steps
// a block of the grid may start left of the picture or end past it, and its coefficients are stored at the places of its samples: the textures have `cdc[2].yz` extra pixels on every side, the
// pass is called with the place in the picture (negative in the border) and reads add the border back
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
vec3 ntsc_x_pixel(vec2 at, vec2 small, float lod, vec4 solved) {
	return ntsc_x_yiq(NTSC_AT(int(clamp(at.x, 0.0, small.x - 1.0)), int(clamp(at.y, 0.0, small.y - 1.0))).rgb);
}
#else
vec3 ntsc_x_pixel(vec2 at, vec2 small, float lod, vec4 solved) {
	vec3 rgb = textureLod(source_texture, (clamp(at, vec2(0.0), small - 1.0) + 0.5) / small, lod).rgb;
#ifdef NTSC_CODEC_CAMERA
	rgb = ntsc_cam_apply_with(rgb, solved);
#endif
	return ntsc_x_yiq(floor(clamp(rgb, 0.0, 1.0) * 255.0 + 0.5) / 255.0);
}
#endif

vec3 ntsc_pass(vec2 pixel) {
	vec2 small = cdc[1].xy;
	vec2 shift = cdc[1].zw;
	vec2 cell = cdc[0].yz;
	float lod = 0.0;
	vec4 solved = vec4(1.0, 1.0, 1.0, 0.0);
#ifndef NTSC_FEED_PREV
	vec2 texels = vec2(textureSize(source_texture, 0));
	lod = max(0.0, log2(max(texels.x / small.x, texels.y / small.y)));
#endif
#ifdef NTSC_CODEC_CAMERA
	solved = ntsc_cam_solve();
#endif
	float luma = (ntsc_x_pixel(pixel, small, lod, solved).x - 0.5) * 255.0;
	vec2 corner = floor((pixel - shift) / cell) * cell + shift;
	vec2 sum = vec2(0.0);
	for (int y = 0; y < int(cell.y); y++) {
		for (int x = 0; x < int(cell.x); x++) {
			sum += ntsc_x_pixel(corner + vec2(float(x), float(y)), small, lod, solved).yz;
		}
	}
	return vec3(luma, sum / (cell.x * cell.y) * 255.0);
}
#endif

#ifdef NTSC_PASS_ROWS
vec3 ntsc_pass(vec2 pixel) {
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

#ifdef NTSC_PASS_DOWN
vec3 ntsc_pass(vec2 pixel) {
	vec2 small = cdc[1].xy;
	int n = int(cdc[0].x);
	vec3 out_ = vec3(0.0);
	for (int c = 0; c < 3; c++) {
		vec2 s = ntsc_x_stride(c);
		int u = int(floor((pixel.x - ntsc_x_origin(pixel.x, s.x, cdc[1].z)) / s.x));
		float start = ntsc_x_origin(pixel.y, s.y, cdc[1].w);
		int v = int(floor((pixel.y - start) / s.y));
		float sum = 0.0;
		for (int k = 0; k < n; k++) {
			float at = clamp(start + float(k) * s.y, -cdc[2].z, small.y - 1.0 + cdc[2].z);
			sum += NTSC_BASIS(v, k) * NTSC_AT(int(pixel.x), int(at))[c];
		}
		float step = max(1.0, floor(NTSC_STEP(c == 0 ? 0 : 1, v, u) + 0.5));
		out_[c] = ntsc_x_round(sum / step) * step;
	}
	return out_;
}
#endif

#ifdef NTSC_PASS_UP
vec3 ntsc_pass(vec2 pixel) {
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
vec3 ntsc_pass(vec2 pixel) {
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
vec3 ntsc_pass(vec2 pixel_) {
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
	vec3 smooth_ = vec3(lessThan(abs(delta), vec3(threshold))) * vec3(lessThan(abs(p1 - p0), vec3(threshold / 2.0))) * vec3(lessThan(abs(q1 - q0), vec3(threshold / 2.0)));
	return delta * smooth_ * share * cdc[2].x;
}

vec3 ntsc_pass(vec2 pixel_) {
	ivec2 pixel = ivec2(pixel_);
	vec3 yiq = ntsc_x_pick(pixel);
	vec3 luma = ntsc_x_edge(pixel, 0);
	vec3 chroma = ntsc_x_edge(pixel, 1);
	return ntsc_x_rgb(yiq + vec3(luma.x, chroma.yz));
}
#endif
