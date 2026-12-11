class_name GlobalValidator
extends RefCounted
## Independent checker for one finished global run (global EDF or global RM)
## on m cores. Same method as TraceValidator, with one occupant per core:
##
##   STAGE 1  the log is well-formed (CHECK 1)
##   STAGE 2  rebuild who ran on each core in each tick from the log alone
##            (CHECK 3, CHECK 6)
##   STAGE 3  re-simulate from the trace and those occupants, checking every
##            tick (CHECK 2, 5, 8, 10, 11) and rebuilding the expected log
##   STAGE 4  compare the rebuilt log with the engine's log record for record
##            (CHECK 4, 7, 9)
##
## Checks (numbering as in the spec doc):
##   CHECK 1   canonical order (tick, type, task, job, core), ticks and cores in
##             range, one END at H
##   CHECK 2   a job runs only between its release and its completion or abort
##   CHECK 3   one occupant per core per tick; a job never on two cores at once
##   CHECK 4   COMPLETE exactly when a job has run its actual execution time
##   CHECK 5   work-conserving: busy cores = min(m, ready jobs) every tick
##   CHECK 6   busy + idle = m * H (every core accounted for in every tick)
##   CHECK 7   MISS exactly for jobs unfinished at their deadline; aux values
##   CHECK 8   the running jobs are exactly the m most urgent under the policy
##   CHECK 9   PREEMPT and DISPATCH records exactly where the occupants change
##   CHECK 10  laxity bookkeeping (self-check of this validator's arithmetic)
##   CHECK 11  core assignment: a job that keeps running stays on its core; the
##             others, most urgent first, go to their last core if free, else
##             to the lowest-numbered free core
##
## Nothing here uses GlobalEngine, Scheduler, Metrics or EventLog.segments().
## The policy comparator and the assignment rule are written again on purpose.
## With m = 1 it accepts exactly the logs the single-core engine produces.
##
## Use case:
##     var rep := GlobalValidator.validate(task_set, trace, engine.event_log, SimConst.POLICY_EDF)
##     if not rep.ok(): print(rep.error_text())

const OCC_UNSET := -2 # tick not covered yet
const OCC_IDLE := -1
const OCC_NONE := -3 # previous occupant ended, nothing opened yet

