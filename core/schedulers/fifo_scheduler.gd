class_name FifoScheduler
extends Scheduler
## Scheduler runs with First-In-First-Out algorithm.
##
## Priority: fixed, earliest release first, then lower task_id, then lower job_index
## Preemption: nonpreemptive, once a job starts it runs to completion (or abort)
## Note: the lack of dynamic prioritization means starvation is unlikely 

func policy_id() -> int:
	return SimConst.POLICY_FIFO

func is_preemptive() -> bool:
	return false

func priority_key(job: Job, _now: int) -> int:
	return job.release
