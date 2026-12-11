extends "res://tests/test_case.gd"
## Hill-climbing weight tuner (core/weight_tuner.gd): objective, determinism,
## caching and improvement over its starting points. Kept small so it runs in
## a few seconds; the full training is tools/train_tuned.gd.

const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

func _small_sets() -> Array[TaskSet]:
	var out: Array[TaskSet] = []
	for k in 3:
		out.append(TaskSetGenerator.generate(5, 2, 1800, 5, k)) # U/m = 0.9 on 2 cores
	return out

## Dhall on 2 cores, H = 22, global EDF: one miss (task 3 finishes at 12 > 11),
## tardiness 1.
func test_score_of_a_log() -> void:
	var res := TaskSetIO.with_overrides(TaskSetIO.load_file(DHALL_PATH).task_set, {"horizon": 22})
	var ts := res.task_set
	var s := WeightTuner.run_score(ts, TraceGenerator.generate(ts), SimConst.POLICY_EDF, PackedInt32Array())
	check_eq(s.misses, 1, "one miss")
	check_eq(s.tardiness, 1, "finishes 1 tick late")
	check_eq(s.miss_free_sets, 0, "not miss-free")
	var a := WeightTuner.Score.new()
	a.misses = 2
	a.tardiness = 9
	var b := WeightTuner.Score.new()
	b.misses = 3
	b.tardiness = 0
	check(a.better_than(b), "fewer misses wins")
	b.misses = 2
	check(b.better_than(a), "then less tardiness")
	check(not a.better_than(a), "never better than itself")

## Same sets and seed: same weights and the same search path.
func test_search_is_deterministic() -> void:
	var first := WeightTuner.new(_small_sets())
	first.max_steps = 3
	var w1 := first.search(1, 2026)
	var second := WeightTuner.new(_small_sets())
	second.max_steps = 3
	var w2 := second.search(1, 2026)
	check_eq(w1, w2, "same weights")
	check_eq(first.log_rows.size(), second.log_rows.size(), "same number of moves")
	check(TunedWeights.is_valid(w1), "weights in range")

## The result is never worse than either named start, each accepted move
## improves, and the cache simulates each vector once.
func test_search_improves_and_caches() -> void:
	var tuner := WeightTuner.new(_small_sets())
	tuner.max_steps = 3
	var w := tuner.search(0, 1)
	var best := tuner.score(w)
	check(not tuner.score(PackedInt32Array(TunedWeights.EDF_WEIGHTS)).better_than(best), "no worse than EDF")
	check(not tuner.score(PackedInt32Array(TunedWeights.LLF_WEIGHTS)).better_than(best), "no worse than LLF")
	var prev: Dictionary = {}
	for r: Dictionary in tuner.log_rows:
		if r["step"] > 0 and not prev.is_empty():
			var improved: bool = r["misses"] < prev["misses"] \
					or (r["misses"] == prev["misses"] and r["tardiness"] < prev["tardiness"])
			check(improved, "start %d step %d improves" % [r["start"], r["step"]])
		prev = r
	var before := tuner.evaluations
	tuner.score(w)
	check_eq(tuner.evaluations, before, "cached: no new simulation")
	# EDF's weights score exactly like global EDF itself.
	var edf := tuner.score_policy(SimConst.POLICY_EDF)
	var as_tuned := tuner.score(PackedInt32Array(TunedWeights.EDF_WEIGHTS))
	check_eq([edf.misses, edf.tardiness], [as_tuned.misses, as_tuned.tardiness], "EDF weights = EDF")
