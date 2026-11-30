extends "res://tests/test_case.gd"
## Metric definitions on hand-checkable runs).

const U := preload("res://tests/test_util.gd")

func test_static_utilization_exact_fraction() -> void:
	var m := U.metrics_of(U.run(U.load_set(U.G1_PATH), SimConst.POLICY_EDF))
	check(m.u_static_exact, "exact fraction available")
	check_eq([m.u_static_num, m.u_static_den], [34, 35], "U = 2/5 + 4/7 = 34/35")
	check(absf(m.u_static - 34.0 / 35.0) < 1e-12, "float U")
	var h := U.metrics_of(U.run(U.load_set(U.HARMONIC_PATH), SimConst.POLICY_RM))
	check_eq([h.u_static_num, h.u_static_den], [1, 1], "harmonic set U = 1/1")

## With constant execution times, demand equals static utilization over Hp:
## (7 jobs * 2 + 5 jobs * 4) / 35 = 34/35. Observed U = busy / H = 34/35 too.
func test_observed_and_demand_utilization() -> void:
	var m := U.metrics_of(U.run(U.load_set(U.G1_PATH), SimConst.POLICY_RM))
	check(absf(m.u_demand - 34.0 / 35.0) < 1e-12, "U_demand = 34/35")
	check(absf(m.u_observed - 34.0 / 35.0) < 1e-12, "U_observed = 34/35")
	check(absf(m.idle_ratio() - 1.0 / 35.0) < 1e-12, "idle ratio = 1/35")

## Resolved jobs are those with d <= H: all 12 G1 jobs (the last deadlines are
## exactly 35). RM misses one of them: miss ratio 1/12, all of it in task 2.
func test_miss_ratio_and_resolution() -> void:
	var m := U.metrics_of(U.run(U.load_set(U.G1_PATH), SimConst.POLICY_RM))
	check_eq(m.released, 12, "released")
	check_eq(m.resolved, 12, "resolved")
	check_eq(m.pending_at_horizon, 0, "pending")
	check(absf(m.miss_ratio() - 1.0 / 12.0) < 1e-12, "miss ratio")
	check_eq(m.get_task_stats(1).misses, 0, "task 1 misses")
	check_eq(m.get_task_stats(2).misses, 1, "task 2 misses")
	check(absf(m.get_task_stats(2).miss_ratio() - 0.2) < 1e-12, "task 2 miss ratio 1/5")

## A job whose deadline lies beyond the horizon and that has not finished is
## "pending": excluded from the miss ratio, reported separately.
func test_pending_at_horizon() -> void:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"horizon": 6},
			"tasks": [{"id": 1, "type": "periodic", "C": 3, "T": 5}]})
	var m := U.metrics_of(U.run(res.task_set, SimConst.POLICY_EDF))
	# Job 2 is released at 5 (d = 10), runs one tick, and is unfinished at H = 6.
	check_eq(m.released, 2, "released")
	check_eq(m.resolved, 1, "only job 1 (d = 5) is resolved")
	check_eq(m.pending_at_horizon, 1, "job 2 pending")
	check_eq(m.completed, 1, "completed")
	# Its laxity at its last decision tick t = 5: d - t - (C - x) = 10 - 5 - 3 = 2.
	# Job 1 finishes at 3: d - f - C + e = 5 - 3 - 3 + 3 = 2. Minimum = 2.
	check_eq(m.get_task_stats(1).min_laxity, 2, "min laxity")

## Response times for G1 under EDF (sticky):
## task 1: 2 + 3 + 4 + 2 + 2 + 3 + 4 = 20 over 7 jobs; task 2: 6 + 5 + 6 + 5 + 4 = 26.
func test_response_times_and_laxity_at_release() -> void:
	var m := U.metrics_of(U.run(U.load_set(U.G1_PATH), SimConst.POLICY_EDF))
	var t1 := m.get_task_stats(1)
	var t2 := m.get_task_stats(2)
	check_eq(t1.response_sum, 20, "task 1 response sum")
	check_eq(t2.response_sum, 26, "task 2 response sum")
	check(absf(t1.mean_response() - 20.0 / 7.0) < 1e-12, "task 1 mean response")
	check_eq(t1.laxity_at_release, 3, "task 1 D - C")
	check_eq(t2.laxity_at_release, 3, "task 2 D - C")

## Live metrics on an unfinished run: time accounting holds at every tick,
## and a deadline equal to `now` is not counted as resolved until detection runs.
func test_live_metrics_while_stepping() -> void:
	var ts := U.load_set(U.G1_PATH)
	var engine := SimEngine.create(ts, SimConst.POLICY_RM)
	while not engine.finished:
		engine.step()
		var m := Metrics.compute(engine.event_log, ts, engine.trace, engine.now)
		check_eq(m.busy_ticks + m.idle_ticks, engine.now, "accounting at tick %d" % engine.now)
		if engine.now == 7 and not engine.finished:
			# J2,1 (d = 7) is late, but its MISS is logged at the start of tick 7.
			check_eq(m.misses, 0, "no MISS yet at now = 7")
		if engine.now == 8:
			check_eq(m.misses, 1, "MISS visible at now = 8")

