class_name Metrics
extends RefCounted
## Run metrics computed from the event log in one pass. Used by UI.
##
## Works for single-core and multi-core logs (global or partitioned): each
## record's core field says which core's lane it belongs to. Time totals are in
## core-ticks, so busy + idle = cores * elapsed.
##
## The same function serves the live HUD (pass elapsed = engine.now on an
## unfinished log) and the batch runner (finished log, elapsed = H), so the
## numbers on screen and in result files can never disagree.
##
## Use case:
## var m := Metrics.compute(engine.event_log, task_set, engine.trace, engine.now)

## Per-task statistics.
class TaskStats extends RefCounted:
	var task_id: int = 0
	var laxity_at_release: int = 0 # D - C: slack a job has if it starts at r and runs exclusively
	var released: int = 0
	var completed: int = 0
	var misses: int = 0 # MISS events (aborted jobs count as misses too)
	var aborted: int = 0
	var resolved: int = 0 # jobs whose deadline has passed (denominator of miss ratio)
	var pending: int = 0 # unfinished, not aborted, deadline after the horizon
	var worst_response: int = -1 # max (f - r) over completed jobs; -1 = none yet
	var response_sum: int = 0
	var max_tardiness: int = 0 # max(0, f - d) over completed jobs
	var min_laxity: int = 0 # min over all decision ticks of lambda(J, t)
	var has_laxity: bool = false # false until at least one job has been ready

	func mean_response() -> float:
		return float(response_sum) / float(completed) if completed > 0 else 0.0

	func miss_ratio() -> float:
		return float(misses) / float(resolved) if resolved > 0 else 0.0

## Working storage for per-job values during compute(). 
## Held in an object so helper functions can update the arrays in place.
class JobTable extends RefCounted:
	var index: Dictionary = {} # (task_id << 32 | job_index) -> row; lookup only
	var task := PackedInt32Array()
	var release := PackedInt32Array()
	var deadline := PackedInt32Array()
	var finish := PackedInt32Array() # -1 = not completed
	var abort_tick := PackedInt32Array() # -1 = not aborted
	var executed := PackedInt32Array() # ticks executed so far
	var last_end := PackedInt32Array() # end of the latest segment, -1 = never ran
	var last_core := PackedInt32Array() # core of the latest DISPATCH, -1 = never ran

	func add(key: int, task_id: int, r: int, d: int) -> void:
		index[key] = task.size()
		task.append(task_id)
		release.append(r)
		deadline.append(d)
		finish.append(-1)
		abort_tick.append(-1)
		executed.append(0)
		last_end.append(-1)
		last_core.append(-1)

	func find(key: int) -> int:
		return index.get(key, -1)

	func size() -> int:
		return task.size()

## Working storage for per-core values during compute(), indexed by core.
## Grows on demand, so a log with a core number above ts.config.cores still
## gets counted (the validators are what report such a log as invalid).
class CoreTable extends RefCounted:
	var occupant_is_job := PackedByteArray() # 1 if a job ran on the core in its latest tick
	var open_job := PackedInt32Array() # JobTable row of the open job bar, -1 = none
	var open_start := PackedInt32Array()
	var idle_open := PackedByteArray()
	var idle_start := PackedInt32Array()
	var busy := PackedInt32Array()
	var idle := PackedInt32Array()
	var switches := PackedInt32Array() # context switches on this core

	func ensure(c: int) -> void:
		while open_job.size() <= c:
			occupant_is_job.append(0)
			open_job.append(-1)
			open_start.append(0)
			idle_open.append(0)
			idle_start.append(0)
			busy.append(0)
			idle.append(0)
			switches.append(0)

	func size() -> int:
		return open_job.size()

	## The core whose open job bar holds JobTable row jx, or -1.
	func core_running(jx: int) -> int:
		if jx < 0:
			return -1
		for c in open_job.size():
			if open_job[c] == jx:
				return c
		return -1

# Time-keeping values
var cores: int = 1 # m, from the task set's config
var elapsed: int = 0 # ticks covered (H for a finished run)
var ended: bool = false # the log contains END
var busy_ticks: int = 0 # summed over cores (core-ticks)
var idle_ticks: int = 0 # summed over cores (core-ticks)
var overhead_ticks: int = 0 # reserved for simulated overhead; always 0 (overhead is only accounted)

# Switching stats
var dispatches: int = 0 # DISPATCH events
var context_switches: int = 0 # job -> different job between consecutive ticks 
var preemptions: int = 0 # context switches away from an unfinished job
var migrations: int = 0 # DISPATCH of a job that already ran (aux > 0) on a different core than last time

# Per-core values, index = core. Totals above are their sums.
var core_busy := PackedInt32Array()
var core_idle := PackedInt32Array()
var core_context_switches := PackedInt32Array()

