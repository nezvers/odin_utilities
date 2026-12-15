// The block codec of the exact effect for one pixel of the capture picture, with the transform done for the pixel's own blocks (the Compatibility renderer has no compute and no shared
// memory, so every pixel repeats its block's work: about 3000 multiply adds). This is the pass of an `NtscScreen` with a source texture, drawn in a SubViewport the size of the capture
// picture; the screen shader reads its texture instead of the source. One coding, blocks of up to 8, the quantiser steps of the look as they are (a rate control is not searched):
// no generations, deblocking, smoothed colour, loss, datamosh or bit errors.
// The front end declares `source_texture` (with mipmaps), `cdc[2]` ([0] block size, colour cell columns and rows; [1] the capture size and where the block grid starts), `basis[16]` (the
// transform, row of the frequency), `lstep[16]` and `cstep[16]` (the quantiser steps of the luma and the colour) and, with the camera first, `cam[6]` and NTSC_RAW (ntsc_camera_screen).

#define NTSC_BASIS(k) basis[(k) / 4][(k) % 4]
#define NTSC_STEP(luma, k) ((luma) ? lstep[(k) / 4][(k) % 4] : cstep[(k) / 4][(k) % 4])

vec3 ntsc_x_yiq(vec3 v) {
	return vec3(dot(v, vec3(0.299, 0.587, 0.114)), dot(v, vec3(0.5959, -0.2746, -0.3213)), dot(v, vec3(0.2115, -0.5227, 0.3112)));
}

float ntsc_x_round(float v) {
	return sign(v) * floor(abs(v) + 0.5);
}

// the colour of a pixel of the capture picture as the codec is fed: the camera's, in 8 bits
vec3 ntsc_x_pixel(vec2 at, vec2 small, float lod, vec4 solved) {
	vec3 rgb = textureLod(source_texture, (clamp(at, vec2(0.0), small - 1.0) + 0.5) / small, lod).rgb;
#ifdef NTSC_CODEC_CAMERA
	rgb = ntsc_cam_apply_with(rgb, solved);
#endif
	return ntsc_x_yiq(floor(clamp(rgb, 0.0, 1.0) * 255.0 + 0.5) / 255.0);
}

// the value of one pixel of a block after the transform, the quantiser and the transform back: `values` are the block's samples (n x n, row by row)
float ntsc_x_decode(float values[64], bool luma, int n, ivec2 at) {
	float rows[64];
	for (int y = 0; y < n; y++) {
		for (int u = 0; u < n; u++) {
			float sum = 0.0;
			for (int x = 0; x < n; x++) {
				sum += NTSC_BASIS(u * n + x) * values[y * n + x];
			}
			rows[y * n + u] = sum;
		}
	}
	float down[64];
	for (int u = 0; u < n; u++) {
		for (int y = 0; y < n; y++) {
			down[y * n + u] = 0.0;
		}
	}
	for (int v = 0; v < n; v++) {
		for (int u = 0; u < n; u++) {
			float sum = 0.0;
			for (int y = 0; y < n; y++) {
				sum += NTSC_BASIS(v * n + y) * rows[y * n + u];
			}
			float step = max(1.0, floor(NTSC_STEP(luma, v * n + u) + 0.5));
			down[v * n + u] = ntsc_x_round(sum / step) * step;
		}
	}
	float result = 0.0;
	for (int u = 0; u < n; u++) {
		float along = 0.0;
		for (int v = 0; v < n; v++) {
			along += NTSC_BASIS(v * n + at.y) * down[v * n + u];
		}
		result += NTSC_BASIS(u * n + at.x) * along;
	}
	return result;
}

vec3 ntsc_codec_exact(vec2 uv) {
	int n = int(cdc[0].x);
	ivec2 cell = ivec2(int(cdc[0].y), int(cdc[0].z));
	vec2 small = cdc[1].xy;
	vec2 shift = cdc[1].zw;
	vec2 pixel = clamp(floor(uv * small), vec2(0.0), small - 1.0);
	vec2 texels = vec2(textureSize(source_texture, 0));
	float lod = max(0.0, log2(max(texels.x / small.x, texels.y / small.y)));
	vec4 solved = vec4(1.0, 1.0, 1.0, 0.0);
#ifdef NTSC_CODEC_CAMERA
	solved = ntsc_cam_solve();
#endif
	// the luma block this pixel is in
	vec2 corner = floor((pixel - shift) / float(n)) * float(n) + shift;
	float samples[64];
	for (int y = 0; y < n; y++) {
		for (int x = 0; x < n; x++) {
			samples[y * n + x] = (ntsc_x_pixel(corner + vec2(float(x), float(y)), small, lod, solved).x - 0.5) * 255.0;
		}
	}
	float luma = ntsc_x_decode(samples, true, n, ivec2(pixel - corner)) / 255.0 + 0.5;
	// the colour of the macroblock: one sample for each cell of the pixels
	vec2 period = vec2(float(n * cell.x), float(n * cell.y));
	vec2 origin = floor((pixel - shift) / period) * period + shift;
	float in_phase[64];
	float quadrature[64];
	float share = 1.0 / float(cell.x * cell.y);
	for (int y = 0; y < n; y++) {
		for (int x = 0; x < n; x++) {
			vec2 sum = vec2(0.0);
			for (int cy = 0; cy < cell.y; cy++) {
				for (int cx = 0; cx < cell.x; cx++) {
					sum += ntsc_x_pixel(origin + vec2(float(x * cell.x + cx), float(y * cell.y + cy)), small, lod, solved).yz;
				}
			}
			in_phase[y * n + x] = sum.x * share * 255.0;
			quadrature[y * n + x] = sum.y * share * 255.0;
		}
	}
	ivec2 own = ivec2((pixel - origin)) / cell;
	vec2 chroma = vec2(ntsc_x_decode(in_phase, false, n, own), ntsc_x_decode(quadrature, false, n, own)) / 255.0;
	vec3 yiq = vec3(luma, chroma);
	return clamp(vec3(yiq.x + 0.956 * yiq.y + 0.619 * yiq.z, yiq.x - 0.272 * yiq.y - 0.647 * yiq.z, yiq.x - 1.106 * yiq.y + 1.703 * yiq.z), 0.0, 1.0);
}
