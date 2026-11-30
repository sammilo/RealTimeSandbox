class_name TraceValidator
extends RefCounted
## Independent checker for one finished run.
##
## Takes the trace (what SHOULD've been released and how long each job really
## runs), event log (what the engine SAYS happened) and policy and re-derives
## everything WITHOUT using SimEngine, Scheduler, Metrics or EventLog.segments(). 
## The policy comparator below is written again on purpose: if the engine or a
## scheduler has a bug, this separately implementation is unlikely to share it.
## 
## Method: re-simulates run from trace + occupancy, checking if the rebuilt log 
## equals the engine's log record for record (this checks every MISS, 
## COMPLETE, aux value and count).
##
## Use cases:
##     var report := TraceValidator.validate(task_set, trace, engine.event_log, policy)
##     if not report.ok(): print(report.error_text())

const MAX_ERRORS := 25
const OCC_UNSET := -2 # tick not covered yet
const OCC_IDLE := -1
const OCC_NONE := -3 # previous occupant ended, nothing opened yet

class Report extends RefCounted:
	var errors: Array[String] = []
	# Independently computed counts, for cross-checking Metrics in tests.
	var stats := {
		"busy": 0, "idle": 0, "dispatches": 0, "context_switches": 0,
		"preemptions": 0, "misses": 0, "aborts": 0, "completed": 0,
	}

	func ok() -> bool:
		return errors.is_empty()

	func add(msg: String) -> void:
		if errors.size() < TraceValidator.MAX_ERRORS:
			errors.append(msg)

	func error_text() -> String:
		return "\n".join(PackedStringArray(errors))