# Job stats
var released: int = 0
var completed: int = 0
var misses: int = 0
var aborts: int = 0
var resolved: int = 0
var pending_at_horizon: int = 0
var max_tardiness: int = 0
var worst_response: int = -1
var min_laxity: int = 0
var has_laxity: bool = false

# Utilization stats
var u_static: float = 0.0 # sum C/T (display)
var u_static_num: int = 0 # exact fraction num/den in lowest terms ... ->
var u_static_den: int = 1
var u_static_exact: bool = true # ... -> unless the denominator too large
var u_static_per_core: float = 0.0 # u_static / cores, comparable with 1
var u_observed: float = 0.0 # busy / (cores * elapsed)
var u_demand: float = -1.0 # sum of actual e over the trace / (cores * H) (-1 without a trace)

# Context-switch overhead accounting. The schedule is simulated with free
# switches; these values estimate what the switches would have cost.
var ctx_switch_cost: int = 0 # kappa, copied from the task set's config
var switch_overhead_ticks: int = 0 # context_switches * kappa
var u_effective: float = 0.0 # (busy + switch overhead) / (cores * elapsed); can exceed 1
var overhead_ratio: float = 0.0 # switch overhead / (cores * elapsed)
var fits_with_overhead: bool = true # on EVERY core: busy + switch overhead <= elapsed (exact, in ints)
var overhead_misfit_core: int = -1 # first core that does not fit, -1 if all fit

var per_task: Array[TaskStats] = [] # ascending task id

func miss_ratio() -> float:
	return float(misses) / float(resolved) if resolved > 0 else 0.0

func idle_ratio() -> float:
	return float(idle_ticks) / float(cores * elapsed) if elapsed > 0 else 0.0

## The schedule itself was simulated with free switches; this says that a real
## CPU paying kappa ticks per context switch could not have run it in time.
func overhead_note() -> String:
	if fits_with_overhead:
		return ""
	if cores > 1:
		var c := overhead_misfit_core
		var core_overhead := core_context_switches[c] * ctx_switch_cost
		return ("With a context-switch cost of %d tick(s), core %d needs %d ticks of CPU time "
				+ "(%d busy + %d overhead) in %d ticks, so the system would not have been able "
				+ "to fit this schedule.") % [ctx_switch_cost, c, core_busy[c] + core_overhead,
				core_busy[c], core_overhead, elapsed]
	return ("Effective utilization %.3f > 1: with a context-switch cost of %d tick(s), "
			+ "this schedule needs %d ticks of CPU time (%d busy + %d overhead) in %d ticks, "
			+ "so the system would not have been able to fit it.") % [u_effective,
			ctx_switch_cost, busy_ticks + switch_overhead_ticks, busy_ticks,
			switch_overhead_ticks, elapsed]

func get_task_stats(task_id: int) -> TaskStats:
	for s: TaskStats in per_task:
		if s.task_id == task_id:
			return s
	return null

