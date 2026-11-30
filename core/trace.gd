class_name Trace
extends RefCounted
## The complete, pre-generated list of jobs for one run.
##
## Stored as fixed-width int32 records [task_id, job_index, release, deadline, exec]
## ordered by (release, task_id, job_index). Every scheduler replays the same
## Trace, so comparisons between policies are paired: same arrivals, same
## execution times, different policy.

const WIDTH := 5
const F_TASK := 0
const F_JOB := 1
const F_RELEASE := 2
const F_DEADLINE := 3 # absolute deadline d = r + D
const F_EXEC := 4 # actual execution time e (hidden from schedulers)

var data := PackedInt32Array()
var horizon: int = 0 # jobs are generated for releases r < horizon
var error: String = "" # non-empty if generation failed (data is then empty)

func ok() -> bool:
	return error.is_empty()

func size() -> int:
	return IntMath.div(data.size(), WIDTH)

func at(i: int, field: int) -> int:
	return data[i * WIDTH + field]

## SHA-256 of the records. 
func hash_hex() -> String:
	return HashUtil.sha256_ints(data)

## Sum of actual execution times of all jobs (for U_demand).
func total_exec() -> int:
	var s := 0
	for i in size():
		s += at(i, F_EXEC)
	return s
