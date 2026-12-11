class_name Job
extends RefCounted
## A released job J_{i,k} at run time.
##
## Schedulers can read every field here. 
## The job's ACTUAL execution time e is hidden since a real scheduler cannot 
## know e in advance, so it must reason with remaining_wcet() = C - executed. 
## This matters for LLF, whose laxity is computed from WCET, not from e.

var task_id: int
var job_index: int # k, starting at 1
var release: int # r
var deadline: int # absolute deadline d = r + D
var wcet: int # C of the owning task
var period: int # T of the owning task (RM priority key)
var trace_pos: int # row in the Trace; engine bookkeeping only

var executed: int = 0 # x: ticks executed so far
var missed: bool = false # set once at miss detection (never cleared)
var in_ready: bool = false # currently in the ready set R
var aborted: bool = false # removed at its deadline under miss_policy "abort"
var finish: int = -1 # f, set on completion (-1 while unfinished)

# Multi-core bookkeeping (global engine only; single-core engines leave these at -1).
var core: int = -1 # core it ran on in the previous tick, if still running there; -1 otherwise
var last_core: int = -1 # core it last ran on (-1 = never ran); used for migrations

func _init(p_task_id: int, p_job_index: int, p_release: int, p_deadline: int,
		p_wcet: int, p_period: int, p_trace_pos: int) -> void:
	task_id = p_task_id
	job_index = p_job_index
	release = p_release
	deadline = p_deadline
	wcet = p_wcet
	period = p_period
	trace_pos = p_trace_pos

## remaining_wcet (rem) = C - x. Never negative since e <= C and job stops at x == e.
func remaining_wcet() -> int:
	return wcet - executed

## Dynamic laxity lambda(J, t) = d - t - rem.
## While the job runs, t and rem both change by 1 per tick, so laxity stays
## constant; while it waits, laxity drops by 1 per tick. Negative laxity means
## the job cannot finish by d if it really needs its full WCET.
func laxity(now: int) -> int:
	return deadline - now - remaining_wcet()

func label() -> String:
	return "J%d,%d" % [task_id, job_index]
