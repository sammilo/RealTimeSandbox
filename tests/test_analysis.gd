extends "res://tests/test_case.gd"
## Schedulability analysis (core/analysis.gd).

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

func _make_set(tasks: Array, cores: int = 1, horizon: Variant = "auto") -> TaskSet:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0,
			"config": {"horizon": horizon, "cores": cores}, "tasks": tasks})
	if not res.ok():
		push_error(res.error_text())
		return null
	return res.task_set

func _check(r: Analysis.Result, name_prefix: String) -> Analysis.Check:
	for c: Analysis.Check in r.checks:
		if c.name.begins_with(name_prefix):
			return c
	return null

func test_exact_utilization() -> void:
	var u := Analysis.utilization(U.load_set(U.G1_PATH))
	check(u["exact"], "exact")
	check_eq([u["num"], u["den"]], [34, 35], "G1 U = 34/35")
	var h := Analysis.utilization(U.load_set(U.HARMONIC_PATH))
	check_eq([h["num"], h["den"]], [1, 1], "harmonic U = 1")

## G1 under RM: R1 = 2, R2 iterates 4 -> 6 -> 8 > D = 7, so task 2 fails.
func test_rm_response_times_g1() -> void:
	var rts := Analysis.rm_response_times(U.load_set(U.G1_PATH))
	check_eq(rts.size(), 2, "one entry per task")
	check_eq([rts[0]["task_id"], rts[0]["response"], rts[0]["schedulable"]], [1, 2, true], "task 1")
	check_eq([rts[1]["task_id"], rts[1]["response"], rts[1]["schedulable"]], [2, 8, false], "task 2")

## Harmonic set (5,10), (6,20), (8,40): R = 5, 16, 40, all within D.
func test_rm_response_times_harmonic() -> void:
	var rts := Analysis.rm_response_times(U.load_set(U.HARMONIC_PATH))
	var rs: Array = []
	for rt: Dictionary in rts:
		rs.append(rt["response"])
	check_eq(rs, [5, 16, 40], "response times")

func test_g1_verdicts() -> void:
	var ts := U.load_set(U.G1_PATH)
	var edf := Analysis.analyze(ts, Analysis.MODE_SINGLE, SimConst.POLICY_EDF)
	check_eq(edf.verdict(), Analysis.VERDICT_SCHEDULABLE, "EDF: U = 34/35 <= 1, exact")
	var rm := Analysis.analyze(ts, Analysis.MODE_SINGLE, SimConst.POLICY_RM)
	check_eq(rm.verdict(), Analysis.VERDICT_NOT_SCHEDULABLE, "RM: response-time analysis fails")
	check_eq(_check(rm, "Liu").verdict, Analysis.VERDICT_INCONCLUSIVE, "LL bound fails (sufficient only)")
	var failing := rm.failing_check()
	check(failing != null and failing.name.begins_with("RM response"), "the RTA check decides")
	check_eq(failing.task_id, 2, "points at task 2")
	check(failing.detail.contains("R >= 8 > D = 7"), "detail: %s" % failing.detail)
	for p: int in [SimConst.POLICY_FIFO, SimConst.POLICY_LLF]:
		check_eq(Analysis.analyze(ts, Analysis.MODE_SINGLE, p).verdict(), Analysis.VERDICT_INCONCLUSIVE,
				"%s: utilization check only" % SimConst.policy_name(p))

## Harmonic set: above the LL bound (inconclusive) but RTA proves it.
func test_harmonic_rm_schedulable() -> void:
	var rm := Analysis.analyze(U.load_set(U.HARMONIC_PATH), Analysis.MODE_SINGLE, SimConst.POLICY_RM)
	check_eq(_check(rm, "Liu").verdict, Analysis.VERDICT_INCONCLUSIVE, "LL bound fails")
	check_eq(rm.verdict(), Analysis.VERDICT_SCHEDULABLE, "RTA proves it")

