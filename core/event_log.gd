class_name EventLog
extends RefCounted
## Flat event log of 6-int records [tick, type, task_id, job_index, aux, core].
##
## The engine appends records in canonical order: tick non-decreasing, then by
## type code within a tick, then by (task_id, job_index), then by core. The log
## is the single source for displaying metrics and the Gantt chart; views only
## read it, so rendering speed can never change a result.
##
## Core field: the core an event happened on (DISPATCH, PREEMPT, COMPLETE,
## IDLE_BEGIN, ABORT of a running job). Events not tied to a core (RELEASE,
## MISS, ABORT of a waiting job, END) use core 0. Single-core runs use 0 everywhere.

## Layout version of the records. 1 = 5-int records (no core), 2 = 6-int
## records with core. A change here changes every log hash.
const LOG_VERSION := 2

const WIDTH := 6
const F_TICK := 0
const F_TYPE := 1
const F_TASK := 2
const F_JOB := 3
const F_AUX := 4
const F_CORE := 5

# Field positions of a segment returned by segments().
# A segment is either a job or an idle stretch.
const SEG_START := 0
const SEG_END := 1
const SEG_TASK := 2 # 0 for idle
const SEG_JOB := 3 # 0 for idle
const SEG_CORE := 4

var data := PackedInt32Array() # packed array for speed/memory

## `core` defaults to 0, so single-core call sites stay unchanged.
func add(tick: int, ev_type: int, task_id: int, job_index: int, aux: int, core: int = 0) -> void:
	data.append(tick)
	data.append(ev_type)
	data.append(task_id)
	data.append(job_index)
	data.append(aux)
	data.append(core)

func size() -> int:
	return IntMath.div(data.size(), WIDTH)

func at(i: int, field: int) -> int:
	return data[i * WIDTH + field]

## SHA-256 of the raw little-endian int32 bytes.
func hash_hex() -> String:
	return HashUtil.sha256_ints(data)

## Gantt view derived from the log, with one lane per core.
## Returns [start, end, task_id, job_index, core] over [start, end).
## Idle stretches have task_id = job_index = 0.
## A job segment opens at DISPATCH (on the record's core) and closes at the next
## PREEMPT, COMPLETE or ABORT of that job, or at END. Closing events are matched
## to the core whose open bar holds that job, so they do not rely on their own
## core field.
## For a live, unfinished log, pass until_tick = engine.now to close open segments.
func segments(until_tick: int = -1) -> Array[PackedInt32Array]:
	var out: Array[PackedInt32Array] = []
	# Per-core state, indexed by core and grown on demand.
	var open_kind := PackedInt32Array() # 0 = nothing open, 1 = job, 2 = idle
	var open_start := PackedInt32Array()
	var open_task := PackedInt32Array()
	var open_job := PackedInt32Array()
	for i in size():
		var t := at(i, F_TICK)
		var ty := at(i, F_TYPE)
		var tid := at(i, F_TASK)
		var k := at(i, F_JOB)
		if ty == SimConst.EV_DISPATCH or ty == SimConst.EV_IDLE_BEGIN:
			var c := at(i, F_CORE)
			while open_kind.size() <= c:
				open_kind.append(0)
				open_start.append(0)
				open_task.append(0)
				open_job.append(0)
			# In a valid log nothing is open on this core except possibly idle
			# (closed by a DISPATCH). Closing defensively keeps the view sane on a
			# bad log; the TraceValidator is what reports such errors.
			if open_kind[c] != 0 and t > open_start[c]:
				out.append(PackedInt32Array([open_start[c], t, open_task[c], open_job[c], c]))
			open_kind[c] = 1 if ty == SimConst.EV_DISPATCH else 2
			open_start[c] = t
			open_task[c] = tid if ty == SimConst.EV_DISPATCH else 0
			open_job[c] = k if ty == SimConst.EV_DISPATCH else 0
		elif ty == SimConst.EV_PREEMPT or ty == SimConst.EV_COMPLETE or ty == SimConst.EV_ABORT:
			# Close the bar of whichever core is running this job (ABORT of a
			# waiting job matches no core and closes nothing).
			for c in open_kind.size():
				if open_kind[c] == 1 and open_task[c] == tid and open_job[c] == k:
					out.append(PackedInt32Array([open_start[c], t, open_task[c], open_job[c], c]))
					open_kind[c] = 0
					break
		elif ty == SimConst.EV_END:
			for c in open_kind.size():
				if open_kind[c] != 0 and t > open_start[c]:
					out.append(PackedInt32Array([open_start[c], t, open_task[c], open_job[c], c]))
				open_kind[c] = 0
	for c in open_kind.size():
		if open_kind[c] != 0 and until_tick > open_start[c]:
			out.append(PackedInt32Array([open_start[c], until_tick, open_task[c], open_job[c], c]))
	return out

## Human-readable dump, one event per line.
func dump(max_lines: int = 200) -> String:
	var lines := PackedStringArray()
	for i in mini(size(), max_lines):
		lines.append("%6d  %-10s  task=%d job=%d aux=%d core=%d" % [at(i, F_TICK),
				SimConst.event_name(at(i, F_TYPE)), at(i, F_TASK), at(i, F_JOB), at(i, F_AUX),
				at(i, F_CORE)])
	if size() > max_lines:
		lines.append("... (%d more)" % (size() - max_lines))
	return "\n".join(lines)
