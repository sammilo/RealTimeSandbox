class_name RunService
extends RefCounted
## Runs one task set under several schedulers for the results screen.
##
## The trace is generated once and replayed by every scheduler, so the rows
## of the comparison differ only because of the schedulers (paired runs).
## For each scheduler the service also computes Metrics, the schedulability
## analysis, and (below a horizon limit) an independent validator check.
## This is the only place that chooses an engine: single-core SimEngine,
## GlobalEngine or PartitionedRunner. The UI never touches engines directly.
##
## Use cases:
##     var entries := RunService.available_runs(task_set.config.cores, RunService.MODE_COMPARE)
##     var batch := RunService.run(task_set, entries)
##     for r: RunService.RunResult in batch.results: print(r.label, " misses: ", r.metrics.misses)

## Mode choices offered by the setup screen.
const MODE_SINGLE := Analysis.MODE_SINGLE # cores = 1
const MODE_GLOBAL := SimConst.MODE_GLOBAL
const MODE_PARTITIONED := SimConst.MODE_PARTITIONED
const MODE_COMPARE := 3 # global EDF, global RM and partitioned EDF on one trace

## Above this horizon the UI asks before running, and validators are skipped.
const INTERACTIVE_HORIZON := 20_000

const VALIDATION_PASSED := 1
const VALIDATION_FAILED := 2
const VALIDATION_SKIPPED := 3

## The outcome of one scheduler.
class RunResult extends RefCounted:
	var label: String = "" # "EDF", "Global RM", "Partitioned EDF", ...
	var mode: int = 0 # MODE_SINGLE, MODE_GLOBAL or MODE_PARTITIONED
	var policy: int = 0
	var weights := PackedInt32Array() # tuned policy only: the weights it ran with
	var ok: bool = false # false if the run could not start
	var error: String = "" # why it could not start, e.g. "not partitionable: task 3 ..."
	var event_log: EventLog = null
	var metrics: Metrics = null
	var analysis: Analysis.Result = null
	var validation: int = 0 # VALIDATION_*
	var validation_errors: Array[String] = []
	var runner: Object = null # SimEngine, GlobalEngine or PartitionedRunner (for Play mode)

## Everything the results screen shows for one Run press.
class RunBatch extends RefCounted:
	var task_set: TaskSet = null
	var trace: Trace = null
	var error: String = "" # set if nothing could run (trace generation failed)
	var results: Array[RunResult] = []
	var master_seed: int = 0
	var task_set_hash: String = ""
	var cores: int = 1
	var horizon: int = 0

	func ok() -> bool:
		return error.is_empty()

## The scheduler entries for a cores/mode choice, in display order.
## Each entry is {"mode": int, "policy": int, "label": String}; the tuned
## entry also carries "weights", read from TunedWeights.PATH (EDF's weights
## until the tuner has been run).
## With 1 core the mode is ignored (single-core).
static func available_runs(cores: int, mode: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if cores <= 1:
		for p: int in [SimConst.POLICY_FIFO, SimConst.POLICY_RM, SimConst.POLICY_EDF, SimConst.POLICY_LLF]:
			out.append(_entry(MODE_SINGLE, p))
		return out
	if mode == MODE_GLOBAL or mode == MODE_COMPARE:
		out.append(_entry(MODE_GLOBAL, SimConst.POLICY_EDF))
		out.append(_entry(MODE_GLOBAL, SimConst.POLICY_RM))
		out.append(_entry(MODE_GLOBAL, SimConst.POLICY_LLF))
		var tuned := _entry(MODE_GLOBAL, SimConst.POLICY_TUNED)
		tuned["weights"] = TunedWeights.read_weights()
		out.append(tuned)
	if mode == MODE_PARTITIONED or mode == MODE_COMPARE:
		out.append(_entry(MODE_PARTITIONED, SimConst.POLICY_EDF))
	return out

static func label_for(mode: int, policy: int) -> String:
	var pname := SimConst.policy_name(policy)
	if mode == MODE_GLOBAL:
		return "Global " + pname
	if mode == MODE_PARTITIONED:
		return "Partitioned " + pname
	return pname

## True if the UI should ask before running (long horizon).
static func needs_confirmation(ts: TaskSet) -> bool:
	return ts.config.horizon > INTERACTIVE_HORIZON

## Runs every entry on one shared trace. `entries` come from available_runs()
## (possibly filtered by the user's checkboxes). Validation runs only when
## `validate` is true and the horizon is at most INTERACTIVE_HORIZON.
static func run(ts: TaskSet, entries: Array[Dictionary], validate: bool = true) -> RunBatch:
	var batch := RunBatch.new()
	batch.task_set = ts
	batch.master_seed = ts.master_seed
	batch.task_set_hash = ts.hash_hex()
	batch.cores = ts.config.cores
	batch.trace = TraceGenerator.generate(ts)
	if not batch.trace.ok():
		batch.error = batch.trace.error
		return batch
	batch.horizon = batch.trace.horizon
	var do_validate := validate and batch.horizon <= INTERACTIVE_HORIZON
	for e: Dictionary in entries:
		var w: PackedInt32Array = e.get("weights", PackedInt32Array())
		batch.results.append(_run_one(ts, batch.trace, e["mode"], e["policy"], do_validate, w))
	return batch

static func _entry(mode: int, policy: int) -> Dictionary:
	return {"mode": mode, "policy": policy, "label": label_for(mode, policy)}

static func _run_one(ts: TaskSet, trace: Trace, mode: int, policy: int, do_validate: bool,
		weights: PackedInt32Array = PackedInt32Array()) -> RunResult:
	var r := RunResult.new()
	r.label = label_for(mode, policy)
	r.mode = mode
	r.policy = policy
	r.weights = weights
	r.analysis = Analysis.analyze(ts, mode, policy)

	var now := 0
	if mode == MODE_SINGLE:
		if ts.config.cores != 1:
			r.error = "single-core schedulers need cores = 1 (task set has %d)" % ts.config.cores
			return r
		var eng := SimEngine.new(ts, trace, SchedulerFactory.create(policy, ts.config.sticky_ties))
		eng.run_to_end()
		r.event_log = eng.event_log
		r.runner = eng
		now = eng.now
	elif mode == MODE_GLOBAL:
		var g := GlobalEngine.create(ts, policy, trace, weights)
		if not g.ok():
			r.error = g.error
			return r
		g.run_to_end()
		r.event_log = g.event_log
		r.runner = g
		now = g.now
	elif mode == MODE_PARTITIONED:
		var p := PartitionedRunner.create(ts, policy, trace)
		if not p.ok():
			r.error = p.error
			return r
		p.run_to_end()
		r.event_log = p.event_log
		r.runner = p
		now = p.now
	else:
		r.error = "unknown mode %d" % mode
		return r

	r.ok = true
	r.metrics = Metrics.compute(r.event_log, ts, trace, now)

	if not do_validate:
		r.validation = VALIDATION_SKIPPED
		return r
	var rep: TraceValidator.Report
	if mode == MODE_SINGLE:
		rep = TraceValidator.validate(ts, trace, r.event_log, policy)
	elif mode == MODE_GLOBAL:
		rep = GlobalValidator.validate(ts, trace, r.event_log, policy, weights)
	else:
		rep = PartitionValidator.validate(ts, trace, r.event_log, policy)
	r.validation = VALIDATION_PASSED if rep.ok() else VALIDATION_FAILED
	r.validation_errors = rep.errors
	return r