func test_overload_not_schedulable() -> void:
	var task := {"type": "periodic", "C": 3, "T": 5}
	var tasks := []
	for i in 3:
		var t: Dictionary = task.duplicate()
		t["id"] = i + 1
		tasks.append(t)
	var ts := _make_set(tasks)
	for p: int in [SimConst.POLICY_FIFO, SimConst.POLICY_RM, SimConst.POLICY_EDF, SimConst.POLICY_LLF]:
		var r := Analysis.analyze(ts, Analysis.MODE_SINGLE, p)
		check_eq(r.verdict(), Analysis.VERDICT_NOT_SCHEDULABLE, "%s: U = 9/5 > 1" % SimConst.policy_name(p))
		check_eq(r.failing_check().name, "Utilization", "%s: utilization decides" % SimConst.policy_name(p))

## Some D < T: EDF uses the density test, which is sufficient only.
func test_edf_density_inconclusive() -> void:
	var ts := _make_set([
		{"id": 1, "type": "periodic", "C": 2, "T": 10, "D": 4},
		{"id": 2, "type": "periodic", "C": 2, "T": 10, "D": 4},
		{"id": 3, "type": "periodic", "C": 1, "T": 10}])
	var r := Analysis.analyze(ts, Analysis.MODE_SINGLE, SimConst.POLICY_EDF)
	var c := _check(r, "EDF density")
	check(c != null and not c.passed, "density 11/10 > 1")
	check_eq(r.verdict(), Analysis.VERDICT_INCONCLUSIVE, "inconclusive, not 'not schedulable'")

## With a phase, RTA is sufficient only: G1 RM drops to inconclusive.
func test_rta_with_phases_is_sufficient() -> void:
	var ts := _make_set([
		{"id": 1, "type": "periodic", "C": 2, "T": 5},
		{"id": 2, "type": "periodic", "C": 4, "T": 7, "phase": 1}])
	var r := Analysis.analyze(ts, Analysis.MODE_SINGLE, SimConst.POLICY_RM)
	check_eq(_check(r, "RM response").kind, Analysis.KIND_SUFFICIENT, "sufficient with phases")
	check_eq(r.verdict(), Analysis.VERDICT_INCONCLUSIVE, "inconclusive")

## Dhall on 2 cores: U = 72/55 <= 2. Global EDF fails the GFB bound
## (72/55 > 2 - 10/11 = 12/11): inconclusive. Partitioned: FFD succeeds.
func test_dhall_multicore_verdicts() -> void:
	var ts := U.load_set(DHALL_PATH)
	var u := Analysis.utilization(ts)
	check_eq([u["num"], u["den"]], [72, 55], "U = 72/55")
	var g_edf := Analysis.analyze(ts, SimConst.MODE_GLOBAL, SimConst.POLICY_EDF)
	var gfb := _check(g_edf, "Global EDF bound")
	check(gfb != null and not gfb.passed, "GFB bound fails")
	check_eq(g_edf.verdict(), Analysis.VERDICT_INCONCLUSIVE, "global EDF inconclusive")
	check_eq(Analysis.analyze(ts, SimConst.MODE_GLOBAL, SimConst.POLICY_RM).verdict(), Analysis.VERDICT_INCONCLUSIVE,
			"global RM: ABJ bound fails (72/55 > 4/4, heavy task 10/11 > 2/4)")
	var part := Analysis.analyze(ts, SimConst.MODE_PARTITIONED, SimConst.POLICY_EDF)
	check_eq(part.verdict(), Analysis.VERDICT_SCHEDULABLE, "partitioned EDF: FFD succeeds")
	check(_check(part, "First-Fit").detail.contains("core 0: [3]"), "detail lists the assignment")

