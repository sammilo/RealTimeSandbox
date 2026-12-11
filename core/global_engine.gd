class_name GlobalEngine
extends RefCounted
## Global multi-core engine: one shared ready set, m cores (global EDF, RM,
## LLF and the tuned weighted-priority policy).
##
## Pure logic like SimEngine: no Node, signals, threads, clock or RNG. Time
## advances only through step(), one tick [now, now+1) per call, so the log
## does not depend on how a UI steps the run.
##
## Each step:
##   1. MISS (and ABORT) detection; an aborted running job frees its core
##   2. RELEASE all trace jobs with r == now
##   3. SELECT the m most urgent ready jobs (Scheduler.select_m)
##   4. ASSIGN cores: a selected job that is already running keeps its core;
##      the other selected jobs, most urgent first, go back to their last core
##      if it is free, otherwise to the lowest-numbered free core
##   5. LOG per core: PREEMPT (job lost its core unfinished), DISPATCH
##      (aux = ticks executed), IDLE_BEGIN (core became idle)
##   6. EXECUTE one tick on every busy core; COMPLETE at tick + 1
## Each batch of records is sorted by (tick, type, task, job, core) before it
## is appended, which keeps the log in canonical order. With m = 1 the log is
## identical to SimEngine's.
##
## Use case:
##     var engine := GlobalEngine.create(task_set, SimConst.POLICY_EDF)
##     if not engine.ok(): print(engine.error)
##     else: engine.run_to_end()

const PREV_UNSET := 0 # before tick 0
const PREV_IDLE := 1
const PREV_JOB := 2

var task_set: TaskSet
var trace: Trace
var scheduler: Scheduler
var event_log := EventLog.new()
var cores: int = 0 # m
var now: int = 0
var horizon: int = 0
var finished: bool = false
var error: String = "" # set if the run cannot start (policy or trace)

var ready: Array[Job] = [] # shared ready set, canonical (task_id, job_index) order
var jobs: Array[Job] = [] # every released job, in release order (for views)

# Actual execution times, indexed by trace position and hidden from schedulers.
var _exec_actual := PackedInt32Array()
var _next_trace: int = 0
var _abort_on_miss: bool = false
var _prev_kind := PackedInt32Array() # per core: what occupied it in the previous tick
var _prev_job: Array[Job] = [] # per core: job of the previous tick (may have finished since)

func ok() -> bool:
	return error.is_empty()

## Policies the global engine (and GlobalValidator) accept.
const POLICIES := [SimConst.POLICY_EDF, SimConst.POLICY_RM, SimConst.POLICY_LLF, SimConst.POLICY_TUNED]

## Builds the engine. Always returns an object; check ok() before running.
## Pass `p_trace` to replay a shared trace (paired comparison with other runs).
## `weights` is used only by POLICY_TUNED (empty = EDF's weights).
static func create(ts: TaskSet, policy: int, p_trace: Trace = null,
		weights: PackedInt32Array = PackedInt32Array()) -> GlobalEngine:
	var e := GlobalEngine.new()
	e.task_set = ts
	e.cores = ts.config.cores
	if not POLICIES.has(policy):
		e.error = "global mode supports EDF, RM, LLF and Tuned only (got %s)" % SimConst.policy_name(policy)
		return e
	if policy == SimConst.POLICY_TUNED and not weights.is_empty() and not TunedWeights.is_valid(weights):
		e.error = "tuned weights must be %d ints in [%d, %d]" % [TunedWeights.COUNT, TunedWeights.W_MIN, TunedWeights.W_MAX]
		return e
	e.trace = p_trace if p_trace != null else TraceGenerator.generate(ts)
	if not e.trace.ok():
		e.error = e.trace.error
		return e
	e.horizon = e.trace.horizon
	e.scheduler = SchedulerFactory.create(policy, ts.config.sticky_ties, weights)
	e._abort_on_miss = ts.config.miss_policy == SimConst.MISS_ABORT
	e._exec_actual.resize(e.trace.size())
	for i in e.trace.size():
		e._exec_actual[i] = e.trace.at(i, Trace.F_EXEC)
	for c in e.cores:
		e._prev_kind.append(PREV_UNSET)
		e._prev_job.append(null)
	return e

func run_to_end() -> void:
	while step():
		pass

func run_until(tick: int) -> void:
	while now < tick and step():
		pass

## Executes one tick on all cores. Returns false if the run had already
## finished or could not start.
func step() -> bool:
	if finished or not ok():
		return false
	_detect_misses()
	_release_jobs()
	var selected := scheduler.select_m(ready, now, cores)
	var assigned := _assign_cores(selected)
	_log_decisions(assigned)
	_update_job_cores(assigned)
	_execute(assigned)
	now += 1
	for c in cores:
		_prev_kind[c] = PREV_JOB if assigned[c] != null else PREV_IDLE
		_prev_job[c] = assigned[c]
	if now >= horizon:
		_finalize()
	return true