static func validate(ts: TaskSet, trace: Trace, ev_log: EventLog, policy: int,
		weights: PackedInt32Array = PackedInt32Array()) -> TraceValidator.Report:
	var rep := TraceValidator.Report.new()
	rep.stats["migrations"] = 0
	var h := trace.horizon
	var m := ts.config.cores
	var n_jobs := trace.size()
	var sticky := ts.config.sticky_ties
	var abort_on_miss := ts.config.miss_policy == SimConst.MISS_ABORT
	if policy != SimConst.POLICY_EDF and policy != SimConst.POLICY_RM \
			and policy != SimConst.POLICY_LLF and policy != SimConst.POLICY_TUNED:
		rep.add("CHECK 8: global mode supports EDF, RM, LLF and Tuned only (got %s)" % SimConst.policy_name(policy))
		return rep
	# Tuned weights, read separately from TunedScheduler (empty = EDF's).
	var w := weights if weights.size() == 4 else PackedInt32Array([1, 0, 0, 0])

	# (task, job index) -> trace row, same 64-bit key packing as Metrics.
	var pos_of: Dictionary = {}
	for p in n_jobs:
		pos_of[(trace.at(p, Trace.F_TASK) << 32) | trace.at(p, Trace.F_JOB)] = p

	## STAGE 1 (CHECK 1): ticks in [0, H], cores in [0, m-1], canonical order,
	## END once and last, at tick H.
	var n := ev_log.size()
	if n == 0:
		rep.add("CHECK 1: event log is empty")
		return rep
	for i in n:
		var t := ev_log.at(i, EventLog.F_TICK)
		var c := ev_log.at(i, EventLog.F_CORE)
		if t < 0 or t > h:
			rep.add("CHECK 1: record %d has tick %d outside [0, %d]" % [i, t, h])
		if c < 0 or c >= m:
			rep.add("CHECK 1: record %d has core %d outside [0, %d]" % [i, c, m - 1])
		if i > 0 and not _record_less(ev_log, i - 1, i):
			rep.add("CHECK 1: records %d and %d are not in canonical order (tick, type, task, job, core)" % [i - 1, i])
		if ev_log.at(i, EventLog.F_TYPE) == SimConst.EV_END and i != n - 1:
			rep.add("CHECK 1: END is not the last record")
	if ev_log.at(n - 1, EventLog.F_TYPE) != SimConst.EV_END or ev_log.at(n - 1, EventLog.F_TICK) != h:
		rep.add("CHECK 1: log must end with END at tick %d" % h)
	if not rep.ok():
		return rep # later stages assume a well-formed log

	## STAGE 2 (CHECK 3, CHECK 6): occupancy per core, from the log alone.
	## occ[c * h + t] is the trace row of the job on core c in tick t, or a marker.
	var occ := PackedInt32Array()
	occ.resize(m * h)
	occ.fill(OCC_UNSET)
	var cur := PackedInt32Array() # current occupant per core while walking the log
	cur.resize(m)
	cur.fill(OCC_UNSET)
	var t_fill := 0
	var ri := 0
	while ri < n:
		var t := ev_log.at(ri, EventLog.F_TICK)
		# Ticks [t_fill, t) had no events, so every core keeps its occupant.
		if t > t_fill:
			for c in m:
				if cur[c] == OCC_UNSET or cur[c] == OCC_NONE:
					rep.add("CHECK 3: core %d, ticks %d..%d have no running job and no IDLE_BEGIN"
							% [c, t_fill, t - 1])
					return rep
				for k in range(t_fill, mini(t, h)):
					occ[c * h + k] = cur[c]
			t_fill = t
		# All events at tick t. COMPLETE/PREEMPT/ABORT end the occupant of tick
		# t-1 on their core; DISPATCH/IDLE_BEGIN set the occupant of tick t.
		while ri < n and ev_log.at(ri, EventLog.F_TICK) == t:
			var ty := ev_log.at(ri, EventLog.F_TYPE)
			var c := ev_log.at(ri, EventLog.F_CORE)
			var key := (ev_log.at(ri, EventLog.F_TASK) << 32) | ev_log.at(ri, EventLog.F_JOB)
			var p: int = pos_of.get(key, -1)
			var is_job_event := ty != SimConst.EV_IDLE_BEGIN and ty != SimConst.EV_END \
					and ty != SimConst.EV_OVERHEAD_BEGIN
			if is_job_event and p < 0:
				rep.add("CHECK 2: record %d names job J%d,%d, which is not in the trace"
						% [ri, ev_log.at(ri, EventLog.F_TASK), ev_log.at(ri, EventLog.F_JOB)])
				return rep
			if (ty == SimConst.EV_DISPATCH or ty == SimConst.EV_IDLE_BEGIN) and t >= h:
				rep.add("CHECK 1: %s at tick %d, at or after the horizon" % [SimConst.event_name(ty), t])
				return rep
			if ty == SimConst.EV_DISPATCH:
				if cur[c] >= 0:
					rep.add("CHECK 3: DISPATCH of %s on core %d at tick %d while %s still holds that core"
							% [_label(trace, p), c, t, _label(trace, cur[c])])
					return rep
				var held := cur.find(p)
				if held >= 0:
					rep.add("CHECK 3: DISPATCH of %s on core %d at tick %d while it still holds core %d"
							% [_label(trace, p), c, t, held])
					return rep
				cur[c] = p
			elif ty == SimConst.EV_IDLE_BEGIN:
				if cur[c] >= 0:
					rep.add("CHECK 3: IDLE_BEGIN on core %d at tick %d while %s still holds it"
							% [c, t, _label(trace, cur[c])])
					return rep
				cur[c] = OCC_IDLE
			elif ty == SimConst.EV_PREEMPT or ty == SimConst.EV_COMPLETE:
				if cur[c] != p:
					rep.add("CHECK 3: %s of %s on core %d at tick %d, but that job did not run there in tick %d"
							% [SimConst.event_name(ty), _label(trace, p), c, t, t - 1])
					return rep
				cur[c] = OCC_NONE
			elif ty == SimConst.EV_ABORT:
				# Aborting a running job frees its core, and the record must name
				# that core. Aborting a waiting job changes no core.
				var running_on := cur.find(p)
				if running_on >= 0:
					if running_on != c:
						rep.add("CHECK 3: ABORT of %s names core %d, but it ran on core %d"
								% [_label(trace, p), c, running_on])
						return rep
					cur[running_on] = OCC_NONE
			elif ty == SimConst.EV_OVERHEAD_BEGIN:
				rep.add("CHECK 1: OVERHEAD_BEGIN found, but context-switch cost is not simulated")
				return rep
			ri += 1
	for i in m * h:
		if occ[i] == OCC_UNSET:
			rep.add("CHECK 6: core %d, tick %d has no occupant" % [IntMath.div(i, h), i % h])
			return rep

	## STAGE 3: re-simulate from trace + occupancy.
	# Packed arrays are resized and then explicitly filled, so no value depends
	# on what resize() leaves in new elements.
	var released := PackedByteArray()
	released.resize(n_jobs)
	released.fill(0)
	var in_ready := PackedByteArray() # 1 while released, unfinished, not aborted
	in_ready.resize(n_jobs)
	in_ready.fill(0)
	var missed := PackedByteArray()
	missed.resize(n_jobs)
	missed.fill(0)
	var x := PackedInt32Array() # ticks executed so far
	x.resize(n_jobs)
	x.fill(0)
	var last_core := PackedInt32Array() # core a job last ran on, -1 = never
	last_core.resize(n_jobs)
	last_core.fill(-1)
	var last_lax := PackedInt32Array() # laxity at the previous tick
	last_lax.resize(n_jobs)
	last_lax.fill(0)
	var last_lax_tick := PackedInt32Array()
	last_lax_tick.resize(n_jobs)
	last_lax_tick.fill(-10)
	var ready: Array[int] = [] # trace rows, sorted by (task_id, job_index)
	var expected := EventLog.new() # record buffer only
	var next_rel := 0
	var prev := PackedInt32Array() # occupant of each core in the previous tick
	prev.resize(m)
	prev.fill(OCC_UNSET)
	var o := PackedInt32Array() # occupant of each core in this tick
	o.resize(m)

	for t in range(0, h + 1):
		# Jobs that ran in the previous tick, and on which core (lookup only).
		var ran_on: Dictionary = {}
		for c in m:
			if prev[c] >= 0:
				ran_on[prev[c]] = c

		# Step 1: MISS for every unfinished job whose deadline has come (core 0).
		var newly_missed: Array[int] = []
		for p: int in ready:
			if trace.at(p, Trace.F_DEADLINE) <= t and missed[p] == 0:
				missed[p] = 1
				expected.add(t, SimConst.EV_MISS, trace.at(p, Trace.F_TASK), trace.at(p, Trace.F_JOB),
						_wcet(ts, trace, p) - x[p])
				newly_missed.append(p)
				rep.stats["misses"] += 1
		if abort_on_miss:
			# ABORT carries the core of a running job, else core 0.
			for p: int in newly_missed:
				expected.add(t, SimConst.EV_ABORT, trace.at(p, Trace.F_TASK), trace.at(p, Trace.F_JOB),
						x[p], ran_on.get(p, 0))
				in_ready[p] = 0
				ready.erase(p)
				rep.stats["aborts"] += 1
		if t == h:
			expected.add(h, SimConst.EV_END, 0, 0, 0)
			break

		# Step 2: releases at t (trace order is already (r, task, job)).
		while next_rel < n_jobs and trace.at(next_rel, Trace.F_RELEASE) == t:
			released[next_rel] = 1
			in_ready[next_rel] = 1
			_insert_sorted(ready, next_rel, trace)
			expected.add(t, SimConst.EV_RELEASE, trace.at(next_rel, Trace.F_TASK),
					trace.at(next_rel, Trace.F_JOB), trace.at(next_rel, Trace.F_DEADLINE))
			next_rel += 1

		var busy_cores := 0
		for c in m:
			o[c] = occ[c * h + t]
			if o[c] >= 0:
				busy_cores += 1
				# CHECK 2: a job may only run between its release and its completion/abort.
				if in_ready[o[c]] == 0:
					var why := "before its release" if released[o[c]] == 0 else "after it completed or was aborted"
					rep.add("CHECK 2: %s ran on core %d in tick %d %s" % [_label(trace, o[c]), c, t, why])
					return rep

		# CHECK 5: work conservation with m cores.
		if busy_cores != mini(m, ready.size()):
			rep.add("CHECK 5: tick %d: %d core(s) busy while %d job(s) were ready on %d core(s)"
					% [t, busy_cores, ready.size(), m])

		# CHECK 8: the running set must be the m most urgent jobs, re-derived from scratch.
		# A job "is running" for the sticky rule if it ran in the previous tick
		# and is still ready.
		var want := _expected_top_m(ts, trace, ready, ran_on, in_ready, t, x, policy, sticky, m, w)
		var set_ok := true
		for p: int in want:
			if not o.has(p):
				set_ok = false
		if not set_ok or want.size() != busy_cores:
			rep.add("CHECK 8: tick %d: %s must run %s, log ran %s"
					% [t, SimConst.policy_name(policy), _labels(trace, want), _labels(trace, Array(o))])
		else:
			# CHECK 11: core assignment, re-derived from scratch.
			var assign := _expected_assignment(want, prev, last_core, m)
			for c in m:
				if assign[c] != o[c]:
					rep.add("CHECK 11: tick %d: core %d should run %s, log ran %s"
							% [t, c, _label(trace, assign[c]), _label(trace, o[c])])
					break

		# CHECK 10: laxity of a ready job drops by 1 per waiting tick and stays
		# constant per running tick (self-check of this validator's arithmetic).
		for p: int in ready:
			var lam := trace.at(p, Trace.F_DEADLINE) - t - (_wcet(ts, trace, p) - x[p])
			if last_lax_tick[p] == t - 1:
				var expect_lam := last_lax[p] - (0 if ran_on.has(p) else 1)
				if lam != expect_lam:
					rep.add("CHECK 10: laxity of %s at tick %d is %d, expected %d" % [_label(trace, p), t, lam, expect_lam])
			last_lax[p] = lam
			last_lax_tick[p] = t

		# Expected PREEMPT / DISPATCH / IDLE_BEGIN per core for this tick.
		var batch: Array[PackedInt32Array] = []
		for c in m:
			var p := prev[c]
			var oc := o[c]
			if p >= 0 and in_ready[p] == 1 and oc != p:
				batch.append(PackedInt32Array([t, SimConst.EV_PREEMPT, trace.at(p, Trace.F_TASK),
						trace.at(p, Trace.F_JOB), 0, c]))
				rep.stats["preemptions"] += 1
			if oc >= 0:
				if p != oc:
					batch.append(PackedInt32Array([t, SimConst.EV_DISPATCH, trace.at(oc, Trace.F_TASK),
							trace.at(oc, Trace.F_JOB), x[oc], c]))
					rep.stats["dispatches"] += 1
					if p >= 0:
						rep.stats["context_switches"] += 1 # job -> different job, on this core
					if x[oc] > 0 and last_core[oc] != c:
						rep.stats["migrations"] += 1
			elif p != OCC_IDLE:
				batch.append(PackedInt32Array([t, SimConst.EV_IDLE_BEGIN, 0, 0, 0, c]))
		_append_sorted(expected, batch)

		# Execute tick t on every core. A job completes when it has run its
		# ACTUAL time e; COMPLETE is stamped with the end of this tick, t + 1.
		var done: Array[PackedInt32Array] = []
		for c in m:
			var oc := o[c]
			if oc >= 0:
				x[oc] += 1
				last_core[oc] = c
				rep.stats["busy"] += 1
				if x[oc] == trace.at(oc, Trace.F_EXEC):
					in_ready[oc] = 0
					ready.erase(oc)
					done.append(PackedInt32Array([t + 1, SimConst.EV_COMPLETE, trace.at(oc, Trace.F_TASK),
							trace.at(oc, Trace.F_JOB), (t + 1) - trace.at(oc, Trace.F_DEADLINE), c]))
					rep.stats["completed"] += 1
			else:
				rep.stats["idle"] += 1
		_append_sorted(expected, done)
		for c in m:
			prev[c] = o[c]

	# CHECK 6: every core is either busy or idle in every tick.
	if rep.stats["busy"] + rep.stats["idle"] != m * h:
		rep.add("CHECK 6: busy %d + idle %d != cores * horizon %d" % [rep.stats["busy"], rep.stats["idle"], m * h])

	## STAGE 4: compare the rebuilt log with the engine's log. Equality covers
	## CHECK 4 (COMPLETE exactly when e ticks have run), CHECK 7 (MISS iff
	## unfinished at d; aux values) and CHECK 9 (PREEMPT and DISPATCH positions).
	var cmp := mini(expected.size(), n)
	for r in cmp:
		for f in EventLog.WIDTH:
			if expected.at(r, f) != ev_log.at(r, f):
				rep.add("CHECK 4/CHECK 7/CHECK 9: record %d differs. expected %s, log has %s"
						% [r, _fmt(expected, r), _fmt(ev_log, r)])
				return rep
	if expected.size() != n:
		rep.add("CHECK 4/CHECK 7/CHECK 9: expected %d records, log has %d" % [expected.size(), n])
	return rep

