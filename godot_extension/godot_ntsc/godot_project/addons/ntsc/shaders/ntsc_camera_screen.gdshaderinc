// The colour part of the camera for the screen shader, which has no compute passes (the Compatibility renderer): exposure and veiling flare from what the picture meters to, the knee and the
// recovery of blown highlights, white balance and tint, black level and saturation: the arithmetic of ntsc_camera.gdshaderinc (CAMERA_SOLVE, CAMERA_PIXELS, CAMERA_FINISH) on the picture's own size.
// What it does not do: the grain of a one chip sensor, noise reduction, smear, the colour mosaic, fields, a slow frame rate, the aliasing of the shrink; the metering looks at a grid of 3 x 3 points
// (the compute pass every second pixel, with the median) so it follows a busy picture less well. The front end declares `cam[6]` (the first 24 numbers of ProcessorCapture, as `c` there), and the macro NTSC_RAW(at), the picture there, encoded RGB; 

float ntsc_cam_c(int k) {
	return cam[k / 4][k % 4];
}

#ifdef NTSC_CAM_ALIAS
// the aliasing of a sensor that takes points instead of areas (capture_alias of ntsc_camera.gdshaderinc): the colours of a capture pixel come from points of the picture, red and blue a third of a
// capture pixel off green unless the sensor has one chip, and above one half the detail boosted. The shader works at the picture's size, so this reads the picture where the capture picture would
vec3 ntsc_cam_point(vec2 uv, float boost) {   // boost 0: a single read
	vec2 full = vec2(textureSize(source_texture, 0));
	// a product that is a whole number lands a hair below it on some GPUs (an exact half on the handheld's): the epsilon keeps the pixel the exact effect takes
	vec2 at = (floor(clamp(uv, vec2(0.0), vec2(1.0) - 0.25 / full) * full + 0.001) + 0.5) / full;
	vec3 v = textureLod(source_texture, at, 0.0).rgb;
	if (!(boost > 0.0)) {
		return v;
	}
	vec3 sum = vec3(0.0);
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			sum += textureLod(source_texture, clamp(at + vec2(float(x), float(y)) / full, vec2(0.0), vec2(1.0)), 0.0).rgb;
		}
	}
	return clamp(v + boost * (v - sum / 9.0), 0.0, 1.0);
}

vec3 ntsc_cam_alias_with(vec2 at, bool boosted) {
	vec3 value = textureLod(source_texture, at, 0.0).rgb;
	float share = ntsc_cam_c(3);
	vec2 small = vec2(ntsc_cam_c(0), ntsc_cam_c(1));
	if (!(share > 0.0) || small.x >= vec2(textureSize(source_texture, 0)).x) {
		return value;
	}
	vec2 cell = floor(clamp(at, vec2(0.0), vec2(0.9999)) * small);
	float boost = boosted ? ntsc_cam_c(4) : 0.0;   // a one chip sensor reads this twenty times a fetch: no 3 x 3 for the boost there
	float off = ntsc_cam_c(5) < 0.5 ? 1.0 / 3.0 : 0.0;
	vec3 taken = vec3(ntsc_cam_point((cell + vec2(0.5 - off, 0.5)) / small, boost).r, ntsc_cam_point((cell + 0.5) / small, boost).g, ntsc_cam_point((cell + vec2(0.5 + off, 0.5)) / small, boost).b);
	return mix(value, taken, share);
}

#endif

#if defined(NTSC_CAM_MOSAIC) || defined(NTSC_CAM_LINES) || defined(NTSC_CAM_WEAVE)
// the picture as the sensor reads it, or the one of the frame before (`earlier`: the fields of an interlaced camera, a picture the front end keeps)
vec3 ntsc_cam_plain(vec2 at, bool earlier) {
#ifdef NTSC_CAM_WEAVE
	if (earlier) {
		return textureLod(prev_texture, at, 0.0).rgb;
	}
#endif
	return NTSC_RAW_PLAIN(at);
}
#endif

