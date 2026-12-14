// The capture of the effect as compute passes of the compositor: the small picture the camera and the codec work on (openfx/example_ntsc capture.odin) and the camera (camera.odin), with the
// same arithmetic. The compositor builds one shader for each of CAPTURE_SHRINK (or, sharper and dearer, CAPTURE_ROWS and CAPTURE_COLUMNS), CAMERA_SENSOR (a one chip sensor,
// sensor.odin; a plain copy with three chips), CAMERA_WEAVE (the fields of an interlaced camera), CAMERA_METER (statistics of the whole picture), CAMERA_SOLVE (the exposure, flare and streaks from them),
// CAMERA_PIXELS, CAMERA_REDUCE (noise reduction), CAMERA_BLUR (the rows of the detail circuit's blur, into alpha) and CAMERA_FINISH (its columns, levels and saturation).
// `c` is the data of ProcessorCapture (its layout: ntsc.CaptureGpuData). Pictures are encoded RGB.

// (a pass declares only what it uses: Godot wants every declared binding supplied)
#ifndef CAMERA_SOLVE
layout(set = 0, binding = 0) uniform sampler2D source_texture;
#endif
#if !defined(CAMERA_SOLVE) && !defined(CAMERA_METER)
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D target_image;
#endif
layout(set = 0, binding = 2, std430) restrict readonly buffer Capture { float c[]; };
// 0: 256 brightness counts, 256: pixels counted, 257 .. 259: weighted light of red, green, blue, 260: weights (fixed point), 261 .. 267: the meter's results (floats),
// 272: the light over 235 of every column (fixed point), then the streak of every column (float)
#if defined(CAMERA_METER) || defined(CAMERA_SOLVE) || defined(CAMERA_PIXELS)
layout(set = 0, binding = 3, std430) restrict buffer Meter { uint m[]; };
#endif
layout(push_constant, std430) uniform Push { vec2 size; vec2 unused; } push;

#ifdef CAPTURE_COLUMNS
layout(set = 0, binding = 4) uniform sampler2D full_texture; // the picture before any scaling: the aliasing takes points of it
#define CAPTURE_FULL full_texture
#else
#define CAPTURE_FULL source_texture
#endif

#if defined(CAMERA_SOLVE)
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;
#elif defined(CAPTURE_ROWS)
// a group is a piece of one output row (or column, below): its pixels share the weights
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;
#elif defined(CAPTURE_COLUMNS)
layout(local_size_x = 1, local_size_y = 64, local_size_z = 1) in;
#else
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
#endif

vec3 camera_yiq(vec3 v) {
	return vec3(dot(v, vec3(0.299, 0.587, 0.114)), dot(v, vec3(0.5959, -0.2746, -0.3213)), dot(v, vec3(0.2115, -0.5227, 0.3112)));
}

vec3 camera_rgb(vec3 y) {
	return vec3(y.x + 0.956 * y.y + 0.619 * y.z, y.x - 0.272 * y.y - 0.647 * y.z, y.x - 1.106 * y.y + 1.703 * y.z);
}

#ifndef CAMERA_SOLVE
vec3 camera_fetch(ivec2 at) {
	return texelFetch(source_texture, clamp(at, ivec2(0), textureSize(source_texture, 0) - 1), 0).rgb;
}
#endif

// code values 0 .. 255 to linear light and back (not clipped above white)
float camera_linear(float code) {
	float v = clamp(code, 0.0, 255.0) / 255.0;
	return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

float camera_srgb(float light) {
	float l = max(light, 0.0);
	return (l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1.0 / 2.4) - 0.055) * 255.0;
}

#if defined(CAPTURE_SHRINK) || defined(CAPTURE_COLUMNS)
// the aliasing of a sensor that takes points instead of areas, red and blue a third of a pixel off green unless it has one chip
vec3 capture_fetch_full(ivec2 at) {
	return texelFetch(CAPTURE_FULL, clamp(at, ivec2(0), textureSize(CAPTURE_FULL, 0) - 1), 0).rgb;
}

vec3 camera_point(ivec2 at, float boost) {
	vec3 v = capture_fetch_full(at);
	if (!(boost > 0.0)) {
		return v;
	}
	vec3 sum = vec3(0.0);
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			sum += capture_fetch_full(at + ivec2(x, y));
		}
	}
	return clamp(v + boost * (v - sum / 9.0), 0.0, 1.0);
}

