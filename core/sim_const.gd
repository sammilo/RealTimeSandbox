class_name SimConst
extends RefCounted
## Shared constants for the simulation core.
##
## Plain integer constants are used instead of enums so that every value can be
## written straight into a PackedInt32Array without conversion.

const SPEC_VERSION := "1.0"
const FORMAT_VERSION := 1 # task-set JSON "version" field

# Task types
const TASK_PERIODIC := 1
const TASK_SPORADIC := 2

# Event types; the numeric order IS the canonical intra-tick order
const EV_COMPLETE := 1
const EV_MISS := 2
const EV_ABORT := 3
const EV_RELEASE := 4
const EV_PREEMPT := 5
const EV_DISPATCH := 6
const EV_IDLE_BEGIN := 7
const EV_OVERHEAD_BEGIN := 8 # only emitted once ctx_switch_cost > 0 is implemented
const EV_END := 9
const EV_NAMES := ["?", "COMPLETE", "MISS", "ABORT", "RELEASE", "PREEMPT",
		"DISPATCH", "IDLE_BEGIN", "OVERHEAD_BEGIN", "END"]

# Miss policies 
const MISS_CONTINUE := 1
const MISS_ABORT := 2

# Arrival models, sporadic tasks only 
const ARR_NONE := 0 # periodic tasks
const ARR_WORST_CASE := 1
const ARR_UNIFORM_EXTRA := 2
const ARR_GEOMETRIC := 3

# Execution-time models 
const EXEC_CONSTANT := 1
const EXEC_UNIFORM := 2
const EXEC_MOSTLY_LOW := 3

# Scheduling policies 
const POLICY_FIFO := 1
const POLICY_RM := 2
const POLICY_EDF := 3
const POLICY_LLF := 4
# Learned weighted priority (TunedScheduler). Global mode only; its weights
# come from TunedWeights and are part of the run, like the policy itself.
const POLICY_TUNED := 5
const POLICY_NAMES := ["?", "FIFO", "RM", "EDF", "LLF", "Tuned"]

# Multi-core scheduling modes. Chosen per run, like the policy; not stored in
# the task-set file (which holds only the number of cores).
const MODE_GLOBAL := 1 # one shared ready set; the m most urgent jobs run
const MODE_PARTITIONED := 2 # tasks assigned to cores before the run
const MODE_NAMES := ["?", "global", "partitioned"]

# Random-stream purposes 
const PURPOSE_ARRIVAL := 1
const PURPOSE_EXEC := 2
const PURPOSE_TASKGEN := 3 # experiments / random test sets only

# Limits enforced on load 
const MAX_TASKS := 32
const MAX_TASK_ID := 65535
const MAX_CORES := 16 # config "cores" accepted from 1 to MAX_CORES
const MAX_PARAM := 1_000_000 # C, T, D, phase, max_extra
const DEFAULT_MAX_HORIZON := 1_000_000
# Absolute ceiling for max_horizon. Keeps every tick value inside int32, which
# the event log and trace store (PackedInt32Array).
const MAX_HORIZON_LIMIT := 100_000_000
# Guard against accidentally generating a trace that exhausts memory.
const MAX_TRACE_JOBS := 5_000_000

static func policy_name(policy: int) -> String:
	if policy >= 1 and policy < POLICY_NAMES.size():
		return POLICY_NAMES[policy]
	return "?"

## Returns the policy code for "FIFO", "RM", "EDF", "LLF" or "Tuned"
## (case-insensitive), or 0 if the name is unknown.
static func policy_from_name(policy: String) -> int:
	var wanted := policy.to_upper()
	for i in range(1, POLICY_NAMES.size()):
		if (POLICY_NAMES[i] as String).to_upper() == wanted:
			return i
	return 0

static func mode_name(mode: int) -> String:
	if mode >= 1 and mode < MODE_NAMES.size():
		return MODE_NAMES[mode]
	return "?"

## Returns the mode code for "global" or "partitioned" (case-insensitive),
## or 0 if the name is unknown.
static func mode_from_name(mode: String) -> int:
	var idx := MODE_NAMES.find(mode.to_lower())
	return idx if idx >= 1 else 0

static func event_name(ev_type: int) -> String:
	if ev_type >= 1 and ev_type < EV_NAMES.size():
		return EV_NAMES[ev_type]
	return "?"