## The m most urgent ready jobs, most urgent first (repeated selection).
## Policy comparator written independently of core/schedulers:
##   key (RM: period, EDF: absolute deadline, LLF: laxity, Tuned: weighted
##   mix), smaller first; on a tie, with sticky ties (every policy but RM), a
##   job that ran in the previous tick and is still ready wins over one that
##   did not; then lower (task, job).
static func _expected_top_m(ts: TaskSet, trace: Trace, ready: Array[int], ran_on: Dictionary,
		in_ready: PackedByteArray, t: int, x: PackedInt32Array, policy: int, sticky: bool,
		m: int, w: PackedInt32Array) -> Array[int]:
	var use_sticky := sticky and policy != SimConst.POLICY_RM
	var picked: Array[int] = []
	for _k in mini(m, ready.size()):
		var best := -1
		for p: int in ready:
			if picked.has(p):
				continue
			if best < 0:
				best = p
				continue
			var kp := _key(ts, trace, p, policy, t, x, w)
			var kb := _key(ts, trace, best, policy, t, x, w)
			if kp != kb:
				if kp < kb:
					best = p
				continue
			if use_sticky:
				var p_running := ran_on.has(p) and in_ready[p] == 1
				var b_running := ran_on.has(best) and in_ready[best] == 1
				if p_running != b_running:
					if p_running:
						best = p
					continue
			if _job_less(trace, p, best):
				best = p
		picked.append(best)
	return picked