vec3 capture_alias(vec3 value, ivec2 made, ivec2 full) {
	if (!(c[3] > 0.0)) {
		return value;
	}
	// which pixels are taken, in whole numbers: a float division lands a hair below the edge of a pixel on some GPUs (an exact half on AMD) and takes the one before
	ivec2 small = ivec2(push.size);
	int row = min(full.y - 1, (2 * made.y + 1) * full.y / (2 * small.y));
	int green = min(full.x - 1, (2 * made.x + 1) * full.x / (2 * small.x));
	int red = green;
	int blue = green;
	if (c[5] < 0.5) {
		// a third of a pixel of the small picture to each side
		red = min(full.x - 1, (6 * made.x + 1) * full.x / (6 * small.x));
		blue = min(full.x - 1, (6 * made.x + 5) * full.x / (6 * small.x));
	}
	vec3 taken = vec3(camera_point(ivec2(red, row), c[4]).r, camera_point(ivec2(green, row), c[4]).g, camera_point(ivec2(blue, row), c[4]).b);
	return mix(value, taken, c[3]);
}
#endif

#ifdef CAPTURE_SHRINK
// the average of what a pixel of the small picture covers (the quick way; CAPTURE_ROWS and CAPTURE_COLUMNS are the exact effect's sharper filter)
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	ivec2 made = pixel;
	if (c[6] > 0.5) {
		made.y -= made.y & 1; // one field of an interlaced camera: the even lines, each twice
	}
	ivec2 full = textureSize(source_texture, 0);
	vec2 ratio = vec2(full) / push.size;
	ivec2 taps = clamp(ivec2(ceil(ratio / 2.0 - 0.01)), ivec2(1), ivec2(6));
	vec3 sum = vec3(0.0);
	for (int y = 0; y < taps.y; y++) {
		for (int x = 0; x < taps.x; x++) {
			sum += textureLod(source_texture, (vec2(made) + (vec2(x, y) + 0.5) / vec2(taps)) / push.size, 0.0).rgb;
		}
	}
	vec3 value = clamp(sum / float(taps.x * taps.y), 0.0, 1.0);
	value = capture_alias(value, made, full);
	imageStore(target_image, pixel, vec4(value, 1.0));
}
#endif

#if defined(CAPTURE_ROWS) || defined(CAPTURE_COLUMNS)
// captureTaps: a Lanczos kernel of 5 lobes, widened by the reduction so that it averages over what an output sample covers. CAPTURE_ROWS scales down the columns first (width x small height),
// CAPTURE_COLUMNS then along the rows, as the exact effect does.
#define CAPTURE_TAPS 1032
shared float weights[CAPTURE_TAPS];
shared int first_tap;
shared int tap_count;

float capture_lanczos(float x) {
	if (abs(x) >= 5.0) {
		return 0.0;
	}
	if (abs(x) < 1e-4) {
		return 1.0;
	}
	float p = 3.14159265 * x;
	return sin(p) / p * (sin(p / 5.0) / (p / 5.0));
}

// the weights of output sample `i` of `outputs` taken from `inputs`, made by the first of the group
void capture_taps(int i, int inputs, int outputs) {
	if (gl_LocalInvocationIndex == 0u) {
		float ratio = float(inputs) / float(outputs);
		float scale = max(1.0, ratio);
		float centre = (float(i) + 0.5) * ratio - 0.5;
		first_tap = int(ceil(centre - 5.0 * scale));
		tap_count = min(int(floor(centre + 5.0 * scale)) - first_tap + 1, CAPTURE_TAPS);
		float sum = 0.0;
		for (int k = 0; k < tap_count; k++) {
			weights[k] = capture_lanczos((float(first_tap + k) - centre) / scale);
			sum += weights[k];
		}
		for (int k = 0; k < tap_count; k++) {
			weights[k] /= sum;
		}
	}
	memoryBarrierShared();
	barrier();
}
#endif

#ifdef CAPTURE_ROWS
// push.size: the width of the picture and the height of the small one
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	capture_taps(int(gl_WorkGroupID.y), textureSize(source_texture, 0).y, int(push.size.y));
	if (pixel.x >= int(push.size.x)) {
		return;
	}
	vec3 sum = vec3(0.0);
	for (int k = 0; k < tap_count; k++) {
		sum += weights[k] * camera_fetch(ivec2(pixel.x, first_tap + k));
	}
	imageStore(target_image, pixel, vec4(sum, 1.0));
}
#endif

