class_name SchedulerFactory
extends RefCounted
## Creates a scheduler from a policy code (SimConst.POLICY_*).
## Kept separate from Scheduler so the base class never refers to its subclasses.

## `weights` is used only by POLICY_TUNED (empty = EDF's weights).
static func create(policy: int, sticky_ties: bool, weights: PackedInt32Array = PackedInt32Array()) -> Scheduler:
	if policy == SimConst.POLICY_FIFO:
		return FifoScheduler.new(sticky_ties)
	if policy == SimConst.POLICY_RM:
		return RmScheduler.new(sticky_ties)
	if policy == SimConst.POLICY_EDF:
		return EdfScheduler.new(sticky_ties)
	if policy == SimConst.POLICY_LLF:
		return LlfScheduler.new(sticky_ties)
	if policy == SimConst.POLICY_TUNED:
		return TunedScheduler.new(sticky_ties, weights)
	push_error("SchedulerFactory: unknown policy %d" % policy)
	return null

## The single-core policies (the tuned policy is global-only, so it is not
## listed; the single-core validator does not know it).
static func all_policies() -> Array[int]:
	var out: Array[int] = [SimConst.POLICY_FIFO, SimConst.POLICY_RM, SimConst.POLICY_EDF, SimConst.POLICY_LLF]
	return out
