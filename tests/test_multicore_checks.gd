extends "res://tests/test_case.gd"
## Tests Multi-core Metrics and the global validator (GlobalValidator).

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

## Two cores, global EDF, H = 12. J1,1 starts on core 0 at t = 3, is preempted
## there at t = 4 by J2,2 (d = 8 < 10), and resumes at t = 5 on core 1, the
## first core to free up: one migration.
const MIGRATION_TASKS := [
	{"id": 1, "type": "periodic", "C": 5, "T": 10},
	{"id": 2, "type": "periodic", "C": 3, "T": 4},
	{"id": 3, "type": "periodic", "C": 5, "T": 6},
]

func _make_set(tasks: Array, cores: int, horizon: int, extra: Dictionary = {}) -> TaskSet:
	var cfg := {"horizon": horizon, "cores": cores}
	cfg.merge(extra)
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": cfg, "tasks": tasks.duplicate(true)})
	if not res.ok():
		push_error(res.error_text())
		return null
	return res.task_set

func _run_global(ts: TaskSet, policy: int) -> GlobalEngine:
	var e := GlobalEngine.create(ts, policy)
	if e.ok():
		e.run_to_end()
	return e

func _metrics(e: GlobalEngine) -> Metrics:
	return Metrics.compute(e.event_log, e.task_set, e.trace, e.now)

func _dhall(extra: Dictionary = {}) -> TaskSet:
	var overrides := {"horizon": 22}
	overrides.merge(extra)
	return U.with_overrides(U.load_set(DHALL_PATH), overrides)

## Metrics on golden multi-core runs
func test_metrics_dhall_global_edf() -> void:
	var e := _run_global(_dhall(), SimConst.POLICY_EDF)
	var m := _metrics(e)
	check_eq(m.cores, 2, "cores")
	check_eq(Array(m.core_busy), [16, 14], "busy per core")
	check_eq(Array(m.core_idle), [6, 8], "idle per core")
	check_eq(Array(m.core_context_switches), [2, 1], "context switches per core")
	check_eq([m.busy_ticks, m.idle_ticks], [30, 14], "totals")
	check_eq(m.busy_ticks + m.idle_ticks, 2 * 22, "busy + idle = m * H")
	check_eq([m.context_switches, m.preemptions, m.migrations, m.dispatches], [3, 0, 0, 7], "switching")
	check_eq([m.misses, m.completed], [1, 7], "jobs")
	check(absf(m.u_observed - 30.0 / 44.0) < 1e-12, "observed U = 30 / (2 * 22)")
	check(absf(m.u_static_per_core - m.u_static / 2.0) < 1e-12, "static U per core")

func test_metrics_dhall_global_rm() -> void:
	var m := _metrics(_run_global(_dhall(), SimConst.POLICY_RM))
	check_eq(Array(m.core_busy), [16, 14], "busy per core")
	check_eq(Array(m.core_context_switches), [3, 2], "context switches per core")
	check_eq([m.context_switches, m.preemptions, m.migrations, m.dispatches], [5, 2, 0, 9], "switching")
	check_eq([m.misses, m.completed], [2, 7], "jobs")

func test_metrics_migration_case() -> void:
	var e := _run_global(_make_set(MIGRATION_TASKS, 2, 12), SimConst.POLICY_EDF)
	check_eq(e.event_log.hash_hex(), "263fc474b67deab0434f7925816f44fc95ba66380b7ec5d0dc19a6c95f4f073c",
			"log hash (independent Python model)")
	var m := _metrics(e)
	check_eq(Array(m.core_busy), [12, 12], "busy per core")
	check_eq(Array(m.core_context_switches), [3, 2], "context switches per core")
	check_eq([m.preemptions, m.migrations], [1, 1], "one preemption, one migration")
	var rep := GlobalValidator.validate(e.task_set, e.trace, e.event_log, SimConst.POLICY_EDF)
	check(rep.ok(), "validator: %s" % rep.error_text())
	check_eq(rep.stats["migrations"], 1, "validator counts the migration")

