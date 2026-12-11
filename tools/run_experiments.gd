extends SceneTree
## Runs the multi-core experiments and writes their results as CSV files.
##
##   godot --headless --path . --script res://tools/run_experiments.gd -- [options]
##
## Options (defaults in brackets):
##   --cores=2,4          core counts; n = 2m + 1 tasks per set [2,4]
##   --sets=100           task sets per (cores, U/m) point [100]
##   --from=300 --to=1000 --step=50   U/m targets in 1/1000 [0.30 .. 1.00 by 0.05]
##   --kappas=0,1,2,3     context-switch costs for the overhead study [0,1,2,3]
##   --extras=0,250,500,1000  sporadic max_extra as 1/1000 of T [0, T/4, T/2, T]
##   --only=schedulability,overhead,sporadic  experiments to run [all three]
##   --seed=7             master seed of the generated sets [7]
##   --validate           also run the independent validator on every periodic run
##   --out=res://results  output folder [res://results]
##
## Task sets: TaskSetGenerator (UUniFast-Discard, periods from {10, 20, 25, 40,
## 50, 100}, D = T, phase 0, constant execution time), so each periodic run is
## the synchronous worst-case trace over 2 x hyperperiod (at most 400 ticks).
## Every scheduler of a set replays the same trace (paired comparison).
##
## 1. schedulability.csv  cores, u_norm, scheduler, source, schedulable, sets, ratio
##    source "analysis": the verdict is "schedulable" (G-EDF: GFB bound,
##    G-RM: Andersson-Baruah-Jonsson bound, P-EDF: First-Fit Decreasing).
##    source "simulation": zero misses on the worst-case trace (a set that
##    cannot be partitioned counts as not schedulable). For global
##    scheduling, synchronous release is not always the worst case, so the
##    simulation ratio is an upper estimate there.
## 2. overhead.csv  cores, u_norm, scheduler, kappa, fits, sets, ratio, mean_switches_per_core
##    "fits": zero misses AND, on every core, busy + switches x kappa <= H
##    (the accounting-only overhead rule of Metrics). kappa = 0 equals the
##    simulation ratio above.
## 3. sporadic.csv  cores, u_norm, scheduler, extra_permille, misses, resolved,
##    miss_ratio, miss_free_sets, ran_sets, sets
##    The same sets with every task sporadic: each gap is T plus a uniform
##    extra in [0, extra x T]. Execution times stay at C, so only the
##    arrivals change. Miss ratio = misses / jobs whose deadline is <= H.
## experiment_info.json  every parameter, the tuned weights used, the mean real
## utilization per point and the number of failed draws.

const TU := preload("res://tools/tool_util.gd")

## [label, mode, policy]
const SCHEDULERS := [
	["Global EDF", SimConst.MODE_GLOBAL, SimConst.POLICY_EDF],
	["Global RM", SimConst.MODE_GLOBAL, SimConst.POLICY_RM],
	["Global LLF", SimConst.MODE_GLOBAL, SimConst.POLICY_LLF],
	["Global Tuned", SimConst.MODE_GLOBAL, SimConst.POLICY_TUNED],
	["Partitioned EDF", SimConst.MODE_PARTITIONED, SimConst.POLICY_EDF],
]
## Schedulers with a sufficient test (the others only have U <= m).
const ANALYZED := ["Global EDF", "Global RM", "Partitioned EDF"]

var _weights := PackedInt32Array()
var _validate := false
var _validation_failures := 0

