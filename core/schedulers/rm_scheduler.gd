class_name RmScheduler
extends Scheduler
## Runs scheduler with Rate Monotonic algorithm.
## 
## Priority: fixed, shorter period first 
## Preemption: preemptive, hp tasks can interrupt lp running tasks
## Miss_policy: "continue" late job keeps its task's priority
## Tie_breaking: for tasks, lower task_id first, for jobs, lower_job index first
## Note: under overload, the miss_policy results in graceful degradation

func policy_id() -> int:
	return SimConst.POLICY_RM

func priority_key(job: Job, _now: int) -> int:
	return job.period
