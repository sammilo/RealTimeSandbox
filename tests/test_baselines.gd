extends "res://tests/test_case.gd"
## Pinned results generated on build.
##
## tests/baselines/baselines.json is created by tools/make_baselines.gd on the
## pinned Godot 4.7 build and then committed. Until it exists these tests are
## skipped. Afterwards they catch any silent change in RNG output (e.g. an
## engine upgrade) or in any pinned run's trace or event log.

const R := preload("res://tests/regression_cases.gd")
const BASELINE_PATH := "res://tests/baselines/baselines.json"

func _load_baselines() -> Dictionary:
	if not FileAccess.file_exists(BASELINE_PATH):
		return {}
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(BASELINE_PATH))
	return data if typeof(data) == TYPE_DICTIONARY else {}

## Hashes assume little-endian int32 bytes.
func test_byte_order_is_little_endian() -> void:
	check(HashUtil.is_little_endian(), "PackedInt32Array.to_byte_array() is not little-endian")

func test_sha256_known_answer() -> void:
	# SHA-256 of the empty input is a published constant; checks the hashing path.
	check_eq(HashUtil.sha256_ints(PackedInt32Array()),
			"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "sha256('')")

func test_baseline_engine_version() -> void:
	var b := _load_baselines()
	if b.is_empty():
		skip("no baselines yet; run tools/make_baselines.gd")
		return
	var current: String = Engine.get_version_info()["string"]
	check_eq(current, b.get("godot_version", ""),
			"baselines were made on another Godot build; if you upgraded on purpose, re-run tools/make_baselines.gd")

func test_rng_known_answers() -> void:
	var b := _load_baselines()
	if b.is_empty():
		skip("no baselines yet; run tools/make_baselines.gd")
		return
	var pinned: Dictionary = b.get("rng", {})
	var now := R.rng_known_answers()
	for key: String in now.keys():
		check_eq(now[key], _to_ints(pinned.get(key, [])), "RandStream draws for seed %s" % key)

func test_regression_hashes() -> void:
	var b := _load_baselines()
	if b.is_empty():
		skip("no baselines yet; run tools/make_baselines.gd")
		return
	var pinned: Dictionary = b.get("regression", {})
	for c: Dictionary in R.CASES:
		var got := R.run_case(c)
		var want: Dictionary = pinned.get(c["name"], {})
		if want.is_empty():
			check(false, "%s: missing from baselines; re-run tools/make_baselines.gd" % c["name"])
			continue
		for field: String in ["task_set_hash", "trace_hash", "log_hash"]:
			check_eq(got.get(field, ""), want.get(field, ""), "%s %s" % [c["name"], field])

## JSON numbers are floats; convert the pinned draws to ints before comparing.
func _to_ints(arr: Array) -> Array:
	var out: Array = []
	for v: Variant in arr:
		out.append(int(v))
	return out
