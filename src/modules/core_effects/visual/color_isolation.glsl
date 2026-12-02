#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

// --- INPUT ---
layout(set = 0, binding = 0) uniform sampler2D source_image;

// --- OUTPUT ---
layout(rgba8, set = 0, binding = 1) uniform writeonly image2D output_image;

// --- PARAMS ---
layout(set = 0, binding = 2, std140) uniform Params {
	vec4 target_color;
	float threshold;
	float softness;
} params;



// HSV is easier for comparing colors since we can look at hue and saturation
// Instead of Red, Green, Blue values.
vec3 rgb_to_hsv(vec3 color_rgb) {
	vec4 constants = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
	vec4 channel_pair = mix(
			vec4(color_rgb.bg, constants.wz),
			vec4(color_rgb.gb, constants.xy),
			step(color_rgb.b, color_rgb.g));
	vec4 sorted_channels = mix(
			vec4(channel_pair.xyw, color_rgb.r),
			vec4(color_rgb.r, channel_pair.yzx),
			step(channel_pair.x, color_rgb.r));

	float chroma = sorted_channels.x - min(sorted_channels.w, sorted_channels.y);
	float epsilon = 1.0e-10;
	return vec3(
			abs(sorted_channels.z + (sorted_channels.w - sorted_channels.y) / (6.0 * chroma + epsilon)),
			chroma / (sorted_channels.x + epsilon),
			sorted_channels.x);
}


void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 output_size = imageSize(output_image);
	if (id.x >= output_size.x || id.y >= output_size.y) {
		return;
	}

	vec4 color = texelFetch(source_image, id, 0);
	if (color.a <= 0.0) {
		imageStore(output_image, id, color);
		return;
	}

	const vec3 luminance_weights = vec3(0.2126, 0.7152, 0.0722);
	float grayscale_value = dot(color.rgb, luminance_weights);
	vec3 pixel_hsv = rgb_to_hsv(color.rgb);
	vec3 target_hsv = rgb_to_hsv(params.target_color.rgb);
	float color_distance = 0.0;
	if (target_hsv.y > 0.08) {
		float hue_difference = abs(pixel_hsv.x - target_hsv.x);
		hue_difference = min(hue_difference, 1.0 - hue_difference) * 2.0;
		float saturation_difference = abs(pixel_hsv.y - target_hsv.y);
		color_distance = clamp(hue_difference + (saturation_difference * 0.25), 0.0, 1.0);
	} else {
		color_distance = clamp(distance(color.rgb, params.target_color.rgb), 0.0, 1.0);
	}

	float keep_color = 1.0 - smoothstep(
			params.threshold,
			params.threshold + max(params.softness, 0.0001),
			color_distance);
	color.rgb = mix(vec3(grayscale_value), color.rgb, keep_color);
	imageStore(output_image, id, color);
}