## Overhead with m cores: the fit test is per core.
## Dhall, global EDF, kappa = 1: core 0 needs 16 + 2 = 18 <= 22, core 1 needs
## 14 + 1 = 15 <= 22, so it fits. The migration case does not: core 0 needs
## 12 + 3 = 15 > 12.
func test_overhead_per_core() -> void:
	var fits := _metrics(_run_global(_dhall({"ctx_switch_cost": 1}), SimConst.POLICY_EDF))
	check(fits.fits_with_overhead, "Dhall fits with kappa = 1")
	check_eq(fits.switch_overhead_ticks, 3, "overhead ticks")
	check(absf(fits.u_effective - 33.0 / 44.0) < 1e-12, "effective U = (30 + 3) / 44")
	check_eq(fits.overhead_note(), "", "no note")

	var tight := _metrics(_run_global(_make_set(MIGRATION_TASKS, 2, 12, {"ctx_switch_cost": 1}),
			SimConst.POLICY_EDF))
	check(not tight.fits_with_overhead, "migration case does not fit")
	check_eq(tight.overhead_misfit_core, 0, "core 0 is the first that does not fit")
	check(tight.overhead_note().contains("core 0 needs 15 ticks of CPU time (12 busy + 3 overhead) in 12 ticks"),
			"note: %s" % tight.overhead_note())

## Live metrics on a stepping global run: every core is accounted for.
func test_live_metrics_multi_core() -> void:
	var e := GlobalEngine.create(_dhall(), SimConst.POLICY_RM)
	while not e.finished:
		e.step()
		var m := _metrics(e)
		check_eq(m.busy_ticks + m.idle_ticks, 2 * mini(e.now, 22), "accounting at tick %d" % e.now)

## Metrics on a partitioned run's merged log (with the full task set) must
## agree with the runner's per-core totals.
func test_metrics_on_partitioned_log() -> void:
	var sets: Array[TaskSet] = [_dhall()]
	for k in 12:
		sets.append(U.with_overrides(U.random_task_set(11000 + k, {"sporadic": true, "random_exec": true,
				"constrained": true, "max_tasks": 6}), {"cores": 2 + k % 3}))
	var ran := 0
	for ts: TaskSet in sets:
		var r := PartitionedRunner.create(ts, SimConst.POLICY_EDF)
		if not r.ok():
			continue
		r.run_to_end()
		ran += 1
		var m := Metrics.compute(r.event_log, ts, r.trace, r.now)
		var t := r.totals()
		for key: String in ["busy_ticks", "idle_ticks", "dispatches", "context_switches", "preemptions",
				"migrations", "misses", "completed", "released", "resolved", "pending_at_horizon"]:
			check_eq(m.get(key), t[key], "%s: %s" % [ts.name, key])
	check(ran >= 3, "at least 3 partitionable sets (got %d)" % ran)

# GlobalValidator checks
func test_validator_accepts_golden_runs() -> void:
	for policy: int in [SimConst.POLICY_EDF, SimConst.POLICY_RM, SimConst.POLICY_LLF, SimConst.POLICY_TUNED]:
		var e := _run_global(_dhall(), policy)
		var rep := GlobalValidator.validate(e.task_set, e.trace, e.event_log, policy)
		check(rep.ok(), "%s: %s" % [SimConst.policy_name(policy), rep.error_text()])

## With one core the global validtor accepts the single-core engine's logs
## and counts the same as TraceValidator.
func test_validator_one_core_matches_single_core() -> void:
	for k in 10:
		var ts := U.random_task_set(12000 + k, {"sporadic": true, "random_exec": true,
				"constrained": true, "miss_policy": "abort" if k % 2 == 1 else "continue",
				"sticky_ties": k % 3 != 0, "c_max_permille": 700})
		for policy: int in [SimConst.POLICY_EDF, SimConst.POLICY_RM, SimConst.POLICY_LLF]:
			var single := U.run(ts, policy)
			var g := GlobalValidator.validate(ts, single.trace, single.event_log, policy)
			var s := TraceValidator.validate(ts, single.trace, single.event_log, policy)
			var tag := "set %d %s" % [k, SimConst.policy_name(policy)]
			check(g.ok(), "%s: %s" % [tag, g.error_text()])
			for key: String in s.stats.keys():
				check_eq(g.stats[key], s.stats[key], "%s: %s" % [tag, key])

