class_name TaskSetGenerator
extends RefCounted
## Random task sets for experiments and training (UUniFast-Discard).
##
## Method, for n tasks with total target utilization U on m cores:
##   1. UUniFast (Bini & Buttazzo 2005) splits U into n task utilizations
##      that are uniformly distributed over all splits with that sum.
##   2. Discard: a split with any U_i > 1 cannot run on one core and is
##      drawn again (Davis & Burns 2009), up to MAX_TRIES times.
##   3. Each task draws T from PERIODS, so the hyperperiod is at most 200
##      and the auto horizon (2 * hyperperiod) at most 400 ticks.
##   4. C = round(U_i * T), clamped to [1, T]. D = T (implicit deadlines),
##      phase 0, constant execution time: the synchronous worst case.
## Rounding moves the real U a little away from the target; every set keeps
## both, and results are grouped by the target.
##
## Randomness: one RandStream per set, seeded from (master seed, purpose
## PURPOSE_TASKGEN, set key), so a set never depends on other sets. UUniFast
## needs floats (pow); they come from integer draws, so the sets are exactly
## reproducible within one Godot build, like the traces. The finished set is
## all integers and is hashed like any other task set.
##
## Use case:
##     var ts := TaskSetGenerator.generate(9, 2, 1800, 2026, 7)   # U = 1.8 on 2 cores
##     var sporadic := TaskSetGenerator.to_sporadic(ts, 500)        # max_extra = T / 2

const PERIODS := [10, 20, 25, 40, 50, 100]
const MAX_TRIES := 10000

## One generated set. task_set is null if generation failed (error says why).
class Generated extends RefCounted:
	var task_set: TaskSet = null
	var u_target_permille: int = 0 # U / m target, in 1/1000
	var u_actual: float = 0.0 # sum C/T after rounding
	var set_key: int = 0
	var error: String = ""

	func ok() -> bool:
		return task_set != null

## n tasks on m cores with target total utilization u_total_permille / 1000.
## set_key identifies the set (with the master seed) and seeds its stream.
static func generate(n: int, m: int, u_total_permille: int, master_seed: int, set_key: int) -> TaskSet:
	return generate_full(n, m, u_total_permille, master_seed, set_key).task_set

static func generate_full(n: int, m: int, u_total_permille: int, master_seed: int, set_key: int) -> Generated:
	var g := Generated.new()
	g.set_key = set_key
	g.u_target_permille = IntMath.div(u_total_permille, maxi(m, 1))
	var rs := RandStream.new(RandStream.derive_seed(master_seed, SimConst.PURPOSE_TASKGEN, set_key))
	var u_total := float(u_total_permille) / 1000.0
	if u_total <= 0.0 or u_total > float(n):
		g.error = "target utilization %.3f is outside (0, n = %d]" % [u_total, n]
		return g
	var us := PackedFloat64Array()
	for _try in MAX_TRIES:
		us = uunifast(rs, n, u_total)
		var fits := true
		for u in us:
			if u > 1.0:
				fits = false
				break
		if fits:
			break
		us = PackedFloat64Array()
	if us.is_empty():
		g.error = "no split with every U_i <= 1 after %d tries" % MAX_TRIES
		return g
	var tasks: Array = []
	for i in n:
		var t: int = PERIODS[rs.range_int(0, PERIODS.size() - 1)]
		var c := clampi(roundi(us[i] * float(t)), 1, t)
		tasks.append({"id": i + 1, "type": "periodic", "C": c, "T": t})
	# The trace seed is derived too, so sporadic versions of the set differ per set.
	var trace_seed := RandStream.derive_seed(master_seed, SimConst.PURPOSE_TASKGEN, set_key + 0x40000000)
	var d := {
		"version": SimConst.FORMAT_VERSION,
		"name": "gen_m%d_u%d_k%d" % [m, g.u_target_permille, set_key],
		"seed": trace_seed,
		"config": {"cores": m, "horizon": "auto", "miss_policy": "continue", "sticky_ties": true},
		"tasks": tasks,
	}
	var res := TaskSetIO.parse_dict(d, d["name"])
	if not res.ok():
		g.error = res.error_text()
		return g
	g.task_set = res.task_set
	g.u_actual = float(Analysis.utilization(res.task_set)["value"])
	return g

## UUniFast: n utilizations summing to u_total, drawn uniformly.
##     sum = U; for i = 1 .. n-1: next = sum * r^(1/(n-i)); U_i = sum - next; sum = next
##     U_n = sum
static func uunifast(rs: RandStream, n: int, u_total: float) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	var sum := u_total
	for i in range(1, n):
		var nxt := sum * pow(unit_float(rs), 1.0 / float(n - i))
		out.append(sum - nxt)
		sum = nxt
	out.append(sum)
	return out

## A float in [0, 1) from one 32-bit draw.
static func unit_float(rs: RandStream) -> float:
	return float(rs.next_u32()) / 4294967296.0

## The same set with every task sporadic: uniform extra gap in
## [0, extra_permille * T / 1000] after each minimum gap T. The horizon is
## written out (sporadic sets need an integer horizon), so the sporadic set
## covers the same ticks as the periodic one.
static func to_sporadic(ts: TaskSet, extra_permille: int) -> TaskSet:
	var d := ts.to_dict()
	d["config"]["horizon"] = ts.config.horizon
	for td: Dictionary in d["tasks"]:
		td["type"] = "sporadic"
		td["arrival_model"] = {"kind": "uniform_extra", "max_extra": IntMath.div(int(td["T"]) * extra_permille, 1000)}
	var res := TaskSetIO.parse_dict(d, ts.name + "_sporadic")
	if not res.ok():
		push_error(res.error_text())
		return null
	return res.task_set

## The same set with a different context-switch cost (kappa).
static func with_switch_cost(ts: TaskSet, kappa: int) -> TaskSet:
	var res := TaskSetIO.with_overrides(ts, {"ctx_switch_cost": kappa})
	return res.task_set if res.ok() else null