#ifdef NTSC_CAM_MOSAIC
// the webcam's mosaic of red, green and blue (ntsc_camera.gdshaderinc, camera_mosaic): a capture pixel reads one colour and takes the other two from its neighbours. The picture is read
// through it from here on: the meter, the pixel and the neighbours of the noise reduction see the mosaic, as in the compute passes.
vec3 ntsc_cam_mosaic(vec2 at, bool earlier) {
	vec2 size = vec2(ntsc_cam_c(0), ntsc_cam_c(1));
	vec2 step_ = 1.0 / size;
	ivec2 cell = ivec2(floor(at * size));
	vec3 n[9];
	for (int y = 0; y < 3; y++) {
		for (int x = 0; x < 3; x++) {
			n[y * 3 + x] = ntsc_cam_plain(clamp(at + vec2(float(x - 1), float(y - 1)) * step_, vec2(0.0), vec2(1.0)), earlier);
		}
	}
	bool even_x = (cell.x & 1) == 0;
	bool even_y = (cell.y & 1) == 0;
	vec3 row = (n[3] + n[5]) * 0.5;
	vec3 column = (n[1] + n[7]) * 0.5;
	if (even_x == even_y) {
		float green = (row.g + column.g) * 0.5;
		vec3 diagonal = (n[0] + n[2] + n[6] + n[8]) * 0.25;
		return even_x ? vec3(n[4].r, green, diagonal.b) : vec3(diagonal.r, green, n[4].b);
	}
	return even_y ? vec3(row.r, n[4].g, column.b) : vec3(column.r, n[4].g, row.b);
}
#endif

#ifdef NTSC_CAM_LINES
// the camcorder's complementary filters (cyan, yellow, magenta, green), two lines summed (camera_read_line of ntsc_camera.gdshaderinc): a line takes the colour it lacks from the line two away
float ntsc_cam_site(int x, int y, vec3 v) {
	bool even = (x & 1) == 0;
	int kind = y & 3;
	if (kind == 0 || kind == 2) {
		return even ? v.g + v.b : v.r + v.g;
	}
	if (kind == 1) {
		return even ? v.g : v.r + v.b;
	}
	return even ? v.r + v.b : v.g;
}

vec2 ntsc_cam_read_line(int x, int y, ivec2 size, bool earlier) {
	float s[5];
	for (int k = 0; k < 5; k++) {
		int column = x + k - 2;
		int at = clamp(column, 0, size.x - 1);
		vec3 upper = pow(clamp(ntsc_cam_plain((vec2(float(at), float(y)) + 0.5) / vec2(size), earlier), 0.0, 1.0), vec3(2.2));
		vec3 lower = pow(clamp(ntsc_cam_plain((vec2(float(at), float(min(y + 1, size.y - 1))) + 0.5) / vec2(size), earlier), 0.0, 1.0), vec3(2.2));
		s[k] = ntsc_cam_site(column, y, upper) + ntsc_cam_site(column, y + 1, lower);
	}
	bool red_line = (y & 3) < 2;
	float acc = 0.0;
	for (int t = 0; t < 4; t++) {
		float step_ = s[t + 1] - s[t];
		acc += float(t == 0 || t == 3 ? 1 : 3) * ((((x + t) & 1) == 0) == red_line ? step_ : -step_);
	}
	return vec2((s[1] + 2.0 * s[2] + s[3]) * 0.25, acc * 0.125);
}

vec3 ntsc_cam_lines(vec2 at, bool earlier) {
	vec2 size_f = vec2(ntsc_cam_c(0), ntsc_cam_c(1));
	ivec2 size = ivec2(size_f);
	if (size.x < 8 || size.y < 16) {
		return ntsc_cam_plain(at, earlier);
	}
	ivec2 cell = clamp(ivec2(floor(at * size_f)), ivec2(0), size - 1);
	vec2 own = ntsc_cam_read_line(cell.x, cell.y, size, earlier);
	float other = ntsc_cam_read_line(cell.x, cell.y >= 2 ? cell.y - 2 : cell.y + 2, size, earlier).y;
	bool red_line = (cell.y & 3) < 2;
	float cr = red_line ? own.y : other;
	float cb = red_line ? other : own.y;
	float green = (2.0 * own.x - cr - cb) / 5.0;
	return pow(clamp(vec3((cr + green) / 2.0, green, (cb + green) / 2.0), 0.0, 1.0), vec3(1.0 / 2.2));
}
#endif

