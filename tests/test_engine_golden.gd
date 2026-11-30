extends "res://tests/test_case.gd"
## Golden schedules and exact tick-boundary semantics.
##
## tests/golden/g1_expected.json holds the expected Gantt segments, idle
## stretches, MISS/ABORT records and summary metrics for every G1 run. Runs
## marked "hand" were derived on paper; runs marked "reference"
## come from an independent Python model only.

const U := preload("res://tests/test_util.gd")

func test_g1_golden_runs() -> void:
	var golden: Dictionary = U.read_json(U.GOLDEN_G1_PATH)
	var base := U.load_set(golden["task_set"])
	check(base != null, "G1 task set loads")
	if base == null:
		return
	for run: Dictionary in golden["runs"]:
		var id: String = run["id"]
		var ts := U.with_overrides(base, run["overrides"]) if not (run["overrides"] as Dictionary).is_empty() else base
		var policy := SimConst.policy_from_name(run["policy"])
		var engine := U.run(ts, policy)

		var rep := U.validate(engine)
		check(rep.ok(), "[%s] validator: %s" % [id, rep.error_text()])

		check_eq(U.job_segments(engine.event_log), U.ints(run["segments"]), "[%s] job segments" % id)
		check_eq(U.idle_segments(engine.event_log), U.ints(run["idle"]), "[%s] idle segments" % id)
		check_eq(U.events_of(engine.event_log, [SimConst.EV_MISS, SimConst.EV_ABORT]),
				U.ints(run["miss_events"]), "[%s] MISS/ABORT records" % id)

		var m := U.metrics_of(engine)
		var want: Dictionary = run["summary"]
		check_eq(m.misses, want["misses"], "[%s] misses" % id)
		check_eq(m.aborts, want["aborts"], "[%s] aborts" % id)
		check_eq(m.max_tardiness, want["max_tardiness"], "[%s] max tardiness" % id)
		check_eq(m.context_switches, want["context_switches"], "[%s] context switches" % id)
		check_eq(m.preemptions, want["preemptions"], "[%s] preemptions" % id)
		check_eq(m.dispatches, want["dispatches"], "[%s] dispatches" % id)
		check_eq(m.busy_ticks, want["busy_ticks"], "[%s] busy ticks" % id)
		check_eq(m.idle_ticks, want["idle_ticks"], "[%s] idle ticks" % id)
		check_eq(m.completed, want["completed"], "[%s] completed jobs" % id)
		for task_key: String in (want["worst_response"] as Dictionary).keys():
			var s := m.get_task_stats(int(task_key))
			check_eq(s.worst_response, want["worst_response"][task_key], "[%s] worst response of task %s" % [id, task_key])
			check_eq(s.min_laxity, want["min_laxity"][task_key], "[%s] min laxity of task %s" % [id, task_key])

## Analytic cross-check: RM response-time analysis gives
## R2 = 4 -> 6 -> 8 -> 8 > D2 = 7, matching the observed worst response of 8.
func test_g1_rm_matches_response_time_analysis() -> void:
	var engine := U.run(U.load_set(U.G1_PATH), SimConst.POLICY_RM)
	var m := U.metrics_of(engine)
	check_eq(m.get_task_stats(1).worst_response, 2, "R1")
	check_eq(m.get_task_stats(2).worst_response, 8, "R2 from RTA")

## With constant execution times every policy replays the identical trace.
func test_g1_runs_share_one_trace() -> void:
	var ts := U.load_set(U.G1_PATH)
	var tr := TraceGenerator.generate(ts)
	for policy: int in SchedulerFactory.all_policies():
		var paired := U.run(ts, policy, tr)
		var fresh := U.run(ts, policy)
		check_eq(fresh.trace.hash_hex(), tr.hash_hex(), "%s regenerates the same trace" % SimConst.policy_name(policy))
		check_eq(paired.event_log.hash_hex(), fresh.event_log.hash_hex(),
				"%s: shared and regenerated traces give the same log" % SimConst.policy_name(policy))

