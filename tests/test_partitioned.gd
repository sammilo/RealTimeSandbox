extends "res://tests/test_case.gd"
## Partitioned EDF: First-Fit Decreasing, per-core runs, merged log, validator.

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

## Builds a task set from task dictionaries with the given cores and horizon.
func _make_set(tasks: Array, cores: int, horizon: Variant = "auto") -> TaskSet:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0,
			"config": {"horizon": horizon, "cores": cores}, "tasks": tasks})
	if not res.ok():
		push_error(res.error_text())
		return null
	return res.task_set

func _run(ts: TaskSet) -> PartitionedRunner:
	var r := PartitionedRunner.create(ts, SimConst.POLICY_EDF)
	if r.ok():
		r.run_to_end()
	return r

func _ids(order: Array[TaskSpec]) -> Array:
	var out: Array = []
	for t: TaskSpec in order:
		out.append(t.id)
	return out

## The Dhall set on 2 cores: heavy task 3 (U = 10/11) alone on core 0, the two
## light tasks (U = 0.2 each) together on core 1.
func test_ffd_dhall_assignment() -> void:
	var part := Partitioner.partition_ffd(U.load_set(DHALL_PATH), 2)
	check(part.ok, "partitionable: %s" % part.error)
	check_eq(part.core_of(3), 0, "task 3 on core 0")
	check_eq(part.core_of(1), 1, "task 1 on core 1")
	check_eq(part.core_of(2), 1, "task 2 on core 1")
	check_eq(Array(part.core_task_ids[0]), [3], "core 0 tasks")
	check_eq(Array(part.core_task_ids[1]), [1, 2], "core 1 tasks")

## Highest utilization first; equal utilization (1/4 and 2/8) by lower id.
func test_ffd_order_and_ties() -> void:
	var ts := _make_set([
		{"id": 5, "type": "periodic", "C": 1, "T": 4},
		{"id": 2, "type": "periodic", "C": 2, "T": 8},
		{"id": 9, "type": "periodic", "C": 1, "T": 2}], 1)
	check_eq(_ids(Partitioner.ffd_order(ts)), [9, 2, 5], "FFD order")

## All D = T: exact utilization test, so U = 1 exactly fits on one core.
func test_admission_exact_fit() -> void:
	var ts := _make_set([
		{"id": 1, "type": "periodic", "C": 5, "T": 10},
		{"id": 2, "type": "periodic", "C": 5, "T": 10}], 1)
	var part := Partitioner.partition_ffd(ts, 1)
	check(part.ok, "U = 1 fits one core: %s" % part.error)

## Some D < T: density test. Densities 2/4 + 2/4 = 1 fit; adding 1/10 does not,
## although the utilization would only be 0.5.
func test_admission_density() -> void:
	var tasks := [
		{"id": 1, "type": "periodic", "C": 2, "T": 10, "D": 4},
		{"id": 2, "type": "periodic", "C": 2, "T": 10, "D": 4},
		{"id": 3, "type": "periodic", "C": 1, "T": 10}]
	var one := Partitioner.partition_ffd(_make_set(tasks, 1), 1)
	check(not one.ok, "density 1.1 does not fit one core")
	check_eq(one.failed_task_id, 3, "task 3 fails")
	var two := Partitioner.partition_ffd(_make_set(tasks, 2), 2)
	check(two.ok, "fits on two cores: %s" % two.error)
	check_eq([two.core_of(1), two.core_of(2), two.core_of(3)], [0, 0, 1], "assignment")

## Three tasks of U = 0.6 on 2 cores: no two fit together, so task 3 fails.
func test_not_partitionable() -> void:
	var task := {"type": "periodic", "C": 3, "T": 5}
	var tasks := []
	for i in 3:
		var t: Dictionary = task.duplicate()
		t["id"] = i + 1
		tasks.append(t)
	var ts := _make_set(tasks, 2)
	var part := Partitioner.partition_ffd(ts, 2)
	check(not part.ok, "not partitionable")
	check_eq(part.failed_task_id, 3, "failed task")
	var r := PartitionedRunner.create(ts, SimConst.POLICY_EDF)
	check(not r.ok(), "runner refuses to run")
	check(r.error.contains("task 3"), "error names task 3: %s" % r.error)
	check(not r.step(), "step() does nothing")

func test_edf_only() -> void:
	var r := PartitionedRunner.create(U.load_set(DHALL_PATH), SimConst.POLICY_RM)
	check(not r.ok(), "RM rejected")
	check(r.error.contains("EDF only"), "error message: %s" % r.error)

