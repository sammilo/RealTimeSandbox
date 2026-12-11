extends "res://tests/test_case.gd"
## Global multi-core engine (global EDF, RM, LLF, Tuned): selection, core
## assignment, golden runs, equivalence with the single-core engine.

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

func _job(task: int, k: int, d: int, t: int, core: int = -1) -> Job:
	var j := Job.new(task, k, 0, d, 1, t, 0)
	j.in_ready = true
	j.core = core
	return j

func _ready_set(jobs: Array) -> Array[Job]:
	var out: Array[Job] = []
	for j: Job in jobs:
		out.append(j)
	return out

func _run(ts: TaskSet, policy: int) -> GlobalEngine:
	var e := GlobalEngine.create(ts, policy)
	if e.ok():
		e.run_to_end()
	return e

func _segments(ev_log: EventLog) -> Array:
	var out: Array = []
	for seg: PackedInt32Array in ev_log.segments():
		out.append(Array(seg))
	return out

## select_m picks the m most urgent jobs, most urgent first.
func test_select_m_order_and_count() -> void:
	var a := _job(1, 1, 30, 30)
	var b := _job(2, 1, 10, 10)
	var c := _job(3, 1, 20, 20)
	var edf := SchedulerFactory.create(SimConst.POLICY_EDF, true)
	check_eq(edf.select_m(_ready_set([a, b, c]), 0, 2), _ready_set([b, c]), "two earliest deadlines")
	check_eq(edf.select_m(_ready_set([a, b, c]), 0, 5), _ready_set([b, c, a]), "fewer ready than cores")
	check_eq(edf.select_m(_ready_set([]), 0, 2), _ready_set([]), "nothing ready")

## Tie at the selection boundary: a job running on any core wins it (sticky,
## EDF only); without sticky, or under RM, the lower task id wins.
func test_select_m_sticky_boundary() -> void:
	var first := _job(1, 1, 10, 10)
	var tied_waiting := _job(2, 1, 20, 20)
	var tied_running := _job(3, 1, 20, 20, 1)
	var ready := _ready_set([first, tied_waiting, tied_running])
	var sticky := SchedulerFactory.create(SimConst.POLICY_EDF, true)
	var plain := SchedulerFactory.create(SimConst.POLICY_EDF, false)
	check_eq(sticky.select_m(ready, 0, 2), _ready_set([first, tied_running]), "running job wins the tie")
	check_eq(plain.select_m(ready, 0, 2), _ready_set([first, tied_waiting]), "non-sticky: lower task id")
	var rm := SchedulerFactory.create(SimConst.POLICY_RM, true)
	check_eq(rm.select_m(ready, 0, 2), _ready_set([first, tied_waiting]), "RM ignores sticky")

func test_policy_restriction() -> void:
	var ts := U.load_set(DHALL_PATH)
	var e := GlobalEngine.create(ts, SimConst.POLICY_FIFO)
	check(not e.ok(), "FIFO rejected")
	check(e.error.contains("EDF, RM, LLF and Tuned only"), "error message: %s" % e.error)
	check(not e.step(), "step() does nothing")
	for policy: int in [SimConst.POLICY_LLF, SimConst.POLICY_TUNED]:
		check(GlobalEngine.create(ts, policy).ok(), "%s accepted" % SimConst.policy_name(policy))
	var bad := GlobalEngine.create(ts, SimConst.POLICY_TUNED, null, PackedInt32Array([11, 0, 0, 0]))
	check(not bad.ok() and bad.error.contains("tuned weights"), "out-of-range weights rejected: %s" % bad.error)

