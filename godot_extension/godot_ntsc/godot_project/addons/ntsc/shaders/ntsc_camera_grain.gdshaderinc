// The grain of the camera for the screen shader, in a file of its own so that the pass that draws it into a texture (NtscScreen._grain_step) can include it without the rest of the camera.
// The front end declares `cam[6]` (the first 24 numbers of ProcessorCapture) and, for a one chip sensor, defines NTSC_CAM_MOSAIC or NTSC_CAM_LINES.

float ntsc_cam_c(int k) {
	return cam[k / 4][k % 4];
}

// the grain is not the exact effect's (its generator runs along a row in 64 bit), the same shape and strength as the compute pass
float ntsc_cam_gauss(uvec3 v) {
	v = v * 1664525u + 1013904223u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	v ^= v >> uvec3(16u);
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	return (float(v.x >> 8u) / 16777216.0 + float(v.y >> 8u) / 16777216.0 - 1.0) * 2.449;
}

#if defined(NTSC_CAM_MOSAIC) || defined(NTSC_CAM_LINES)
// the grain of a one chip sensor (camera_sensor_grain of ntsc_camera.gdshaderinc, camera_grain.odin): noise at every photosite put through the sensor's own reconstruction of the colours, so the
// colour grain comes in blotches a few capture pixels across
float ntsc_cam_photosite(int x, int y, int tag) {
	return ntsc_cam_gauss(uvec3(uint(x + 2), uint(y + 4), uint(int(ntsc_cam_c(18))) * 5u + 7u + uint(tag)));
}

int ntsc_cam_bounce(int v, int count) {
	return v < 0 ? -v : (v >= count ? 2 * count - 2 - v : v);
}

#ifdef NTSC_CAM_LINES
vec2 ntsc_cam_noise_line(int x, int y) {
	int tag = (y & 1) == 0 ? 2 : 3;
	float s[5];
	for (int k = 0; k < 5; k++) {
		s[k] = ntsc_cam_photosite(x + k - 2, y, tag) + ntsc_cam_photosite(x + k - 2, y + 1, tag);
	}
	bool red_line = (y & 3) < 2;
	float acc = 0.0;
	for (int t = 0; t < 4; t++) {
		float step_ = s[t + 1] - s[t];
		acc += float(t == 0 || t == 3 ? 1 : 3) * ((((x + t) & 1) == 0) == red_line ? step_ : -step_);
	}
	return vec2((s[1] + 2.0 * s[2] + s[3]) * 0.25, acc * 0.125);
}

vec3 ntsc_cam_sensor_grain_compute(ivec2 px) {
	vec2 own = ntsc_cam_noise_line(px.x, px.y);
	float other = ntsc_cam_noise_line(px.x, px.y >= 2 ? px.y - 2 : px.y + 2).y;
	bool red_line = (px.y & 3) < 2;
	float cr = red_line ? own.y : other;
	float cb = red_line ? other : own.y;
	float green = (2.0 * own.x - cr - cb) / 5.0;
	return vec3((cr + green) / 2.0, green, (cb + green) / 2.0);
}
#else
vec3 ntsc_cam_sensor_grain_compute(ivec2 px) {
	ivec2 size = ivec2(int(ntsc_cam_c(0)), int(ntsc_cam_c(1)));
	float n[9];
	for (int y = 0; y < 3; y++) {
		for (int x = 0; x < 3; x++) {
			n[y * 3 + x] = ntsc_cam_photosite(ntsc_cam_bounce(px.x + x - 1, size.x), ntsc_cam_bounce(px.y + y - 1, size.y), 1);
		}
	}
	bool even_x = (px.x & 1) == 0;
	bool even_y = (px.y & 1) == 0;
	if (even_x == even_y) {
		float diagonal = (n[0] + n[2] + n[6] + n[8]) * 0.25;
		return vec3(even_x ? n[4] : diagonal, (n[3] + n[5] + n[1] + n[7]) * 0.25, even_x ? diagonal : n[4]);
	}
	float across = (n[3] + n[5]) * 0.5;
	float along = (n[1] + n[7]) * 0.5;
	return vec3(even_y ? across : along, n[4], even_y ? along : across);
}
#endif
#endif

