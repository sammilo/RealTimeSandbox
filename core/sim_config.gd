class_name SimConfig
extends RefCounted
## Run configuration stored in the task-set file. 

var horizon: int = 0 # resolved horizon H in ticks (always >= 1 after loading)
var horizon_auto: bool = true # the file said "auto"; kept so saving round-trips
var max_horizon: int = SimConst.DEFAULT_MAX_HORIZON
var miss_policy: int = SimConst.MISS_CONTINUE
var ctx_switch_cost: int = 0 # kappa; default 0, cost > 0 implementation pending
var sticky_ties: bool = true # tie-break step (EDF and LLF only)
var cores: int = 1 # default 1, multi-core implementation pending
var tick_us: int = 0 # display metadata only; 0 means null; never affects results

func to_dict() -> Dictionary:
	var d := {
		"horizon": "auto", # number of ticks to simulate (ticks 0 to H − 1)
		"max_horizon": max_horizon,
		"miss_policy": "continue",
		"ctx_switch_cost": ctx_switch_cost,
		"sticky_ties": sticky_ties,
		"cores": cores,
		"tick_us": null,
	}
	# Set typed values separately (avoids mixed-type ternaries).
	if not horizon_auto:
		d["horizon"] = horizon
	if miss_policy == SimConst.MISS_ABORT:
		d["miss_policy"] = "abort"
	if tick_us > 0:
		d["tick_us"] = tick_us
	return d
