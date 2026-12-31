// Impostor cards of `spatial/impostor` for the 3D layer of the Karl2D fork (GLSL, GL and WebGL2), a custom shader (`R3d_Shader_Source`): the views a card reads and how visible it is are found once per instance from the viewer in the plant's frame, the pixel blends the three views in linear light, takes the coverage of one of them by interleaved gradient noise, lights the blended normal with the sun and an ambient, and fades in by a dither at the hand over. The view from straight above turns the card's uv (`TopTurn` in impostor.odin).
// Inputs: albedo_tex = color atlas, normal_tex = surface atlas (octahedral normal in rg), material_user[0] = (grid columns, grid rows, 0, 0), [1] = (sun light, 1: write linear light), [2] = (ambient light, 0), [3] = (toward the sun, zero: the environment's sun_direction), instance texel 6 = (turn, hand over distance, dither phase, 0). The quad is a unit quad scaled by the instance transform.

// Cast modes (the hook's SHADOW and DEPTH stages of rendering's scene drawer): material_user[3].w = 1 draws for a shadow cascade (the layer's camera is the light, so the viewer's position rides in material_user[0].zw and material_user[2].w), 2 writes the linear view depth for the occlusion prepass; both cut out at half visibility instead of the dither.

VARYING vec2 v_uv;
VARYING vec3 v_card_world;
VARYING vec3 v_light_clip;
FLAT_VARYING vec4 v_card_a;
FLAT_VARYING vec4 v_card_b;
FLAT_VARYING vec4 v_card_w;
FLAT_VARYING vec4 v_card_t;

#ifdef R3D_VERTEX

// Impostor cards: the views a card reads and how visible it is, found once per instance from the viewer in the plant's frame. Instance texel 6 is
// (turn, hand over distance, dither phase, 0); normal_params is not used here, material_user[0].xy is the grid of the atlas.
vec3 card_eye() {
	return ((material_user[3].w > 0.5 && material_user[3].w < 1.5) || material_user[3].w > 2.5) ? vec3(material_user[0].z, material_user[0].w, material_user[2].w) : camera_position.xyz;
}

void card_setup(vec4 r0, vec4 r1, vec4 r2, vec4 params) {
	vec3 right = vec3(r0.x, r1.x, r2.x);
	vec3 up = vec3(r0.y, r1.y, r2.y);
	vec3 centre = vec3(r0.w, r1.w, r2.w);
	vec2 grid = material_user[0].xy;
	float turn = params.x;
	float visibility = 1.0;

	if (params.y > 0.0) {
		float reach = length(vec2(length(right), length(up)));
		float mesh_start = params.y / 1.08;
		float card_start = max(0.0, (mesh_start - reach) / 1.08);
		float card_end = card_start * 1.08;
		float dist = length(card_eye() - centre);
		visibility = card_end <= card_start ? (dist >= card_start ? 1.0 : 0.0) : clamp((dist - card_start) / (card_end - card_start), 0.0, 1.0);
	}

	vec3 d = normalize(card_eye() - centre);
	float c = cos(turn);
	float s = sin(turn);
	vec3 local_d = vec3(c * d.x - s * d.z, d.y, s * d.x + c * d.z);
	float sum = abs(local_d.x) + max(local_d.y, 0.0) + abs(local_d.z);
	vec2 p = sum < 1e-9 ? vec2(0.0) : vec2(local_d.x, local_d.z) / sum;
	vec2 place = vec2(p.x + p.y, p.x - p.y);
	vec2 at = (place * 0.5 + 0.5) * (grid - 1.0);
	vec2 base = floor(at);
	vec2 f = at - base;
	vec2 a;
	vec2 b;
	vec2 k;
	vec3 w;

	if (f.x + f.y <= 1.0) {
		a = base; b = base + vec2(1.0, 0.0); k = base + vec2(0.0, 1.0);
		w = vec3(1.0 - f.x - f.y, f.x, f.y);
	} else {
		a = base + vec2(1.0, 0.0); b = base + vec2(0.0, 1.0); k = base + vec2(1.0, 1.0);
		w = vec3(1.0 - f.y, 1.0 - f.x, f.x + f.y - 1.0);
	}

	vec2 top = grid - 1.0;
	v_card_a = vec4(clamp(a, vec2(0.0), top), clamp(b, vec2(0.0), top));
	v_card_b = vec4(clamp(k, vec2(0.0), top), visibility, params.z);
	v_card_w = vec4(w, turn);
	// the view from straight above has no upright: the card's uv turns about the picture's middle before that view reads it (impostor TopTurn)
	vec3 rn = normalize(right);
	vec3 un = normalize(up);
	vec3 rl = vec3(c * rn.x - s * rn.z, rn.y, s * rn.x + c * rn.z);
	vec3 ul = vec3(c * un.x - s * un.z, un.y, s * un.x + c * un.z);
	float aspect = length(up) / max(length(right), 1e-6);
	v_card_t = vec4(rl.z, -ul.z * aspect, -rl.x / aspect, ul.x);
}

