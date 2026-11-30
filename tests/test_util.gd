extends RefCounted
## Shared helpers for the test suites (static functions only).

const G1_PATH := "res://data/tasksets/g1_ll_counterexample.json"
const HARMONIC_PATH := "res://data/tasksets/harmonic_full.json"
const SPORADIC_PATH := "res://data/tasksets/sporadic_demo.json"
const GOLDEN_G1_PATH := "res://tests/golden/g1_expected.json"

static func load_set(path: String) -> TaskSet:
	var res := TaskSetIO.load_file(path)
	if not res.ok():
		push_error(res.error_text())
		return null
	return res.task_set

static func with_overrides(ts: TaskSet, overrides: Dictionary) -> TaskSet:
	var res := TaskSetIO.with_overrides(ts, overrides)
	if not res.ok():
		push_error(res.error_text())
		return null
	return res.task_set

## Runs a task set to the end under one policy. Pass `trace` to replay a
## shared trace (paired comparison); otherwise it is generated from the seed.
static func run(ts: TaskSet, policy: int, trace: Trace = null) -> SimEngine:
	var tr := trace if trace != null else TraceGenerator.generate(ts)
	var engine := SimEngine.new(ts, tr, SchedulerFactory.create(policy, ts.config.sticky_ties))
	engine.run_to_end()
	return engine

static func metrics_of(engine: SimEngine) -> Metrics:
	return Metrics.compute(engine.event_log, engine.task_set, engine.trace, engine.now)

static func validate(engine: SimEngine) -> TraceValidator.Report:
	return TraceValidator.validate(engine.task_set, engine.trace, engine.event_log,
			engine.scheduler.policy_id())

## Job segments as plain [start, end, task, job] int arrays; idle excluded.
static func job_segments(ev_log: EventLog) -> Array:
	var out: Array = []
	for seg: PackedInt32Array in ev_log.segments():
		if seg[EventLog.SEG_TASK] != 0:
			out.append(Array(seg.slice(0, 4)))
	return out

## Idle stretches as [start, end] int arrays.
static func idle_segments(ev_log: EventLog) -> Array:
	var out: Array = []
	for seg: PackedInt32Array in ev_log.segments():
		if seg[EventLog.SEG_TASK] == 0:
			out.append([seg[EventLog.SEG_START], seg[EventLog.SEG_END]])
	return out

## All records of the given event types as [tick, type, task, job, aux].
static func events_of(ev_log: EventLog, types: Array) -> Array:
	var out: Array = []
	for i in ev_log.size():
		if types.has(ev_log.at(i, EventLog.F_TYPE)):
			out.append([ev_log.at(i, 0), ev_log.at(i, 1), ev_log.at(i, 2), ev_log.at(i, 3), ev_log.at(i, 4)])
	return out

## Converts JSON numbers (floats) to ints, recursively through arrays.
static func ints(v: Variant) -> Variant:
	if typeof(v) == TYPE_FLOAT:
		return int(v)
	if typeof(v) == TYPE_ARRAY:
		var out: Array = []
		for item: Variant in v:
			out.append(ints(item))
		return out
	return v

static func read_json(path: String) -> Variant:
	var text := FileAccess.get_file_as_string(path)
	return JSON.parse_string(text)

## Exact test of U <= 1 in integers: sum C*(Hp/T) <= Hp.
## Returns -1 if U < 1, 0 if U == 1, +1 if U > 1, or 2 if Hp is too large.
static func compare_u_to_one(ts: TaskSet) -> int:
	var hp := ts.hyperperiod(SimConst.MAX_HORIZON_LIMIT)
	if hp < 0:
		return 2
	var demand := 0
	for t: TaskSpec in ts.tasks:
		demand += t.wcet * IntMath.div(hp, t.period)
	if demand < hp:
		return -1
	if demand == hp:
		return 0
	return 1

## Deterministic random task set for property tests. Options:
##   max_tasks (5), c_max_permille (500: C <= T/2), constrained (false: D = T),
##   sporadic (false), random_exec (false), phases (false), miss_policy ("continue"),
##   sticky_ties (true).
## Periods come from a harmonic-friendly list so hyperperiods stay small.
static func random_task_set(set_seed: int, opts: Dictionary = {}) -> TaskSet:
	var s := RandStream.new(RandStream.derive_seed(set_seed, SimConst.PURPOSE_TASKGEN, 0))
	var periods := [10, 20, 25, 40, 50, 100]
	var n := s.range_int(2, int(opts.get("max_tasks", 5)))
	var c_permille := int(opts.get("c_max_permille", 500))
	var tasks: Array = []
	var any_sporadic := false
	for i in n:
		var period: int = periods[s.range_int(0, periods.size() - 1)]
		var c_hi := maxi(1, IntMath.div(period * c_permille, 1000))
		var c := s.range_int(1, mini(c_hi, period))
		var dl := s.range_int(c, period) if opts.get("constrained", false) else period
		var task := {"id": i + 1, "type": "periodic", "C": c, "T": period, "D": dl}
		if opts.get("phases", false):
			task["phase"] = s.range_int(0, 10)
		if opts.get("sporadic", false) and s.range_int(0, 2) == 0:
			task["type"] = "sporadic"
			task["arrival_model"] = {"kind": "uniform_extra", "max_extra": s.range_int(0, period)}
			any_sporadic = true
		if opts.get("random_exec", false) and c > 1:
			task["exec_model"] = {"kind": "uniform", "min": 1, "max": c}
		tasks.append(task)
	var config := {
		"horizon": "auto", # "auto" needs all-periodic tasks ->
		"miss_policy": opts.get("miss_policy", "continue"),
		"sticky_ties": opts.get("sticky_ties", true),
	}
	if any_sporadic:
		config["horizon"] = 300   # -> so sporadic sets get an explicit horizon
	var doc := {"version": 1, "name": "random_%d" % set_seed, "seed": set_seed, "config": config, "tasks": tasks}
	var res := TaskSetIO.parse_dict(doc, "random")
	if not res.ok():
		push_error(res.error_text())
		return null
	return res.task_set
