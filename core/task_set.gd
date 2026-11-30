class_name TaskSet
extends RefCounted
## A validated task set: master seed, config and tasks sorted by id.
##
## Used by trace generator, engine, metrics, validator and tests.
## Fields are populated and checked by TaskSetIO (load_file / parse_text / parse_dict).

var format_version: int = SimConst.FORMAT_VERSION
var name: String = ""
var master_seed: int = 0 # JSON key "seed" from [0, 2^32 - 1]
var config: SimConfig = SimConfig.new()
var tasks: Array[TaskSpec] = [] # ascending id (canonical order)
var _by_id: Dictionary = {} # id -> TaskSpec, lookup only (never iterated)

## Called by TaskSetIO once tasks are sorted and validated.
func rebuild_index() -> void:
	_by_id.clear()
	for t: TaskSpec in tasks:
		_by_id[t.id] = t

func get_task(task_id: int) -> TaskSpec:
	return _by_id.get(task_id, null)

## Hyperperiod H_p = lcm(T_1 .. T_n), or -1 if it exceeds cap.
func hyperperiod(cap: int) -> int:
	var h := 1
	for t: TaskSpec in tasks:
		h = IntMath.lcm_capped(h, t.period, cap)
		if h < 0:
			return -1
	return h

## Canonical int32 encoding: prefix [version, n, seed, horizon, miss_policy, 
## kappa, sticky, cores] followed by 13-int record per task in asc. id order.
## max_horizon (a load-time limit, not part of the run).
# Golden test G1 encoding example:
# [1, 2, 12345, 35, 1, 0, 1, 1,          prefix: version 1, 2 tasks, seed 12345, H 35,
#                                        continue, kappa 0, sticky on, 1 core
# 1, 1, 2, 5, 5, 0, 0,0,0, 1, 0,0,0,     task 1: id 1, periodic, C 2, T 5, D 5, phase 0,
#                                        no arrival model, constant exec
# 2, 1, 4, 7, 7, 0, 0,0,0, 1, 0,0,0]     task 2: id 2, periodic, C 4, T 7, D 7, phase 0,
#                                        no arrival model, constant exec
func canonical_ints() -> PackedInt32Array:
	var out := PackedInt32Array([
		format_version,
		tasks.size(),
		IntMath.to_i32(master_seed), # seeds above 2^31 - 1 wrap explicitly (two's complement)
		config.horizon,
		config.miss_policy,
		config.ctx_switch_cost,
		1 if config.sticky_ties else 0,
		config.cores,
	])
	for t: TaskSpec in tasks:
		out.append_array(t.canonical_record())
	return out

func hash_hex() -> String:
	return HashUtil.sha256_ints(canonical_ints())

## Static utilization as a float, for display only.
func utilization() -> float:
	var u := 0.0
	for t: TaskSpec in tasks:
		u += float(t.wcet) / float(t.period)
	return u

func to_dict() -> Dictionary:
	var task_list: Array = []
	for t: TaskSpec in tasks:
		task_list.append(t.to_dict())
	return {
		"version": format_version,
		"name": name,
		"seed": master_seed,
		"config": config.to_dict(),
		"tasks": task_list,
	}