#if defined(NTSC_CAM_MOSAIC) || defined(NTSC_CAM_LINES) || defined(NTSC_CAM_WEAVE)
vec3 ntsc_cam_sensed(vec2 at, bool earlier) {
#if defined(NTSC_CAM_MOSAIC)
	return ntsc_cam_mosaic(at, earlier);
#elif defined(NTSC_CAM_LINES)
	return ntsc_cam_lines(at, earlier);
#else
	return ntsc_cam_plain(at, earlier);
#endif
}
#endif

#ifdef NTSC_CAM_WEAVE
// an interlaced camera: the odd lines are those of the frame before; blended (c[21] 3) mixes every line 1 2 1 with the lines beside it (CAMERA_WEAVE of ntsc_camera.gdshaderinc)
vec3 ntsc_cam_field(vec2 at) {
	float rows = ntsc_cam_c(1);
	int line = int(floor(clamp(at.y, 0.0, 1.0) * rows));
	return ntsc_cam_sensed(vec2(at.x, clamp(at.y, 0.0, 1.0)), (clamp(line, 0, int(rows) - 1) & 1) == 1);
}

vec3 ntsc_cam_weave(vec2 at) {
	vec3 v = ntsc_cam_field(at);
	if (ntsc_cam_c(21) > 2.5) {
		float line = 1.0 / ntsc_cam_c(1);
		v = (ntsc_cam_field(at - vec2(0.0, line)) + 2.0 * v + ntsc_cam_field(at + vec2(0.0, line))) * 0.25;
	}
	return v;
}
#undef NTSC_RAW
#define NTSC_RAW(at) ntsc_cam_weave(at)
#elif defined(NTSC_CAM_MOSAIC)
#undef NTSC_RAW
#define NTSC_RAW(at) ntsc_cam_mosaic(at, false)
#elif defined(NTSC_CAM_LINES)
#undef NTSC_RAW
#define NTSC_RAW(at) ntsc_cam_lines(at, false)
#elif defined(NTSC_CAM_ALIAS)
#undef NTSC_RAW
#define NTSC_RAW(at) ntsc_cam_alias_with(at, true)
#endif

#ifdef NTSC_CAM_ALIAS
// the meter looks at the picture the way the capture picture would average it: a grid of 3 x 3 points on the aliased picture would hit the extremes of a busy one and meter another exposure
#define NTSC_METER(at) textureLod(source_texture, at, max(0.0, log2(float(textureSize(source_texture, 0).x) / max(1.0, ntsc_cam_c(0)))) ).rgb
#else
#define NTSC_METER(at) NTSC_RAW(at)
#endif

float ntsc_cam_linear(float code) {
	float v = clamp(code, 0.0, 255.0) / 255.0;
	return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

float ntsc_cam_srgb(float light) {
	float l = max(light, 0.0);
	return (l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1.0 / 2.4) - 0.055) * 255.0;
}

float ntsc_cam_sensor_gain(float median) {
	return min(8.0, max(1.0, ntsc_cam_linear(100.0) / max(median, 1e-4)));
}

