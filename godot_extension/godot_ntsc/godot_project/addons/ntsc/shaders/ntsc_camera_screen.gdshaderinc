// The colour part of the camera for the screen shader, which has no compute passes (the Compatibility renderer): exposure and veiling flare from what the picture meters to, the knee and the
// recovery of blown highlights, white balance and tint, black level and saturation: the arithmetic of ntsc_camera.gdshaderinc (CAMERA_SOLVE, CAMERA_PIXELS, CAMERA_FINISH) on the picture's own size.
// What it does not do: sensor grain and noise reduction, sharpening, smear, the colour mosaic, fields, a slow frame rate, the aliasing of the shrink; the metering looks at a grid of 3 x 3 points
// (the compute pass every second pixel, with the median) so it follows a busy picture less well. The front end declares `cam[6]` (the first 24 numbers of ProcessorCapture, as `c` there), and the macro NTSC_RAW(at), the picture there, encoded RGB; 

float ntsc_cam_c(int k) {
	return cam[k / 4][k % 4];
}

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
vec4 ntsc_cam_solve() {
	float response = ntsc_cam_c(12);
	float noise = ntsc_cam_c(8);
	float low_light = ntsc_cam_c(9);
	vec3 gain = vec3(1.0 + 0.25 * ntsc_cam_c(13), 1.0 - 0.15 * ntsc_cam_c(14), 1.0 - 0.25 * ntsc_cam_c(13));
	float veil = 0.0;
	if (response > 0.0 || (low_light > 0.0 && noise > 0.0)) {
		vec3 light = vec3(0.0);
		float weights = 0.0;
		float code_sum = 0.0;
		for (int j = 0; j < 3; j++) {
			for (int i = 0; i < 3; i++) {
				vec2 at = (vec2(float(i), float(j)) + 0.5) / 3.0;
				vec3 code = floor(clamp(NTSC_RAW(at), 0.0, 1.0) * 255.0 + 0.5);
				vec2 d = at * 2.0 - 1.0;
				float weight = max(0.15, 1.0 - 0.6 * dot(d, d));
				for (int k = 0; k < 3; k++) {
					light[k] += ntsc_cam_linear(code[k]) * weight;
				}
				weights += weight;
				code_sum += dot(code, vec3(0.299, 0.587, 0.114));
			}
		}
		if (response > 0.0) {
			float sensor = ntsc_cam_sensor_gain(ntsc_cam_linear(code_sum / 9.0));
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

// The camera on one pixel with a gain and veil that were metered already: the exposure, the knee, black level and saturation
vec3 ntsc_cam_apply_with(vec3 rgb, vec4 solved) {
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

vec3 ntsc_cam_apply(vec3 rgb) {
	return ntsc_cam_apply_with(rgb, ntsc_cam_solve());
}
