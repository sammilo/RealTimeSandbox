extends "res://tests/test_case.gd"
## Properties checked on many seeded random task sets.
##
## Every run is checked by the independent TraceValidator, and analytic
## results from scheduling theory are used as oracles where they apply.

const U := preload("res://tests/test_util.gd")
const RANDOM_SETS := 30

## Conducts checks on every policy, both miss policies, random sporadic arrivals,
## random execution times, constrained deadlines and phases. Metrics must
## agree with the validator's independently computed counts.
func test_validator_accepts_every_policy_on_random_sets() -> void:
	var runs := 0
	for k in RANDOM_SETS:
		for miss_policy: String in ["continue", "abort"]:
			var ts := U.random_task_set(1000 + k, {"max_tasks": 5, "c_max_permille": 600,
					"constrained": true, "sporadic": true, "random_exec": true, "phases": true,
					"miss_policy": miss_policy, "sticky_ties": k % 2 == 0})
			if ts == null:
				check(false, "random set %d failed to build" % k)
				continue
			var tr := TraceGenerator.generate(ts) # one trace, replayed by every policy
			for policy: int in SchedulerFactory.all_policies():
				var engine := U.run(ts, policy, tr)
				var rep := U.validate(engine)
				var tag := "set %d, %s, %s" % [k, miss_policy, SimConst.policy_name(policy)]
				check(rep.ok(), "%s: %s" % [tag, rep.error_text()])
				var m := U.metrics_of(engine)
				check_eq(m.busy_ticks, rep.stats["busy"], "%s busy" % tag)
				check_eq(m.idle_ticks, rep.stats["idle"], "%s idle" % tag)
				check_eq(m.dispatches, rep.stats["dispatches"], "%s dispatches" % tag)
				check_eq(m.context_switches, rep.stats["context_switches"], "%s context switches" % tag)
				check_eq(m.preemptions, rep.stats["preemptions"], "%s preemptions" % tag)
				check_eq(m.misses, rep.stats["misses"], "%s misses" % tag)
				check_eq(m.aborts, rep.stats["aborts"], "%s aborts" % tag)
				check_eq(m.completed, rep.stats["completed"], "%s completed" % tag)
				check_eq(m.busy_ticks + m.idle_ticks, ts.config.horizon, "%s time accounting" % tag)
				check(m.context_switches >= m.preemptions, "%s: context switches >= preemptions" % tag)
				runs += 1
	check(runs == RANDOM_SETS * 2 * 4, "all %d runs executed (got %d)" % [RANDOM_SETS * 8, runs])

## The validator must reject a log that breaks the rules. Here an RM log is
## checked as if it were EDF, and an EDF log with a MISS record removed.
func test_validator_detects_violations() -> void:
	var ts := U.load_set(U.G1_PATH)
	var rm := U.run(ts, SimConst.POLICY_RM)
	var as_edf := TraceValidator.validate(ts, rm.trace, rm.event_log, SimConst.POLICY_EDF)
	check(not as_edf.ok(), "RM schedule rejected as EDF")
	check_contains(as_edf.errors, "V8", "policy violation reported")

	var tampered := EventLog.new()
	for i in rm.event_log.size():
		if rm.event_log.at(i, EventLog.F_TYPE) != SimConst.EV_MISS:
			tampered.add(rm.event_log.at(i, 0), rm.event_log.at(i, 1), rm.event_log.at(i, 2),
					rm.event_log.at(i, 3), rm.event_log.at(i, 4))
	var no_miss := TraceValidator.validate(ts, rm.trace, tampered, SimConst.POLICY_RM)
	check(not no_miss.ok(), "log without its MISS rejected")