## Random 2- to 4-core global runs: the validator accepts every run, and
## Metrics agrees with the validator's independent counts.
func test_random_global_runs_validate() -> void:
	for k in 24:
		var m := 2 + k % 3
		var ts := U.with_overrides(U.random_task_set(13000 + k, {"max_tasks": 8, "constrained": true,
				"sporadic": true, "random_exec": true, "phases": true, "c_max_permille": 800,
				"miss_policy": "abort" if k % 2 == 1 else "continue", "sticky_ties": k % 3 != 0}),
				{"cores": m})
		for policy: int in [SimConst.POLICY_EDF, SimConst.POLICY_RM, SimConst.POLICY_LLF]:
			var e := _run_global(ts, policy)
			var tag := "set %d m=%d %s" % [k, m, SimConst.policy_name(policy)]
			var rep := GlobalValidator.validate(ts, e.trace, e.event_log, policy)
			check(rep.ok(), "%s: %s" % [tag, rep.error_text()])
			var met := _metrics(e)
			check_eq(met.busy_ticks, rep.stats["busy"], "%s busy" % tag)
			check_eq(met.idle_ticks, rep.stats["idle"], "%s idle" % tag)
			check_eq(met.dispatches, rep.stats["dispatches"], "%s dispatches" % tag)
			check_eq(met.context_switches, rep.stats["context_switches"], "%s context switches" % tag)
			check_eq(met.preemptions, rep.stats["preemptions"], "%s preemptions" % tag)
			check_eq(met.migrations, rep.stats["migrations"], "%s migrations" % tag)
			check_eq(met.misses, rep.stats["misses"], "%s misses" % tag)
			check_eq(met.aborts, rep.stats["aborts"], "%s aborts" % tag)
			check_eq(met.completed, rep.stats["completed"], "%s completed" % tag)
			check_eq(met.busy_ticks + met.idle_ticks, m * ts.config.horizon, "%s busy + idle = m * H" % tag)
			check(met.migrations <= met.preemptions, "%s migrations <= preemptions" % tag)
			var sum_busy := 0
			for c in met.core_busy.size():
				sum_busy += met.core_busy[c]
			check_eq(sum_busy, met.busy_ticks, "%s per-core busy sums to total" % tag)

## A global RM log checked as global EDF: at t = 10 EDF must keep J3,1
## (d = 11) running, RM ran the two light jobs instead.
func test_validator_detects_wrong_policy() -> void:
	var e := _run_global(_dhall(), SimConst.POLICY_RM)
	var rep := GlobalValidator.validate(e.task_set, e.trace, e.event_log, SimConst.POLICY_EDF)
	check(not rep.ok(), "RM log rejected as EDF")
	check_contains(rep.errors, "CHECK 8: tick 10", "policy violation at tick 10")

## Swapping cores 0 and 1 everywhere gives a log that is consistent on its own
## but breaks the assignment rule: at t = 0, J1,1 must take the lowest free core.
func test_validator_detects_wrong_core_assignment() -> void:
	var e := _run_global(_dhall(), SimConst.POLICY_EDF)
	var swapped := _rebuild(e.event_log, func(rec: PackedInt32Array) -> PackedInt32Array:
		var ty := rec[EventLog.F_TYPE]
		if ty == SimConst.EV_DISPATCH or ty == SimConst.EV_PREEMPT or ty == SimConst.EV_COMPLETE \
				or ty == SimConst.EV_IDLE_BEGIN:
			rec[EventLog.F_CORE] = 1 - rec[EventLog.F_CORE]
		return rec)
	var rep := GlobalValidator.validate(e.task_set, e.trace, swapped, SimConst.POLICY_EDF)
	check(not rep.ok(), "swapped cores rejected")
	check_contains(rep.errors, "CHECK 11: tick 0: core 0 should run J1,1", "assignment error")

func test_validator_detects_missing_miss() -> void:
	var e := _run_global(_dhall(), SimConst.POLICY_EDF)
	var no_miss := _rebuild(e.event_log, func(rec: PackedInt32Array) -> PackedInt32Array:
		return PackedInt32Array() if rec[EventLog.F_TYPE] == SimConst.EV_MISS else rec)
	var rep := GlobalValidator.validate(e.task_set, e.trace, no_miss, SimConst.POLICY_EDF)
	check(not rep.ok(), "log without its MISS rejected")
	check_contains(rep.errors, "CHECK 4/CHECK 7/CHECK 9", "log comparison error")

## Copies a log through `change` (return an empty array to drop a record), then
## re-sorts it into canonical order.
func _rebuild(ev: EventLog, change: Callable) -> EventLog:
	var recs: Array[PackedInt32Array] = []
	for i in ev.size():
		var rec := PackedInt32Array([ev.at(i, 0), ev.at(i, 1), ev.at(i, 2), ev.at(i, 3), ev.at(i, 4), ev.at(i, 5)])
		var out: PackedInt32Array = change.call(rec)
		if out.size() == EventLog.WIDTH:
			recs.append(out)
	recs.sort_custom(func(a: PackedInt32Array, b: PackedInt32Array) -> bool:
		for f in [0, 1, 2, 3, 5]:
			if a[f] != b[f]:
				return a[f] < b[f]
		return false)
	var outlog := EventLog.new()
	for r: PackedInt32Array in recs:
		outlog.add(r[0], r[1], r[2], r[3], r[4], r[5])
	return outlog
