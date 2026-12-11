class_name Analysis
extends RefCounted
## Schedulability analysis for the report shown above the results.
##
## Every check has a kind, and the kind decides what passing or failing means:
##   KIND_EXACT       pass -> schedulable,   fail -> not schedulable
##   KIND_SUFFICIENT  pass -> schedulable,   fail -> inconclusive
##   KIND_NECESSARY   pass -> inconclusive,  fail -> not schedulable
## A scheduler's overall verdict: not schedulable if any check says so;
## otherwise schedulable if any check says so; otherwise inconclusive.
##
## Sporadic tasks are analyzed at their worst case (periodic with period T).
## All comparisons use exact integer fractions. Only if a denominator would
## exceed FRACTION_LIMIT does a test fall back to a float comparison, with a
## margin chosen so the fallback can only make a verdict weaker, never wrong.
##
## Use case:
##     var result := Analysis.analyze(task_set, SimConst.MODE_GLOBAL, SimConst.POLICY_EDF)
##     print(result.verdict_text())
##     for c: Analysis.Check in result.checks: print(c.name, ": ", c.detail)

const VERDICT_SCHEDULABLE := 1
const VERDICT_NOT_SCHEDULABLE := 2
const VERDICT_INCONCLUSIVE := 3
const VERDICT_NAMES := ["?", "schedulable", "not schedulable", "inconclusive"]

const KIND_EXACT := 1
const KIND_SUFFICIENT := 2
const KIND_NECESSARY := 3
const KIND_NAMES := ["?", "exact", "sufficient", "necessary"]

## Mode value for single-core runs (cores = 1). Multi-core runs use
## SimConst.MODE_GLOBAL or SimConst.MODE_PARTITIONED.
const MODE_SINGLE := 0

## Largest denominator kept exact (2^57); see _frac_add().
const FRACTION_LIMIT := 144115188075855872
const FLOAT_MARGIN := 1e-9

## One test and its outcome
class Check extends RefCounted:
	var name: String = "" # e.g. "Utilization", "RM response-time analysis"
	var kind: int = 0 # KIND_*
	var passed: bool = false
	var verdict: int = 0 # VERDICT_*, derived from kind and passed
	var detail: String = "" # human-readable numbers, e.g. "U = 34/35 (0.971) <= 1"
	var task_id: int = 0 # the task the result points at (0 = whole set)

	func kind_name() -> String:
		return Analysis.KIND_NAMES[kind]

## All checks that apply to one scheduler.
class Result extends RefCounted:
	var checks: Array[Check] = []
	var response_times: Array[Dictionary] = [] # RM only: {task_id, response, schedulable}

	func verdict() -> int:
		var any_yes := false
		for c: Check in checks:
			if c.verdict == Analysis.VERDICT_NOT_SCHEDULABLE:
				return Analysis.VERDICT_NOT_SCHEDULABLE
			if c.verdict == Analysis.VERDICT_SCHEDULABLE:
				any_yes = true
		return Analysis.VERDICT_SCHEDULABLE if any_yes else Analysis.VERDICT_INCONCLUSIVE

	func verdict_text() -> String:
		return Analysis.VERDICT_NAMES[verdict()]

	## The first check that decided "not schedulable", or null.
	func failing_check() -> Check:
		for c: Check in checks:
			if c.verdict == Analysis.VERDICT_NOT_SCHEDULABLE:
				return c
		return null

## Runs every check that applies to (mode, policy) on this task set.
## mode: MODE_SINGLE, SimConst.MODE_GLOBAL or SimConst.MODE_PARTITIONED.
static func analyze(ts: TaskSet, mode: int, policy: int) -> Result:
	var res := Result.new()
	var m := ts.config.cores
	var implicit := all_implicit(ts)

	# Necessary for every scheduler: total utilization U <= m.
	res.checks.append(_utilization_check(ts, m))

	if mode == MODE_SINGLE:
		if policy == SimConst.POLICY_EDF:
			res.checks.append(_edf_single_check(ts, implicit))
		elif policy == SimConst.POLICY_RM:
			if implicit:
				res.checks.append(_liu_layland_check(ts))
			_add_rta_checks(ts, res)
		# FIFO and LLF: utilization check only.
	elif mode == SimConst.MODE_PARTITIONED:
		res.checks.append(_partition_check(ts, m))
	elif mode == SimConst.MODE_GLOBAL:
		if policy == SimConst.POLICY_EDF and implicit:
			res.checks.append(_gfb_check(ts, m))
		elif policy == SimConst.POLICY_RM and implicit and m >= 2:
			res.checks.append(_abj_check(ts, m))
		# Global LLF and Tuned: utilization check only.
	return res