func _initialize() -> void:
	var args := TU.parse_args()
	var cores := TU.int_list_arg(args, "cores", [2, 4])
	var per_point := TU.int_arg(args, "sets", 100)
	var u_from := TU.int_arg(args, "from", 300)
	var u_to := TU.int_arg(args, "to", 1000)
	var u_step := maxi(TU.int_arg(args, "step", 50), 1)
	var kappas := TU.int_list_arg(args, "kappas", [0, 1, 2, 3])
	var extras := TU.int_list_arg(args, "extras", [0, 250, 500, 1000])
	var only := TU.str_arg(args, "only", "schedulability,overhead,sporadic").split(",", false)
	var master := TU.int_arg(args, "seed", 7)
	var out_dir := TU.str_arg(args, "out", "res://results")
	_validate = args.has("validate")
	var do_sched := only.has("schedulability")
	var do_over := only.has("overhead")
	var do_spor := only.has("sporadic")
	var start_ms := Time.get_ticks_msec()
	if not TU.ensure_dir(out_dir):
		quit(1)
		return
	_weights = TunedWeights.read_weights()
	if not FileAccess.file_exists(TunedWeights.PATH):
		print("note: %s not found, so Global Tuned uses EDF's weights (run tools/train_tuned.gd first)" % TunedWeights.PATH)
	print("Global Tuned weights: %s" % TunedWeights.describe(_weights))

	var u_points: Array[int] = []
	var u := u_from
	while u <= u_to:
		u_points.append(u)
		u += u_step

	var sched_rows: Array = []
	var over_rows: Array = []
	var spor_rows: Array = []
	var point_info: Array = []
	for m: int in cores:
		for up: int in u_points:
			# Counters for this point (lookup only; rows are written in fixed order).
			var analysis_ok := {}
			var sim_ok := {}
			var fits := {} # "label|kappa" -> count
			var switches := {} # label -> total context switches
			var ran := {} # label -> periodic runs that started
			var spor := {} # "label|extra" -> [misses, resolved, miss_free, ran]
			var generated := 0
			var failed := 0
			var u_actual_sum := 0.0
			for k in per_point:
				var key := m * 10_000_000 + up * 1000 + k
				var g := TaskSetGenerator.generate_full(2 * m + 1, m, up * m, master, key)
				if not g.ok():
					failed += 1
					continue
				generated += 1
				u_actual_sum += g.u_actual / float(m)
				var ts := g.task_set
				var periodic := {} # label -> [misses, resolved, ran]
				if do_sched or do_over or (do_spor and extras.has(0)):
					var trace := TraceGenerator.generate(ts)
					for s: Array in SCHEDULERS:
						var label: String = s[0]
						if do_sched and ANALYZED.has(label):
							if Analysis.analyze(ts, s[1], s[2]).verdict() == Analysis.VERDICT_SCHEDULABLE:
								analysis_ok[label] = analysis_ok.get(label, 0) + 1
						var ev := _run(ts, trace, s[1], s[2])
						if ev == null:
							periodic[label] = [0, 0, false]
							continue
						var met := Metrics.compute(ev, ts, trace, trace.horizon)
						periodic[label] = [met.misses, met.resolved, true]
						ran[label] = ran.get(label, 0) + 1
						switches[label] = switches.get(label, 0) + met.context_switches
						if met.misses == 0:
							sim_ok[label] = sim_ok.get(label, 0) + 1
						for kappa: int in kappas:
							if met.misses == 0 and _fits(met, kappa):
								var fk := "%s|%d" % [label, kappa]
								fits[fk] = fits.get(fk, 0) + 1
				if do_spor:
					for extra: int in extras:
						var sts := ts if extra == 0 else TaskSetGenerator.to_sporadic(ts, extra)
						if sts == null:
							continue
						var strace := TraceGenerator.generate(sts)
						for s: Array in SCHEDULERS:
							var label: String = s[0]
							var res: Array
							if extra == 0 and periodic.has(label):
								res = periodic[label] # extra 0 = the periodic trace
							else:
								var ev := _run(sts, strace, s[1], s[2])
								res = [0, 0, false] if ev == null else [_count_misses(ev), _resolved(strace), true]
							var sk := "%s|%d" % [label, extra]
							var acc: Array = spor.get(sk, [0, 0, 0, 0])
							if res[2]:
								acc[0] += res[0]
								acc[1] += res[1]
								acc[2] += 1 if res[0] == 0 else 0
								acc[3] += 1
							spor[sk] = acc

			# Rows for this point.
			var un := float(up) / 1000.0
			for s: Array in SCHEDULERS:
				var label: String = s[0]
				if do_sched:
					if ANALYZED.has(label):
						var a: int = analysis_ok.get(label, 0)
						sched_rows.append([m, un, label, "analysis", a, generated, _ratio(a, generated)])
					var sm: int = sim_ok.get(label, 0)
					sched_rows.append([m, un, label, "simulation", sm, generated, _ratio(sm, generated)])
				if do_over:
					var runs: int = ran.get(label, 0)
					var mean_sw := float(switches.get(label, 0)) / float(runs * m) if runs > 0 else 0.0
					for kappa: int in kappas:
						var fv: int = fits.get("%s|%d" % [label, kappa], 0)
						over_rows.append([m, un, label, kappa, fv, generated, _ratio(fv, generated), mean_sw])
				if do_spor:
					for extra: int in extras:
						var acc: Array = spor.get("%s|%d" % [label, extra], [0, 0, 0, 0])
						spor_rows.append([m, un, label, extra, acc[0], acc[1], _ratio(acc[0], acc[1]),
								acc[2], acc[3], generated])
			point_info.append({"cores": m, "u_norm": un, "generated": generated, "failed": failed,
					"mean_u_actual_over_m": u_actual_sum / float(generated) if generated > 0 else 0.0})
			print("[%s] m=%d U/m=%.2f: %d sets (%d failed draws)" % [TU.elapsed_text(start_ms), m, un, generated, failed])

	if do_sched:
		TU.write_csv(out_dir.path_join("schedulability.csv"),
				["cores", "u_norm", "scheduler", "source", "schedulable", "sets", "ratio"], sched_rows)
	if do_over:
		TU.write_csv(out_dir.path_join("overhead.csv"),
				["cores", "u_norm", "scheduler", "kappa", "fits", "sets", "ratio", "mean_switches_per_core"], over_rows)
	if do_spor:
		TU.write_csv(out_dir.path_join("sporadic.csv"),
				["cores", "u_norm", "scheduler", "extra_permille", "misses", "resolved", "miss_ratio",
				"miss_free_sets", "ran_sets", "sets"], spor_rows)
	TU.write_json(out_dir.path_join("experiment_info.json"), {
		"note": "Written by tools/run_experiments.gd.",
		"cores": cores, "sets_per_point": per_point, "u_over_m_permille": u_points,
		"kappas": kappas, "extras_permille": extras, "experiments": Array(only), "seed": master,
		"periods": TaskSetGenerator.PERIODS, "tasks_per_set": "2m + 1",
		"tuned_weights": Array(_weights), "tuned_formula": TunedWeights.describe(_weights),
		"validated": _validate, "validation_failures": _validation_failures,
		"points": point_info,
		"spec_version": SimConst.SPEC_VERSION,
		"godot_version": Engine.get_version_info()["string"],
		"generated_utc": Time.get_datetime_string_from_system(true),
		"elapsed": TU.elapsed_text(start_ms),
	})
	if _validate:
		print("validation failures: %d" % _validation_failures)
	print("done in %s" % TU.elapsed_text(start_ms))
	quit(1 if _validation_failures > 0 else 0)

