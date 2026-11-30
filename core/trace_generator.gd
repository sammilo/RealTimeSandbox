class_name TraceGenerator
extends RefCounted
## Builds the Trace for a task set from its master seed.
##
## The simulation engine never draws random numbers; all randomness happens
## here, before the run. Draw order is fixed and documented:
##   for each task in ascending id order:
##     arrival stream  -> one "extra" gap per sporadic release (none for periodic)
##     exec stream     -> one execution time per job, in job-index order
## Because each task owns two private streams and draws job by job, a trace for
## horizon H1 is an exact prefix of the trace for any H2 > H1.

## Generates the trace. horizon_override >= 1 replaces the configured horizon
## (used by the prefix-property test). On failure result has non-empty `error` \
## and no records.
static func generate(ts: TaskSet, horizon_override: int = -1) -> Trace:
	var trace := Trace.new()
	var h := ts.config.horizon if horizon_override < 1 else horizon_override
	trace.horizon = h

	var records: Array[PackedInt32Array] = []
	for t: TaskSpec in ts.tasks:
		var arrivals := RandStream.new(RandStream.derive_seed(ts.master_seed, SimConst.PURPOSE_ARRIVAL, t.id))
		var execs := RandStream.new(RandStream.derive_seed(ts.master_seed, SimConst.PURPOSE_EXEC, t.id))

		# First release: phi for periodic, phi + extra for sporadic.
		var r := t.phase
		if t.is_sporadic():
			r += _draw_extra(t, arrivals)

		var k := 1 # job indices start at 1 
		while r < h:
			var e := _draw_exec(t, execs)
			records.append(PackedInt32Array([t.id, k, r, r + t.deadline, e]))
			if records.size() > SimConst.MAX_TRACE_JOBS:
				trace.error = "trace exceeds %d jobs; reduce the horizon" % SimConst.MAX_TRACE_JOBS
				return trace
			k += 1
			# Next release: exactly T later (periodic), or at least T later (sporadic).
			r += t.period
			if t.is_sporadic():
				r += _draw_extra(t, arrivals)

	# Order by (release, task_id, job_index). (task_id, job_index) is unique per
	# job, so this comparator is a strict total order and the result does not
	# depend on whether sort_custom is stable.
	records.sort_custom(func(a: PackedInt32Array, b: PackedInt32Array) -> bool:
		if a[Trace.F_RELEASE] != b[Trace.F_RELEASE]:
			return a[Trace.F_RELEASE] < b[Trace.F_RELEASE]
		if a[Trace.F_TASK] != b[Trace.F_TASK]:
			return a[Trace.F_TASK] < b[Trace.F_TASK]
		return a[Trace.F_JOB] < b[Trace.F_JOB])

	for rec: PackedInt32Array in records:
		trace.data.append_array(rec)
	return trace

## Extra gap beyond the minimum inter-arrival time T.
static func _draw_extra(t: TaskSpec, s: RandStream) -> int:
	if t.arrival_kind == SimConst.ARR_UNIFORM_EXTRA:
		return s.range_int(0, t.max_extra)
	if t.arrival_kind == SimConst.ARR_GEOMETRIC:
		# Each draw stops with probability p_permille/1000, otherwise the gap 
		# grows by one tick, capped at max_extra.
		var extra := 0
		while extra < t.max_extra:
			if s.next_u32() % 1000 < t.p_permille:
				break
			extra += 1
		return extra
	return 0 # worst_case: densest legal arrivals, no draw

## Actual execution time e of one job, always 1 <= e <= C.
static func _draw_exec(t: TaskSpec, s: RandStream) -> int:
	if t.exec_kind == SimConst.EXEC_UNIFORM:
		return s.range_int(t.exec_min, t.exec_max)
	if t.exec_kind == SimConst.EXEC_MOSTLY_LOW:
		# One draw decides high vs low; a low job then takes a second draw.
		if s.next_u32() % 1000 < t.p_high_permille:
			return t.wcet
		return s.range_int(t.exec_min, t.exec_low_max)
	return t.wcet # constant: e = C, no draw
