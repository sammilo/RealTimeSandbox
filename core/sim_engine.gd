class_name SimEngine
extends RefCounted
## Single-core, discrete-time simulation engine.
##
## Pure logic: no Node, no signals, no threads, no clock, no RNG.
## Time advances ONLY through step(); each call executes exactly one tick
## [now, now+1). A UI may call step() any number of times per frame, pause, or
## single-step: the event log is identical in every case.
##
## Use cases:
##     var engine := SimEngine.create(task_set, SimConst.POLICY_EDF)
##     engine.run_to_end()
##     var m := Metrics.compute(engine.event_log, task_set, engine.trace, engine.now)

# Previous tick occupant.
const PREV_UNSET := 0 # before tick 0
const PREV_IDLE := 1
const PREV_JOB := 2

var task_set: TaskSet
var trace: Trace
var scheduler: Scheduler
var event_log := EventLog.new()

var now: int = 0 # boundary before the next tick to execute
var horizon: int = 0 # H: ticks 0 -> H-1 are executed
var finished: bool = false # set after the final miss pass and END at now == H

var ready: Array[Job] = [] # ready set R in canonical (task_id, job_index) order
var jobs: Array[Job] = [] # every released job, in release order (for views)

# Actual execution times, indexed by trace position. 
# Kept here so schedulers cannot read them.
var _exec_actual := PackedInt32Array()
var _next_trace: int = 0 # next trace row to release
var _prev_kind: int = PREV_UNSET
var _prev_job: Job = null
var _abort_on_miss: bool = false

## Builds the engine for an existing trace. Pass the same trace to several
## engines for paired policy comparisons (spec D4).
func _init(p_task_set: TaskSet, p_trace: Trace, p_scheduler: Scheduler) -> void:
	task_set = p_task_set
	trace = p_trace
	scheduler = p_scheduler
	horizon = trace.horizon
	_abort_on_miss = task_set.config.miss_policy == SimConst.MISS_ABORT
	assert(task_set.config.cores == 1, "Single core support only")
	# ctx_switch_cost (kappa) is not simulated: it only feeds the overhead
	# accounting in Metrics, so engine ignores it.
	assert(trace.ok() and horizon >= 1, "Trace must be generated without error")
	_exec_actual.resize(trace.size())
	for i in trace.size():
		_exec_actual[i] = trace.at(i, Trace.F_EXEC)

## Convenience: generate the trace and the scheduler from the task set's config.
## Returns null if trace generation fails.
static func create(ts: TaskSet, policy: int) -> SimEngine:
	# This engine is single-core. The assert in _init() is removed in release
	# builds, so refuse multi-core task sets here as well.
	if ts.config.cores != 1:
		push_error("SimEngine is single-core; task set has %d cores" % ts.config.cores)
		return null
	var tr := TraceGenerator.generate(ts)
	if not tr.ok():
		push_error(tr.error)
		return null
	return SimEngine.new(ts, tr, SchedulerFactory.create(policy, ts.config.sticky_ties))

func run_to_end() -> void:
	while not finished:
		step()

## Runs until `now` reaches `tick` (or the horizon). Useful for UI scrubbing:
## re-create the engine and run_until(t) to show the state at time t.
func run_until(tick: int) -> void:
	while not finished and now < tick:
		step()

## Executes one tick [now, now+1) in the exact order defined in spec doc.
## Returns false if the run had already finished.
func step() -> bool:
	if finished:
		return false

	# 1. MISS (and ABORT) detection, before anything else at this boundary.
	_detect_misses()

	# 2. RELEASE all trace jobs with r==now.
	_release_jobs()

	# 3. SELECT. `running` is the previous tick's job only if it is still ready.
	# A job that completed or was aborted cannot be "running" any more.
	var running: Job = null
	if _prev_kind == PREV_JOB and _prev_job.in_ready:
		running = _prev_job
	var sel: Job = scheduler.pick_next(ready, running, now)
	if sel != null and not sel.in_ready:
		push_error("scheduler %s returned a job that is not ready: %s" % [scheduler.policy_name(), sel.label()])

	# 4. LOG the decision (PREEMPT / DISPATCH / IDLE_BEGIN).
	_log_decision(sel)

	# 5. EXECUTE one tick.
	_execute(sel)

	# 6. Advance time.
	now += 1
	if sel != null:
		_prev_kind = PREV_JOB
		_prev_job = sel
	else:
		_prev_kind = PREV_IDLE
		_prev_job = null

	if now >= horizon:
		_finalize()
	return true