## Computes every metric. `trace` may be null (then u_demand stays -1).
## `elapsed` is the number of executed ticks: engine.now for a live run, or
## H for a finished one (the END record also sets it).
static func compute(ev_log: EventLog, ts: TaskSet, trace: Trace, elapsed_ticks: int) -> Metrics:
	var m := Metrics.new()
	m.elapsed = elapsed_ticks

	# Create one TaskStats per task in ascending id order
	var stats_by_id: Dictionary = {} # task_id -> TaskStats (lookup only)
	for t: TaskSpec in ts.tasks:
		var s := TaskStats.new()
		s.task_id = t.id
		s.laxity_at_release = t.deadline - t.wcet
		m.per_task.append(s)
		stats_by_id[t.id] = s # Maps task id to its stats object

	# Per-job working arrays, in release order.
	var jt := JobTable.new()

	# Segment state, one entry per core (see CoreTable). occupant_is_job tracks
	# what ran on a core in its most recent tick: only DISPATCH (job) and
	# IDLE_BEGIN (idle) change it, because every tick either continues the
	# previous occupant or starts with one of those events.
	m.cores = ts.config.cores
	var ct := CoreTable.new()
	ct.ensure(m.cores - 1)

	for i in ev_log.size():
		var t := ev_log.at(i, EventLog.F_TICK)
		var ty := ev_log.at(i, EventLog.F_TYPE)
		# Unique integer key per job
		var key := (ev_log.at(i, EventLog.F_TASK) << 32) | ev_log.at(i, EventLog.F_JOB)
		
		# Places each record in its corresponding branch (RELEASE, DISPATCH, PREEMPT,
		# COMPLETE, ABORT, MISS, IDLE_BEGIN, or END) based on the event type.
		if ty == SimConst.EV_RELEASE:
			# RELEASE aux = absolute deadline.
			jt.add(key, ev_log.at(i, EventLog.F_TASK), t, ev_log.at(i, EventLog.F_AUX))
		elif ty == SimConst.EV_DISPATCH:
			var c := ev_log.at(i, EventLog.F_CORE)
			ct.ensure(c)
			if ct.idle_open[c] == 1:
				ct.idle[c] += t - ct.idle_start[c]
				ct.idle_open[c] = 0
			if ct.open_job[c] >= 0: # cannot happen in a valid log; close defensively
				_close_segment(m, jt, ct, c, t)
			m.dispatches += 1
			# Job -> job counts (including the next job of the same task, and a
			# job replacing one that just completed or aborted); idle -> job
			# and the very first dispatch do not count as context switches.
			# Counted per core: each core follows the single-core definition.
			if ct.occupant_is_job[c] == 1:
				ct.switches[c] += 1
				m.context_switches += 1
			ct.occupant_is_job[c] = 1
			var jd := jt.find(key)
			# Migration: the job already ran (aux = ticks executed > 0) and
			# its last DISPATCH was on a different core.
			if jd >= 0:
				if ev_log.at(i, EventLog.F_AUX) > 0 and jt.last_core[jd] >= 0 and jt.last_core[jd] != c:
					m.migrations += 1
				jt.last_core[jd] = c
			ct.open_job[c] = jd
			ct.open_start[c] = t
		elif ty == SimConst.EV_PREEMPT:
			m.preemptions += 1
			# Close the bar on whichever core runs this job.
			var cp := ct.core_running(jt.find(key))
			if cp >= 0:
				_close_segment(m, jt, ct, cp, t)
		elif ty == SimConst.EV_COMPLETE:
			var jc := jt.find(key)
			if jc >= 0:
				jt.finish[jc] = t
				var cc := ct.core_running(jc)
				if cc >= 0:
					_close_segment(m, jt, ct, cc, t)
		elif ty == SimConst.EV_ABORT:
			var ja := jt.find(key)
			if ja >= 0:
				jt.abort_tick[ja] = t
				var ca := ct.core_running(ja)
				if ca >= 0: # close segment if aborted job = running job
					_close_segment(m, jt, ct, ca, t)
		elif ty == SimConst.EV_MISS:
			m.misses += 1
			var tid_m := ev_log.at(i, EventLog.F_TASK)
			if stats_by_id.has(tid_m):
				var sm: TaskStats = stats_by_id[tid_m]
				sm.misses += 1
		elif ty == SimConst.EV_IDLE_BEGIN:
			var ci := ev_log.at(i, EventLog.F_CORE)
			ct.ensure(ci)
			if ct.open_job[ci] >= 0: # cannot happen in a valid log
				_close_segment(m, jt, ct, ci, t)
			ct.idle_open[ci] = 1
			ct.idle_start[ci] = t
			ct.occupant_is_job[ci] = 0 # next DISPATCH isn't counted as context switch
		elif ty == SimConst.EV_END:
			m.ended = true
			m.elapsed = t

	# Close whatever is still open at the end of the covered time, on every core.
	for c in ct.size():
		if ct.open_job[c] >= 0:
			_close_segment(m, jt, ct, c, m.elapsed)
		if ct.idle_open[c] == 1:
			ct.idle[c] += m.elapsed - ct.idle_start[c]
			ct.idle_open[c] = 0
	m.core_busy = ct.busy
	m.core_idle = ct.idle
	m.core_context_switches = ct.switches
	for c in ct.size():
		m.idle_ticks += ct.idle[c]

	# A job's deadline is "resolved" once miss detection for it has run. 
	# On a finished log, that's every d <= H (the final pass checks d == H). 
	# On a live log, detection for d == now hasn't run yet, only d <= now - 1 counts.
	var resolve_cutoff := m.elapsed if m.ended else m.elapsed - 1

	# For each job, look up its task's stats and WCET C, then count it as 
	# released and, if its deadline passed the cutoff, as resolved.
	for jx in jt.size():
		var s: TaskStats = stats_by_id[jt.task[jx]]
		var c := ts.get_task(jt.task[jx]).wcet
		var d := jt.deadline[jx]
		s.released += 1
		m.released += 1
		if d <= resolve_cutoff:
			s.resolved += 1
			m.resolved += 1

		# Minimum laxity over the job's decision ticks. Laxity is constant while
		# the job runs and drops by 1 per tick while it waits, so it never
		# increases; the minimum is the value at the LAST tick t_last at which the
		# job was in R at decision time: 
		# lambda_min = d - t_last - (C - x_before), 
		# where x_before = ticks executed before t_last ran.
		var t_last := 0
		var x_before := 0
		var f := jt.finish[jx]
		if f >= 0:
			# Completed: t_last = f - 1 and it ran then, so x_before = e - 1.
			# lambda_min = d - (f-1) - (C - (e-1)) = d - f - C + e.
			var e := jt.executed[jx]
			s.completed += 1
			m.completed += 1
			var response := f - jt.release[jx]
			s.response_sum += response
			s.worst_response = maxi(s.worst_response, response)
			m.worst_response = maxi(m.worst_response, response)
			var tardiness := maxi(0, f - d)
			s.max_tardiness = maxi(s.max_tardiness, tardiness)
			m.max_tardiness = maxi(m.max_tardiness, tardiness)
			t_last = f - 1
			x_before = e - 1
		else:
			if jt.abort_tick[jx] >= 0:
				# Aborted at step 1 of tick t_a, so its last decision tick was t_a - 1.
				s.aborted += 1
				m.aborts += 1
				t_last = jt.abort_tick[jx] - 1
			else:
				# Still unfinished: last decision tick is the last executed tick.
				t_last = m.elapsed - 1
				if m.ended and d > m.elapsed:
					s.pending += 1
					m.pending_at_horizon += 1
			# If its latest segment ended at t_last + 1, it ran during t_last.
			x_before = jt.executed[jx] - (1 if jt.last_end[jx] == t_last + 1 else 0)

		if t_last >= jt.release[jx]:
			var lam := d - t_last - (c - x_before)
			if not s.has_laxity or lam < s.min_laxity:
				s.min_laxity = lam
				s.has_laxity = true
			if not m.has_laxity or lam < m.min_laxity:
				m.min_laxity = lam
				m.has_laxity = true

	# Measure utilization, per core-tick (cores * elapsed).
	m.u_observed = float(m.busy_ticks) / float(m.cores * m.elapsed) if m.elapsed > 0 else 0.0
	_static_utilization(m, ts)
	m.u_static_per_core = m.u_static / float(m.cores)
	if trace != null and trace.horizon > 0:
		m.u_demand = float(trace.total_exec()) / float(m.cores * trace.horizon)
	_switch_overhead(m, ts)
	return m

