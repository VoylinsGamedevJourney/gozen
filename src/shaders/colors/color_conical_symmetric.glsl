#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

// --- OUTPUTS ---
layout(rgba8, set = 0, binding = 0) uniform writeonly image2D output_image;

// --- PARAMS ---
layout(set = 0, binding = 1, std140) uniform Params {
	int shape;
	vec4 color_1;
	vec4 color_2;
	vec2 pos_1;
	vec2 pos_2;
	int pass_index;
	int frame_nr;
} params;



vec4 interpolate_gradient(float factor) {
	vec4 premultiply = mix(
			vec4(params.color_1.rgb * params.color_1.a, params.color_1.a),
			vec4(params.color_2.rgb * params.color_2.a, params.color_2.a),
			clamp(factor, 0.0, 1.0));
	if (premultiply.a > 0.0001) {
		return vec4(clamp(premultiply.rgb / premultiply.a, 0.0, 1.0), premultiply.a);
	}
	return vec4(0.0);
}


void main() {
	const float PI = 3.14159265359;

	ivec2 pixel_coord = ivec2(gl_GlobalInvocationID.xy);
	ivec2 output_size = imageSize(output_image);
	if (pixel_coord.x >= output_size.x || pixel_coord.y >= output_size.y) {
		return;
	}

	vec2 segment = params.pos_2 - params.pos_1;
	vec2 delta = (vec2(pixel_coord) + 0.5) - params.pos_1;
	float factor = 0.0;
	if (dot(segment, segment) > 0.0001 && dot(delta, delta) > 0.0001) {
		vec2 base_dir = normalize(segment);
		vec2 pixel_dir = normalize(delta);
		float angle = acos(clamp(dot(pixel_dir, base_dir), -1.0, 1.0));
		factor = angle / PI;
	}
	imageStore(output_image, pixel_coord, interpolate_gradient(factor));
}