## A job is late if unfinished at t == d. MISS records use core 0 (a miss is
## not tied to a core). Under "abort" the job is removed; an ABORT of a running
## job carries its core, which is then free for this tick's selection.
func _detect_misses() -> void:
	var missed_now: Array[Job] = []
	for j: Job in ready: # canonical order => canonical MISS order
		if j.deadline <= now and not j.missed:
			j.missed = true
			event_log.add(now, SimConst.EV_MISS, j.task_id, j.job_index, j.remaining_wcet())
			missed_now.append(j)
	if _abort_on_miss:
		for j: Job in missed_now:
			event_log.add(now, SimConst.EV_ABORT, j.task_id, j.job_index, j.executed, maxi(j.core, 0))
			j.aborted = true
			j.in_ready = false
			j.core = -1
			ready.erase(j)

## Same as SimEngine: consecutive trace rows with r == now.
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

func _insert_ready(j: Job) -> void:
	var idx := ready.size()
	for i in ready.size():
		var o: Job = ready[i]
		if o.task_id > j.task_id or (o.task_id == j.task_id and o.job_index > j.job_index):
			idx = i
			break
	ready.insert(idx, j)

## Core assignment rule. Returns one entry per core: the job to run there this
## tick, or null to idle. `selected` is most urgent first, and has at most m
## jobs, so a free core always exists for each job still to place.
func _assign_cores(selected: Array[Job]) -> Array[Job]:
	var out: Array[Job] = []
	for c in cores:
		out.append(null)
	# 1. Selected jobs that are already running keep their core.
	for c in cores:
		var p: Job = _prev_job[c]
		if p != null and p.in_ready and selected.has(p):
			out[c] = p
	# 2. The rest, most urgent first: last core if free, else lowest free core.
	for j: Job in selected:
		if out.has(j):
			continue
		if j.last_core >= 0 and out[j.last_core] == null:
			out[j.last_core] = j
		else:
			out[out.find(null)] = j
	return out

## Per-core records for this tick: PREEMPT for a job that lost its core while
## unfinished; DISPATCH for a job starting or resuming on a core; IDLE_BEGIN for
## a core that becomes idle. Same rules as SimEngine, applied per core.
func _log_decisions(assigned: Array[Job]) -> void:
	var batch: Array[PackedInt32Array] = []
	for c in cores:
		var p: Job = _prev_job[c]
		var o: Job = assigned[c]
		if _prev_kind[c] == PREV_JOB and p.in_ready and o != p:
			batch.append(PackedInt32Array([now, SimConst.EV_PREEMPT, p.task_id, p.job_index, 0, c]))
		if o != null:
			if _prev_kind[c] != PREV_JOB or o != p:
				batch.append(PackedInt32Array([now, SimConst.EV_DISPATCH, o.task_id, o.job_index, o.executed, c]))
		elif _prev_kind[c] != PREV_IDLE:
			batch.append(PackedInt32Array([now, SimConst.EV_IDLE_BEGIN, 0, 0, 0, c]))
	_append_sorted(batch)

## Keeps Job.core / Job.last_core in step with the assignment, so the sticky
## rule sees which jobs are running at the next selection.
func _update_job_cores(assigned: Array[Job]) -> void:
	for c in cores:
		var p: Job = _prev_job[c]
		if p != null and p.in_ready and not assigned.has(p):
			p.core = -1 # preempted
	for c in cores:
		var o: Job = assigned[c]
		if o != null:
			o.core = c
			o.last_core = c

## One tick on every busy core. A job completes when it has run its actual
## execution time; COMPLETE is stamped f = now + 1 with aux = f - d.
func _execute(assigned: Array[Job]) -> void:
	var batch: Array[PackedInt32Array] = []
	for c in cores:
		var o: Job = assigned[c]
		if o == null:
			continue
		o.executed += 1
		if o.executed == _exec_actual[o.trace_pos]:
			o.finish = now + 1
			o.in_ready = false
			o.core = -1
			ready.erase(o)
			batch.append(PackedInt32Array([o.finish, SimConst.EV_COMPLETE, o.task_id, o.job_index,
					o.finish - o.deadline, c]))
	_append_sorted(batch)

## After the last tick: final miss pass at H, then END.
func _finalize() -> void:
	_detect_misses()
	event_log.add(horizon, SimConst.EV_END, 0, 0, 0, 0)
	finished = true

## Sorts a batch by (tick, type, task, job, core) and appends it. Keys within a
## batch are unique (a job appears at most once per type; idle records differ by
## core), so the comparator is a strict total order.
func _append_sorted(batch: Array[PackedInt32Array]) -> void:
	batch.sort_custom(func(a: PackedInt32Array, b: PackedInt32Array) -> bool:
		for f in [EventLog.F_TICK, EventLog.F_TYPE, EventLog.F_TASK, EventLog.F_JOB, EventLog.F_CORE]:
			if a[f] != b[f]:
				return a[f] < b[f]
		return false)
	for rec: PackedInt32Array in batch:
		event_log.add(rec[0], rec[1], rec[2], rec[3], rec[4], rec[5])
