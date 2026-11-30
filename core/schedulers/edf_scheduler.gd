class_name EdfScheduler
extends Scheduler
## Scheduler runs with Earliest Deadline First algorithm.
##
## Priority: dynamic, earliest absolute deadline first
## Preemption: preemptive, hp tasks can interrupt lp running tasks
## Miss_policy: "continue" late job keep past deadline have highest priority
## Tie_breaking: "sticky_ties" if two jobs have equal keys, the job running wins
## Note: under overload, the miss_policy results in the domino effect 

func policy_id() -> int:
	return SimConst.POLICY_EDF

func uses_sticky_ties() -> bool:
	return true 

func priority_key(job: Job, _now: int) -> int:
	return job.deadline # absolute deadline d = r + D
