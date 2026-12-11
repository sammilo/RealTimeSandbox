class_name TunedScheduler
extends Scheduler
## Scheduler with a learned priority function: a weighted mix of four job
## features, with integer weights found by WeightTuner (hill climbing).
##
## Priority: dynamic, smallest key first, where
##     key = w_deadline * (d - now)      time left until the deadline
##         + w_laxity   * lambda         laxity d - now - rem
##         + w_period   * T              the task's period
##         + w_remaining * rem           WCET still to run, C - x
## Preemption: preemptive, like EDF and LLF.
## Tie_breaking: "sticky_ties" (running job wins), then task id, job index.
##
## Special cases: weights [1, 0, 0, 0] order jobs exactly like EDF ((d - now)
## and d differ by the same amount for every job at one tick), and [0, 1, 0, 0]
## is LLF. Laxity is (d - now) - rem, so the four features are not independent;
## the search space still covers every mix of deadline, period and work.

var weights := PackedInt32Array([1, 0, 0, 0])

func _init(p_sticky_ties: bool = true, p_weights: PackedInt32Array = PackedInt32Array()) -> void:
	super(p_sticky_ties)
	if p_weights.size() == TunedWeights.COUNT:
		weights = p_weights.duplicate()

func policy_id() -> int:
	return SimConst.POLICY_TUNED

func uses_sticky_ties() -> bool:
	return true # dynamic priority, like EDF and LLF

func priority_key(job: Job, now: int) -> int:
	return TunedWeights.key(weights, job.deadline - now, job.laxity(now), job.period, job.remaining_wcet())
