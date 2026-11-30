class_name HashUtil
extends RefCounted
## SHA-256 over canonical int32 encodings.
##
## Godot's built-in hash() is NOT used since it is only 32 bits. 
## Hashes are taken over int arrays, never over file text, so whitespace 
## and Windows line endings cannot change them.

## SHA-256 (lowercase hex) of the raw bytes of an int32 array.
## to_byte_array() emits the platform's native byte order; on x86/x64 Windows
## that is little-endian, which the spec requires. 
## is_little_endian() lets a test assert this instead of assuming it.
static func sha256_ints(ints: PackedInt32Array) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	var bytes := ints.to_byte_array()
	# HashingContext.update() rejects an empty chunk, so skip it for empty input
	if bytes.size() > 0:
		ctx.update(bytes)
	return ctx.finish().hex_encode()

static func is_little_endian() -> bool:
	var bytes := PackedInt32Array([1]).to_byte_array()
	return bytes.size() == 4 and bytes[0] == 1 and bytes[1] == 0 and bytes[2] == 0 and bytes[3] == 0