void main() {
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec3 world = transform_point(r0, r1, r2, a_position);
	v_uv = a_uv;
	v_card_world = world;
	gl_Position = view_proj * vec4(world, 1.0);
	v_light_clip = vec3(0.0, 0.0, 1.0);
	if (material_user[3].w > 2.5) {
		// mode 3: a local light's view moves into its tile of the atlas as the shapes' casters do (shapes_karl2d.glsl r_light_remap); material_user[1] = tile x, y, atlas width, height
		vec4 tile = material_user[1];
		gl_Position.x *= tile.z / tile.w;
		v_light_clip = vec3(gl_Position.xy, gl_Position.w);
		gl_Position.xy = gl_Position.xy * vec2(1024.0 / tile.z, 1024.0 / tile.w)
			+ gl_Position.w * vec2(1024.0 / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - 1024.0 / tile.w - 2.0 * tile.y / tile.w);
	}
	card_setup(r0, r1, r2, fetch_instance(gl_InstanceID, 6));
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

vec3 card_oct_decode(vec2 e) {
	vec3 n = vec3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));

	if (n.z < 0.0) {
		n.xy = vec2((1.0 - abs(e.y)) * (e.x < 0.0 ? -1.0 : 1.0), (1.0 - abs(e.x)) * (e.y < 0.0 ? -1.0 : 1.0));
	}

	return normalize(n);
}

const int CARD_BAYER[16] = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);

// An impostor card: the three views of v_card_* blended in linear light, the coverage of one of them by interleaved gradient noise, lit by the sun and an ambient.
void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy);
	int phase = int(v_card_b.w + 0.5);
	int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

	float cast_mode = material_user[3].w;

	if (cast_mode > 0.5) {
		if (v_card_b.z < 0.5) discard;
	} else if (v_card_b.z <= (float(CARD_BAYER[index]) + 0.5) / 16.0) {
		discard;
	}

	vec2 grid = material_user[0].xy;
	// filled one by one: the Mali compiler of the phone refuses array constructors (no default precision for 'vec2[3]')
	highp vec2 cells[3];
	cells[0] = v_card_a.xy;
	cells[1] = v_card_a.zw;
	cells[2] = v_card_b.xy;
	highp float w[3];
	w[0] = v_card_w.x;
	w[1] = v_card_w.y;
	w[2] = v_card_w.z;
	float t = fract(52.9829189 * fract(dot(floor(gl_FragCoord.xy), vec2(0.06711056, 0.00583715))));
	int pick = t < w[0] ? 0 : (t < w[0] + w[1] ? 1 : 2);
	vec3 lin = vec3(0.0);
	vec3 n = vec3(0.0);
	float alpha = 0.0;

	for (int k = 0; k < 3; k++) {
		vec2 point = v_uv;

		// the middle cell of an odd grid is the view from straight above
		if (grid.x > 2.5 && grid.y > 2.5 && cells[k] * 2.0 == grid - 1.0) {
			point = clamp(vec2(0.5) + mat2(v_card_t.x, v_card_t.z, v_card_t.y, v_card_t.w) * (v_uv - vec2(0.5)), 0.0, 1.0);
		}

		vec2 st = (cells[k] + point) / grid;
		vec4 c = texture(albedo_tex, st);

		if (k == pick) alpha = c.a;
		if (w[k] <= 0.0) continue;

		vec4 sf = texture(normal_tex, st);
		lin += w[k] * pow(c.rgb, vec3(2.2));
		n += w[k] * card_oct_decode(sf.rg * 2.0 - 1.0);
	}

	if (alpha < 0.5) discard;

	if (cast_mode > 2.5) {
		// a light's view: the neighbours of the tile are in reach of a big quad; the colour is the distance from the light (r_light_pack)
		if (any(greaterThan(abs(v_light_clip.xy), vec2(v_light_clip.z)))) discard;
		float packed_v = clamp(length(v_card_world - camera_position.xyz) / 1024.0, 0.0, 0.99999);
		vec3 e = fract(packed_v * vec3(1.0, 255.0, 65025.0));
		e -= e.yzz * vec3(1.0 / 255.0, 1.0 / 255.0, 0.0);
		frag_color = vec4(e, 1.0);
		return;
	}
	if (cast_mode > 0.5) {
		frag_color = vec4(cast_mode > 1.5 ? -(view * vec4(v_card_world, 1.0)).z : 0.0);
		return;
	}

	n = normalize(n);
	float turn = v_card_w.w;
	float cs = cos(turn);
	float sn = sin(turn);
	vec3 world_n = vec3(cs * n.x + sn * n.z, n.y, -sn * n.x + cs * n.z);
	vec3 to_sun = dot(material_user[3].xyz, material_user[3].xyz) > 0.0 ? normalize(material_user[3].xyz) : sun_direction.xyz;
	float ndl = max(dot(world_n, to_sun), 0.0);
	// the layer's sun shadow (1 when the layer has none), looked up at the card's point; the viewer's depth picks the cascade
	float shadow = material_user[2].w > 0.5 ? r3d_sun_shadow(v_card_world, world_n, ndl, -(view * vec4(v_card_world, 1.0)).z) : 1.0;
	vec3 lit = lin * (material_user[2].xyz + material_user[1].xyz * ndl * shadow);
	frag_color = vec4(material_user[1].w > 0.5 ? lit : pow(lit, vec3(1.0 / 2.2)), 1.0);
}

#endif