## Andersson-Baruah-Jonsson bound for global RM (m >= 2, D = T):
## U <= m^2/(3m - 2) and every U_i <= m/(3m - 2).
func test_abj_global_rm() -> void:
	var light := []
	for i in 3:
		light.append({"id": i + 1, "type": "periodic", "C": 1, "T": 10})
	var r := Analysis.analyze(_make_set(light, 2), SimConst.MODE_GLOBAL, SimConst.POLICY_RM)
	check(_check(r, "Global RM bound") != null, "ABJ check listed")
	check_eq(r.verdict(), Analysis.VERDICT_SCHEDULABLE, "3/10 <= 1 and 1/10 <= 1/2")
	# Exactly on both bounds (2 cores): U = 1 = 4/4, each U_i = 1/2 = 2/4.
	var edge := [{"id": 1, "type": "periodic", "C": 5, "T": 10}, {"id": 2, "type": "periodic", "C": 5, "T": 10}]
	check_eq(Analysis.analyze(_make_set(edge, 2), SimConst.MODE_GLOBAL, SimConst.POLICY_RM).verdict(),
			Analysis.VERDICT_SCHEDULABLE, "equality passes (exact fractions)")
	# U = 7/10 is fine, but task 1 has U_1 = 6/10 > 1/2.
	var heavy := [{"id": 1, "type": "periodic", "C": 6, "T": 10}, {"id": 2, "type": "periodic", "C": 1, "T": 10}]
	var h := Analysis.analyze(_make_set(heavy, 2), SimConst.MODE_GLOBAL, SimConst.POLICY_RM)
	check_eq(h.verdict(), Analysis.VERDICT_INCONCLUSIVE, "heavy task: inconclusive")
	check_eq(_check(h, "Global RM bound").task_id, 1, "names the heavy task")
	# 4 cores: bound 16/10, U_i <= 4/10. Four tasks of 4/10 sit exactly on it.
	var four := []
	for i in 4:
		four.append({"id": i + 1, "type": "periodic", "C": 4, "T": 10})
	check_eq(Analysis.analyze(_make_set(four, 4), SimConst.MODE_GLOBAL, SimConst.POLICY_RM).verdict(),
			Analysis.VERDICT_SCHEDULABLE, "4 cores at the bound")
	# Not applied with D < T, or with one core (the theorem needs m >= 2).
	var constrained := [{"id": 1, "type": "periodic", "C": 1, "T": 10, "D": 5}]
	check(_check(Analysis.analyze(_make_set(constrained, 2), SimConst.MODE_GLOBAL, SimConst.POLICY_RM),
			"Global RM bound") == null, "no ABJ check for D < T")
	check(_check(Analysis.analyze(_make_set(light, 1), SimConst.MODE_GLOBAL, SimConst.POLICY_RM),
			"Global RM bound") == null, "no ABJ check on one core")

## Global LLF and Tuned have only the utilization check.
func test_global_llf_and_tuned_checks() -> void:
	var ts := U.load_set(DHALL_PATH)
	for policy: int in [SimConst.POLICY_LLF, SimConst.POLICY_TUNED]:
		var r := Analysis.analyze(ts, SimConst.MODE_GLOBAL, policy)
		check_eq(r.checks.size(), 1, "%s: utilization only" % SimConst.policy_name(policy))
		check_eq(r.verdict(), Analysis.VERDICT_INCONCLUSIVE, "%s: inconclusive" % SimConst.policy_name(policy))

## Light tasks on 2 cores pass the GFB bound: 3/10 <= 2 - 1/10.
func test_gfb_pass() -> void:
	var tasks := []
	for i in 3:
		tasks.append({"id": i + 1, "type": "periodic", "C": 1, "T": 10})
	var r := Analysis.analyze(_make_set(tasks, 2), SimConst.MODE_GLOBAL, SimConst.POLICY_EDF)
	check_eq(r.verdict(), Analysis.VERDICT_SCHEDULABLE, "GFB proves it")

## Three tasks of U = 0.6 on 2 cores: U = 1.8 <= 2, but no partition exists.
func test_partition_failure_names_task() -> void:
	var tasks := []
	for i in 3:
		tasks.append({"id": i + 1, "type": "periodic", "C": 3, "T": 5})
	var r := Analysis.analyze(_make_set(tasks, 2), SimConst.MODE_PARTITIONED, SimConst.POLICY_EDF)
	var c := _check(r, "First-Fit")
	check(not c.passed, "partition fails")
	check_eq(c.task_id, 3, "points at task 3")
	check_eq(r.verdict(), Analysis.VERDICT_INCONCLUSIVE, "inconclusive (another assignment might exist)")