#ifdef CAPTURE_COLUMNS
// then the aliasing of a sensor that takes points instead of areas
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 full = textureSize(full_texture, 0);
	capture_taps(int(gl_WorkGroupID.x), full.x, int(push.size.x));
	if (pixel.y >= int(push.size.y)) {
		return;
	}
	ivec2 made = pixel;
	if (c[6] > 0.5) {
		made.y -= made.y & 1; // one field of an interlaced camera: the even lines, each twice
	}
	vec3 sum = vec3(0.0);
	for (int k = 0; k < tap_count; k++) {
		sum += weights[k] * camera_fetch(ivec2(first_tap + k, made.y));
	}
	vec3 value = clamp(sum, 0.0, 1.0);
	value = capture_alias(value, made, full);
	imageStore(target_image, pixel, vec4(value, 1.0));
}
#endif

#ifdef CAMERA_METER
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	vec3 rgb = clamp(camera_fetch(pixel), 0.0, 1.0);
	ivec3 code = ivec3(floor(rgb * 255.0 + 0.5));
	if (c[11] > 0.0) {
		int top = max(code.r, max(code.g, code.b));
		if (top >= 235) {
			atomicAdd(m[272 + pixel.x], uint(float(top - 234) / 21.0 * 1024.0 + 0.5));
		}
	}
	if (((pixel.x | pixel.y) & 1) != 0) {
		return;
	}
	atomicAdd(m[min(255, (306 * code.r + 601 * code.g + 117 * code.b) >> 10)], 1u);
	atomicAdd(m[256], 1u);
	vec2 d = (vec2(pixel) + 0.5) / push.size * 2.0 - 1.0;
	float weight = max(0.15, 1.0 - 0.6 * dot(d, d));
	for (int k = 0; k < 3; k++) {
		atomicAdd(m[257 + k], uint(camera_linear(float(code[k])) * weight * 1024.0 + 0.5));
	}
	atomicAdd(m[260], uint(weight * 1024.0 + 0.5));
}
#endif

#ifdef CAMERA_SOLVE
float camera_sensor_gain(float median) {
	return min(8.0, max(1.0, camera_linear(100.0) / max(median, 1e-4)));
}

float camera_metered(vec3 gain) {
	if (m[260] == 0u) {
		return 0.18;
	}
	return dot(vec3(float(m[257]), float(m[258]), float(m[259])) * gain, vec3(0.2126, 0.7152, 0.0722)) / float(m[260]);
}

void main() {
	float median = 1.0;
	uint seen = 0u;
	for (int v = 0; v < 256; v++) {
		seen += m[v];
		if (seen * 2u >= m[256]) {
			median = camera_linear(float(v));
			break;
		}
	}
	float noise = c[8];
	float low_light = c[9];
	float response = c[12];
	vec3 gain = vec3(1.0 + 0.25 * c[13], 1.0 - 0.15 * c[14], 1.0 - 0.25 * c[13]);
	float sensor = 1.0;
	bool dark_noise = low_light > 0.0 && c[8] > 0.0;
	if (dark_noise || response > 0.0) {
		sensor = camera_sensor_gain(median);
	}
	if (dark_noise) {
		noise *= 1.0 + low_light * (sensor - 1.0);
	}
	float flare = 0.0;
	if (response > 0.0) {
		float full = min(4.0, max(0.5, 0.40 / max(camera_metered(gain), 1e-4)));
		if (full > 1.0) {
			full = max(1.0, min(full, 8.0 / max(1.0, sensor)));
		}
		gain *= pow(full, response);
		flare = 0.03 * response * camera_metered(gain);
	}
	bool streaks = false;
	if (c[11] > 0.0) {
		if (response <= 0.0 && !dark_noise) {
			sensor = camera_sensor_gain(median);
		}
		float scale = c[11] * 1.25 * sqrt(sensor / 8.0);
		int width = int(push.size.x);
		for (int x = 0; x < width; x++) {
			float part = (float(m[272 + max(x - 1, 0)]) + 2.0 * float(m[272 + x]) + float(m[272 + min(x + 1, width - 1)])) / 1024.0 / 4.0 / push.size.y;
			float streak = min(1.0, sqrt(part) * scale);
			m[272 + width + x] = floatBitsToUint(streak);
			streaks = streaks || streak > 0.0;
		}
	}
	bool lit = gain != vec3(1.0) || flare > 0.0 || streaks || response > 0.0;
	m[261] = floatBitsToUint(gain.r);
	m[262] = floatBitsToUint(gain.g);
	m[263] = floatBitsToUint(gain.b);
	m[264] = floatBitsToUint(flare);
	m[265] = floatBitsToUint(noise);
	m[266] = streaks ? 1u : 0u;
	m[267] = lit ? 1u : 0u;
}
#endif