## True if every task has D = T.
static func all_implicit(ts: TaskSet) -> bool:
	for t: TaskSpec in ts.tasks:
		if t.deadline != t.period:
			return false
	return true

## Total utilization U = sum C/T as an exact fraction.
## Returns {"num", "den", "exact", "value"}; value is the float for display.
static func utilization(ts: TaskSet) -> Dictionary:
	var pairs: Array = []
	for t: TaskSpec in ts.tasks:
		pairs.append([t.wcet, t.period])
	return _frac_sum(pairs)

## Density sum C/D as an exact fraction (same dictionary as utilization()).
static func density(ts: TaskSet) -> Dictionary:
	var pairs: Array = []
	for t: TaskSpec in ts.tasks:
		pairs.append([t.wcet, t.deadline])
	return _frac_sum(pairs)

## Liu & Layland bound n(2^(1/n) - 1). A float: the bound is irrational.
static func liu_layland_bound(n: int) -> float:
	return n * (pow(2.0, 1.0 / n) - 1.0)

## Exact response-time analysis for fixed priorities in RM order (T, then id),
## synchronous release, worst-case arrivals:
##     R = C_i + sum over higher-priority j of ceil(R / T_j) * C_j
## iterated from R = C_i until it stops changing (converged) or exceeds D_i.
## R only grows, so the loop always ends. Returns one dictionary per task in
## ascending id order: {"task_id", "response", "schedulable"}. When the task
## is not schedulable, "response" is the first value above D (a lower bound).
static func rm_response_times(ts: TaskSet) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for ti: TaskSpec in ts.tasks:
		var hp: Array[TaskSpec] = []
		for tj: TaskSpec in ts.tasks:
			if tj.period < ti.period or (tj.period == ti.period and tj.id < ti.id):
				hp.append(tj)
		var r := ti.wcet
		var ok := true
		while true:
			var nxt := ti.wcet
			for tj: TaskSpec in hp:
				nxt += IntMath.ceil_div(r, tj.period) * tj.wcet
			if nxt > ti.deadline:
				r = nxt
				ok = false
				break
			if nxt == r:
				break
			r = nxt
		out.append({"task_id": ti.id, "response": r, "schedulable": ok})
	return out

## Individual checks
static func _utilization_check(ts: TaskSet, m: int) -> Check:
	var u := utilization(ts)
	var c := Check.new()
	c.name = "Utilization"
	c.kind = KIND_NECESSARY
	c.passed = _frac_le(u, m, false)
	c.detail = "U = %s %s %d core(s)" % [_frac_text(u), "<=" if c.passed else ">", m]
	if not c.passed:
		c.detail += ": more work is released than the cores can execute"
	_set_verdict(c)
	return c

## Single-core EDF: exact U <= 1 when every D = T; density test otherwise.
static func _edf_single_check(ts: TaskSet, implicit: bool) -> Check:
	var c := Check.new()
	if implicit:
		var u := utilization(ts)
		c.name = "EDF utilization test"
		c.kind = KIND_EXACT if u["exact"] else KIND_SUFFICIENT
		c.passed = _frac_le(u, 1, c.kind == KIND_SUFFICIENT)
		c.detail = "U = %s %s 1" % [_frac_text(u), "<=" if c.passed else ">"]
	else:
		var dens := density(ts)
		c.name = "EDF density test"
		c.kind = KIND_SUFFICIENT
		c.passed = _frac_le(dens, 1, true)
		c.detail = "sum C/D = %s %s 1 (some D < T, so this test is sufficient only)" \
				% [_frac_text(dens), "<=" if c.passed else ">"]
	_set_verdict(c)
	return c

