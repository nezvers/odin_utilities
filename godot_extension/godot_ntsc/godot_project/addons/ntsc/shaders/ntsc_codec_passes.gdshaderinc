// The block codec of the exact effect as five small passes of SubViewports (the Compatibility renderer has no compute and no shared memory), the transform done one direction at a time:
// FEED the picture the codec is given (the camera's, in 8 bits, the colour averaged over its cells), ROWS the transform along the rows, DOWN along the columns with the quantiser, UP back along the
// columns, COLUMNS back along the rows and the colours again. Every pass is one texture of the capture picture's size in half floats: the channels are the luma and the two colour
// planes in code values, the colour planes on a grid of cells (a cell holds one value for all its pixels, so a pass reads the same value from any pixel of a cell).
// One coding, blocks of up to 8, the quantiser steps of the look as they are (a rate control is not searched); no generations, deblocking, smoothed colour, loss, datamosh or bit errors.
// The front end declares `cdc[2]` ([0] block size, colour cell columns and rows; [1] the capture size and where the block grid starts), `basis[16]` (the transform), `lstep[16]` and `cstep[16]`
// (the quantiser steps), `prev` (the pass before; FEED has `source_texture` with mipmaps and, with the camera first, `cam[6]`, NTSC_RAW and NTSC_CODEC_CAMERA).

#define NTSC_BASIS(k) basis[(k) / 4][(k) % 4]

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
vec3 ntsc_x_pixel(vec2 at, vec2 small, float lod, vec4 solved) {
	vec3 rgb = textureLod(source_texture, (clamp(at, vec2(0.0), small - 1.0) + 0.5) / small, lod).rgb;
#ifdef NTSC_CODEC_CAMERA
	rgb = ntsc_cam_apply_with(rgb, solved);
#endif
	return ntsc_x_yiq(floor(clamp(rgb, 0.0, 1.0) * 255.0 + 0.5) / 255.0);
}

vec3 ntsc_pass(vec2 pixel) {
	vec2 small = cdc[1].xy;
	vec2 shift = cdc[1].zw;
	vec2 cell = cdc[0].yz;
	vec2 texels = vec2(textureSize(source_texture, 0));
	float lod = max(0.0, log2(max(texels.x / small.x, texels.y / small.y)));
	vec4 solved = vec4(1.0, 1.0, 1.0, 0.0);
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
			float at = clamp(start + float(k) * s, 0.0, small.x - 1.0);
			sum += NTSC_BASIS(u * n + k) * texelFetch(prev, ivec2(int(at), int(pixel.y)), 0)[c];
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
			float at = clamp(start + float(k) * s.y, 0.0, small.y - 1.0);
			sum += NTSC_BASIS(v * n + k) * texelFetch(prev, ivec2(int(pixel.x), int(at)), 0)[c];
		}
		float step = max(1.0, floor((c == 0 ? lstep[(v * n + u) / 4][(v * n + u) % 4] : cstep[(v * n + u) / 4][(v * n + u) % 4]) + 0.5));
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
			float row = clamp(start + float(v) * s, 0.0, small.y - 1.0);
			sum += NTSC_BASIS(v * n + at_y) * texelFetch(prev, ivec2(int(pixel.x), int(row)), 0)[c];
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
			float column = clamp(start + float(u) * s, 0.0, small.x - 1.0);
			sum += NTSC_BASIS(u * n + at_x) * texelFetch(prev, ivec2(int(column), int(pixel.y)), 0)[c];
		}
		out_[c] = sum;
	}
	vec3 yiq = vec3(out_.x / 255.0 + 0.5, out_.yz / 255.0);
	return clamp(vec3(yiq.x + 0.956 * yiq.y + 0.619 * yiq.z, yiq.x - 0.272 * yiq.y - 0.647 * yiq.z, yiq.x - 1.106 * yiq.y + 1.703 * yiq.z), 0.0, 1.0);
}
#endif
