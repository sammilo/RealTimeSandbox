extends "res://tests/test_case.gd"
## Test scheduler decisions in isolation: keys, tie-breaks, preemption.

## Job helper: J(task, k) with release r, absolute deadline d, C, T, executed x.
func _job(task: int, k: int, r: int, d: int, c: int, t: int, x: int = 0) -> Job:
	var j := Job.new(task, k, r, d, c, t, 0)
	j.executed = x
	j.in_ready = true
	return j

## pick_next() takes a typed Array[Job]; build one explicitly.
func _ready_set(jobs: Array) -> Array[Job]:
	var out: Array[Job] = []
	for j: Job in jobs:
		out.append(j)
	return out

func test_empty_ready_returns_null() -> void:
	for policy: int in SchedulerFactory.all_policies():
		var s := SchedulerFactory.create(policy, true)
		check(s.pick_next(_ready_set([]), null, 0) == null, "%s with empty ready set" % s.policy_name())

func test_edf_picks_earliest_deadline() -> void:
	var a := _job(1, 1, 0, 12, 2, 12)
	var b := _job(2, 1, 0, 9, 2, 9)
	var s := SchedulerFactory.create(SimConst.POLICY_EDF, true)
	check(s.pick_next(_ready_set([a, b]), a, 3) == b, "earlier deadline preempts")

func test_edf_sticky_tie_keeps_running_job() -> void:
	var a := _job(1, 1, 0, 10, 2, 10)
	var b := _job(2, 1, 0, 10, 2, 10)
	check(SchedulerFactory.create(SimConst.POLICY_EDF, true).pick_next(_ready_set([a, b]), b, 1) == b,
			"sticky: running job wins the tie")
	check(SchedulerFactory.create(SimConst.POLICY_EDF, false).pick_next(_ready_set([a, b]), b, 1) == a,
			"non-sticky: lower task id wins the tie")
	check(SchedulerFactory.create(SimConst.POLICY_EDF, true).pick_next(_ready_set([a, b]), null, 1) == a,
			"sticky without a running job: lower task id")

func test_rm_ignores_sticky_ties() -> void:
	var a := _job(1, 1, 0, 10, 2, 10)
	var b := _job(2, 1, 0, 10, 2, 10)
	check(SchedulerFactory.create(SimConst.POLICY_RM, true).pick_next(_ready_set([a, b]), b, 1) == a,
			"RM: equal periods resolved by task id, never by who is running")

func test_rm_older_job_of_same_task_first() -> void:
	var late := _job(2, 1, 0, 7, 4, 7, 3) # missed, still unfinished (continue policy)
	var fresh := _job(2, 2, 7, 14, 4, 7)
	check(SchedulerFactory.create(SimConst.POLICY_RM, true).pick_next(_ready_set([late, fresh]), null, 7) == late,
			"same priority: lower job index first")

func test_fifo_is_non_preemptive() -> void:
	var running := _job(2, 1, 4, 30, 5, 30, 1)
	var earlier := _job(1, 1, 0, 6, 1, 6)
	var s := SchedulerFactory.create(SimConst.POLICY_FIFO, true)
	check(s.pick_next(_ready_set([earlier, running]), running, 5) == running, "a started job keeps the CPU")
	check(s.pick_next(_ready_set([earlier, running]), null, 5) == earlier, "otherwise earliest release first")

## LLF uses remaining WCET (C - x), never the hidden actual time.
func test_llf_laxity_uses_remaining_wcet() -> void:
	var a := _job(1, 1, 0, 10, 4, 10, 3) # lambda(5) = 10 - 5 - (4 - 3) = 4
	var b := _job(2, 1, 0, 12, 6, 12, 0) # lambda(5) = 12 - 5 - 6 = 1
	check_eq(a.laxity(5), 4, "laxity of a")
	check_eq(b.laxity(5), 1, "laxity of b")
	check(SchedulerFactory.create(SimConst.POLICY_LLF, true).pick_next(_ready_set([a, b]), a, 5) == b,
			"smaller laxity runs")

func test_policy_name_lookup() -> void:
	check_eq(SimConst.policy_from_name("edf"), SimConst.POLICY_EDF, "edf")
	check_eq(SimConst.policy_from_name("LLF"), SimConst.POLICY_LLF, "LLF")
	check_eq(SimConst.policy_from_name("SJF"), 0, "unknown name")
	check_eq(SchedulerFactory.create(SimConst.POLICY_RM, true).policy_name(), "RM", "name of RM")
