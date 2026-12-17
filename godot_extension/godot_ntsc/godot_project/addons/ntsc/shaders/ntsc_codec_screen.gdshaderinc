// A fast approximation of the block codec for the screen shader (the Compatibility renderer has no compute): each read of the picture returns what the codec would have made of
// the block it sits in, from means of the block read at coarse mip levels instead of its whole transform: the four quadrants of a luma block give its DC and its first three
// cosines (1,0) (0,1) (1,1), quantised with the steps of the real tables; a macroblock gives one DC to each colour. The blocks, the steps and the loss of fine detail follow the look
// (a heavy quality gives flat blocks), the ringing of the higher cosines, the generations, the rate control, loss, datamosh and bit errors are not drawn.
// The front end declares `source_texture` with mipmaps and `cdc[4]`: [0] block size, colour cell (columns, rows) of a macroblock; [1] the size of the capture picture and where the grid
// starts; [2] the quantiser steps of the luma at (0,0) (1,0) (0,1) (1,1); [3].x the step of the colour DC. `NTSC_CODEC_CAMERA` says the camera comes first (ntsc_camera_screen.gdshaderinc).

const float GRAIN_CHROMA = 0.2;
vec3 ntsc_codec_rgb(vec3 yiq) {
	return vec3(yiq.x + 0.956 * yiq.y + 0.619 * yiq.z, yiq.x - 0.272 * yiq.y - 0.647 * yiq.z, yiq.x - 1.106 * yiq.y + 1.703 * yiq.z);
}

vec3 ntsc_codec_yiq(vec3 v) {
	return vec3(dot(v, vec3(0.299, 0.587, 0.114)), dot(v, vec3(0.5959, -0.2746, -0.3213)), dot(v, vec3(0.2115, -0.5227, 0.3112)));
}

float ntsc_codec_round(float v) {
	return sign(v) * floor(abs(v) + 0.5);
}

// the mean colour of a square of the capture picture (its corner, its side), after the camera
vec3 ntsc_codec_mean(vec2 corner, vec2 side, vec4 solved) {
	vec2 small = cdc[1].xy;
	vec2 texels = vec2(textureSize(source_texture, 0));
	float lod = max(0.0, log2(max(side.x * texels.x / small.x, side.y * texels.y / small.y)));
	vec2 at = (corner + side * 0.5) / small;
#ifdef NTSC_CODEC_CAMERA
	return ntsc_cam_apply_with(textureLod(source_texture, at, lod).rgb, solved);
#else
	return textureLod(source_texture, at, lod).rgb;
#endif
}

// the picture at `uv` after the codec
vec3 ntsc_codec_fetch(vec2 uv) {
	float n = cdc[0].x;
	vec2 cell = cdc[0].yz;
	vec2 small = cdc[1].xy;
	vec2 shift = cdc[1].zw;
	vec2 pixel = clamp(floor(uv * small), vec2(0.0), small - 1.0);
	vec4 solved = vec4(1.0, 1.0, 1.0, 0.0);
	float grain = 0.0;
#ifdef NTSC_CODEC_CAMERA
	float sensor_gain;
	solved = ntsc_cam_solve_n(grain, sensor_gain);
#endif
	vec2 block = floor((pixel - shift) / n);
	vec2 corner = block * n + shift;
	vec2 local = pixel - corner;
	float half_side = n * 0.5;
	// the four quadrants of the luma block, by column then row
	float m00 = ntsc_codec_yiq(ntsc_codec_mean(corner, vec2(half_side), solved)).x;
	float m10 = ntsc_codec_yiq(ntsc_codec_mean(corner + vec2(half_side, 0.0), vec2(half_side), solved)).x;
	float m01 = ntsc_codec_yiq(ntsc_codec_mean(corner + vec2(0.0, half_side), vec2(half_side), solved)).x;
	float m11 = ntsc_codec_yiq(ntsc_codec_mean(corner + vec2(half_side), vec2(half_side), solved)).x;
	float s0 = 0.5 * sqrt(n);                                           // sum of the first cosine over half a block
	float s1 = sqrt(2.0 / n) / (2.0 * sin(3.14159265 / (2.0 * n)));     // the same for the second
	vec4 steps = cdc[2];
	float c00 = s0 * s0 * (m00 + m10 + m01 + m11 - 2.0) * 255.0;
	float c10 = s1 * s0 * ((m00 + m01) - (m10 + m11)) * 255.0;
	float c01 = s0 * s1 * ((m00 + m10) - (m01 + m11)) * 255.0;
	float c11 = s1 * s1 * (m00 - m10 - m01 + m11) * 255.0;
	// only what the quantiser takes from these terms is added to the pixel: a fine quality leaves the picture alone, a coarse one steps the low frequencies
	float e00 = ntsc_codec_round(c00 / steps.x) * steps.x - c00;
	float e10 = ntsc_codec_round(c10 / steps.y) * steps.y - c10;
	float e01 = ntsc_codec_round(c01 / steps.z) * steps.z - c01;
	float e11 = ntsc_codec_round(c11 / steps.w) * steps.w - c11;
	// the first two cosines at this pixel
	vec2 x = (local + 0.5) / n;
	float b0 = sqrt(1.0 / n);
	vec2 b1 = sqrt(2.0 / n) * cos(3.14159265 * x);
	// the pixel itself, not the capture pixel's mean: the output keeps the detail of the screen's own resolution
	vec3 raw = textureLod(source_texture, uv, 0.0).rgb;
	vec3 grained = vec3(0.0);
#ifdef NTSC_CODEC_CAMERA
	raw = ntsc_cam_apply_with(raw, solved);
	if (grain > 0.0) {
		grained = ntsc_cam_apply_full(textureLod(source_texture, uv, 0.0).rgb, solved, grain, uv) - raw;
	}
#endif
	float own = ntsc_codec_yiq(raw).x;
	// the camera's grain, in the luma only (the colour cells average it out); the exact codec keeps about as much of it at every quality tried (2.4, 1.3, 2.5 of 9), so it is not damped by the quantiser's step
	own += ntsc_codec_yiq(grained).x * 0.8;
	float luma = own + (e00 * b0 * b0 + e10 * b1.x * b0 + e01 * b0 * b1.y + e11 * b1.x * b1.y) / 255.0;
	// the colour: one value for every cell of the macroblock, and the quantiser's error of the DC of the macroblock
	vec2 period = n * cell;
	vec2 origin = floor((pixel - shift) / period) * period + shift;
	vec3 colors = ntsc_codec_yiq(ntsc_codec_mean(origin, period, solved));
	vec2 dc = colors.yz * n * 255.0;
	vec2 error = (vec2(ntsc_codec_round(dc.x / cdc[3].x), ntsc_codec_round(dc.y / cdc[3].x)) * cdc[3].x - dc) / (n * 255.0);
	vec2 corner_cell = origin + floor((pixel - origin) / cell) * cell;
	vec2 chroma = ntsc_codec_yiq(ntsc_codec_mean(corner_cell, cell, solved)).yz + error;
	chroma += ntsc_codec_yiq(grained).yz * GRAIN_CHROMA;
	return clamp(ntsc_codec_rgb(vec3(luma, chroma)), 0.0, 1.0);
}
