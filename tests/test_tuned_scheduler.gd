extends "res://tests/test_case.gd"
## Tuned weighted-priority scheduler: key formula, equivalence with EDF and
## LLF, validator agreement, weights file.

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"
const TMP_PATH := "user://test_tuned_weights.json"

func _run(ts: TaskSet, policy: int, w: PackedInt32Array = PackedInt32Array(), trace: Trace = null) -> GlobalEngine:
	var e := GlobalEngine.create(ts, policy, trace, w)
	if e.ok():
		e.run_to_end()
	return e

## A small mixed set on 2 to 4 cores, for the equivalence checks.
func _random_sets(base: int, count: int) -> Array[TaskSet]:
	var out: Array[TaskSet] = []
	for k in count:
		var ts := U.random_task_set(base + k, {"max_tasks": 8, "constrained": true, "sporadic": true,
				"random_exec": true, "phases": true, "c_max_permille": 800,
				"miss_policy": "abort" if k % 2 == 1 else "continue", "sticky_ties": k % 3 != 0})
		out.append(U.with_overrides(ts, {"cores": 2 + k % 3}))
	return out

## key = w0 * (d - now) + w1 * laxity + w2 * T + w3 * rem
func test_key_formula() -> void:
	var j := Job.new(1, 1, 0, 20, 6, 25, 0) # r = 0, d = 20, C = 6, T = 25
	j.executed = 2 # rem = 4
	var now := 5 # d - now = 15, laxity = 15 - 4 = 11
	var s := TunedScheduler.new(true, PackedInt32Array([2, -1, 1, 3]))
	check_eq(s.priority_key(j, now), 2 * 15 - 11 + 25 + 3 * 4, "weighted sum")
	check_eq(TunedScheduler.new(true, PackedInt32Array([1, 0, 0, 0])).priority_key(j, now), 15, "EDF weights")
	check_eq(TunedScheduler.new(true, PackedInt32Array([0, 1, 0, 0])).priority_key(j, now), 11, "LLF weights")
	check_eq(TunedScheduler.new().weights, PackedInt32Array([1, 0, 0, 0]), "default = EDF")
	check_eq(SchedulerFactory.create(SimConst.POLICY_TUNED, true, PackedInt32Array([0, 0, 1, 0])).policy_name(),
			"Tuned", "factory and name")
	check_eq(SimConst.policy_from_name("tuned"), SimConst.POLICY_TUNED, "name lookup")

## EDF's weights reproduce global EDF and LLF's weights reproduce global LLF,
## record for record, on the same trace.
func test_matches_edf_and_llf() -> void:
	var sets := _random_sets(31000, 12)
	sets.append(U.load_set(DHALL_PATH))
	for ts: TaskSet in sets:
		var tr := TraceGenerator.generate(ts)
		var pairs := [[SimConst.POLICY_EDF, TunedWeights.EDF_WEIGHTS], [SimConst.POLICY_LLF, TunedWeights.LLF_WEIGHTS]]
		for pr: Array in pairs:
			var base := _run(ts, pr[0], PackedInt32Array(), tr)
			var tuned := _run(ts, SimConst.POLICY_TUNED, PackedInt32Array(pr[1]), tr)
			check(base.ok() and tuned.ok(), "%s runs" % ts.name)
			check_eq(tuned.event_log.hash_hex(), base.event_log.hash_hex(),
					"%s: Tuned %s = Global %s" % [ts.name, str(pr[1]), SimConst.policy_name(pr[0])])

## The validator's own key agrees with the engine for unusual weights,
## and Metrics agrees with its counts.
func test_validator_accepts_tuned_runs() -> void:
	var weights := [[1, 0, 0, 1], [0, 0, 1, 0], [2, -1, 0, 3], [-1, 2, 1, -2], [0, 0, 0, 0]]
	var sets := _random_sets(32000, 8)
	for k in sets.size():
		var ts := sets[k]
		var w := PackedInt32Array(weights[k % weights.size()])
		var e := _run(ts, SimConst.POLICY_TUNED, w)
		var tag := "%s weights %s" % [ts.name, str(w)]
		check(e.ok(), "%s: %s" % [tag, e.error])
		var rep := GlobalValidator.validate(ts, e.trace, e.event_log, SimConst.POLICY_TUNED, w)
		check(rep.ok(), "%s: %s" % [tag, rep.error_text()])
		var met := Metrics.compute(e.event_log, ts, e.trace, e.now)
		check_eq(met.misses, rep.stats["misses"], "%s misses" % tag)
		check_eq(met.preemptions, rep.stats["preemptions"], "%s preemptions" % tag)

## Global LLF on random multi-core sets passes the validator too.
func test_validator_accepts_global_llf() -> void:
	for ts: TaskSet in _random_sets(33000, 8):
		var e := _run(ts, SimConst.POLICY_LLF)
		var rep := GlobalValidator.validate(ts, e.trace, e.event_log, SimConst.POLICY_LLF)
		check(rep.ok(), "%s: %s" % [ts.name, rep.error_text()])

## Weights file: round trip, describe(), and the EDF fallback.
func test_weights_file() -> void:
	var w := PackedInt32Array([3, -2, 0, 1])
	check_eq(TunedWeights.save(TMP_PATH, w, {"note": "test"}), OK, "saved")
	check_eq(TunedWeights.read_weights(TMP_PATH), w, "read back")
	check_eq(TunedWeights.describe(w), "3*(d-t) + -2*laxity + 0*T + 1*rem", "describe")
	check_eq(TunedWeights.read_weights("user://no_such_file.json"), TunedWeights.default_weights(), "missing file -> EDF")
	var f := FileAccess.open(TMP_PATH, FileAccess.WRITE)
	f.store_string("{\"weights\": [1, 2, 99, 0]}")
	f.close()
	check_eq(TunedWeights.read_weights(TMP_PATH), TunedWeights.default_weights(), "out of range -> EDF")
	f = FileAccess.open(TMP_PATH, FileAccess.WRITE)
	f.store_string("{\"weights\": [1, 0.5, 0, 0]}")
	f.close()
	check_eq(TunedWeights.read_weights(TMP_PATH), TunedWeights.default_weights(), "non-integer -> EDF")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_PATH))
