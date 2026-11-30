extends "res://tests/test_case.gd"
## Test RandStream and seed derivation.
##
## mix32/derive_seed are our own integer code, so their known answers are
## fixed forever (computed independently in Python). The RandomNumberGenerator
## output itself is engine-dependent; its known answers live in the baselines
## file (test_baselines.gd).

func test_mix32_known_answers() -> void:
	check_eq(RandStream.mix32(0), 0, "mix32(0)")
	check_eq(RandStream.mix32(1), 824515495, "mix32(1)")
	check_eq(RandStream.mix32(12345), 1747545881, "mix32(12345)")
	check_eq(RandStream.mix32(4294967295), 539527247, "mix32(2^32 - 1)")

func test_derive_seed_known_answers() -> void:
	check_eq(RandStream.derive_seed(0, 1, 1), 2368328882, "derive_seed(0, 1, 1)")
	check_eq(RandStream.derive_seed(12345, 1, 1), 3880268305, "derive_seed(12345, 1, 1)")
	check_eq(RandStream.derive_seed(12345, 2, 1), 2208796634, "derive_seed(12345, 2, 1)")
	check_eq(RandStream.derive_seed(12345, 1, 3), 1915902164, "derive_seed(12345, 1, 3)")
	check_eq(RandStream.derive_seed(4294967295, 2, 7), 499840178, "derive_seed(2^32 - 1, 2, 7)")

func test_same_seed_same_sequence() -> void:
	var a := RandStream.new(99)
	var b := RandStream.new(99)
	for i in 200:
		var va := a.next_u32()
		var vb := b.next_u32()
		if va != vb:
			check(false, "draw %d differs: %d vs %d" % [i, va, vb])
			return

func test_different_seeds_differ() -> void:
	var a := RandStream.new(1)
	var b := RandStream.new(2)
	var same := 0
	for _i in 50:
		if a.next_u32() == b.next_u32():
			same += 1
	check(same < 50, "seeds 1 and 2 produced identical sequences")

## randi() should return an unsigned 32-bit value.
func test_next_u32_is_unsigned_32_bit() -> void:
	var s := RandStream.new(7)
	var saw_high_bit := false
	for i in 2000:
		var v := s.next_u32()
		if v < 0 or v > 4294967295:
			check(false, "draw %d out of [0, 2^32 - 1]: %d" % [i, v])
			return
		if v >= 2147483648:
			saw_high_bit = true
	check(saw_high_bit, "no draw used the top bit; randi() may not be 32-bit unsigned")


## Assigning a seed must fully reset the generator.
## (Uses RandomNumberGenerator directly; only the core is barred from that.)
func test_assigning_seed_resets_state() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var first := [rng.randi(), rng.randi(), rng.randi()]
	for _i in 37:
		rng.randi()
	rng.seed = 5
	var again := [rng.randi(), rng.randi(), rng.randi()]
	check_eq(again, first, "sequence after re-seeding")

func test_range_int_bounds_and_coverage() -> void:
	var s := RandStream.new(2024)
	var seen := {}
	for _i in 2000:
		var v := s.range_int(3, 7)
		if v < 3 or v > 7:
			check(false, "range_int(3, 7) returned %d" % v)
			return
		seen[v] = true
	check_eq(seen.size(), 5, "values 3..7 all produced")
	check_eq(RandStream.new(1).range_int(4, 4), 4, "single-value range")
