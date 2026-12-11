class_name PartitionValidator
extends RefCounted
## Independent checker for one finished partitioned EDF run.
##
## Method:
##   1. Re-derive the First-Fit Decreasing assignment with code written
##      separately from Partitioner (selection instead of sorting, and an
##      LCM-based admission test instead of running fractions).
##   2. Check the merged log's shape: canonical order, cores in range, one END
##      at H, and every job record on the core its task is assigned to.
##   3. Split the merged log by core and check each core's log with the
##      single-core TraceValidator (core numbers rewritten to 0). A core with
##      no tasks must be idle for the whole run.
## Counts from all cores are summed into the report's stats.
##
## Use case:
##     var rep := PartitionValidator.validate(task_set, trace, runner.event_log, SimConst.POLICY_EDF)
##     if not rep.ok(): print(rep.error_text())

## Largest LCM the admission test computes exactly (2^56). With at most 32
## terms each <= LCM, the scaled sum stays below 2^61.
const LCM_LIMIT := 72057594037927936

static func validate(ts: TaskSet, trace: Trace, ev_log: EventLog, policy: int) -> TraceValidator.Report:
	var rep := TraceValidator.Report.new()
	rep.stats["migrations"] = 0 # a partitioned job never changes core
	var m := ts.config.cores
	var h := trace.horizon
	if policy != SimConst.POLICY_EDF:
		rep.add("PART: partitioned mode supports EDF only")
		return rep

	# 1. Independent First-Fit Decreasing.
	var core_of := _ffd(ts, m)
	if core_of.size() != ts.tasks.size():
		rep.add("PART: the task set is not partitionable by First-Fit Decreasing")
		return rep

	# 2. Shape of the merged log.
	var n := ev_log.size()
	if n == 0:
		rep.add("PART: event log is empty")
		return rep
	for i in n:
		var c := ev_log.at(i, EventLog.F_CORE)
		var ty := ev_log.at(i, EventLog.F_TYPE)
		if c < 0 or c >= m:
			rep.add("PART: record %d has core %d outside [0, %d]" % [i, c, m - 1])
		if i > 0 and not TraceValidator._record_less(ev_log, i - 1, i):
			rep.add("PART: records %d and %d are not in canonical order" % [i - 1, i])
		if ty == SimConst.EV_END and i != n - 1:
			rep.add("PART: END is not the last record")
		var is_job := ty != SimConst.EV_IDLE_BEGIN and ty != SimConst.EV_END \
				and ty != SimConst.EV_OVERHEAD_BEGIN
		if is_job:
			var tid := ev_log.at(i, EventLog.F_TASK)
			if not core_of.has(tid):
				rep.add("PART: record %d names task %d, which is not in the task set" % [i, tid])
			elif c != core_of[tid]:
				rep.add("PART: record %d puts J%d,%d on core %d; its task is assigned to core %d"
						% [i, tid, ev_log.at(i, EventLog.F_JOB), c, core_of[tid]])
	if ev_log.at(n - 1, EventLog.F_TYPE) != SimConst.EV_END or ev_log.at(n - 1, EventLog.F_TICK) != h:
		rep.add("PART: log must end with END at tick %d" % h)
	if not rep.ok():
		return rep

	# 3. Each core as a single-core run.
	for c in m:
		var ids := PackedInt32Array()
		for t: TaskSpec in ts.tasks: # ascending id
			if core_of[t.id] == c:
				ids.append(t.id)
		var sub_log := EventLog.new()
		for i in n:
			if ev_log.at(i, EventLog.F_CORE) == c and ev_log.at(i, EventLog.F_TYPE) != SimConst.EV_END:
				sub_log.add(ev_log.at(i, EventLog.F_TICK), ev_log.at(i, EventLog.F_TYPE),
						ev_log.at(i, EventLog.F_TASK), ev_log.at(i, EventLog.F_JOB),
						ev_log.at(i, EventLog.F_AUX), 0)
		sub_log.add(h, SimConst.EV_END, 0, 0, 0, 0)
		if ids.is_empty():
			# An empty core: exactly IDLE_BEGIN at 0, then END.
			var idle_ok := sub_log.size() == 2 and sub_log.at(0, EventLog.F_TICK) == 0 \
					and sub_log.at(0, EventLog.F_TYPE) == SimConst.EV_IDLE_BEGIN
			if not idle_ok:
				rep.add("PART: core %d has no tasks but is not idle for the whole run" % c)
			rep.stats["idle"] += h
			continue
		var sub_ts := Partitioner.core_task_set(ts, ids)
		var sub_trace := Partitioner.filter_trace(trace, ids)
		var r := TraceValidator.validate(sub_ts, sub_trace, sub_log, SimConst.POLICY_EDF)
		for e: String in r.errors:
			rep.add("core %d: %s" % [c, e])
		for key: String in r.stats.keys():
			rep.stats[key] = rep.stats.get(key, 0) + r.stats[key]
	return rep

## First-Fit Decreasing, written independently of Partitioner.
## Returns task id -> core, or a smaller dictionary if some task fits nowhere.
static func _ffd(ts: TaskSet, m: int) -> Dictionary:
	var core_of := {}
	var on_core: Array = []
	for c in m:
		on_core.append([])
	var remaining: Array = ts.tasks.duplicate()
	while not remaining.is_empty():
		# Select the highest utilization; equal utilization -> lower id.
		var best: TaskSpec = remaining[0]
		for t: TaskSpec in remaining:
			var lhs := t.wcet * best.period
			var rhs := best.wcet * t.period
			if lhs > rhs or (lhs == rhs and t.id < best.id):
				best = t
		remaining.erase(best)
		var placed := false
		for c in m:
			var candidate: Array = (on_core[c] as Array).duplicate()
			candidate.append(best)
			if _admits(candidate):
				(on_core[c] as Array).append(best)
				core_of[best.id] = c
				placed = true
				break
		if not placed:
			return core_of
	return core_of

## EDF admission on one core: sum C/T <= 1 if every D = T, else sum C/D <= 1.
## Exact via a common denominator L = lcm of the divisors:
## sum C * (L / div) <= L. Falls back to a conservative float test if L is huge.
static func _admits(tasks: Array) -> bool:
	var implicit := true
	for t: TaskSpec in tasks:
		if t.deadline != t.period:
			implicit = false
	var l := 1
	for t: TaskSpec in tasks:
		l = IntMath.lcm_capped(l, t.period if implicit else t.deadline, LCM_LIMIT)
		if l < 0:
			var s := 0.0
			for u: TaskSpec in tasks:
				s += float(u.wcet) / float(u.period if implicit else u.deadline)
			return s <= 1.0 - 1e-9
	var demand := 0
	for t: TaskSpec in tasks:
		demand += t.wcet * IntMath.div(l, t.period if implicit else t.deadline)
	return demand <= l