## With one core, the global engine must reproduce the single-core engine's log
## exactly, for EDF, RM and LLF, sticky on/off and both miss policies.
func test_one_core_equals_single_core() -> void:
	var sets: Array[TaskSet] = [U.load_set(U.G1_PATH), U.load_set(U.HARMONIC_PATH), U.load_set(U.SPORADIC_PATH)]
	for k in 12:
		sets.append(U.random_task_set(9000 + k, {"constrained": true, "sporadic": true,
				"random_exec": true, "phases": true, "c_max_permille": 700}))
	for ts0: TaskSet in sets:
		for policy: int in [SimConst.POLICY_EDF, SimConst.POLICY_RM, SimConst.POLICY_LLF]:
			for sticky: bool in [true, false]:
				for miss: String in ["continue", "abort"]:
					var ts := U.with_overrides(ts0, {"sticky_ties": sticky, "miss_policy": miss})
					var tag := "%s %s sticky=%s %s" % [ts0.name, SimConst.policy_name(policy), sticky, miss]
					var g := _run(ts, policy)
					check(g.ok(), "%s: %s" % [tag, g.error])
					var single := U.run(ts, policy)
					check_eq(g.event_log.hash_hex(), single.event_log.hash_hex(), "%s: same log" % tag)

## Golden: Dhall set on 2 cores under global EDF, H = 22.
## t=0: J1,1 and J2,1 (d = 10) take both cores; J3,1 (C = 10, d = 11) waits.
## t=2: J3,1 starts on core 0 and needs 10 ticks -> finishes at 12 > 11: MISS.
## Total utilization is only 1.31 of 2 cores: Dhall's effect.
func test_dhall_global_edf_golden() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	var e := _run(ts, SimConst.POLICY_EDF)
	check(e.ok(), e.error)
	check_eq(_segments(e.event_log), [
		[0, 2, 1, 1, 0], [0, 2, 2, 1, 1], [2, 10, 0, 0, 1], [10, 12, 1, 2, 1],
		[2, 12, 3, 1, 0], [12, 14, 2, 2, 0], [14, 20, 0, 0, 0], [20, 22, 1, 3, 0],
		[12, 22, 3, 2, 1],
	], "per-core segments")
	check_eq(U.events_of(e.event_log, [SimConst.EV_MISS]), [[11, SimConst.EV_MISS, 3, 1, 1]], "one miss")
	check_eq(U.events_of(e.event_log, [SimConst.EV_PREEMPT]), [], "no preemptions")
	check_eq(e.event_log.hash_hex(), "d38f0d4ceabb4f1b85088529f9ab7a095a2b533bba43e672528e0debb0ab4469",
			"log hash (independent Python model)")

## Golden: Dhall set under global RM. Task 3 (T = 11) has the lowest priority,
## so the light tasks also preempt it at t = 10 and t = 20; it misses both
## deadlines (11 and 22). J3,1 resumes at t = 12 on its last core (0).
func test_dhall_global_rm_golden() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	var e := _run(ts, SimConst.POLICY_RM)
	check(e.ok(), e.error)
	check_eq(_segments(e.event_log), [
		[0, 2, 1, 1, 0], [0, 2, 2, 1, 1], [2, 10, 3, 1, 0], [2, 10, 0, 0, 1],
		[10, 12, 1, 2, 0], [10, 12, 2, 2, 1], [12, 14, 3, 1, 0], [12, 20, 3, 2, 1],
		[14, 20, 0, 0, 0], [20, 22, 1, 3, 0], [20, 22, 2, 3, 1],
	], "per-core segments")
	check_eq(U.events_of(e.event_log, [SimConst.EV_MISS]),
			[[11, SimConst.EV_MISS, 3, 1, 2], [22, SimConst.EV_MISS, 3, 2, 2]], "two misses")
	check_eq(e.event_log.hash_hex(), "6dcf3a758163ccd4301688a1b4f3bbf73f883af4c3b352541f5dcc2754f15522",
			"log hash (independent Python model)")

## Same trace, three algorithms: partitioning avoids the miss that both global
## policies suffer on the Dhall set.
func test_dhall_global_vs_partitioned() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	var tr := TraceGenerator.generate(ts)
	var g_edf := GlobalEngine.create(ts, SimConst.POLICY_EDF, tr)
	var g_rm := GlobalEngine.create(ts, SimConst.POLICY_RM, tr)
	var part := PartitionedRunner.create(ts, SimConst.POLICY_EDF, tr)
	g_edf.run_to_end()
	g_rm.run_to_end()
	part.run_to_end()
	check_eq(U.events_of(g_edf.event_log, [SimConst.EV_MISS]).size(), 1, "global EDF misses")
	check_eq(U.events_of(g_rm.event_log, [SimConst.EV_MISS]).size(), 2, "global RM misses")
	check_eq(U.events_of(part.event_log, [SimConst.EV_MISS]).size(), 0, "partitioned EDF misses")

