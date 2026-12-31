// gpu_particles for the 3D layer of the Karl2D fork (GL and WebGL2). The glue puts the core's `particle_vertex` (PARTICLE_GLSL) where the
// marker line is. The quad's corners are the mesh positions (-1..1); the eight instance texels are the GpuParticle; material_user[0].x is the
// system time. The camera's axes come from the layer's `view`. Soft particles: material_user[1] = (far, softness, 1 when there is a scene
// depth, thickness); material_user[2].x = 1: a sorted draw, the instance is the slot at
// gl_InstanceID of the order texture (the occlusion map); material_user[3].xy the pixel of the first curve row in the atlas, .zw the pixel of the trim table; the depth texture is the material's emissive map (unit 7), read texel by texel at the fragment (the core's particle_depth.glsl
// goes in at the second marker line, particle_half.glsl at the third). material_user[2].z = 1: the half resolution pass (HalfPass), the
// depth map is its half depth and the depth test is done here. material_user[2].w = 3: lit and shadowed, the sun's part of the light is the tint.

VARYING vec2 v_uv;
VARYING vec4 v_colour;
FLAT_VARYING float v_additive;
VARYING float v_depth;
FLAT_VARYING float v_soft;
VARYING vec2 v_corner;
FLAT_VARYING float v_size;
VARYING vec3 v_world;
// mode 5 (a light's view): the clip position before it moves into its tile, x, y and w
VARYING vec3 v_light_clip;

//PARTICLE_DEPTH
//PARTICLE_HALF

#ifdef R3D_VERTEX

//PARTICLE_VERTEX

void main() {
	vec3 right = vec3(view[0][0], view[1][0], view[2][0]);
	vec3 up = vec3(view[0][1], view[1][1], view[2][1]);
	vec3 world;
	vec2 uv;
	vec4 colour;
	float additive;
	float size;
	float facing;
	// a ring draw covers one run of the ring, from slot material_user[2].y (gp.ParticleSystemDrawRanges)
	int i = gl_InstanceID + int(material_user[2].y);
	// a sorted draw reads the ring through the slots of the order texture (occlusion map, 1024 a row), back to front
	if (material_user[2].x > 0.5) {
		i = int(texelFetch(occlusion_tex, ivec2(gl_InstanceID % 1024, gl_InstanceID / 1024), 0).r);
	}
	vec2 quad = a_position.xy;
	if (!particle_vertex(fetch_instance(i, 0), fetch_instance(i, 1), fetch_instance(i, 2), fetch_instance(i, 3), fetch_instance(i, 4), fetch_instance(i, 5),
			fetch_instance(i, 6), fetch_instance(i, 7), material_user[0].x, quad, right, up, camera_position.xyz, albedo_tex, material_user[3],
			world, uv, colour, additive, size, facing)) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		v_uv = vec2(0.0);
		v_colour = vec4(0.0);
		v_additive = 0.0;
		v_depth = 0.0;
		v_soft = 0.0;
		v_corner = vec2(0.0);
		v_size = 0.0;
		return;
	}
	v_world = world;
	v_uv = uv;
	v_colour = colour;
	v_additive = additive;
	gl_Position = view_proj * vec4(world, 1.0);
	if (material_user[2].w > 4.5) {
		// the view of a local light goes into its tile of the atlas as the shapes' casters do (shapes_karl2d.glsl r_light_remap):
		// material_user[0].yzw = tile origin x and y, atlas width; material_user[1].y = atlas height
		vec4 tile = vec4(material_user[0].yzw, material_user[1].y);
		gl_Position.x *= tile.z / tile.w;
		v_light_clip = vec3(gl_Position.xy, gl_Position.w);
		float tile_size = 1024.0;
		gl_Position.xy = gl_Position.xy * vec2(tile_size / tile.z, tile_size / tile.w)
			+ gl_Position.w * vec2(tile_size / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - tile_size / tile.w - 2.0 * tile.y / tile.w);
	}
	v_depth = gl_Position.w;
	// GROUND facing lies on the surface: a decal would fade away
	v_soft = facing > 1.5 ? 0.0 : 1.0;
	// the sprite's size for the depth of its puff
	v_size = size;
	v_corner = quad;
	if (material_user[1].z > 0.5 && v_soft > 0.5 && material_user[1].w > 0.0) {
		float push = particle_soft_push(v_depth, material_user[1].w * 0.5 * v_size);
		gl_Position = view_proj * vec4(camera_position.xyz + (world - camera_position.xyz) * push, 1.0);
	}
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

// premultiplied output (the material's blend mode): an additive particle adds its light and covers nothing (alpha 0), others cover by
// their alpha; both in one draw, as the raylib glue
void main() {
	vec4 c = texture(albedo_tex, v_uv) * v_colour;
	if (material_user[2].w > 3.5) {
		// a shadow cascade (the layer's camera is the light): only the solid blended part writes depth
		if (c.a * (1.0 - v_additive) < material_user[1].x) discard;
		if (material_user[2].w > 4.5) {
			// a light's view: the neighbours of the tile are in reach of a big quad, and the colour is the distance from the light (r_light_pack)
			if (any(greaterThan(abs(v_light_clip.xy), vec2(v_light_clip.z)))) discard;
			float v = clamp(length(v_world - camera_position.xyz) / 1024.0, 0.0, 0.99999);
			vec3 e = fract(v * vec3(1.0, 255.0, 65025.0));
			e -= e.yzz * vec3(1.0 / 255.0, 1.0 / 255.0, 0.0);
			frag_color = vec4(e, 1.0);
			return;
		}
		frag_color = vec4(0.0);
		return;
	}
	if (material_user[1].z > 0.5) {
		vec4 texel = texelFetch(emissive_tex, ivec2(gl_FragCoord.xy), 0);
		float scene = particle_scene_depth(texel, material_user[1].z, material_user[1].x);
		// the half pass has no depth buffer of the scene: what the fade does not hide is tested here
		if (material_user[2].z > 0.5 && (v_soft < 0.5 || material_user[1].y <= 0.0) && r_half_hidden(scene, v_depth)) {
			discard;
		}
		if (v_soft > 0.5) {
			c.a *= particle_soft_fade(scene, v_depth, particle_soft_reach(v_size, material_user[1].w, v_corner), material_user[1].y);
		}
	}
	if (c.a < 1.0 / 255.0) {
		discard;
	}
	// material_user[2].w: 1 linear light into a float target that is tone mapped after the draw, 2 also lit by material_user[0].yzw
	vec3 light = material_user[0].yzw;
	// mode 3: the layer's sun shadow takes the sun's part (the tint) of the light away, looked up at the quad's point with the sun as the normal
	if (material_user[2].w > 2.5) light -= tint.rgb * (1.0 - r3d_sun_shadow(v_world, sun_direction.xyz, 1.0, v_depth));
	vec3 rgb = particle_light(c.rgb, material_user[2].w, light, v_additive);
	frag_color = vec4(rgb * c.a, c.a * (1.0 - v_additive));
}

#endif
