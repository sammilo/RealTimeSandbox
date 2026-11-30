extends "res://tests/test_case.gd"
## IntMath: division helpers, gcd/lcm, int32 mapping.

func test_div_and_ceil_div() -> void:
	check_eq(IntMath.div(7, 2), 3, "7 / 2")
	check_eq(IntMath.div(0, 5), 0, "0 / 5")
	check_eq(IntMath.ceil_div(7, 2), 4, "ceil(7 / 2)")
	check_eq(IntMath.ceil_div(8, 2), 4, "ceil(8 / 2)")
	check_eq(IntMath.ceil_div(0, 5), 0, "ceil(0 / 5)")
	check_eq(IntMath.ceil_div(1, 5), 1, "ceil(1 / 5)")

func test_gcd_and_lcm() -> void:
	check_eq(IntMath.gcd(12, 18), 6, "gcd(12, 18)")
	check_eq(IntMath.gcd(7, 0), 7, "gcd(7, 0)")
	check_eq(IntMath.lcm_capped(5, 7, 1000), 35, "lcm(5, 7)")
	check_eq(IntMath.lcm_capped(4, 6, 1000), 12, "lcm(4, 6)")
	check_eq(IntMath.lcm_capped(10, 10, 10), 10, "lcm equal to cap is allowed")
	check_eq(IntMath.lcm_capped(1000, 999, 10000), -1, "lcm above cap returns -1")

func test_to_i32_two_complement() -> void:
	check_eq(IntMath.to_i32(0), 0, "0")
	check_eq(IntMath.to_i32(2147483647), 2147483647, "2^31 - 1")
	check_eq(IntMath.to_i32(2147483648), -2147483648, "2^31 wraps")
	check_eq(IntMath.to_i32(4294967295), -1, "2^32 - 1 wraps to -1")
