extends SceneTree
## Trains the tuned scheduler's weights and tests them on held-out task sets.
##
##   godot --headless --path . --script res://tools/train_tuned.gd -- [options]
##
## Options (defaults in brackets):
##   --cores=2,4         core counts of the generated sets [2,4]; n = 2m + 1 tasks
##   --u=800,850,900,950 U/m targets in 1/1000 [800,850,900,950]
##   --train=4           training sets per (cores, U/m) point [4]
##   --test=10           held-out test sets per point [10]
##   --restarts=4        random starts besides EDF and LLF [4]
##   --steps=30          most hill-climbing moves per start [30]
##   --seed=2026         master seed; the test sets use seed + 1 [2026]
##   --out=res://results folder for the CSV files [res://results]
##
## Writes:
##   res://data/tuned_weights.json  the weights (read by the app and the
##                                  experiments) with the training summary
##   <out>/tuning_log.csv           every accepted hill-climbing move
##   <out>/tuning_test.csv          per held-out set: EDF, LLF, Tuned
##   <out>/tuning_summary.csv       totals per split and scheduler
## The training and test sets are generated with different seeds, so the
## test sets were never seen during the search.

const TU := preload("res://tools/tool_util.gd")
const BASELINES := [SimConst.POLICY_EDF, SimConst.POLICY_LLF]

func _initialize() -> void:
	var args := TU.parse_args()
	var cores := TU.int_list_arg(args, "cores", [2, 4])
	var u_points := TU.int_list_arg(args, "u", [800, 850, 900, 950])
	var per_train := TU.int_arg(args, "train", 4)
	var per_test := TU.int_arg(args, "test", 10)
	var restarts := TU.int_arg(args, "restarts", 4)
	var steps := TU.int_arg(args, "steps", 30)
	var master := TU.int_arg(args, "seed", 2026)
	var out_dir := TU.str_arg(args, "out", "res://results")
	var start_ms := Time.get_ticks_msec()
	if not TU.ensure_dir(out_dir):
		quit(1)
		return

	var train_info := _make_sets(cores, u_points, per_train, master)
	var test_info := _make_sets(cores, u_points, per_test, master + 1)
	var train_sets: Array[TaskSet] = []
	train_sets.assign(train_info["sets"])
	var test_sets: Array[TaskSet] = []
	test_sets.assign(test_info["sets"])
	print("training on %d sets, testing on %d held-out sets" % [train_sets.size(), test_sets.size()])

	# Search.
	var tuner := WeightTuner.new(train_sets)
	tuner.max_steps = steps
	tuner.progress = func(line: String) -> void: print("[%s] %s" % [TU.elapsed_text(start_ms), line])
	var best := tuner.search(restarts, master)
	var train_tuned := tuner.score(best)
	print("best weights [%s] = %s" % [TunedWeights.to_text(best), TunedWeights.describe(best)])

	# Totals on both splits, against the baselines.
	var tester := WeightTuner.new(test_sets)
	var summary_rows: Array = []
	var summary := {}
	for split: String in ["train", "test"]:
		var t: WeightTuner = tuner if split == "train" else tester
		for policy: int in BASELINES:
			var s := t.score_policy(policy)
			summary_rows.append([split, SimConst.policy_name(policy), s.misses, s.tardiness, s.miss_free_sets, s.sets])
			summary["%s_%s" % [split, SimConst.policy_name(policy)]] = s.text()
		var st := train_tuned if split == "train" else tester.score(best)
		summary_rows.append([split, "Tuned", st.misses, st.tardiness, st.miss_free_sets, st.sets])
		summary["%s_Tuned" % split] = st.text()
	for row: Array in summary_rows:
		print("%-5s %-6s %s misses, tardiness %s, %s/%s miss-free" % row)

	# Per held-out set.
	var per_set: Array = []
	var edf := tester.per_set_scores(SimConst.POLICY_EDF, PackedInt32Array())
	var llf := tester.per_set_scores(SimConst.POLICY_LLF, PackedInt32Array())
	var tuned := tester.per_set_scores(SimConst.POLICY_TUNED, best)
	var meta: Array = test_info["meta"]
	for i in tester.sets.size():
		var ts := tester.sets[i]
		per_set.append([i, ts.config.cores, meta[i][0], meta[i][1], ts.hash_hex().substr(0, 12),
				edf[i].misses, edf[i].tardiness, llf[i].misses, llf[i].tardiness, tuned[i].misses, tuned[i].tardiness])

	# Files.
	var log_rows: Array = []
	for r: Dictionary in tuner.log_rows:
		var w: PackedInt32Array = r["weights"]
		log_rows.append([r["start"], r["step"], w[0], w[1], w[2], w[3], r["misses"], r["tardiness"], r["evaluations"]])
	TU.write_csv(out_dir.path_join("tuning_log.csv"),
			["start", "step", "w_deadline", "w_laxity", "w_period", "w_remaining", "misses", "tardiness", "vectors_simulated"],
			log_rows)
	TU.write_csv(out_dir.path_join("tuning_test.csv"),
			["set", "cores", "u_target", "u_actual", "task_set_hash", "edf_misses", "edf_tardiness",
			"llf_misses", "llf_tardiness", "tuned_misses", "tuned_tardiness"], per_set)
	TU.write_csv(out_dir.path_join("tuning_summary.csv"),
			["split", "scheduler", "misses", "tardiness", "miss_free_sets", "sets"], summary_rows)
	var info := {
		"note": "Written by tools/train_tuned.gd. Weights order: deadline, laxity, period, remaining.",
		"formula": TunedWeights.describe(best),
		"objective": "fewest deadline misses, then least total tardiness, on the training sets (global scheduling)",
		"search": {"method": "steepest-ascent hill climbing with restarts", "restarts": restarts,
				"max_steps": steps, "vectors_simulated": tuner.evaluations},
		"sets": {"cores": cores, "u_over_m_permille": u_points, "train_per_point": per_train,
				"test_per_point": per_test, "seed": master, "test_seed": master + 1,
				"train_sets": train_sets.size(), "test_sets": test_sets.size()},
		"summary": summary,
		"spec_version": SimConst.SPEC_VERSION,
		"godot_version": Engine.get_version_info()["string"],
		"generated_utc": Time.get_datetime_string_from_system(true),
	}
	var err := TunedWeights.save(TunedWeights.PATH, best, info)
	if err != OK:
		printerr("could not write %s (error %d)" % [TunedWeights.PATH, err])
		quit(1)
		return
	print("wrote %s" % ProjectSettings.globalize_path(TunedWeights.PATH))
	print("done in %s" % TU.elapsed_text(start_ms))
	quit(0)

## Generates (cores x U/m x per_point) sets. Returns {"sets": [...], "meta":
## [[u_target, u_actual], ...]} in the same order. Failed draws are reported
## and left out.
func _make_sets(cores: Array[int], u_points: Array[int], per_point: int, master: int) -> Dictionary:
	var out: Array = []
	var meta: Array = []
	for m: int in cores:
		for u: int in u_points:
			for k in per_point:
				var key := m * 10_000_000 + u * 1000 + k
				var g := TaskSetGenerator.generate_full(2 * m + 1, m, u * m, master, key)
				if not g.ok():
					printerr("set m=%d u=%d k=%d: %s" % [m, u, k, g.error])
					continue
				out.append(g.task_set)
				meta.append([float(u) / 1000.0, g.u_actual])
	return {"sets": out, "meta": meta}
