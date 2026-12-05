#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

// --- INPUT ---
layout(set = 0, binding = 0) uniform sampler2D source_image;

// --- OUTPUT ---
layout(rgba8, set = 0, binding = 1) uniform writeonly image2D output_image;

// --- PARAMS --- (std140 requires 16 byte blocks)
// mat4 = 64 bytes
// float = 4 bytes
layout(set = 0, binding = 2, std140) uniform Params {
	mat4 transform_matrix;	// offset = 0
	float alpha;			// offset = 64
} params; // 68 bytes



vec4 sample_premultiplied_texel(ivec2 texel_coord, ivec2 source_size) {
	if (texel_coord.x < 0 || texel_coord.x >= source_size.x || texel_coord.y < 0 || texel_coord.y >= source_size.y) {
		return vec4(0.0);
	}
	vec4 texel_color = texelFetch(source_image, texel_coord, 0);
	return vec4(texel_color.rgb * texel_color.a, texel_color.a);
}


void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy); // Target pixel id
	ivec2 out_size = imageSize(output_image);
	if (id.x >= out_size.x || id.y >= out_size.y) {
		return; // Boundary check
	}

	vec4 target_pixel = vec4(float(id.x) + 0.5, float(id.y) + 0.5, 0.0, 1.0);
	vec4 source_position = params.transform_matrix * target_pixel;
	ivec2 source_size = textureSize(source_image, 0);
	vec2 sample_coord = source_position.xy - 0.5;
	vec4 color = vec4(0.0);
	if (sample_coord.x > -1.0 && sample_coord.x < float(source_size.x) && sample_coord.y > -1.0 && sample_coord.y < float(source_size.y)) {
		ivec2 base_coord = ivec2(floor(sample_coord));
		vec2 fract_coord = sample_coord - vec2(base_coord);

		vec4 texel_00 = sample_premultiplied_texel(base_coord + ivec2(0, 0), source_size);
		vec4 texel_10 = sample_premultiplied_texel(base_coord + ivec2(1, 0), source_size);
		vec4 texel_01 = sample_premultiplied_texel(base_coord + ivec2(0, 1), source_size);
		vec4 texel_11 = sample_premultiplied_texel(base_coord + ivec2(1, 1), source_size);

		vec4 premult_color = mix(
				mix(texel_00, texel_10, fract_coord.x),
				mix(texel_01, texel_11, fract_coord.x),
				fract_coord.y);
		if (premult_color.a > 0.0001) {
			color = vec4(clamp(premult_color.rgb / premult_color.a, 0.0, 1.0), premult_color.a * params.alpha);
		}
	}
	imageStore(output_image, id, color);
}