## Golden: Dhall set, partitioned EDF, H = 22 (two periods of task 3).
## Core 0: J3,1 [0, 10), idle, J3,2 [11, 21), idle.
## Core 1: J1,1 [0, 2), J2,1 [2, 4), idle, J1,2 [10, 12), J2,2 [12, 14), idle,
##         J1,3 [20, 22). J2,3 (released 20, d = 30) is pending at H.
## No deadline is missed: partitioning avoids Dhall's effect.
func test_dhall_golden() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	var r := _run(ts)
	check(r.ok(), "runs: %s" % r.error)
	if not r.ok():
		return
	var expected := [
		[0, 2, 1, 1, 1], [2, 4, 2, 1, 1], [0, 10, 3, 1, 0], [4, 10, 0, 0, 1],
		[10, 11, 0, 0, 0], [10, 12, 1, 2, 1], [12, 14, 2, 2, 1], [14, 20, 0, 0, 1],
		[11, 21, 3, 2, 0], [20, 22, 1, 3, 1], [21, 22, 0, 0, 0],
	]
	var segs: Array = []
	for seg: PackedInt32Array in r.event_log.segments():
		segs.append(Array(seg))
	check_eq(segs, expected, "per-core segments")
	check_eq(U.events_of(r.event_log, [SimConst.EV_MISS]), [], "no misses")
	# Hash of the merged log from an independent Python model of the same rules.
	check_eq(r.event_log.hash_hex(), "d8a5e80b9bfe0efa6a994e8ca9613275a106bdb90f8e119eb66c5063adeb9181",
			"merged log hash")

	var rep := PartitionValidator.validate(ts, r.trace, r.event_log, SimConst.POLICY_EDF)
	check(rep.ok(), "validator: %s" % rep.error_text())

	var per := r.core_metrics()
	check_eq([per[0].busy_ticks, per[0].idle_ticks, per[0].context_switches], [20, 2, 0], "core 0 metrics")
	check_eq([per[1].busy_ticks, per[1].idle_ticks, per[1].context_switches], [10, 12, 2], "core 1 metrics")
	var t := r.totals()
	check_eq(t["busy_ticks"] + t["idle_ticks"], 2 * 22, "busy + idle = m * H")
	check_eq(t["migrations"], 0, "no migrations")
	check_eq(t["preemptions"], 0, "no preemptions")
	check_eq(t["released"], 8, "released")
	check_eq(t["completed"], 7, "completed")
	check_eq(t["pending_at_horizon"], 1, "J2,3 pending")
	check(absf(t["u_observed"] - 30.0 / 44.0) < 1e-12, "observed U = 30 / (2 * 22)")

## A core with no tasks is idle from tick 0 (4 cores, 3 tasks -> core 3 empty).
func test_empty_core_is_idle() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22, "cores": 4})
	var r := _run(ts)
	check(r.ok(), "runs: %s" % r.error)
	if not r.ok():
		return
	check_eq(Array(r.partition.core_task_ids[2]), [], "core 2 empty")
	check_eq(Array(r.partition.core_task_ids[3]), [], "core 3 empty")
	var idle_lanes := 0
	for seg: PackedInt32Array in r.event_log.segments():
		if seg[EventLog.SEG_CORE] >= 2:
			check_eq(Array(seg), [0, 22, 0, 0, seg[EventLog.SEG_CORE]], "empty core idle all run")
			idle_lanes += 1
	check_eq(idle_lanes, 2, "two idle lanes")
	var rep := PartitionValidator.validate(ts, r.trace, r.event_log, SimConst.POLICY_EDF)
	check(rep.ok(), "validator: %s" % rep.error_text())
	check_eq(r.totals()["busy_ticks"] + r.totals()["idle_ticks"], 4 * 22, "busy + idle = m * H")

## With one core, partitioned EDF is exactly single-core EDF.
func test_one_core_equals_single_core_edf() -> void:
	for path: String in [U.G1_PATH, U.HARMONIC_PATH]:
		for sticky: bool in [true, false]:
			var ts := U.with_overrides(U.load_set(path), {"sticky_ties": sticky})
			var r := _run(ts)
			check(r.ok(), "%s runs: %s" % [path.get_file(), r.error])
			if not r.ok():
				continue
			var single := U.run(ts, SimConst.POLICY_EDF)
			check_eq(r.event_log.hash_hex(), single.event_log.hash_hex(),
					"%s sticky=%s: same log as single-core EDF" % [path.get_file(), sticky])

