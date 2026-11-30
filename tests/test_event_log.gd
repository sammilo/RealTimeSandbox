extends "res://tests/test_case.gd"
## Event log record layout (6 fields with core) and per-core Gantt segments.

const U := preload("res://tests/test_util.gd")

func test_record_layout_and_default_core() -> void:
	check_eq(EventLog.WIDTH, 6, "record width")
	check_eq(EventLog.LOG_VERSION, 2, "log layout version")
	var ev := EventLog.new()
	ev.add(3, SimConst.EV_DISPATCH, 1, 2, 0)
	ev.add(3, SimConst.EV_DISPATCH, 2, 1, 0, 1)
	check_eq(ev.size(), 2, "two records")
	check_eq(ev.at(0, EventLog.F_CORE), 0, "core defaults to 0")
	check_eq(ev.at(1, EventLog.F_CORE), 1, "explicit core stored")
	check_eq(ev.data.size(), 12, "6 ints per record")
	check(ev.dump().contains("core=1"), "dump shows the core")

## Two cores going idle at the same tick differ only by core, so the core
## must be part of the canonical order.
func test_canonical_order_includes_core() -> void:
	var ev := EventLog.new()
	ev.add(5, SimConst.EV_IDLE_BEGIN, 0, 0, 0, 0)
	ev.add(5, SimConst.EV_IDLE_BEGIN, 0, 0, 0, 1)
	check(TraceValidator._record_less(ev, 0, 1), "core 0 before core 1")
	check(not TraceValidator._record_less(ev, 1, 0), "core 1 not before core 0")
	check(not TraceValidator._record_less(ev, 0, 0), "a record is not before itself")

## Hand-built 2-core log:
##   core 0: J1,1 runs [0, 2), idle [2, 5), J2,1 resumes [5, 6)  (a migration)
##   core 1: J2,1 runs [0, 4), preempted; J3,1 runs [4, 6)
func _two_core_log(with_end: bool) -> EventLog:
	var ev := EventLog.new()
	ev.add(0, SimConst.EV_RELEASE, 1, 1, 10, 0)
	ev.add(0, SimConst.EV_RELEASE, 2, 1, 10, 0)
	ev.add(0, SimConst.EV_DISPATCH, 1, 1, 0, 0)
	ev.add(0, SimConst.EV_DISPATCH, 2, 1, 0, 1)
	ev.add(2, SimConst.EV_COMPLETE, 1, 1, -8, 0)
	ev.add(2, SimConst.EV_IDLE_BEGIN, 0, 0, 0, 0)
	ev.add(4, SimConst.EV_RELEASE, 3, 1, 8, 0)
	ev.add(4, SimConst.EV_PREEMPT, 2, 1, 0, 1)
	ev.add(4, SimConst.EV_DISPATCH, 3, 1, 0, 1)
	ev.add(5, SimConst.EV_DISPATCH, 2, 1, 4, 0)
	if with_end:
		ev.add(6, SimConst.EV_END, 0, 0, 0, 0)
	return ev

func test_segments_per_core() -> void:
	var expected := [
		[0, 2, 1, 1, 0],
		[0, 4, 2, 1, 1],
		[2, 5, 0, 0, 0],
		[5, 6, 2, 1, 0],
		[4, 6, 3, 1, 1],
	]
	check_eq(_as_arrays(_two_core_log(true).segments()), expected, "segments of a finished log")
	check_eq(_as_arrays(_two_core_log(false).segments(6)), expected, "live log closed at until_tick")

## Single-core runs: every record and segment is on core 0, and the first four
## segment fields are unchanged by the wider records.
func test_single_core_runs_use_core_0() -> void:
	var engine := U.run(U.load_set(U.G1_PATH), SimConst.POLICY_EDF)
	for i in engine.event_log.size():
		if engine.event_log.at(i, EventLog.F_CORE) != 0:
			check(false, "record %d has core %d" % [i, engine.event_log.at(i, EventLog.F_CORE)])
			return
	var segs := engine.event_log.segments()
	check(segs.size() > 0, "segments exist")
	for seg: PackedInt32Array in segs:
		check_eq(seg.size(), 5, "segment has 5 fields")
		check_eq(seg[EventLog.SEG_CORE], 0, "segment on core 0")

## The single-core validator rejects multi-core task sets and records off core 0.
func test_single_core_validator_rejects_cores() -> void:
	var ts := U.load_set(U.G1_PATH)
	var engine := U.run(ts, SimConst.POLICY_EDF)
	var moved := EventLog.new()
	for i in engine.event_log.size():
		var core := 1 if engine.event_log.at(i, EventLog.F_TYPE) == SimConst.EV_DISPATCH and i > 5 else 0
		moved.add(engine.event_log.at(i, 0), engine.event_log.at(i, 1), engine.event_log.at(i, 2),
				engine.event_log.at(i, 3), engine.event_log.at(i, 4), core)
	var rep := TraceValidator.validate(ts, engine.trace, moved, SimConst.POLICY_EDF)
	check(not rep.ok(), "record on core 1 rejected")
	check_contains(rep.errors, "single-core records use core 0", "core error message")

	var two := U.with_overrides(ts, {"cores": 2})
	var rep2 := TraceValidator.validate(two, engine.trace, engine.event_log, SimConst.POLICY_EDF)
	check_contains(rep2.errors, "this validator is single-core", "multi-core task set rejected")

func _as_arrays(segs: Array[PackedInt32Array]) -> Array:
	var out: Array = []
	for seg: PackedInt32Array in segs:
		out.append(Array(seg))
	return out
