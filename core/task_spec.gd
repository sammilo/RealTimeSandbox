class_name TaskSpec
extends RefCounted
## One task tau_i = (id, type, C, T, D, phase, arrival_model, exec_model).
##
## Instances are created and validated by TaskSetIO; all defaults are already
## filled in, so the canonical encoding below never depends on which optional
## JSON keys were present.

var id: int = 0
var name: String = ""
var type: int = SimConst.TASK_PERIODIC
var wcet: int = 0 # C: worst-case execution time (ticks)
var period: int = 0 # T: period (periodic) or minimum inter-arrival time (sporadic)
var deadline: int = 0 # D: relative deadline, with 1 <= C <= D <= T (spec A6)
var phase: int = 0 # phi: offset of the first release

# Arrival model (sporadic only; ARR_NONE if periodic).
var arrival_kind: int = SimConst.ARR_NONE
var max_extra: int = 0 # uniform_extra / geometric: upper bound on extra gap
var p_permille: int = 0 # geometric: per-draw stop probability, in 1/1000

# Execution-time model. exec_* bounds always satisfy 1 <= value <= C.
var exec_kind: int = SimConst.EXEC_CONSTANT
var exec_min: int = 0 # uniform / mostly_low lower bound (the BCET)
var exec_max: int = 0 # uniform upper bound
var p_high_permille: int = 0 # mostly_low: chance (in 1/1000) that a job takes exactly C
var exec_low_max: int = 0 # mostly_low: upper bound of the "low" range

func is_sporadic() -> bool:
	return type == SimConst.TASK_SPORADIC

## Fixed-width int32 record used for task_set_hash.
## [id, type, C, T, D, phi, a_kind, a_p1, a_p2, e_kind, e_p1, e_p2, e_p3]
## Unused parameters are 0, so two equivalent task sets encode the same.
func canonical_record() -> PackedInt32Array:
	var a_p1 := 0
	var a_p2 := 0
	if arrival_kind == SimConst.ARR_UNIFORM_EXTRA:
		a_p1 = max_extra
	elif arrival_kind == SimConst.ARR_GEOMETRIC:
		a_p1 = p_permille
		a_p2 = max_extra

	var e_p1 := 0
	var e_p2 := 0
	var e_p3 := 0
	if exec_kind == SimConst.EXEC_UNIFORM:
		e_p1 = exec_min
		e_p2 = exec_max
	elif exec_kind == SimConst.EXEC_MOSTLY_LOW:
		e_p1 = p_high_permille
		e_p2 = exec_min
		e_p3 = exec_low_max

	return PackedInt32Array([id, type, wcet, period, deadline, phase,
			arrival_kind, a_p1, a_p2, exec_kind, e_p1, e_p2, e_p3])

## JSON-ready dictionary (used when saving).
func to_dict() -> Dictionary:
	var d := {
		"id": id,
		"name": name,
		"type": "sporadic" if is_sporadic() else "periodic",
		"C": wcet,
		"T": period,
		"D": deadline,
		"phase": phase,
	}
	if is_sporadic():
		if arrival_kind == SimConst.ARR_UNIFORM_EXTRA:
			d["arrival_model"] = {"kind": "uniform_extra", "max_extra": max_extra}
		elif arrival_kind == SimConst.ARR_GEOMETRIC:
			d["arrival_model"] = {"kind": "geometric", "p_permille": p_permille, "max_extra": max_extra}
		else:
			d["arrival_model"] = {"kind": "worst_case"}

	if exec_kind == SimConst.EXEC_UNIFORM:
		d["exec_model"] = {"kind": "uniform", "min": exec_min, "max": exec_max}
	elif exec_kind == SimConst.EXEC_MOSTLY_LOW:
		d["exec_model"] = {"kind": "mostly_low", "p_high_permille": p_high_permille,
				"min": exec_min, "low_max": exec_low_max}
	else:
		d["exec_model"] = {"kind": "constant"}
	return d