## Structural checks on random 2- to 4-core runs (the full multi-core validator
## comes in the next phase): every core is accounted for in every tick, no job
## runs on two cores at once, records are in canonical order, and migrations
## never exceed preemptions.
func test_random_global_runs_are_well_formed() -> void:
	for k in 20:
		var m := 2 + k % 3
		var ts := U.with_overrides(U.random_task_set(9500 + k, {"max_tasks": 8, "constrained": true,
				"sporadic": true, "random_exec": true, "phases": true, "c_max_permille": 800,
				"miss_policy": "abort" if k % 2 == 1 else "continue", "sticky_ties": k % 3 != 0}),
				{"cores": m})
		for policy: int in [SimConst.POLICY_EDF, SimConst.POLICY_RM]:
			var e := _run(ts, policy)
			var tag := "set %d m=%d %s" % [k, m, SimConst.policy_name(policy)]
			check(e.ok(), "%s: %s" % [tag, e.error])
			_check_well_formed(e, tag)

func _check_well_formed(e: GlobalEngine, tag: String) -> void:
	var h := e.horizon
	var m := e.cores
	var ev := e.event_log
	for i in range(1, ev.size()):
		if not TraceValidator._record_less(ev, i - 1, i):
			check(false, "%s: records %d and %d out of order" % [tag, i - 1, i])
			return
	# Occupancy grid from the segments: exactly one segment covers each (core, tick).
	var cover := PackedInt32Array()
	cover.resize(m * h)
	cover.fill(0)
	var job_tick := {} # (task << 32 | job) * H + tick -> core; detects a job on two cores
	for seg: PackedInt32Array in ev.segments():
		var c := seg[EventLog.SEG_CORE]
		for t in range(seg[EventLog.SEG_START], seg[EventLog.SEG_END]):
			cover[c * h + t] += 1
			if seg[EventLog.SEG_TASK] != 0:
				var key := ((seg[EventLog.SEG_TASK] << 32) | seg[EventLog.SEG_JOB]) * h + t
				if job_tick.has(key):
					check(false, "%s: J%d,%d on two cores at tick %d" % [tag, seg[2], seg[3], t])
					return
				job_tick[key] = c
	for i in cover.size():
		if cover[i] != 1:
			check(false, "%s: core %d tick %d covered %d times" % [tag, IntMath.div(i, h), i % h, cover[i]])
			return
	# Migrations: a resumed job (DISPATCH aux > 0) on a different core than last time.
	var last := {}
	var migrations := 0
	var preemptions := 0
	for i in ev.size():
		var ty := ev.at(i, EventLog.F_TYPE)
		var key2 := (ev.at(i, EventLog.F_TASK) << 32) | ev.at(i, EventLog.F_JOB)
		if ty == SimConst.EV_PREEMPT:
			preemptions += 1
		elif ty == SimConst.EV_DISPATCH:
			if ev.at(i, EventLog.F_AUX) > 0 and last.get(key2, -1) != ev.at(i, EventLog.F_CORE):
				migrations += 1
			last[key2] = ev.at(i, EventLog.F_CORE)
	check(migrations <= preemptions, "%s: migrations %d > preemptions %d" % [tag, migrations, preemptions])

## The log does not depend on how the run is stepped.
func test_log_independent_of_stepping_pattern() -> void:
	for k in 6:
		var ts := U.with_overrides(U.random_task_set(9800 + k, {"sporadic": true, "random_exec": true,
				"constrained": true}), {"cores": 2 + k % 3})
		for policy: int in [SimConst.POLICY_EDF, SimConst.POLICY_RM]:
			var straight := _run(ts, policy)
			var chunked := GlobalEngine.create(ts, policy)
			var chunks := RandStream.new(k)
			while not chunked.finished:
				chunked.run_until(chunked.now + chunks.range_int(1, 7))
			check_eq(chunked.event_log.hash_hex(), straight.event_log.hash_hex(),
					"set %d %s: chunked == straight" % [k, SimConst.policy_name(policy)])