#if defined(CAMERA_SENSOR) || defined(CAMERA_PIXELS)
// what the photosite at column x of line y reads of linear red, green and blue: the complementary filters (cyan, yellow, magenta, green) of a camcorder
float camera_site(int x, int y, vec3 v) {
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

// Two lines summed, five columns around x: their brightness (x) and the one colour difference the line carries (y), 2R - G or 2B - G by line
vec2 camera_line(float s[5], int x, int y) {
	bool red_line = (y & 3) < 2;
	float acc = 0.0;
	for (int t = 0; t < 4; t++) {
		float step_ = s[t + 1] - s[t];
		acc += float(t == 0 || t == 3 ? 1 : 3) * ((((x + t) & 1) == 0) == red_line ? step_ : -step_);
	}
	return vec2((s[1] + 2.0 * s[2] + s[3]) * 0.25, acc * 0.125);
}

// red, green and blue of a line out of its brightness, its own colour difference and that of the line two away
vec3 camera_complement(float luma, float own, float other, int y) {
	bool red_line = (y & 3) < 2;
	float cr = red_line ? own : other;
	float cb = red_line ? other : own;
	float green = (2.0 * luma - cr - cb) / 5.0;
	return vec3((cr + green) / 2.0, green, (cb + green) / 2.0);
}

int camera_mirror(int v, int count) {
	return v < 0 ? -v : (v >= count ? 2 * count - 2 - v : v);
}
#endif

#ifdef CAMERA_SENSOR
vec2 camera_read_line(int x, int y) {
	ivec2 size = ivec2(push.size);
	float s[5];
	for (int k = 0; k < 5; k++) {
		int column = x + k - 2;
		int at = clamp(column, 0, size.x - 1);
		vec3 upper = pow(clamp(camera_fetch(ivec2(at, y)), 0.0, 1.0), vec3(2.2));
		vec3 lower = pow(clamp(camera_fetch(ivec2(at, min(y + 1, size.y - 1))), 0.0, 1.0), vec3(2.2));
		s[k] = camera_site(column, y, upper) + camera_site(column, y + 1, lower);
	}
	return camera_line(s, x, y);
}

// the webcam's mosaic of red, green and blue: a pixel reads one colour and takes the other two from its neighbours
vec3 camera_mosaic(ivec2 p) {
	ivec2 size = ivec2(push.size);
	vec3 n[9];
	for (int y = 0; y < 3; y++) {
		for (int x = 0; x < 3; x++) {
			n[y * 3 + x] = camera_fetch(ivec2(camera_mirror(p.x + x - 1, size.x), camera_mirror(p.y + y - 1, size.y)));
		}
	}
	bool even_x = (p.x & 1) == 0;
	bool even_y = (p.y & 1) == 0;
	vec3 row = (n[3] + n[5]) * 0.5;
	vec3 column = (n[1] + n[7]) * 0.5;
	if (even_x == even_y) {
		float green = (row.g + column.g) * 0.5;
		vec3 diagonal = (n[0] + n[2] + n[6] + n[8]) * 0.25;
		return even_x ? vec3(n[4].r, green, diagonal.b) : vec3(diagonal.r, green, n[4].b);
	}
	return even_y ? vec3(row.r, n[4].g, column.b) : vec3(column.r, n[4].g, row.b);
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	int sensor = int(c[20]);
	vec3 v = camera_fetch(pixel);
	if (sensor > 0 && push.size.x >= 8.0 && push.size.y >= 16.0) {
		if (sensor == 1) {
			v = camera_mosaic(pixel);
		} else {
			// a line takes the colour it lacks from the line two up (two down for the first two)
			vec2 own = camera_read_line(pixel.x, pixel.y);
			float other = camera_read_line(pixel.x, pixel.y >= 2 ? pixel.y - 2 : pixel.y + 2).y;
			v = pow(clamp(camera_complement(own.x, own.y, other, pixel.y), 0.0, 1.0), vec3(1.0 / 2.2));
		}
	}
	imageStore(target_image, pixel, vec4(v, 1.0));
}
#endif

#ifdef CAMERA_WEAVE
layout(set = 0, binding = 5) uniform sampler2D before_texture; // the sensed picture of the frame before

vec3 camera_field(ivec2 at) {
	at = clamp(at, ivec2(0), ivec2(push.size) - 1);
	return (at.y & 1) == 1 ? texelFetch(before_texture, at, 0).rgb : camera_fetch(at);
}

// the odd lines are those of the frame before; blended mixes every line 1 2 1 with the lines beside it
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	vec3 v = camera_field(pixel);
	if (c[21] > 2.5) {
		v = (camera_field(pixel - ivec2(0, 1)) + 2.0 * v + camera_field(pixel + ivec2(0, 1))) * 0.25;
	}
	imageStore(target_image, pixel, vec4(v, 1.0));
}
#endif