## The log depends only on the inputs, never on how the run is stepped. 
## One engine runs straight through; another advances in irregular chunks 
## with live metric reads in between (as a UI would). Hashes must match.
func test_log_independent_of_stepping_pattern() -> void:
	for k in 10:
		var ts := U.random_task_set(2000 + k, {"sporadic": true, "random_exec": true, "constrained": true})
		for policy: int in SchedulerFactory.all_policies():
			var straight := U.run(ts, policy)
			var chunked := SimEngine.create(ts, policy)
			var chunks := RandStream.new(k) # chunk sizes only; unrelated to the trace
			while not chunked.finished:
				var n := chunks.range_int(1, 7)
				chunked.run_until(chunked.now + n)
				var live := Metrics.compute(chunked.event_log, ts, chunked.trace, chunked.now)
				check_eq(live.busy_ticks + live.idle_ticks, mini(chunked.now, ts.config.horizon),
						"live accounting at tick %d" % chunked.now)
			var again := U.run(ts, policy)
			var tag := "set %d %s" % [k, SimConst.policy_name(policy)]
			check_eq(chunked.event_log.hash_hex(), straight.event_log.hash_hex(), "%s chunked == straight" % tag)
			check_eq(again.event_log.hash_hex(), straight.event_log.hash_hex(), "%s replay == straight" % tag)

## EDF is optimal on one core: periodic, D = T, U <= 1  =>  no deadline misses.
func test_edf_meets_all_deadlines_when_u_le_1() -> void:
	var applicable := 0
	for k in 60:
		var ts := U.random_task_set(3000 + k, {"c_max_permille": 450})
		if U.compare_u_to_one(ts) > 0:
			continue
		applicable += 1
		var m := U.metrics_of(U.run(ts, SimConst.POLICY_EDF))
		check_eq(m.misses, 0, "set %d (U = %.3f) under EDF" % [k, ts.utilization()])
	check(applicable >= 10, "at least 10 sets with U <= 1 (got %d)" % applicable)

## Liu & Layland: periodic, D = T, U <= n(2^(1/n) - 1)  =>  RM meets all deadlines.
## The bound is only a float for display, so sets within 1e-9 of it are skipped
## rather than used as a knife-edge oracle.
func test_rm_meets_all_deadlines_under_liu_layland_bound() -> void:
	var applicable := 0
	for k in 60:
		var ts := U.random_task_set(4000 + k, {"c_max_permille": 300})
		var n := ts.tasks.size()
		var bound := n * (pow(2.0, 1.0 / n) - 1.0)
		if ts.utilization() > bound - 1e-9:
			continue
		applicable += 1
		var m := U.metrics_of(U.run(ts, SimConst.POLICY_RM))
		check_eq(m.misses, 0, "set %d (U = %.3f <= %.3f) under RM" % [k, ts.utilization(), bound])
	check(applicable >= 10, "at least 10 sets under the bound (got %d)" % applicable)

## Overload: periodic, synchronous, D = T, U > 1 => more work is released in
## [0, Hp) than fits, and all of it is due by Hp, so EVERY policy misses.
func test_every_policy_misses_under_overload() -> void:
	var applicable := 0
	for k in 60:
		var ts := U.random_task_set(5000 + k, {"c_max_permille": 900})
		if U.compare_u_to_one(ts) != 1:
			continue
		applicable += 1
		for policy: int in SchedulerFactory.all_policies():
			var m := U.metrics_of(U.run(ts, policy))
			check(m.misses > 0, "set %d (U = %.3f) under %s has no miss" % [k, ts.utilization(), SimConst.policy_name(policy)])
	check(applicable >= 5, "at least 5 overloaded sets (got %d)" % applicable)

## Harmonic periods: RM is schedulable up to U = 1, where Liu & Layland is
## pessimistic. harmonic_full.json has U = 1 exactly, so the CPU never idles.
func test_harmonic_set_at_full_utilization() -> void:
	var ts := U.load_set(U.HARMONIC_PATH)
	check_eq(U.compare_u_to_one(ts), 0, "U == 1 exactly")
	for policy: int in [SimConst.POLICY_RM, SimConst.POLICY_EDF, SimConst.POLICY_LLF]:
		var m := U.metrics_of(U.run(ts, policy))
		check_eq(m.misses, 0, "%s misses" % SimConst.policy_name(policy))
		check_eq(m.idle_ticks, 0, "%s idle ticks" % SimConst.policy_name(policy))