// The gain of the three colours and the veil (xyz, w) from a grid of 3 x 3 points of the picture (the meter and the solve of the compute passes). Godot has no global variables in a shader
// and the vertex stage cannot read the screen, so every fetch works it out again: that is why the grid is small and the median is the mean of the brightness codes.
vec4 ntsc_cam_solve_n(out float grain, out float sensor_out) {
	float response = ntsc_cam_c(12);
	float noise = ntsc_cam_c(8);
	grain = noise;
	sensor_out = 1.0;
	float low_light = ntsc_cam_c(9);
	vec3 gain = vec3(1.0 + 0.25 * ntsc_cam_c(13), 1.0 - 0.15 * ntsc_cam_c(14), 1.0 - 0.25 * ntsc_cam_c(13));
	float veil = 0.0;
	if (response > 0.0 || (low_light > 0.0 && noise > 0.0) || ntsc_cam_c(11) > 0.0) {
		vec3 light = vec3(0.0);
		float weights = 0.0;
		float code_sum = 0.0;
		for (int j = 0; j < 3; j++) {
			for (int i = 0; i < 3; i++) {
				vec2 at = (vec2(float(i), float(j)) + 0.5) / 3.0;
				vec3 code = floor(clamp(NTSC_METER(at), 0.0, 1.0) * 255.0 + 0.5);
				vec2 d = at * 2.0 - 1.0;
				float weight = max(0.15, 1.0 - 0.6 * dot(d, d));
				for (int k = 0; k < 3; k++) {
					light[k] += ntsc_cam_linear(code[k]) * weight;
				}
				weights += weight;
				code_sum += dot(code, vec3(0.299, 0.587, 0.114));
			}
		}
		float sensor = ntsc_cam_sensor_gain(ntsc_cam_linear(code_sum / 9.0));
		sensor_out = sensor;
		if (low_light > 0.0 && noise > 0.0) {
			// a dark picture is gained up and the grain with it
			grain = noise * (1.0 + low_light * (sensor - 1.0));
		}
		if (response > 0.0) {
			vec3 mean = light / weights;
			float metered = dot(mean * gain, vec3(0.2126, 0.7152, 0.0722));
			float full = min(4.0, max(0.5, 0.40 / max(metered, 1e-4)));
			if (full > 1.0) {
				full = max(1.0, min(full, 8.0 / max(1.0, sensor)));
			}
			gain *= pow(full, response);
			veil = 0.03 * response * dot(mean * gain, vec3(0.2126, 0.7152, 0.0722));
		}
	}
	return vec4(gain, veil);
}

vec4 ntsc_cam_solve() {
	float grain;
	float sensor;
	return ntsc_cam_solve_n(grain, sensor);
}

// how far a column of the picture is over white (the compute meter adds up every pixel of the column, here 8 rows)
float ntsc_cam_column(float x) {
	float sum = 0.0;
	// the rows are at places that differ from column to column (a regular grid meets a checkerboard's rows the same way in every column)
	float jitter = fract(sin(x * 12345.678) * 43758.5453);
	for (int j = 0; j < 16; j++) {
		vec3 code = floor(clamp(NTSC_RAW(vec2(x, (float(j) + jitter) / 16.0)), 0.0, 1.0) * 255.0 + 0.5);
		float top = max(code.r, max(code.g, code.b));
		if (top >= 235.0) {
			sum += (top - 234.0) / 21.0;
		}
	}
	return sum / 16.0;
}