#ifdef CAMERA_PIXELS
// the grain is not the exact effect's (its generator runs along a row in 64 bit), the same shape and strength
float camera_gauss(uvec3 v) {
	v = v * 1664525u + 1013904223u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	v ^= v >> uvec3(16u);
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	return (float(v.x >> 8u) / 16777216.0 + float(v.y >> 8u) / 16777216.0 - 1.0) * 2.449;
}

// a one chip sensor: noise at every photosite, put through the reconstruction of the colours, so the colour grain comes in blotches (camera_grain.odin)
float camera_photosite(int x, int y, int tag) {
	return camera_gauss(uvec3(uint(x + 2), uint(y + 4), uint(int(c[18])) * 5u + 7u + uint(tag)));
}

vec2 camera_noise_line(int x, int y) {
	int tag = (y & 1) == 0 ? 2 : 3;
	float s[5];
	for (int k = 0; k < 5; k++) {
		s[k] = camera_photosite(x + k - 2, y, tag) + camera_photosite(x + k - 2, y + 1, tag);
	}
	return camera_line(s, x, y);
}

vec3 camera_sensor_grain(ivec2 p) {
	if (c[20] > 1.5) {
		vec2 own = camera_noise_line(p.x, p.y);
		return camera_complement(own.x, own.y, camera_noise_line(p.x, p.y >= 2 ? p.y - 2 : p.y + 2).y, p.y);
	}
	ivec2 size = ivec2(push.size);
	float n[9];
	for (int y = 0; y < 3; y++) {
		for (int x = 0; x < 3; x++) {
			n[y * 3 + x] = camera_photosite(camera_mirror(p.x + x - 1, size.x), camera_mirror(p.y + y - 1, size.y), 1);
		}
	}
	bool even_x = (p.x & 1) == 0;
	bool even_y = (p.y & 1) == 0;
	vec3 v;
	if (even_x == even_y) {
		float diagonal = (n[0] + n[2] + n[6] + n[8]) * 0.25;
		v.g = (n[3] + n[5] + n[1] + n[7]) * 0.25;
		v.r = even_x ? n[4] : diagonal;
		v.b = even_x ? diagonal : n[4];
	} else {
		float across = (n[3] + n[5]) * 0.5;
		float along = (n[1] + n[7]) * 0.5;
		v.g = n[4];
		v.r = even_y ? across : along;
		v.b = even_y ? along : across;
	}
	return v;
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	vec3 v = clamp(camera_fetch(pixel), 0.0, 1.0) * 255.0;
	float response = c[12];
	if (m[267] != 0u) {
		vec3 gain = vec3(uintBitsToFloat(m[261]), uintBitsToFloat(m[262]), uintBitsToFloat(m[263]));
		float veil = uintBitsToFloat(m[264]);
		if (m[266] != 0u) {
			veil += uintBitsToFloat(m[272 + int(push.size.x) + pixel.x]);
		}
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
			v[k] = camera_srgb(camera_linear(v[k]) * gain[k] * over + veil);
		}
	}
	float noise = uintBitsToFloat(m[265]);
	float shade = 1.3 - 0.6 * min(255.0, dot(v, vec3(0.299, 0.587, 0.114))) / 255.0;
	if (noise > 0.0 && c[20] > 0.5) {
		v += 15.1 * noise * shade * camera_sensor_grain(pixel);
	} else if (noise > 0.0) {
		uvec3 at = uvec3(uvec2(pixel), uint(int(c[18])) * 3u);
		float n = camera_gauss(at) * 7.0 * noise * shade;
		float nb = camera_gauss(at + uvec3(0u, 0u, 1u)) * 11.0 * noise * shade;
		float nc = camera_gauss(at + uvec3(0u, 0u, 2u)) * 11.0 * noise * shade;
		v += vec3(n + 1.402 * nc, n - 0.344136 * nb - 0.714136 * nc, n + 1.772 * nb);
	}
	if (response > 0.0) {
		float knee = 183.6;
		vec3 squeezed = min(vec3(255.0), vec3(knee) + (v - knee) * (1.0 - 0.62 * response));
		v = mix(v, squeezed, vec3(greaterThan(v, vec3(knee))));
	}
	imageStore(target_image, pixel, vec4(clamp(v, 0.0, 255.0) / 255.0, 1.0));
}
#endif

