class_name Scheduler
extends RefCounted
## Base class for scheduling policies, extended by all scheduling algorithms.
##
## Outlines the task/job selection logic (pick_next) and full tie-break chain 
## policy. Subclasses override priority_key() (smaller = higher priority) and, 
## where needed, is_preemptive() and uses_sticky_ties(). Extending RefCounted 
## makes the schedulers plain objects. Since they aren't nodes, they have no 
## scene, no _process() callbacks, no signals and no frame timing, allowing
## the core to remain deterministic since nothing outside the engine can call 
## into a scheduler.

var sticky_ties: bool = true

func _init(p_sticky_ties: bool = true) -> void:
	sticky_ties = p_sticky_ties

func policy_id() -> int:
	return 0 # 0 means "no policy"

func policy_name() -> String:
	return SimConst.policy_name(policy_id())

## Non-preemptive policies (FIFO) keep the running job until it finishes.
func is_preemptive() -> bool:
	return true

## Determines whether the tie-break policy ("running job wins ties") applies.
## True for EDF and LLF only; RM uses a strict static order.
func uses_sticky_ties() -> bool:
	return false

## Policy priority of a job at time `now`; smaller value = higher priority.
func priority_key(_job: Job, _now: int) -> int:
	push_error("Scheduler.priority_key() must be overridden")
	return 0

## Strict total order (tie-break chain):
##   1. policy key (smaller wins)
##   2. sticky: the running job wins a tie (only if enabled and used by policy)
##   3. lower task_id
##   4. lower job_index
## (task_id, job_index) is unique, so no two distinct jobs compare equal. 
## A linear min-scan therefore finds one unique winner, without sorting.
func precedes(a: Job, b: Job, running: Job, now: int) -> bool:
	var ka := priority_key(a, now)
	var kb := priority_key(b, now)
	if ka != kb:
		return ka < kb
	if sticky_ties and uses_sticky_ties() and running != null:
		if a == running:
			return true
		if b == running:
			return false
	if a.task_id != b.task_id:
		return a.task_id < b.task_id
	return a.job_index < b.job_index

## Multi-core version of precedes() for global scheduling. Same chain, but the
## sticky rule favours a job that is running on any core (job.core >= 0) over
## one that is not. Two running (or two waiting) jobs fall through to task id.
func precedes_global(a: Job, b: Job, now: int) -> bool:
	var ka := priority_key(a, now)
	var kb := priority_key(b, now)
	if ka != kb:
		return ka < kb
	if sticky_ties and uses_sticky_ties():
		var a_running := a.core >= 0
		var b_running := b.core >= 0
		if a_running != b_running:
			return a_running
	if a.task_id != b.task_id:
		return a.task_id < b.task_id
	return a.job_index < b.job_index

## Global scheduling: the m most urgent ready jobs (fewer if fewer are ready),
## most urgent first. Built from m repeated min-scans with precedes_global(), so
## no sorting by a key that can tie. For preemptive policies only (global EDF
## and RM); FIFO's non-preemption is not applied here.
## Pure function of (ready, each job's core, now, m), like pick_next().
func select_m(ready: Array[Job], now: int, m: int) -> Array[Job]:
	var picked: Array[Job] = []
	for _k in mini(m, ready.size()):
		var best: Job = null
		for j: Job in ready:
			if picked.has(j):
				continue
			if best == null or precedes_global(j, best, now):
				best = j
		picked.append(best)
	return picked

## Chooses the job to run in tick [now, now+1), or null to idle.
## `ready` is in canonical (task_id, job_index) order. 
## `running` is the job that ran in previous tick if it's still ready, else null.
## Returns null only when `ready` is empty; every policy is work-conserving.
## Pure function: for the same parameters, pick_next() always returns the same job.
func pick_next(ready: Array[Job], running: Job, now: int) -> Job:
	if ready.is_empty():
		return null
	if running != null and not is_preemptive():
		return running
	var best: Job = ready[0]
	for i in range(1, ready.size()): # no sorting needed, max # of tasks is 32
		var candidate: Job = ready[i]
		if precedes(candidate, best, running, now):
			best = candidate
	return best
