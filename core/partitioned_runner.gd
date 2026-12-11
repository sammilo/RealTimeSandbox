class_name PartitionedRunner
extends RefCounted
## Runs a partitioned schedule on m cores.
##
## Tasks are assigned to cores once, before the run (Partitioner, First-Fit
## Decreasing). Each core with tasks then runs its own single-core SimEngine on
## the rows of the shared trace that belong to its tasks. Every step advances
## all cores by one tick and merges their new records into one log:
##   - job records carry the core their task is assigned to
##   - a core with no tasks logs IDLE_BEGIN at tick 0 and stays idle
##   - the per-core END records are dropped; one END is written at H
## Each step's records are sorted by (tick, type, task, job, core), which keeps
## the merged log in canonical order.
##
## Same driving interface as SimEngine: step(), run_until(), run_to_end(),
## now, finished, event_log.
##
## Use case:
##     var runner := PartitionedRunner.create(task_set, SimConst.POLICY_EDF)
##     if not runner.ok(): print(runner.error)  # e.g. not partitionable
##     else: runner.run_to_end()

var task_set: TaskSet
var trace: Trace # full trace, all tasks
var policy: int = 0
var cores: int = 0
var partition: Partitioner.Result
var core_sets: Array[TaskSet] = [] # per core; null for a core with no tasks
var core_traces: Array[Trace] = [] # per core; null for a core with no tasks
var engines: Array[SimEngine] = [] # per core; null for a core with no tasks
var event_log := EventLog.new() # merged log, all cores
var now: int = 0
var horizon: int = 0
var finished: bool = false
var error: String = "" # set if the run cannot start (policy, trace, partition)

var _merged := PackedInt32Array() # per core: records of its engine log already merged

func ok() -> bool:
	return error.is_empty()

## Builds the runner. Always returns an object; check ok() before running.
## Pass `p_trace` to replay a shared trace (paired comparison with global runs).
static func create(ts: TaskSet, p_policy: int, p_trace: Trace = null) -> PartitionedRunner:
	var r := PartitionedRunner.new()
	r.task_set = ts
	r.policy = p_policy
	r.cores = ts.config.cores
	if p_policy != SimConst.POLICY_EDF:
		r.error = "partitioned mode supports EDF only (got %s)" % SimConst.policy_name(p_policy)
		return r
	r.trace = p_trace if p_trace != null else TraceGenerator.generate(ts)
	if not r.trace.ok():
		r.error = r.trace.error
		return r
	r.horizon = r.trace.horizon
	r.partition = Partitioner.partition_ffd(ts, r.cores)
	if not r.partition.ok:
		r.error = r.partition.error
		return r
	for c in r.cores:
		var ids := r.partition.core_task_ids[c]
		if ids.is_empty():
			r.core_sets.append(null)
			r.core_traces.append(null)
			r.engines.append(null)
		else:
			var sub := Partitioner.core_task_set(ts, ids)
			var sub_trace := Partitioner.filter_trace(r.trace, ids)
			r.core_sets.append(sub)
			r.core_traces.append(sub_trace)
			r.engines.append(SimEngine.new(sub, sub_trace,
					SchedulerFactory.create(p_policy, ts.config.sticky_ties)))
		r._merged.append(0)
	return r

func run_to_end() -> void:
	while step():
		pass

func run_until(tick: int) -> void:
	while now < tick and step():
		pass

## Advances every core by one tick and merges the new records.
## Returns false if the run had already finished or could not start.
func step() -> bool:
	if finished or not ok():
		return false
	var batch: Array[PackedInt32Array] = []
	for c in cores:
		var eng: SimEngine = engines[c]
		if eng == null:
			if now == 0:
				batch.append(PackedInt32Array([0, SimConst.EV_IDLE_BEGIN, 0, 0, 0, c]))
			continue
		eng.step()
		var lg := eng.event_log
		for i in range(_merged[c], lg.size()):
			if lg.at(i, EventLog.F_TYPE) == SimConst.EV_END:
				continue
			batch.append(PackedInt32Array([lg.at(i, EventLog.F_TICK), lg.at(i, EventLog.F_TYPE),
					lg.at(i, EventLog.F_TASK), lg.at(i, EventLog.F_JOB), lg.at(i, EventLog.F_AUX), c]))
		_merged[c] = lg.size()
	# Keys are unique (each task lives on one core; idle records differ by core),
	# so this comparator is a strict total order and stability does not matter.
	batch.sort_custom(func(a: PackedInt32Array, b: PackedInt32Array) -> bool:
		return _record_before(a, b))
	for rec: PackedInt32Array in batch:
		event_log.add(rec[0], rec[1], rec[2], rec[3], rec[4], rec[5])
	now += 1
	if now >= horizon:
		event_log.add(horizon, SimConst.EV_END, 0, 0, 0, 0)
		finished = true
	return true

## Canonical order (tick, type, task, job, core) for 6-int records.
static func _record_before(a: PackedInt32Array, b: PackedInt32Array) -> bool:
	for f in [EventLog.F_TICK, EventLog.F_TYPE, EventLog.F_TASK, EventLog.F_JOB, EventLog.F_CORE]:
		if a[f] != b[f]:
			return a[f] < b[f]
	return false

## Per-core metrics, from each core's own single-core log. A core with no tasks
## gets a Metrics object that is idle for the whole elapsed time.
func core_metrics() -> Array[Metrics]:
	var out: Array[Metrics] = []
	if not ok():
		return out
	for c in cores:
		var eng: SimEngine = engines[c]
		if eng == null:
			var idle := Metrics.new()
			idle.elapsed = now
			idle.ended = finished
			idle.idle_ticks = now
			idle.ctx_switch_cost = task_set.config.ctx_switch_cost
			out.append(idle)
		else:
			out.append(Metrics.compute(eng.event_log, core_sets[c], core_traces[c], eng.now))
	return out

## Run totals across cores. Counts are summed; maxima are taken over cores.
## Utilizations are per core-tick: busy / (m * elapsed).
## migrations is always 0: a partitioned job never leaves its core.
## fits_with_overhead holds only if every core fits its own switch overhead.
func totals() -> Dictionary:
	var t := {
		"elapsed": now, "busy_ticks": 0, "idle_ticks": 0, "dispatches": 0,
		"context_switches": 0, "preemptions": 0, "migrations": 0, "misses": 0,
		"aborts": 0, "released": 0, "completed": 0, "resolved": 0,
		"pending_at_horizon": 0, "max_tardiness": 0, "worst_response": -1,
		"switch_overhead_ticks": 0, "fits_with_overhead": true,
		"u_observed": 0.0, "u_effective": 0.0,
	}
	for m: Metrics in core_metrics():
		for key: String in ["busy_ticks", "idle_ticks", "dispatches", "context_switches",
				"preemptions", "misses", "aborts", "released", "completed", "resolved",
				"pending_at_horizon", "switch_overhead_ticks"]:
			t[key] += m.get(key)
		t["max_tardiness"] = maxi(t["max_tardiness"], m.max_tardiness)
		t["worst_response"] = maxi(t["worst_response"], m.worst_response)
		if not m.fits_with_overhead:
			t["fits_with_overhead"] = false
	var core_ticks := cores * now
	if core_ticks > 0:
		t["u_observed"] = float(t["busy_ticks"]) / float(core_ticks)
		t["u_effective"] = float(t["busy_ticks"] + t["switch_overhead_ticks"]) / float(core_ticks)
	return t
