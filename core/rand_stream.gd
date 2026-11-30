class_name RandStream
extends RefCounted
## One independent random stream.
##
## Wraps a privately owned, explicitly seeded RandomNumberGenerator so every
## random draw in the project goes through one place. Rules:
##   - Never call randomize() or the global randi()/randf(). The globals share
##     state with the rest of the engine, so unrelated code could shift a sequence.
##   - Never use randi_range()/randf_range(). Their mapping is hidden, and the
##     float version is not exact. All range mapping goes through range_int().
##
## Determinism: identical output is expected ONLY within this Godot build. 
## The known-answer test (tests/test_baselines.gd) and the committed hash table
## make any drift after an engine upgrade visible.

const M32 := 0xFFFFFFFF 
var _rng := RandomNumberGenerator.new()

func _init(stream_seed: int) -> void:
	# Explicit seed; assigning seed resets the generator state
	_rng.seed = stream_seed & M32 # keeps only the low 32 bits of stream_seed

## One draw; expected range [0, 2^32 - 1].
func next_u32() -> int:
	return _rng.randi()

## Uniform integer in [lo, hi], inclusive, using exactly one draw.
## Modulo mapping has a bias of at most (hi - lo + 1) / 2^32, which is
## negligible for the small ranges used here.
func range_int(lo: int, hi: int) -> int:
	assert(lo <= hi, "range_int: lo must be <= hi")
	return lo + next_u32() % (hi - lo + 1)

## 32-bit integer finaliser. Stable across engine versions. 
## Each multiply is masked back to 32 bits.
## The intermediate product is < 2^32 * 2^27, which fits in a 64-bit int.
static func mix32(x: int) -> int:
	x &= M32
	# shift bits 16 places toward lower end, fold, multiply, and trim to 32 bits 
	x = ((x ^ (x >> 16)) * 0x45D9F3B) & M32 
	x = ((x ^ (x >> 16)) * 0x45D9F3B) & M32
	return x ^ (x >> 16)

## Seed for one (purpose, task) stream, derived from the task set's master seed.
## Each task gets its own arrival and execution streams, so adding
## a task or changing one model never shifts any other random sequence.
## 0x9E3779B1 is the 32-bit golden-ratio constant; it spreads purposes apart so
## arrival numbers and execution time numbers don't collide.
static func derive_seed(master: int, purpose: int, task_id: int) -> int:
	return mix32(mix32(master) ^ mix32(purpose * 0x9E3779B1 + task_id))