## Runs one scheduler on the shared trace. Returns its log, or null if it
## could not start (a set that cannot be partitioned).
func _run(ts: TaskSet, trace: Trace, mode: int, policy: int) -> EventLog:
	var w := _weights if policy == SimConst.POLICY_TUNED else PackedInt32Array()
	if mode == SimConst.MODE_GLOBAL:
		var g := GlobalEngine.create(ts, policy, trace, w)
		if not g.ok():
			return null
		g.run_to_end()
		if _validate:
			_check(GlobalValidator.validate(ts, trace, g.event_log, policy, w), ts, policy)
		return g.event_log
	var p := PartitionedRunner.create(ts, policy, trace)
	if not p.ok():
		return null
	p.run_to_end()
	if _validate:
		_check(PartitionValidator.validate(ts, trace, p.event_log, policy), ts, policy)
	return p.event_log

func _check(rep: TraceValidator.Report, ts: TaskSet, policy: int) -> void:
	if rep.ok():
		return
	_validation_failures += 1
	if _validation_failures <= 5:
		printerr("validator: %s %s: %s" % [ts.name, SimConst.policy_name(policy), rep.errors[0]])

## On every core: busy + context switches x kappa <= elapsed (exact ints).
static func _fits(met: Metrics, kappa: int) -> bool:
	for c in met.core_busy.size():
		if met.core_busy[c] + met.core_context_switches[c] * kappa > met.elapsed:
			return false
	return true

static func _count_misses(ev: EventLog) -> int:
	var n := 0
	for i in ev.size():
		if ev.at(i, EventLog.F_TYPE) == SimConst.EV_MISS:
			n += 1
	return n

## Jobs whose deadline is at or before the horizon (the miss-ratio denominator).
static func _resolved(trace: Trace) -> int:
	var n := 0
	for i in trace.size():
		if trace.at(i, Trace.F_DEADLINE) <= trace.horizon:
			n += 1
	return n

static func _ratio(a: int, b: int) -> float:
	return float(a) / float(b) if b > 0 else 0.0