## Overhead accounting: every context switch (a job replacing a different job;
## idle -> job is free) would have cost kappa ticks. The fit test is exact,
## in integers, and per core: the schedule fits if on every core
## busy + overhead <= elapsed ticks (one core's spare time cannot absorb
## another core's switches). With one core this is the single-core test.
static func _switch_overhead(m: Metrics, ts: TaskSet) -> void:
	m.ctx_switch_cost = ts.config.ctx_switch_cost
	m.switch_overhead_ticks = m.context_switches * m.ctx_switch_cost
	m.fits_with_overhead = true
	m.overhead_misfit_core = -1
	for c in m.core_busy.size():
		if m.core_busy[c] + m.core_context_switches[c] * m.ctx_switch_cost > m.elapsed:
			m.fits_with_overhead = false
			m.overhead_misfit_core = c
			break
	if m.elapsed > 0:
		var core_ticks := float(m.cores * m.elapsed)
		m.u_effective = float(m.busy_ticks + m.switch_overhead_ticks) / core_ticks
		m.overhead_ratio = float(m.switch_overhead_ticks) / core_ticks
		
## Closes the open job bar on core c at end_tick: adds [start, end) to busy
## time (total and per core) and to the job.
static func _close_segment(m: Metrics, jt: JobTable, ct: CoreTable, c: int, end_tick: int) -> void:
	var jx := ct.open_job[c]
	var length := end_tick - ct.open_start[c]
	m.busy_ticks += length
	ct.busy[c] += length
	if jx >= 0:
		jt.executed[jx] += length
		jt.last_end[jx] = end_tick
	ct.open_job[c] = -1

## U = sum C_i / T_i, both as a float and as an exact fraction num/den.
## Fractions are added as num/den + C/T = (num*T + C*den) / (den*T) and
## reduced by the gcd after every step. 
## Overflow guard: num <= 32*den (U <= n because C <= T), so with den <= 1e11 
## and T <= 1e6 every product stays below 3.2e18 < 2^63. 
## Beyond that the exact form is dropped; the float stays valid.
static func _static_utilization(m: Metrics, ts: TaskSet) -> void:
	var num := 0
	var den := 1
	var exact := true
	for t: TaskSpec in ts.tasks:
		m.u_static += float(t.wcet) / float(t.period)
		if not exact:
			continue
		if den > 100_000_000_000:
			exact = false
			continue
		num = num * t.period + t.wcet * den
		den = den * t.period
		var g := IntMath.gcd(num, den)
		num = IntMath.div(num, g)
		den = IntMath.div(den, g)
	m.u_static_exact = exact
	if exact:
		m.u_static_num = num
		m.u_static_den = den