#ifdef CAMERA_REDUCE
// the brightness moves towards the pixels of its 3 x 3 that are close to it, the colour towards the mean of 5 x 5
void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
	float reduction = c[10];
	vec3 centre = camera_yiq(camera_fetch(pixel));
	float threshold = (4.0 + 26.0 * reduction) / 255.0;
	float sum = 0.0;
	float taken = 0.0;
	vec2 chroma = vec2(0.0);
	for (int y = -2; y <= 2; y++) {
		for (int x = -2; x <= 2; x++) {
			vec3 v = camera_yiq(camera_fetch(pixel + ivec2(x, y)));
			chroma += v.yz;
			if (abs(x) <= 1 && abs(y) <= 1 && abs(v.x - centre.x) < threshold) {
				sum += v.x;
				taken += 1.0;
			}
		}
	}
	float luma = centre.x + (sum / max(taken, 1.0) - centre.x) * min(1.0, reduction * 1.2);
	imageStore(target_image, pixel, vec4(camera_rgb(vec3(luma, mix(centre.yz, chroma / 25.0, min(1.0, reduction)))), 1.0));
}
#endif

#if defined(CAMERA_BLUR) || defined(CAMERA_FINISH)
// a box blur `halo` pixels to each side, a fraction takes the kernel between the two whole radii
float camera_box(ivec2 pixel, ivec2 step_, bool of_alpha) {
	float halo = c[17];
	int radius = int(halo);
	float share = halo - float(radius);
	float sum = 0.0;
	float outer = 0.0;
	for (int d = -radius - 1; d <= radius + 1; d++) {
		ivec2 at = clamp(pixel + step_ * d, ivec2(0), ivec2(push.size) - 1);
		float v = of_alpha ? texelFetch(source_texture, at, 0).a : camera_yiq(camera_fetch(at)).x;
		if (abs(d) > radius) {
			outer += v;
		} else {
			sum += v;
		}
	}
	float soft = sum / float(2 * radius + 1);
	if (share > 0.0) {
		soft += ((sum + outer) / float(2 * radius + 3) - soft) * share;
	}
	return soft;
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(push.size.x) || pixel.y >= int(push.size.y)) {
		return;
	}
#ifdef CAMERA_BLUR
	imageStore(target_image, pixel, vec4(camera_fetch(pixel), camera_box(pixel, ivec2(1, 0), false)));
#else
	vec3 yiq = camera_yiq(camera_fetch(pixel));
	if (c[16] > 0.0) {
		yiq.x = clamp(yiq.x + 2.2 * c[16] * (yiq.x - camera_box(pixel, ivec2(0, 1), true)), 0.0, 1.0);
	}
	float response = c[12];
	yiq.x = 16.0 / 255.0 * response + yiq.x * (1.0 - response * 16.0 / 255.0);
	yiq.yz *= c[15] * (1.0 - response * (1.0 - 1.09 * 224.0 / 255.0));
	imageStore(target_image, pixel, vec4(camera_rgb(yiq), 1.0));
#endif
}
#endif