## Overhead accounting with kappa = 0: no overhead, effective U equals observed U.
func test_no_switch_overhead_by_default() -> void:
	var m := U.metrics_of(U.run(U.load_set(U.G1_PATH), SimConst.POLICY_EDF))
	check_eq(m.ctx_switch_cost, 0, "kappa")
	check_eq(m.switch_overhead_ticks, 0, "overhead ticks")
	check(absf(m.u_effective - m.u_observed) < 1e-12, "effective U = observed U")
	check(m.fits_with_overhead, "fits")
	check_eq(m.overhead_note(), "", "no note")
	check_eq(m.overhead_ticks, 0, "simulated overhead stays 0")

## G1 with kappa = 1: overhead = context switches x 1 for each policy.
## EDF: 12 switches -> 12 ticks; effective U = (34 + 12) / 35 = 46/35 > 1.
func test_switch_overhead_g1_kappa_1() -> void:
	var ts := U.with_overrides(U.load_set(U.G1_PATH), {"ctx_switch_cost": 1})
	var expected := {
		SimConst.POLICY_FIFO: 11,
		SimConst.POLICY_RM: 16,
		SimConst.POLICY_EDF: 12,
		SimConst.POLICY_LLF: 15,
	}
	for policy: int in expected.keys():
		var m := U.metrics_of(U.run(ts, policy))
		var pname := SimConst.policy_name(policy)
		check_eq(m.switch_overhead_ticks, expected[policy], "%s overhead ticks" % pname)
		check_eq(m.busy_ticks, 34, "%s busy ticks unchanged" % pname)
		check(not m.fits_with_overhead, "%s does not fit with overhead" % pname)
		check(m.overhead_note().contains("would not have been able to fit"), "%s note" % pname)
	var edf := U.metrics_of(U.run(ts, SimConst.POLICY_EDF))
	check(absf(edf.u_effective - 46.0 / 35.0) < 1e-12, "EDF effective U = 46/35")
	check(absf(edf.overhead_ratio - 12.0 / 35.0) < 1e-12, "EDF overhead ratio = 12/35")
	# LLF thrashing: without sticky ties 21 switches -> 21 ticks of overhead.
	var nonsticky := U.with_overrides(ts, {"sticky_ties": false})
	check_eq(U.metrics_of(U.run(nonsticky, SimConst.POLICY_LLF)).switch_overhead_ticks, 21,
			"LLF non-sticky overhead ticks")

## Two tasks C = 1, T = D = 10, H = 10 under EDF: J1,1 runs [0, 1), J2,1 runs
## [1, 2), then idle. One context switch (idle -> job is free), busy = 2.
## kappa = 3: 2 + 3 = 5 <= 10 fits. kappa = 8: 2 + 8 = 10 fits exactly.
## kappa = 9: 2 + 9 = 11 > 10 does not fit.
func test_switch_overhead_fit_boundary() -> void:
	var base := {"version": 1, "seed": 0, "config": {"horizon": 10}, "tasks": [
		{"id": 1, "type": "periodic", "C": 1, "T": 10},
		{"id": 2, "type": "periodic", "C": 1, "T": 10}]}
	var cases := [[3, true, 0.5, 0.3], [8, true, 1.0, 0.8], [9, false, 1.1, 0.9]]
	for c: Array in cases:
		var d: Dictionary = base.duplicate(true)
		d["config"]["ctx_switch_cost"] = c[0]
		var m := U.metrics_of(U.run(TaskSetIO.parse_dict(d).task_set, SimConst.POLICY_EDF))
		check_eq(m.context_switches, 1, "kappa %d: context switches" % c[0])
		check_eq(m.switch_overhead_ticks, c[0], "kappa %d: overhead ticks" % c[0])
		check_eq(m.fits_with_overhead, c[1], "kappa %d: fits" % c[0])
		check(absf(m.u_effective - c[2]) < 1e-12, "kappa %d: effective U" % c[0])
		check(absf(m.overhead_ratio - c[3]) < 1e-12, "kappa %d: overhead ratio" % c[0])
		check_eq(m.overhead_note().is_empty(), c[1], "kappa %d: note only when it does not fit" % c[0])

## Accounting only: kappa never changes the simulated schedule.
func test_switch_overhead_leaves_schedule_unchanged() -> void:
	var ts := U.load_set(U.G1_PATH)
	var with_kappa := U.with_overrides(ts, {"ctx_switch_cost": 2})
	for policy: int in SchedulerFactory.all_policies():
		var a := U.run(ts, policy)
		var b := U.run(with_kappa, policy)
		check_eq(b.event_log.hash_hex(), a.event_log.hash_hex(),
				"%s log identical with kappa = 2" % SimConst.policy_name(policy))
		check(U.validate(b).ok(), "%s validator accepts kappa = 2" % SimConst.policy_name(policy))