static func validate(ts: TaskSet, trace: Trace, ev_log: EventLog, policy: int) -> Report:
	# Create report and copy out repeatedly-used values
	var rep := Report.new()
	var h := trace.horizon
	var n_jobs := trace.size()
	var sticky := ts.config.sticky_ties
	var abort_on_miss := ts.config.miss_policy == SimConst.MISS_ABORT

	# Maps each job's (task, job index) to its row in the trace,
	# using the same 64-bit key packing as Metrics.
	var pos_of: Dictionary = {}
	for p in n_jobs:
		pos_of[(trace.at(p, Trace.F_TASK) << 32) | trace.at(p, Trace.F_JOB)] = p

	## STAGE 1: validates that ticks are between 0 and H, records are in 
	## cannonical order, there are no dupe keys, and END appears once at tick H.
	# This validator checks single-core runs only.
	if ts.config.cores != 1:
		rep.add("CHECK 1: task set has %d cores; this validator is single-core" % ts.config.cores)
		return rep

	var n := ev_log.size()
	if n == 0:
		rep.add("CHECK 1: event log is empty")
		return rep
	for i in n:
		var t := ev_log.at(i, EventLog.F_TICK)
		if t < 0 or t > h:
			rep.add("CHECK 1: record %d has tick %d outside [0, %d]" % [i, t, h])
		if i > 0 and not _record_less(ev_log, i - 1, i):
			rep.add("CHECK 1: records %d and %d are not in canonical order (tick, type, task, job, core)" % [i - 1, i])
		if ev_log.at(i, EventLog.F_CORE) != 0:
			rep.add("CHECK 1: record %d has core %d; single-core records use core 0" % [i, ev_log.at(i, EventLog.F_CORE)])
		if ev_log.at(i, EventLog.F_TYPE) == SimConst.EV_END and i != n - 1:
			rep.add("CHECK 1: END is not the last record")
	if ev_log.at(n - 1, EventLog.F_TYPE) != SimConst.EV_END or ev_log.at(n - 1, EventLog.F_TICK) != h:
		rep.add("CHECK 1: log must end with END at tick %d" % h)
	# If any checks fail, the functions stops.
	if not rep.ok():
		return rep # later stages assume a well-formed log

	## STAGE 2: validates event log's internal consistency, building an array 
	## (occ) with one entry per tick, where each entry is a job or a marker.
	var occ := PackedInt32Array()
	occ.resize(h)
	occ.fill(OCC_UNSET)
	var cur := OCC_UNSET
	var t_fill := 0
	var ri := 0
	while ri < n:
		var t := ev_log.at(ri, EventLog.F_TICK)
		# Ticks [t_fill, t) had no events, so they keep the current occupant.
		if t > t_fill:
			if cur == OCC_UNSET or cur == OCC_NONE:
				rep.add("CHECK 3: ticks %d..%d have no running job and no IDLE_BEGIN" % [t_fill, t - 1])
				return rep
			for k in range(t_fill, mini(t, h)):
				occ[k] = cur
			t_fill = t
		# Apply all events at tick t. COMPLETE/PREEMPT/ABORT refer to the
		# occupant of tick t-1; DISPATCH/IDLE_BEGIN set the occupant of tick t.
		while ri < n and ev_log.at(ri, EventLog.F_TICK) == t:
			var ty := ev_log.at(ri, EventLog.F_TYPE)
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
				if cur >= 0:
					rep.add("CHECK 3: DISPATCH of %s at tick %d while %s still holds the CPU"
							% [_label(trace, p), t, _label(trace, cur)])
					return rep
				cur = p
			elif ty == SimConst.EV_IDLE_BEGIN:
				if cur >= 0:
					rep.add("CHECK 3: IDLE_BEGIN at tick %d while %s still holds the CPU" % [t, _label(trace, cur)])
					return rep
				cur = OCC_IDLE
			elif ty == SimConst.EV_PREEMPT or ty == SimConst.EV_COMPLETE:
				if cur != p:
					rep.add("CHECK 3: %s of %s at tick %d, but that job did not run in tick %d"
							% [SimConst.event_name(ty), _label(trace, p), t, t - 1])
					return rep
				cur = OCC_NONE
			elif ty == SimConst.EV_ABORT and cur == p:
				cur = OCC_NONE
			elif ty == SimConst.EV_OVERHEAD_BEGIN:
				rep.add("CHECK 1: OVERHEAD_BEGIN found, but context-switch cost is not part of v1")
				return rep
			ri += 1
	for k in h:
		if occ[k] == OCC_UNSET:
			rep.add("CHECK 6: tick %d has no occupant" % k)
			return rep

	# STAGE 3: Re-simulate from trace + occupancy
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
	var last_lax := PackedInt32Array() # laxity at the previous tick 
	last_lax.resize(n_jobs)
	last_lax.fill(0)
	var last_lax_tick := PackedInt32Array()
	last_lax_tick.resize(n_jobs)
	last_lax_tick.fill(-10)
	var ready: Array[int] = [] # trace rows, sorted by (task_id, job_index)
	var expected := EventLog.new() # used only as a record buffer, not for its views
	var next_rel := 0
	var prev := OCC_UNSET

	for t in range(0, h + 1):
		# Step 1: MISS for every unfinished job whose deadline has come.
		var newly_missed: Array[int] = []
		for p: int in ready:
			if trace.at(p, Trace.F_DEADLINE) <= t and missed[p] == 0:
				missed[p] = 1
				var rem := _wcet(ts, trace, p) - x[p]
				expected.add(t, SimConst.EV_MISS, trace.at(p, Trace.F_TASK), trace.at(p, Trace.F_JOB), rem)
				newly_missed.append(p)
				rep.stats["misses"] += 1
		if abort_on_miss:
			for p: int in newly_missed:
				expected.add(t, SimConst.EV_ABORT, trace.at(p, Trace.F_TASK), trace.at(p, Trace.F_JOB), x[p])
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

		var o := occ[t]

		# CHECK 2: A job may only run between its release and its completion/abort.
		if o >= 0 and in_ready[o] == 0:
			var why := "before its release" if released[o] == 0 else "after it completed or was aborted"
			rep.add("CHECK 2: %s ran in tick %d %s" % [_label(trace, o), t, why])
			return rep

		# CHECK 5: Ensure work conservation.
		if o == OCC_IDLE and not ready.is_empty():
			rep.add("V5: CPU idle in tick %d while %d job(s) were ready" % [t, ready.size()])

		# CHECK 8: Checks the policy decision, re-derived from scratch.
		var running := prev if (prev >= 0 and in_ready[prev] == 1) else -1
		if not ready.is_empty():
			var want := _expected_choice(ts, trace, ready, running, t, x, policy, sticky)
			if o != want:
				rep.add("V8: tick %d: %s must run %s, log ran %s"
						% [t, SimConst.policy_name(policy), _label(trace, want), _label(trace, o)])

		# CHECK 10: laxity of a job that stays ready drops by 1 per waiting tick and
		# stays constant per running tick. It is a self-check of this
		# validator's own laxity arithmetic; it becomes a real constraint once
		# context-switch overhead (ticks where nobody runs) exists.
		for p: int in ready:
			var lam := trace.at(p, Trace.F_DEADLINE) - t - (_wcet(ts, trace, p) - x[p])
			if last_lax_tick[p] == t - 1:
				var expect_lam := last_lax[p] - (0 if prev == p else 1)
				if lam != expect_lam:
					rep.add("V10: laxity of %s at tick %d is %d, expected %d" % [_label(trace, p), t, lam, expect_lam])
			last_lax[p] = lam
			last_lax_tick[p] = t

		# Expected PREEMPT / DISPATCH / IDLE_BEGIN for this tick.
		if o >= 0:
			if prev != o:
				if prev >= 0 and in_ready[prev] == 1:
					expected.add(t, SimConst.EV_PREEMPT, trace.at(prev, Trace.F_TASK), trace.at(prev, Trace.F_JOB), 0)
					rep.stats["preemptions"] += 1
				expected.add(t, SimConst.EV_DISPATCH, trace.at(o, Trace.F_TASK), trace.at(o, Trace.F_JOB), x[o])
				rep.stats["dispatches"] += 1
				if prev >= 0:
					rep.stats["context_switches"] += 1   # job -> different job
		elif prev != OCC_IDLE:
			expected.add(t, SimConst.EV_IDLE_BEGIN, 0, 0, 0)

		# Execute tick t. A job completes when it has run its ACTUAL time e,
		# and COMPLETE is stamped with the end of this tick, t + 1.
		if o >= 0:
			x[o] += 1
			rep.stats["busy"] += 1
			if x[o] == trace.at(o, Trace.F_EXEC):
				in_ready[o] = 0
				ready.erase(o)
				expected.add(t + 1, SimConst.EV_COMPLETE, trace.at(o, Trace.F_TASK), trace.at(o, Trace.F_JOB),
						(t + 1) - trace.at(o, Trace.F_DEADLINE))
				rep.stats["completed"] += 1
		else:
			rep.stats["idle"] += 1
		prev = o

	# CHECK 6: every tick is either busy or idle.
	if rep.stats["busy"] + rep.stats["idle"] != h:
		rep.add("V6: busy %d + idle %d != horizon %d" % [rep.stats["busy"], rep.stats["idle"], h])

	# STAGE 4: Compare the rebuilt log with the engine's log 
	# Equality covers CHECK 4 (COMPLETE exactly when e ticks have run, never after),
	# CHECK 7 (MISS iff unfinished at d; COMPLETE aux = f - d) and CHECK 9 (PREEMPT and
	# DISPATCH counts and positions).
	var m := mini(expected.size(), n)
	for r in m:
		for f in EventLog.WIDTH:
			if expected.at(r, f) != ev_log.at(r, f):
				rep.add("CHECK 4/CHECK 7/CHECK 9: record %d differs. expected %s, log has %s"
						% [r, _fmt(expected, r), _fmt(ev_log, r)])
				return rep
	if expected.size() != n:
		rep.add("CHECK 4/CHECK 7/CHECK 9: expected %d records, log has %d" % [expected.size(), n])
	return rep