## A job is late if it is still unfinished at the boundary t==d, 
## so the check is d <= now. A job that completed exactly at d was removed from 
## R at the end of tick d-1 and is on time.
func _detect_misses() -> void:
	var missed_now: Array[Job] = []
	for j: Job in ready: # canonical order => canonical MISS order
		if j.deadline <= now and not j.missed:
			j.missed = true
			event_log.add(now, SimConst.EV_MISS, j.task_id, j.job_index, j.remaining_wcet())
			missed_now.append(j)
	# Under "abort", every newly late job is removed. All MISS records are
	# written first, then all ABORT records, to keep the canonical type order.
	if _abort_on_miss:
		for j: Job in missed_now:
			event_log.add(now, SimConst.EV_ABORT, j.task_id, j.job_index, j.executed)
			j.aborted = true
			j.in_ready = false
			ready.erase(j)

## The trace is sorted by (r, task_id, job_index), so all
## releases at `now` are consecutive rows starting at _next_trace.
func _release_jobs() -> void:
	while _next_trace < trace.size() and trace.at(_next_trace, Trace.F_RELEASE) == now:
		var i := _next_trace
		var spec := task_set.get_task(trace.at(i, Trace.F_TASK))
		var j := Job.new(spec.id, trace.at(i, Trace.F_JOB), now,
				trace.at(i, Trace.F_DEADLINE), spec.wcet, spec.period, i)
		j.in_ready = true
		_insert_ready(j)
		jobs.append(j)
		event_log.add(now, SimConst.EV_RELEASE, j.task_id, j.job_index, j.deadline)
		_next_trace += 1

## Keeps R sorted by (task_id, job_index) with a linear insertion (n <= 32
## tasks, so a scan is cheap + no stability concerns).
func _insert_ready(j: Job) -> void:
	var idx := ready.size()
	for i in ready.size():
		var o: Job = ready[i]
		if o.task_id > j.task_id or (o.task_id == j.task_id and o.job_index > j.job_index):
			idx = i
			break
	ready.insert(idx, j)

## Events are written only when the occupant changes:
##   job -> different job : PREEMPT(old) if old is still ready, then DISPATCH(new)
##   idle/start -> job    : DISPATCH(new) (not a context switch)
##   job/start -> idle    : IDLE_BEGIN
## DISPATCH aux = ticks already executed (0 = first start, > 0 = resume).
func _log_decision(sel: Job) -> void:
	if sel != null:
		if _prev_kind != PREV_JOB or sel != _prev_job:
			if _prev_kind == PREV_JOB and _prev_job.in_ready:
				event_log.add(now, SimConst.EV_PREEMPT, _prev_job.task_id, _prev_job.job_index, 0)
			event_log.add(now, SimConst.EV_DISPATCH, sel.task_id, sel.job_index, sel.executed)
	elif _prev_kind != PREV_IDLE:
		event_log.add(now, SimConst.EV_IDLE_BEGIN, 0, 0, 0)

## The job is complete when executed == e (its hidden actual execution time). 
## Its finish time is the END of this tick, f = now + 1, so
## the COMPLETE record carries tick f and aux = f - d (>0 late, <=0 on time).
func _execute(sel: Job) -> void:
	if sel == null:
		return
	sel.executed += 1
	if sel.executed == _exec_actual[sel.trace_pos]:
		sel.finish = now + 1
		sel.in_ready = false
		ready.erase(sel)
		event_log.add(sel.finish, SimConst.EV_COMPLETE, sel.task_id, sel.job_index,
				sel.finish - sel.deadline)

## After the last tick (now == H): run miss detection once more, so jobs whose
## deadline equals H are flagged, then write END.
func _finalize() -> void:
	_detect_misses()
	event_log.add(horizon, SimConst.EV_END, 0, 0, 0)
	finished = true
