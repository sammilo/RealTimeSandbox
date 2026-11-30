class_name LlfScheduler
extends Scheduler
## Scheduler runs with Least Laxity First algorithm.
##
## Priority: dynamic, smallest laxity lambda = d - now - (C - x) first
## Preemption: preemptive, hp tasks can interrupt lp running tasks
## Miss_policy: "continue" late job has negative laxity, so highest priority
## Tie_breaking: "sticky_ties" if two jobs have equal keys, running job wins
## Note: sticky_ties results in less context switches and preemptions

func policy_id() -> int:
	return SimConst.POLICY_LLF

func uses_sticky_ties() -> bool:
	return true # can be toggled to compare the effect on overhead

func priority_key(job: Job, now: int) -> int:
	return job.laxity(now)