## Finishing exactly at the deadline is on time: no MISS.
func test_completion_at_deadline_is_on_time() -> void:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"horizon": 9},
			"tasks": [{"id": 1, "type": "periodic", "C": 3, "T": 3}]})
	var engine := U.run(res.task_set, SimConst.POLICY_EDF)
	check_eq(U.events_of(engine.event_log, [SimConst.EV_MISS]), [], "no misses")
	check_eq(U.events_of(engine.event_log, [SimConst.EV_COMPLETE]),
			[[3, 1, 1, 1, 0], [6, 1, 1, 2, 0], [9, 1, 1, 3, 0]], "COMPLETE at f = d, aux 0")

## A deadline equal to the horizon is checked by the final pass.
## t1 = (C1, T2), t2 = (C2, T3), RM, H = 3: t2's first job still needs 1 tick
## at t = 3, so MISS is logged at tick 3, after t1's COMPLETE and before END.
func test_deadline_at_horizon_is_flagged() -> void:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"horizon": 3}, "tasks": [
		{"id": 1, "type": "periodic", "C": 1, "T": 2},
		{"id": 2, "type": "periodic", "C": 2, "T": 3}]})
	var engine := U.run(res.task_set, SimConst.POLICY_RM)
	var n := engine.event_log.size()
	var tail := U.events_of(engine.event_log, [SimConst.EV_COMPLETE, SimConst.EV_MISS, SimConst.EV_END])
	check_eq(tail.slice(tail.size() - 3), [[3, 1, 1, 2, -1], [3, 2, 2, 1, 1], [3, 9, 0, 0, 0]],
			"COMPLETE(3), MISS(3), END(3)")
	check_eq(engine.event_log.at(n - 1, EventLog.F_TYPE), SimConst.EV_END, "END is last")
	check(U.validate(engine).ok(), "validator accepts the run")

## A phase leaves the CPU idle from tick 0: IDLE_BEGIN at 0, DISPATCH at 3.
func test_phase_starts_with_idle() -> void:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"horizon": 10},
			"tasks": [{"id": 1, "type": "periodic", "C": 2, "T": 5, "phase": 3}]})
	var engine := U.run(res.task_set, SimConst.POLICY_EDF)
	check_eq(U.idle_segments(engine.event_log), [[0, 3], [5, 8]], "idle stretches")
	check_eq(U.job_segments(engine.event_log), [[3, 5, 1, 1], [8, 10, 1, 2]], "job segments")
	check_eq(engine.event_log.at(0, EventLog.F_TYPE), SimConst.EV_IDLE_BEGIN, "first event")

## G1 uses no randomness, so its hashes depend only on the spec's byte layout
## (canonical encodings, little-endian int32, SHA-256) and not on the
## Godot build. These values were computed by an independent Python model of
## the spec. A mismatch here while the segment tests pass points at an
## encoding difference (record layout, field order or byte order).
func test_g1_hashes_match_independent_reference() -> void:
	var ts := U.load_set(U.G1_PATH)
	check_eq(ts.hash_hex(), "445d3a34377b245dfa3073a541c049d1a27b7145bc13b93a9810fff3529e2580", "task_set_hash")
	check_eq(TraceGenerator.generate(ts).hash_hex(),
			"9bc1e0636da0ca9d746212fb9231ad5e7aeee7678bfd7488dcc0264713faecd9", "trace_hash")
	var expected_logs := {
		SimConst.POLICY_RM: "5e35cbf1f290e80c0cf2ee995eef6899a8c1befb05165c985ab8461aa444c92b",
		SimConst.POLICY_EDF: "4137a09c0a3c94c65d43b1d74ffe399021f9efbe54f66615ab65ea3d7bc63f05",
		SimConst.POLICY_FIFO: "1fb743fdba4a80cd224db9e968a2af5db288562281f80ef40a68e12547247cf1",
		SimConst.POLICY_LLF: "1bd58d56ac71c63161170623833925f58c6329355302d047091544535715da41",
	}
	for policy: int in expected_logs.keys():
		check_eq(U.run(ts, policy).event_log.hash_hex(), expected_logs[policy],
				"%s log_hash" % SimConst.policy_name(policy))