## The validator rejects a job moved off its assigned core.
func test_validator_detects_wrong_core() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	var r := _run(ts)
	var moved := EventLog.new()
	for i in r.event_log.size():
		var core := r.event_log.at(i, EventLog.F_CORE)
		var is_first_dispatch := r.event_log.at(i, EventLog.F_TYPE) == SimConst.EV_DISPATCH \
				and r.event_log.at(i, EventLog.F_TASK) == 3 and r.event_log.at(i, EventLog.F_JOB) == 1
		moved.add(r.event_log.at(i, 0), r.event_log.at(i, 1), r.event_log.at(i, 2),
				r.event_log.at(i, 3), r.event_log.at(i, 4), 1 if is_first_dispatch else core)
	var rep := PartitionValidator.validate(ts, r.trace, moved, SimConst.POLICY_EDF)
	check(not rep.ok(), "moved job rejected")
	check_contains(rep.errors, "assigned to core 0", "error names the assigned core")

## Random sets on 2 to 4 cores (sporadic arrivals, random execution times,
## constrained deadlines, phases, both miss policies). Every partitionable set
## must validate, and the per-core metrics must agree with the validator.
func test_random_partitioned_runs() -> void:
	var ran := 0
	for k in 40:
		var base := U.random_task_set(6000 + k, {"max_tasks": 6, "c_max_permille": 600,
				"constrained": true, "sporadic": true, "random_exec": true, "phases": true,
				"miss_policy": "abort" if k % 2 == 1 else "continue", "sticky_ties": k % 3 != 0})
		var m := 2 + k % 3
		var ts := U.with_overrides(base, {"cores": m})
		var r := _run(ts)
		if not r.ok():
			check(r.error.begins_with("not partitionable"), "set %d: unexpected error %s" % [k, r.error])
			continue
		ran += 1
		var rep := PartitionValidator.validate(ts, r.trace, r.event_log, SimConst.POLICY_EDF)
		check(rep.ok(), "set %d (m = %d): %s" % [k, m, rep.error_text()])
		var t := r.totals()
		check_eq(t["busy_ticks"] + t["idle_ticks"], m * ts.config.horizon, "set %d: busy + idle = m * H" % k)
		check_eq(t["busy_ticks"], rep.stats["busy"], "set %d: busy" % k)
		check_eq(t["context_switches"], rep.stats["context_switches"], "set %d: context switches" % k)
		check_eq(t["preemptions"], rep.stats["preemptions"], "set %d: preemptions" % k)
		check_eq(t["misses"], rep.stats["misses"], "set %d: misses" % k)
		check_eq(t["completed"], rep.stats["completed"], "set %d: completed" % k)
		check_eq(t["migrations"], 0, "set %d: no migrations" % k)
	check(ran >= 5, "at least 5 partitionable sets (got %d)" % ran)

## EDF is optimal on each core: if every D = T and partitioning succeeds
## (each core has U <= 1), no deadline is missed.
func test_partitioned_edf_meets_deadlines_when_partitionable() -> void:
	var ran := 0
	for k in 40:
		var m := 2 + k % 3
		var ts := U.with_overrides(U.random_task_set(7000 + k, {"max_tasks": 8, "c_max_permille": 900}),
				{"cores": m})
		var r := _run(ts)
		if not r.ok():
			continue
		ran += 1
		check_eq(r.totals()["misses"], 0, "set %d (m = %d) has misses" % [k, m])
	check(ran >= 5, "at least 5 partitionable sets (got %d)" % ran)

## The merged log does not depend on how the run is stepped.
func test_log_independent_of_stepping_pattern() -> void:
	for k in 6:
		var ts := U.with_overrides(U.random_task_set(8000 + k, {"sporadic": true, "random_exec": true,
				"constrained": true}), {"cores": 2 + k % 2})
		var straight := _run(ts)
		if not straight.ok():
			continue
		var chunked := PartitionedRunner.create(ts, SimConst.POLICY_EDF)
		var chunks := RandStream.new(k)
		while not chunked.finished:
			chunked.run_until(chunked.now + chunks.range_int(1, 7))
			var live := chunked.totals()
			check_eq(live["busy_ticks"] + live["idle_ticks"], chunked.cores * chunked.now,
					"set %d: live accounting at tick %d" % [k, chunked.now])
		check_eq(chunked.event_log.hash_hex(), straight.event_log.hash_hex(), "set %d: chunked == straight" % k)