## Policy comparator, written independently of core/schedulers.
static func _expected_choice(ts: TaskSet, trace: Trace, ready: Array[int], running: int,
		t: int, x: PackedInt32Array, policy: int, sticky: bool) -> int:
	# FIFO is non-preemptive: a started job keeps the CPU while it is ready.
	if policy == SimConst.POLICY_FIFO and running >= 0:
		return running
	var best := -1
	var best_key := 0
	for p: int in ready:
		var key := 0
		if policy == SimConst.POLICY_FIFO:
			key = trace.at(p, Trace.F_RELEASE)
		elif policy == SimConst.POLICY_RM:
			key = ts.get_task(trace.at(p, Trace.F_TASK)).period
		elif policy == SimConst.POLICY_EDF:
			key = trace.at(p, Trace.F_DEADLINE)
		else: # LLF: d - t - (C - x)
			key = trace.at(p, Trace.F_DEADLINE) - t - (_wcet(ts, trace, p) - x[p])
		if best < 0 or key < best_key:
			best = p
			best_key = key
		elif key == best_key:
			# Tie: sticky (EDF/LLF only) -> running job; then lower (task, job).
			var use_sticky := sticky and (policy == SimConst.POLICY_EDF or policy == SimConst.POLICY_LLF)
			if use_sticky and p == running:
				best = p
			elif use_sticky and best == running:
				pass
			elif _job_less(trace, p, best):
				best = p
	return best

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
static func _fmt(ev: EventLog, r: int) -> String:
	return "[%d %s J%d,%d aux=%d core=%d]" % [ev.at(r, EventLog.F_TICK), SimConst.event_name(ev.at(r, EventLog.F_TYPE)),
			ev.at(r, EventLog.F_TASK), ev.at(r, EventLog.F_JOB), ev.at(r, EventLog.F_AUX),
			ev.at(r, EventLog.F_CORE)]
