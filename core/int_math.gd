class_name IntMath
extends RefCounted
## Int helper functions for dividing integers, finding the gcd and lcm, etc. 
##
## All simulation arithmetic is integer-only.
## GDScript ints are signed 64-bit. 

const M32 := 0xFFFFFFFF
const I32_MAX := 2147483647

## Floor division for non-negative a and positive b. 
## GDScript's truncating division equals floor division.
@warning_ignore("integer_division")
static func div(a: int, b: int) -> int:
	assert(a >= 0 and b > 0, "IntMath.div expects a >= 0 and b > 0")
	return a / b

## Ceiling division for non-negative a and positive b, without floats.
## (a + b - 1) / b rounds up whenever a is not a multiple of b.
static func ceil_div(a: int, b: int) -> int:
	return div(a + b - 1, b)

## Greatest common divisor (Euclid); gcd(0, b) = b.
static func gcd(a: int, b: int) -> int:
	a = absi(a)
	b = absi(b)
	while b != 0:
		var t := a % b
		a = b
		b = t
	return a

## Least common multiple of positive a and b, or -1 if it would exceed cap.
## lcm = (a / gcd) * b. 
## Overflow-safe test: q * b > cap  <=>  q > floor(cap / b).
static func lcm_capped(a: int, b: int, cap: int) -> int:
	var q := div(a, gcd(a, b))
	if q > div(cap, b):
		return -1
	return q * b

## Maps any int onto the signed 32-bit value with the same low 32 bits
## (two's complement). 
## Used to put seeds in [0, 2^32 - 1] into an int32 array deterministically 
## instead of relying on an implicit narrowing cast.
static func to_i32(x: int) -> int:
	x &= M32
	return x - 0x100000000 if x > I32_MAX else x
