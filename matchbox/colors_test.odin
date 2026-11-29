#+build windows

package matchbox

import "core:testing"

// The decode against the sRGB standard's own numbers (IEC 61966-2-1), which a 2.2 power misses: 0.5 is 0.2140, and the straight part below 0.04045
@(test)
an_srgb_colour_decodes_on_the_standards_curve_and_alpha_is_left :: proc(t:^testing.T) {
	near :: proc(a, b:f32) -> bool { return abs(a - b) < 1e-5 }
	linear := calculate_linear_color({0.5, 0.04045, 1, 0.5})
	testing.expectf(t, near(linear.r, 0.21404114), "0.5 decoded to %v", linear.r)
	testing.expectf(t, near(linear.g, 0.04045 / 12.92), "0.04045 decoded to %v", linear.g)
	testing.expect_value(t, linear.b, 1)
	testing.expect_value(t, linear.a, 0.5)
	testing.expect_value(t, calculate_linear_color({0, 0, 0, 1}), [4]f32{0, 0, 0, 1})

	// Encoding is its inverse, so a glTF colour stored as sRGB comes back from the draw-time decode as it was
	for value in ([?]f32{0, 0.001, 0.0031308, 0.2, 0.5, 0.9, 1}) {
		round_trip := calculate_linear_color(calculate_srgb_color({value, value, value, 1}))
		testing.expectf(t, near(round_trip.r, value), "%v came back as %v", value, round_trip.r)
	}
}