static func _liu_layland_check(ts: TaskSet) -> Check:
	var u := utilization(ts)
	var bound := liu_layland_bound(ts.tasks.size())
	var c := Check.new()
	c.name = "Liu & Layland bound"
	c.kind = KIND_SUFFICIENT
	# The bound is irrational, so a set exactly on it cannot occur; the margin
	# only guards against float rounding.
	c.passed = float(u["value"]) <= bound - FLOAT_MARGIN
	c.detail = "U = %.4f %s n(2^(1/n) - 1) = %.4f for n = %d" \
			% [u["value"], "<=" if c.passed else ">", bound, ts.tasks.size()]
	_set_verdict(c)
	return c

## One check for the whole set: exact if every phase is 0 (synchronous release
## is then the critical instant), sufficient otherwise. Points at the first
## task that fails.
static func _add_rta_checks(ts: TaskSet, res: Result) -> void:
	var synchronous := true
	for t: TaskSpec in ts.tasks:
		if t.phase != 0:
			synchronous = false
	res.response_times = rm_response_times(ts)
	var c := Check.new()
	c.name = "RM response-time analysis"
	c.kind = KIND_EXACT if synchronous else KIND_SUFFICIENT
	c.passed = true
	var parts := PackedStringArray()
	for rt: Dictionary in res.response_times:
		var t := ts.get_task(rt["task_id"])
		if rt["schedulable"]:
			parts.append("task %d: R = %d <= D = %d" % [t.id, rt["response"], t.deadline])
		else:
			parts.append("task %d: R >= %d > D = %d" % [t.id, rt["response"], t.deadline])
			if c.passed:
				c.passed = false
				c.task_id = t.id
	c.detail = "; ".join(parts)
	if not synchronous:
		c.detail += " (phases are not all 0, so this test is sufficient only)"
	_set_verdict(c)
	res.checks.append(c)

static func _partition_check(ts: TaskSet, m: int) -> Check:
	var part := Partitioner.partition_ffd(ts, m)
	var c := Check.new()
	c.name = "First-Fit Decreasing partition"
	c.kind = KIND_SUFFICIENT
	c.passed = part.ok
	if part.ok:
		var parts := PackedStringArray()
		for core in m:
			parts.append("core %d: %s" % [core, str(Array(part.core_task_ids[core]))])
		c.detail = "every core passes its EDF admission test; " + ", ".join(parts)
	else:
		c.task_id = part.failed_task_id
		c.detail = "%s; another assignment might exist, but partitioned EDF cannot run" % part.error
	_set_verdict(c)
	return c

## Goossens-Funk-Baruah bound for global EDF with D = T:
## U <= m - (m - 1) * u_max, tested exactly as U + (m - 1) * u_max <= m.
static func _gfb_check(ts: TaskSet, m: int) -> Check:
	var heavy: TaskSpec = ts.tasks[0]
	for t: TaskSpec in ts.tasks:
		if t.wcet * heavy.period > heavy.wcet * t.period:
			heavy = t
	var pairs: Array = []
	for t: TaskSpec in ts.tasks:
		pairs.append([t.wcet, t.period])
	pairs.append([(m - 1) * heavy.wcet, heavy.period])
	var lhs := _frac_sum(pairs)
	var u := utilization(ts)
	var c := Check.new()
	c.name = "Global EDF bound (Goossens-Funk-Baruah)"
	c.kind = KIND_SUFFICIENT
	c.passed = _frac_le(lhs, m, true)
	var rhs := float(m) - float(m - 1) * float(heavy.wcet) / float(heavy.period)
	c.detail = "U = %.4f %s m - (m - 1) * u_max = %.4f (u_max = %d/%d, task %d)" \
			% [u["value"], "<=" if c.passed else ">", rhs, heavy.wcet, heavy.period, heavy.id]
	_set_verdict(c)
	return c

