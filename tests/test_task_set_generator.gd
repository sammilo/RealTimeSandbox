extends "res://tests/test_case.gd"
## Random task sets for experiments (core/task_set_generator.gd): UUniFast,
## discard rule, periods, reproducibility, sporadic and overhead variants.

## UUniFast splits the total exactly (up to float rounding).
func test_uunifast_sums_to_target() -> void:
	var rs := RandStream.new(42)
	for n: int in [2, 5, 9]:
		for u: float in [0.5, 1.8, 3.6]:
			var us := TaskSetGenerator.uunifast(rs, n, u)
			check_eq(us.size(), n, "n = %d values" % n)
			var total := 0.0
			for v in us:
				check(v >= 0.0, "non-negative")
				total += v
			check(absf(total - u) < 1e-9, "n=%d: sum %.12f = %.3f" % [n, total, u])

func test_generated_set_shape() -> void:
	for k in 20:
		var g := TaskSetGenerator.generate_full(9, 4, 3200, 7, k) # U/m = 0.8 on 4 cores
		check(g.ok(), "set %d: %s" % [k, g.error])
		if not g.ok():
			continue
		var ts := g.task_set
		check_eq(ts.tasks.size(), 9, "9 tasks")
		check_eq(ts.config.cores, 4, "4 cores")
		check_eq(g.u_target_permille, 800, "target U/m")
		for t: TaskSpec in ts.tasks:
			check(TaskSetGenerator.PERIODS.has(t.period), "period %d from the list" % t.period)
			check(t.wcet >= 1 and t.wcet <= t.period, "1 <= C <= T")
			check_eq(t.deadline, t.period, "implicit deadline")
			check_eq(t.phase, 0, "phase 0")
			check(not t.is_sporadic(), "periodic")
		check(ts.config.horizon <= 400, "auto horizon <= 400 (got %d)" % ts.config.horizon)
		# Rounding C (and C >= 1) moves each task by at most 1/T <= 0.1, so the real U stays near the target.
		check(absf(g.u_actual - 3.2) <= 9 * 0.1 + 1e-9, "real U %.3f near 3.2" % g.u_actual)

func test_reproducible_and_independent() -> void:
	var a := TaskSetGenerator.generate(5, 2, 1500, 99, 3)
	var b := TaskSetGenerator.generate(5, 2, 1500, 99, 3)
	check_eq(a.hash_hex(), b.hash_hex(), "same seed and key: same set")
	var c := TaskSetGenerator.generate(5, 2, 1500, 99, 4)
	check(a.hash_hex() != c.hash_hex(), "another key: another set")
	var d := TaskSetGenerator.generate(5, 2, 1500, 100, 3)
	check(a.hash_hex() != d.hash_hex(), "another master seed: another set")

func test_bad_target_is_reported() -> void:
	var g := TaskSetGenerator.generate_full(3, 2, 3500, 1, 0) # U = 3.5 > n = 3
	check(not g.ok(), "rejected")
	check(g.error.contains("outside"), "message: %s" % g.error)

func test_sporadic_variant() -> void:
	var ts := TaskSetGenerator.generate(5, 2, 1400, 11, 0)
	var sp := TaskSetGenerator.to_sporadic(ts, 500)
	check(sp != null, "built")
	if sp == null:
		return
	check_eq(sp.config.horizon, ts.config.horizon, "same horizon")
	for t: TaskSpec in sp.tasks:
		check(t.is_sporadic(), "sporadic")
		check_eq(t.arrival_kind, SimConst.ARR_UNIFORM_EXTRA, "uniform extra")
		check_eq(t.max_extra, IntMath.div(t.period * 500, 1000), "max_extra = T / 2")
		check_eq(t.wcet, ts.get_task(t.id).wcet, "same C")
	# Extra 0 gives exactly the periodic releases.
	var zero := TaskSetGenerator.to_sporadic(ts, 0)
	var t0 := TraceGenerator.generate(ts)
	var t1 := TraceGenerator.generate(zero)
	check_eq(t1.data, t0.data, "extra 0 = periodic trace")
	# Gaps never shrink below T, so a sporadic trace never has more jobs.
	check(TraceGenerator.generate(sp).size() <= t0.size(), "no more jobs than periodic")

func test_switch_cost_variant() -> void:
	var ts := TaskSetGenerator.generate(5, 2, 1400, 11, 0)
	var k2 := TaskSetGenerator.with_switch_cost(ts, 2)
	check_eq(k2.config.ctx_switch_cost, 2, "kappa set")
	check(k2.hash_hex() != ts.hash_hex(), "kappa is part of the hash")
