extends "res://tests/test_case.gd"
## Test trace generation: arrivals, execution times, determinism, & prefix property.

const U := preload("res://tests/test_util.gd")

## Rows of one task, as [job, release, deadline, exec], in job order.
func _rows_of(trace: Trace, task_id: int) -> Array:
	var rows: Array = []
	for i in trace.size():
		if trace.at(i, Trace.F_TASK) == task_id:
			rows.append([trace.at(i, Trace.F_JOB), trace.at(i, Trace.F_RELEASE),
					trace.at(i, Trace.F_DEADLINE), trace.at(i, Trace.F_EXEC)])
	return rows

func test_periodic_releases_and_order() -> void:
	var ts := U.load_set(U.G1_PATH)
	var tr := TraceGenerator.generate(ts)
	check(tr.ok(), "generated")
	check_eq(tr.size(), 12, "7 jobs of t1 + 5 jobs of t2 in [0, 35)")
	var r1: Array = []
	for row: Array in _rows_of(tr, 1):
		r1.append(row[1])
		check_eq(row[2], row[1] + 5, "t1 deadline = r + D")
		check_eq(row[3], 2, "t1 constant exec = C")
	check_eq(r1, [0, 5, 10, 15, 20, 25, 30], "t1 releases")
	var r2: Array = []
	for row: Array in _rows_of(tr, 2):
		r2.append(row[1])
	check_eq(r2, [0, 7, 14, 21, 28], "t2 releases")
	# Canonical order (release, task, job).
	for i in range(1, tr.size()):
		var prev := [tr.at(i - 1, Trace.F_RELEASE), tr.at(i - 1, Trace.F_TASK), tr.at(i - 1, Trace.F_JOB)]
		var cur := [tr.at(i, Trace.F_RELEASE), tr.at(i, Trace.F_TASK), tr.at(i, Trace.F_JOB)]
		check(_lex_less(prev, cur), "row %d out of order" % i)

func _lex_less(a: Array, b: Array) -> bool:
	for k in a.size():
		if a[k] != b[k]:
			return a[k] < b[k]
	return false

func test_sporadic_separation_and_exec_bounds() -> void:
	var ts := U.load_set(U.SPORADIC_PATH)
	var tr := TraceGenerator.generate(ts)
	check(tr.ok(), "generated")
	for t: TaskSpec in ts.tasks:
		var rows := _rows_of(tr, t.id)
		check(rows.size() > 0, "task %d has jobs" % t.id)
		for k in rows.size():
			var row: Array = rows[k]
			check_eq(row[0], k + 1, "task %d job indices are 1, 2, 3, ..." % t.id)
			check_eq(row[2], row[1] + t.deadline, "task %d deadline = r + D" % t.id)
			var e: int = row[3]
			check(e >= 1 and e <= t.wcet, "task %d exec %d within [1, C]" % [t.id, e])
			if t.exec_kind == SimConst.EXEC_UNIFORM:
				check(e >= t.exec_min and e <= t.exec_max, "task %d uniform exec in [min, max]" % t.id)
			elif t.exec_kind == SimConst.EXEC_MOSTLY_LOW:
				check(e == t.wcet or (e >= t.exec_min and e <= t.exec_low_max), "task %d mostly_low exec" % t.id)
			elif t.exec_kind == SimConst.EXEC_CONSTANT:
				check_eq(e, t.wcet, "task %d constant exec" % t.id)
			if k == 0:
				check(row[1] >= t.phase, "task %d first release at or after phase" % t.id)
			else:
				var gap: int = row[1] - rows[k - 1][1]
				if t.is_sporadic():
					var max_gap := t.period + t.max_extra
					check(gap >= t.period and gap <= max_gap,
							"task %d gap %d outside [T, T + max_extra]" % [t.id, gap])
				else:
					check_eq(gap, t.period, "task %d periodic gap" % t.id)

func test_worst_case_sporadic_is_periodic() -> void:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 9, "config": {"horizon": 50}, "tasks": [
		{"id": 1, "type": "sporadic", "C": 1, "T": 7, "phase": 3}]})
	check(res.ok(), res.error_text())
	var tr := TraceGenerator.generate(res.task_set)
	var rel: Array = []
	for row: Array in _rows_of(tr, 1):
		rel.append(row[1])
	check_eq(rel, [3, 10, 17, 24, 31, 38, 45], "densest legal arrivals")

func test_same_seed_same_trace() -> void:
	var ts := U.load_set(U.SPORADIC_PATH)
	check_eq(TraceGenerator.generate(ts).hash_hex(), TraceGenerator.generate(ts).hash_hex(), "trace hash")

func test_different_seed_different_trace() -> void:
	var ts := U.load_set(U.SPORADIC_PATH)
	var other := U.with_overrides(ts, {"seed": ts.master_seed + 1})
	check(TraceGenerator.generate(ts).hash_hex() != TraceGenerator.generate(other).hash_hex(),
			"a new seed changes the random trace")

## The trace for a shorter horizon is an exact prefix of a longer one.
func test_prefix_property() -> void:
	var ts := U.load_set(U.SPORADIC_PATH)
	var short := TraceGenerator.generate(ts, 150)
	var long := TraceGenerator.generate(ts, 400)
	check(short.size() > 0 and short.size() < long.size(), "short trace is shorter")
	check_eq(long.data.slice(0, short.data.size()), short.data, "short trace is a prefix")

## Adding a task must not change any other task's jobs (per-task streams).
func test_streams_are_independent_per_task() -> void:
	var ts := U.load_set(U.SPORADIC_PATH)
	var d := ts.to_dict()
	(d["tasks"] as Array).append({"id": 9, "type": "sporadic", "C": 1, "T": 30,
			"arrival_model": {"kind": "uniform_extra", "max_extra": 10},
			"exec_model": {"kind": "uniform", "min": 1, "max": 1}})
	var res := TaskSetIO.parse_dict(d)
	check(res.ok(), res.error_text())
	if not res.ok():
		return
	var before := TraceGenerator.generate(ts)
	var after := TraceGenerator.generate(res.task_set)
	for t: TaskSpec in ts.tasks:
		check_eq(_rows_of(after, t.id), _rows_of(before, t.id), "task %d jobs unchanged" % t.id)