## Andersson-Baruah-Jonsson (RTSS 2001, Theorem 3) for global RM with D = T
## and m >= 2: schedulable if every U_i <= m / (3m - 2) and
## U <= m^2 / (3m - 2). Both are tested exactly in integers:
##   C_i * (3m - 2) <= m * T_i         for every task
##   U_num * (3m - 2) <= m^2 * U_den   for the total
## If U was not kept exact, the total falls back to a float with a margin
## below the bound, so the fallback can only make the verdict weaker.
static func _abj_check(ts: TaskSet, m: int) -> Check:
	var k := 3 * m - 2
	var heavy_ok := true
	var heavy: TaskSpec = null
	for t: TaskSpec in ts.tasks:
		if t.wcet * k > m * t.period:
			heavy_ok = false
			heavy = t
			break
	var u := utilization(ts)
	var total_ok := false
	if u["exact"] and int(u["den"]) <= IntMath.div(FRACTION_LIMIT, m * m):
		total_ok = int(u["num"]) * k <= m * m * int(u["den"])
	else:
		total_ok = float(u["value"]) <= float(m * m) / float(k) - FLOAT_MARGIN
	var c := Check.new()
	c.name = "Global RM bound (Andersson-Baruah-Jonsson)"
	c.kind = KIND_SUFFICIENT
	c.passed = heavy_ok and total_ok
	c.detail = "U = %s %s m^2/(3m - 2) = %d/%d" % [_frac_text(u), "<=" if total_ok else ">", m * m, k]
	if heavy_ok:
		c.detail += "; every U_i <= m/(3m - 2) = %d/%d" % [m, k]
	else:
		c.task_id = heavy.id
		c.detail += "; task %d has U_i = %d/%d > m/(3m - 2) = %d/%d" % [heavy.id, heavy.wcet, heavy.period, m, k]
	_set_verdict(c)
	return c

static func _set_verdict(c: Check) -> void:
	if c.kind == KIND_NECESSARY:
		c.verdict = VERDICT_INCONCLUSIVE if c.passed else VERDICT_NOT_SCHEDULABLE
	elif c.kind == KIND_EXACT:
		c.verdict = VERDICT_SCHEDULABLE if c.passed else VERDICT_NOT_SCHEDULABLE
	else:
		c.verdict = VERDICT_SCHEDULABLE if c.passed else VERDICT_INCONCLUSIVE

# Exact fractions
## Sum of fractions c/d given as [c, d] pairs with c >= 0, d >= 1.
## Returns {"num", "den", "exact", "value"} with num/den reduced.
static func _frac_sum(pairs: Array) -> Dictionary:
	var num := 0
	var den := 1
	var exact := true
	var value := 0.0
	for pr: Array in pairs:
		var c: int = pr[0]
		var d: int = pr[1]
		value += float(c) / float(d)
		if exact:
			var sum := _frac_add(num, den, c, d)
			if sum.is_empty():
				exact = false
			else:
				num = sum[0]
				den = sum[1]
	return {"num": num, "den": den, "exact": exact, "value": value}
	
## num/den + c/d = (num * (d/g) + c * (den/g)) / (den/g * d), g = gcd(den, d),
## reduced. Returns [] if the new denominator would exceed FRACTION_LIMIT or a
## product could overflow (numerators can exceed denominators here, since
## sums go above 1, so both products checked).
static func _frac_add(num: int, den: int, c: int, d: int) -> Array:
	var g := IntMath.gcd(den, d)
	var a := IntMath.div(den, g)
	if a > IntMath.div(FRACTION_LIMIT, d):
		return []
	var b := IntMath.div(d, g)
	if num > 0 and b > IntMath.div(FRACTION_LIMIT, num):
		return []
	if c > 0 and a > IntMath.div(FRACTION_LIMIT, c):
		return []
	var n := num * b + c * a
	var dd := a * d
	var r := IntMath.gcd(n, dd)
	if r > 1:
		n = IntMath.div(n, r)
		dd = IntMath.div(dd, r)
	return [n, dd]

## frac <= k for a small integer k. Exact when possible. In the float fallback,
## `conservative` asks for a margin below k (used when passing proves
## schedulability); otherwise a margin above k (used for necessary tests,
## where failing proves the opposite).
static func _frac_le(f: Dictionary, k: int, conservative: bool) -> bool:
	if f["exact"]:
		return int(f["num"]) <= k * int(f["den"])
	var v: float = f["value"]
	return v <= float(k) - FLOAT_MARGIN if conservative else v <= float(k) + FLOAT_MARGIN

## "34/35 (0.971)", or "0.971" when the exact form not kept.
static func _frac_text(f: Dictionary) -> String:
	if f["exact"]:
		if int(f["den"]) == 1:
			return "%d" % f["num"]
		return "%d/%d (%.3f)" % [f["num"], f["den"], f["value"]]
	return "%.3f" % f["value"]