## Priority key of trace row p at tick t (smaller = more urgent).
## LLF and Tuned use rem = C - x, never the actual execution time.
static func _key(ts: TaskSet, trace: Trace, p: int, policy: int, t: int, x: PackedInt32Array,
		w: PackedInt32Array) -> int:
	var spec := ts.get_task(trace.at(p, Trace.F_TASK))
	if policy == SimConst.POLICY_RM:
		return spec.period
	var d := trace.at(p, Trace.F_DEADLINE)
	if policy == SimConst.POLICY_EDF:
		return d
	var rem := spec.wcet - x[p]
	var lax := d - t - rem
	if policy == SimConst.POLICY_LLF:
		return lax
	# Tuned: w0 * (d - t) + w1 * laxity + w2 * T + w3 * rem
	return w[0] * (d - t) + w[1] * lax + w[2] * spec.period + w[3] * rem

## Core assignment rule (CHECK 11), written independently of GlobalEngine:
## 1. a selected job that ran on core c in the previous tick stays on c;
## 2. the other selected jobs, most urgent first: their last core if it is
##    free, otherwise the lowest-numbered free core.
static func _expected_assignment(want: Array[int], prev: PackedInt32Array,
		last_core: PackedInt32Array, m: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(m)
	out.fill(OCC_IDLE)
	for c in m:
		if prev[c] >= 0 and want.has(prev[c]):
			out[c] = prev[c]
	for p: int in want:
		if out.has(p):
			continue
		var lc := last_core[p]
		if lc >= 0 and out[lc] == OCC_IDLE:
			out[lc] = p
		else:
			out[out.find(OCC_IDLE)] = p
	return out

# Orders two jobs by (task, job index).
static func _job_less(trace: Trace, a: int, b: int) -> bool:
	if trace.at(a, Trace.F_TASK) != trace.at(b, Trace.F_TASK):
		return trace.at(a, Trace.F_TASK) < trace.at(b, Trace.F_TASK)
	return trace.at(a, Trace.F_JOB) < trace.at(b, Trace.F_JOB)

# Puts a new job in its place in the sorted ready set; linear insertion.
static func _insert_sorted(ready: Array[int], p: int, trace: Trace) -> void:
	var idx := ready.size()
	for k in ready.size():
		if _job_less(trace, p, ready[k]):
			idx = k
			break
	ready.insert(idx, p)

# Looks up a job's C through its task.
static func _wcet(ts: TaskSet, trace: Trace, p: int) -> int:
	return ts.get_task(trace.at(p, Trace.F_TASK)).wcet

## Sorts a batch of 6-int records by (tick, type, task, job, core) and appends it.
static func _append_sorted(ev: EventLog, batch: Array[PackedInt32Array]) -> void:
	batch.sort_custom(func(a: PackedInt32Array, b: PackedInt32Array) -> bool:
		for f in [EventLog.F_TICK, EventLog.F_TYPE, EventLog.F_TASK, EventLog.F_JOB, EventLog.F_CORE]:
			if a[f] != b[f]:
				return a[f] < b[f]
		return false)
	for rec: PackedInt32Array in batch:
		ev.add(rec[0], rec[1], rec[2], rec[3], rec[4], rec[5])

## Lexicographic (tick, type, task, job, core) comparison of two log records.
static func _record_less(ev_log: EventLog, a: int, b: int) -> bool:
	for f in [EventLog.F_TICK, EventLog.F_TYPE, EventLog.F_TASK, EventLog.F_JOB, EventLog.F_CORE]:
		var va := ev_log.at(a, f)
		var vb := ev_log.at(b, f)
		if va != vb:
			return va < vb
	return false # equal keys = duplicate record = not canonical

# Formatting helper functions for printing errors.
static func _label(trace: Trace, p: int) -> String:
	if p == OCC_IDLE:
		return "idle"
	if p < 0:
		return "nothing"
	return "J%d,%d" % [trace.at(p, Trace.F_TASK), trace.at(p, Trace.F_JOB)]

static func _labels(trace: Trace, rows: Array) -> String:
	var parts := PackedStringArray()
	for p: int in rows:
		parts.append(_label(trace, p))
	return "[" + ", ".join(parts) + "]"

static func _fmt(ev: EventLog, r: int) -> String:
	return "[%d %s J%d,%d aux=%d core=%d]" % [ev.at(r, EventLog.F_TICK), SimConst.event_name(ev.at(r, EventLog.F_TYPE)),
			ev.at(r, EventLog.F_TASK), ev.at(r, EventLog.F_JOB), ev.at(r, EventLog.F_AUX),
			ev.at(r, EventLog.F_CORE)]