// the streak of the column at `at`: light of the lamps over white smeared down the whole column (smeared sideways by the weights 1 2 1)
float ntsc_cam_streak(vec2 at, float sensor) {
	float width = ntsc_cam_c(0);
	float px = floor(at.x * width);
	float left = (max(px - 1.0, 0.0) + 0.5) / width;
	float middle = (px + 0.5) / width;
	float right = (min(px + 1.0, width - 1.0) + 0.5) / width;
	float part = (ntsc_cam_column(left) + 2.0 * ntsc_cam_column(middle) + ntsc_cam_column(right)) / 4.0;
	return min(1.0, sqrt(part) * ntsc_cam_c(11) * 1.25 * sqrt(sensor / 8.0));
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

vec3 ntsc_cam_sensor_grain(ivec2 px) {
	vec2 own = ntsc_cam_noise_line(px.x, px.y);
	float other = ntsc_cam_noise_line(px.x, px.y >= 2 ? px.y - 2 : px.y + 2).y;
	bool red_line = (px.y & 3) < 2;
	float cr = red_line ? own.y : other;
	float cb = red_line ? other : own.y;
	float green = (2.0 * own.x - cr - cb) / 5.0;
	return vec3((cr + green) / 2.0, green, (cb + green) / 2.0);
}
#else
vec3 ntsc_cam_sensor_grain(ivec2 px) {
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

vec3 ntsc_cam_yiq(vec3 v) {
	return vec3(dot(v, vec3(0.299, 0.587, 0.114)), dot(v, vec3(0.5959, -0.2746, -0.3213)), dot(v, vec3(0.2115, -0.5227, 0.3112)));
}

// The camera on one pixel with a gain and veil that were metered already: the exposure, the grain `noise` at the place `at` of the picture (0 .. 1), the knee, black level and saturation
vec3 ntsc_cam_apply_full(vec3 rgb, vec4 solved, float noise, vec2 at) {
	vec3 v = clamp(rgb, 0.0, 1.0) * 255.0;
	float response = ntsc_cam_c(12);
	vec3 cam_gain = solved.xyz;
	float cam_veil = solved.w;
	if (any(notEqual(cam_gain, vec3(1.0))) || cam_veil > 0.0 || response > 0.0) {
		float over = 1.0;
		float top = max(v.r, max(v.g, v.b));
		if (response > 0.0 && top >= 235.0) {
			// a lamp is taken to be as far over white as the knee clips
			float edge = (183.6 + (255.0 - 183.6) / (1.0 - 0.62 * response)) / 255.0;
			float clip_light = pow((edge + 0.055) / 1.055, 2.4);
			float t = min(1.0, (top - 234.0) / 21.0);
			float white = min(v.r, min(v.g, v.b)) / top;
			over = 1.0 + (clip_light - 1.0) * t * t * white * white;
		}
		for (int k = 0; k < 3; k++) {
			v[k] = ntsc_cam_srgb(ntsc_cam_linear(v[k]) * cam_gain[k] * over + cam_veil);
		}
	}
#if defined(NTSC_CAM_MOSAIC) || defined(NTSC_CAM_LINES)
	if (noise > 0.0) {
		float shade = 1.3 - 0.6 * min(255.0, dot(v, vec3(0.299, 0.587, 0.114))) / 255.0;
		v += 15.1 * noise * shade * ntsc_cam_sensor_grain(ivec2(floor(at * vec2(ntsc_cam_c(0), ntsc_cam_c(1)))));
	}
#else
	if (noise > 0.0) {
		float shade = 1.3 - 0.6 * min(255.0, dot(v, vec3(0.299, 0.587, 0.114))) / 255.0;
		uvec3 cell = uvec3(uvec2(floor(at * vec2(ntsc_cam_c(0), ntsc_cam_c(1)))), uint(int(ntsc_cam_c(18))) * 3u);
		float n = ntsc_cam_gauss(cell) * 7.0 * noise * shade;
		float nb = ntsc_cam_gauss(cell + uvec3(0u, 0u, 1u)) * 11.0 * noise * shade;
		float nc = ntsc_cam_gauss(cell + uvec3(0u, 0u, 2u)) * 11.0 * noise * shade;
		v += vec3(n + 1.402 * nc, n - 0.344136 * nb - 0.714136 * nc, n + 1.772 * nb);
	}
#endif
	if (response > 0.0) {
		float knee = 183.6;
		vec3 squeezed = min(vec3(255.0), vec3(knee) + (v - knee) * (1.0 - 0.62 * response));
		v = mix(v, squeezed, vec3(greaterThan(v, vec3(knee))));
	}
	v = clamp(v, 0.0, 255.0) / 255.0;
	vec3 yiq = vec3(dot(v, vec3(0.299, 0.587, 0.114)), dot(v, vec3(0.5959, -0.2746, -0.3213)), dot(v, vec3(0.2115, -0.5227, 0.3112)));
	yiq.x = 16.0 / 255.0 * response + yiq.x * (1.0 - response * 16.0 / 255.0);
	yiq.yz *= ntsc_cam_c(15) * (1.0 - response * (1.0 - 1.09 * 224.0 / 255.0));
	return vec3(yiq.x + 0.956 * yiq.y + 0.619 * yiq.z, yiq.x - 0.272 * yiq.y - 0.647 * yiq.z, yiq.x - 1.106 * yiq.y + 1.703 * yiq.z);
}

vec3 ntsc_cam_apply_with(vec3 rgb, vec4 solved) {
	return ntsc_cam_apply_full(rgb, solved, 0.0, vec2(0.0));
}

vec3 ntsc_cam_apply(vec3 rgb) {
	return ntsc_cam_apply_with(rgb, ntsc_cam_solve());
}

// With the grain and the sharpening: the brightness moves away from a box blur of the picture `halo` pixels (of the capture picture) wide, read at the mip level of that size
vec3 ntsc_cam_apply_solved(vec3 rgb, vec2 at, vec4 solved, float grain, float sensor) {
	if (ntsc_cam_c(11) > 0.0) {
		solved.w += ntsc_cam_streak(at, sensor);
	}
	vec3 out_ = ntsc_cam_apply_full(rgb, solved, grain, at);
#ifdef NTSC_CAM_REDUCE
	float reduction = ntsc_cam_c(10);
	if (reduction > 0.0) {
		// noise reduction: the brightness moves towards the pixels of its 3 x 3 that are close to it, the colour towards their mean (the exact effect's colour reaches 5 x 5)
		vec2 pixel = 1.0 / vec2(ntsc_cam_c(0), ntsc_cam_c(1));
		vec3 centre = ntsc_cam_yiq(out_);
		float threshold = (4.0 + 26.0 * reduction) / 255.0;
		float sum = 0.0;
		float taken = 0.0;
		vec2 chroma = vec2(0.0);
		for (int y = -1; y <= 1; y++) {
			for (int x = -1; x <= 1; x++) {
				vec2 near = clamp(at + vec2(float(x), float(y)) * pixel, vec2(0.0), vec2(1.0));
				vec3 v = (x == 0 && y == 0) ? centre : ntsc_cam_yiq(ntsc_cam_apply_full(NTSC_RAW(near), solved, grain, near));
				chroma += v.yz;
				if (abs(v.x - centre.x) < threshold) {
					sum += v.x;
					taken += 1.0;
				}
			}
		}
		float luma = centre.x + (sum / max(taken, 1.0) - centre.x) * min(1.0, reduction * 1.2);
		vec2 colour = mix(centre.yz, chroma / 9.0, min(1.0, reduction));
		out_ = vec3(luma + 0.956 * colour.x + 0.619 * colour.y, luma - 0.272 * colour.x - 0.647 * colour.y, luma - 1.106 * colour.x + 1.703 * colour.y);
	}
#endif
#ifdef NTSC_CAM_SHARPEN
	float sharpen = ntsc_cam_c(16);
	if (sharpen > 0.0) {
		float lod = log2(max(1.0, (2.0 * floor(ntsc_cam_c(17)) + 1.0) * float(textureSize(source_texture, 0).x) / max(1.0, ntsc_cam_c(0))));
		vec3 soft = ntsc_cam_apply_full(textureLod(source_texture, at, lod).rgb, solved, 0.0, at);
		float boost = 2.2 * sharpen * (dot(out_, vec3(0.299, 0.587, 0.114)) - dot(soft, vec3(0.299, 0.587, 0.114)));
		out_ = clamp(out_ + vec3(boost), 0.0, 1.0);
	}
#endif
	return out_;
}

vec3 ntsc_cam_apply_at(vec3 rgb, vec2 at) {
	float grain;
	float sensor;
	vec4 solved = ntsc_cam_solve_n(grain, sensor);
	return ntsc_cam_apply_solved(rgb, at, solved, grain, sensor);
}
