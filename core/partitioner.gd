class_name Partitioner
extends RefCounted
## Assigns tasks to cores for partitioned scheduling (First-Fit Decreasing).
##
## Order: tasks by utilization C/T, highest first; equal utilizations by lower
## task id, so the order is strict. Each task goes on the lowest-numbered core
## where it passes the admission test together with the tasks already there.
##
## Admission test for one core (EDF):
##   - every task on the core has D = T: exact test  sum C/T <= 1
##   - otherwise:                        density test sum C/D <= 1 (sufficient only)
## Sums are exact fractions in integers. Only if a denominator would exceed
## FRACTION_LIMIT does the test fall back to a conservative float comparison.
##
## Use case:
##     var part := Partitioner.partition_ffd(task_set, task_set.config.cores)
##     if not part.ok: print(part.error)

## Largest denominator the exact fraction sums may reach (2^57). With every
## partial sum kept <= 1, all intermediate products stay below 2^63.
const FRACTION_LIMIT := 144115188075855872

## Result of partitioning. task_core and core_task_ids are filled only if ok.
class Result extends RefCounted:
	var ok: bool = false
	var cores: int = 0
	var task_core: Dictionary = {} # task id -> core (lookup only, never iterated)
	var core_task_ids: Array[PackedInt32Array] = [] # per core, ascending task ids
	var failed_task_id: int = 0 # first task that fit on no core (0 if ok)
	var error: String = ""

	func core_of(task_id: int) -> int:
		return task_core.get(task_id, -1)

static func partition_ffd(ts: TaskSet, m: int) -> Result:
	var res := Result.new()
	res.cores = m
	var placed: Array = [] # per core: Array of TaskSpec placed so far
	for c in m:
		placed.append([])
	for t: TaskSpec in ffd_order(ts):
		var core := -1
		for c in m:
			var candidate: Array = (placed[c] as Array).duplicate()
			candidate.append(t)
			if fits(candidate):
				core = c
				break
		if core < 0:
			res.failed_task_id = t.id
			res.error = "not partitionable: task %d (C=%d, T=%d, D=%d) fits on none of the %d cores" \
					% [t.id, t.wcet, t.period, t.deadline, m]
			return res
		(placed[core] as Array).append(t)
		res.task_core[t.id] = core
	for c in m:
		var ids := PackedInt32Array()
		for t: TaskSpec in placed[c]:
			ids.append(t.id)
		ids.sort() # ids are unique ints, so plain sorting is deterministic
		res.core_task_ids.append(ids)
	res.ok = true
	return res

## Tasks in First-Fit Decreasing order. Utilizations are compared by
## cross-multiplying (C_a * T_b vs C_b * T_a), never as floats; products are
## at most 10^12. Ties go to the lower id, so the comparator is a strict total
## order and sort stability does not matter.
static func ffd_order(ts: TaskSet) -> Array[TaskSpec]:
	var order: Array[TaskSpec] = []
	for t: TaskSpec in ts.tasks:
		order.append(t)
	order.sort_custom(func(a: TaskSpec, b: TaskSpec) -> bool:
		var lhs := a.wcet * b.period
		var rhs := b.wcet * a.period
		if lhs != rhs:
			return lhs > rhs # higher utilization first
		return a.id < b.id)
	return order

## Admission test for the tasks on one core (see class comment).
static func fits(tasks: Array) -> bool:
	var implicit := true
	for t: TaskSpec in tasks:
		if t.deadline != t.period:
			implicit = false
	# Running sum num/den, reduced, adding c/d one task at a time:
	#   num/den + c/d = (num * (d/g) + c * (den/g)) / (den/g * d),  g = gcd(den, d)
	# The new denominator den/g * d is checked against FRACTION_LIMIT first.
	# num <= den and c <= d keep both products <= the new denominator.
	var num := 0
	var den := 1
	for t: TaskSpec in tasks:
		var c := t.wcet
		var d := t.period if implicit else t.deadline
		var g := IntMath.gcd(den, d)
		var a := IntMath.div(den, g)
		if a > IntMath.div(FRACTION_LIMIT, d):
			return _fits_float(tasks, implicit)
		num = num * IntMath.div(d, g) + c * a
		den = a * d
		var r := IntMath.gcd(num, den)
		num = IntMath.div(num, r)
		den = IntMath.div(den, r)
		if num > den: # partial sum > 1; terms are positive, so it can only grow
			return false
	return true

## Fallback for huge denominators only. Conservative: requires a small margin
## below 1, so float rounding can never accept a core that does not fit (it may
## occasionally reject one that fits exactly).
static func _fits_float(tasks: Array, implicit: bool) -> bool:
	var s := 0.0
	for t: TaskSpec in tasks:
		s += float(t.wcet) / float(t.period if implicit else t.deadline)
	return s <= 1.0 - 1e-9

## A single-core copy of `ts` holding only the tasks in `ids`: same seed and
## config, cores = 1, and the full task set's horizon written explicitly (an
## "auto" horizon would otherwise be recomputed from the subset's periods).
static func core_task_set(ts: TaskSet, ids: PackedInt32Array) -> TaskSet:
	var d := ts.to_dict()
	var kept: Array = []
	for td: Dictionary in d["tasks"]:
		if ids.has(int(td["id"])):
			kept.append(td)
	d["tasks"] = kept
	var cfg: Dictionary = d["config"]
	cfg["cores"] = 1
	cfg["horizon"] = ts.config.horizon
	var res := TaskSetIO.parse_dict(d, ts.name)
	if not res.ok():
		push_error("core_task_set: %s" % res.error_text())
		return null
	return res.task_set

## The rows of `trace` whose task is in `ids`, in the original order (still
## sorted by release, task, job). Per-task random streams mean these rows are
## exactly what the subset would generate, so paired comparisons still hold.
static func filter_trace(trace: Trace, ids: PackedInt32Array) -> Trace:
	var out := Trace.new()
	out.horizon = trace.horizon
	for i in trace.size():
		if ids.has(trace.at(i, Trace.F_TASK)):
			out.data.append_array(trace.data.slice(i * Trace.WIDTH, (i + 1) * Trace.WIDTH))
	return out
