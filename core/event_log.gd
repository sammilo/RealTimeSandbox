class_name EventLog
extends RefCounted
## Flat event log of 5-int records [tick, type, task_id, job_index, aux].
##
## The engine appends records in canonical order: tick non-decreasing, then by
## type code within a tick, then by (task_id, job_index). The log is the single
## source for displaying metrics and the Gantt chart; views only read it, so
## rendering speed can never change a result.

const WIDTH := 5
const F_TICK := 0
const F_TYPE := 1
const F_TASK := 2
const F_JOB := 3
const F_AUX := 4

# Field positions of a segment returned by segments().
# A segment is either a job or an idle stretch.
const SEG_START := 0
const SEG_END := 1
const SEG_TASK := 2 # 0 for idle
const SEG_JOB := 3 # 0 for idle

var data := PackedInt32Array() # packed array for speed/memory

func add(tick: int, ev_type: int, task_id: int, job_index: int, aux: int) -> void:
	data.append(tick)
	data.append(ev_type)
	data.append(task_id)
	data.append(job_index)
	data.append(aux)

func size() -> int:
	return IntMath.div(data.size(), WIDTH)

func at(i: int, field: int) -> int:
	return data[i * WIDTH + field]

## SHA-256 of the raw little-endian int32 bytes.
func hash_hex() -> String:
	return HashUtil.sha256_ints(data)

## Gantt view derived from the log.
## Returns [start, end, task_id, job_index] over [start, end). 
## Idle stretches have task_id = job_index = 0. 
## A job segment opens at DISPATCH and closes at the next PREEMPT, COMPLETE or 
## ABORT of that job, or at END. 
## For a live, unfinished log, pass until_tick = engine.now to close open segment.
func segments(until_tick: int = -1) -> Array[PackedInt32Array]:
	var out: Array[PackedInt32Array] = []
	var open_kind := 0 # 0 = nothing open, 1 = job, 2 = idle
	var open_start := 0
	var open_task := 0
	var open_job := 0
	for i in size():
		var t := at(i, F_TICK)
		var ty := at(i, F_TYPE)
		var tid := at(i, F_TASK)
		var k := at(i, F_JOB)
		if ty == SimConst.EV_DISPATCH or ty == SimConst.EV_IDLE_BEGIN:
			# In a valid log nothing is open here except possibly idle (closed by
			# a DISPATCH). Closing defensively keeps the view sane on a bad log;
			# the TraceValidator is what reports such errors.
			if open_kind != 0 and t > open_start:
				out.append(PackedInt32Array([open_start, t, open_task, open_job]))
			open_kind = 1 if ty == SimConst.EV_DISPATCH else 2
			open_start = t
			open_task = tid if ty == SimConst.EV_DISPATCH else 0
			open_job = k if ty == SimConst.EV_DISPATCH else 0
		elif ty == SimConst.EV_PREEMPT or ty == SimConst.EV_COMPLETE or ty == SimConst.EV_ABORT:
			if open_kind == 1 and tid == open_task and k == open_job:
				out.append(PackedInt32Array([open_start, t, open_task, open_job]))
				open_kind = 0
		elif ty == SimConst.EV_END:
			if open_kind != 0 and t > open_start:
				out.append(PackedInt32Array([open_start, t, open_task, open_job]))
			open_kind = 0
	if open_kind != 0 and until_tick > open_start:
		out.append(PackedInt32Array([open_start, until_tick, open_task, open_job]))
	return out

## Human-readable dump, one event per line.
func dump(max_lines: int = 200) -> String:
	var lines := PackedStringArray()
	for i in mini(size(), max_lines):
		lines.append("%6d  %-10s  task=%d job=%d aux=%d" % [at(i, F_TICK),
				SimConst.event_name(at(i, F_TYPE)), at(i, F_TASK), at(i, F_JOB), at(i, F_AUX)])
	if size() > max_lines:
		lines.append("... (%d more)" % (size() - max_lines))
	return "\n".join(lines)
