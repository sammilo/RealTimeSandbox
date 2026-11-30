extends RefCounted
## Run descriptors whose hashes are pinned in tests/baselines/baselines.json.
## Shared by tests/test_baselines.gd (checks) and tools/make_baselines.gd (writes).
##
## A changed hash means a result changed. That is fine when intended (a bug
## fix, a spec change, an engine upgrade), but it must be deliberate: re-run
## the tool and say why in the commit message.

const U := preload("res://tests/test_util.gd")
const G1 := "res://data/tasksets/g1_ll_counterexample.json"
const SPORADIC := "res://data/tasksets/sporadic_demo.json"
const HARMONIC := "res://data/tasksets/harmonic_full.json"

const CASES := [
	{"name": "g1_rm", "path": G1, "policy": "RM", "overrides": {}},
	{"name": "g1_edf", "path": G1, "policy": "EDF", "overrides": {}},
	{"name": "g1_edf_nonsticky", "path": G1, "policy": "EDF", "overrides": {"sticky_ties": false}},
	{"name": "g1_fifo", "path": G1, "policy": "FIFO", "overrides": {}},
	{"name": "g1_llf", "path": G1, "policy": "LLF", "overrides": {}},
	{"name": "g1_rm_abort", "path": G1, "policy": "RM", "overrides": {"miss_policy": "abort"}},
	{"name": "g1_llf_overhead", "path": G1, "policy": "LLF", "overrides": {"ctx_switch_cost": 1}},
	{"name": "sporadic_fifo", "path": SPORADIC, "policy": "FIFO", "overrides": {}},
	{"name": "sporadic_rm", "path": SPORADIC, "policy": "RM", "overrides": {}},
	{"name": "sporadic_edf", "path": SPORADIC, "policy": "EDF", "overrides": {}},
	{"name": "sporadic_llf", "path": SPORADIC, "policy": "LLF", "overrides": {}},
	{"name": "harmonic_rm", "path": HARMONIC, "policy": "RM", "overrides": {}},
]

## Seeds whose first RNG_DRAWS RandStream outputs are pinned (engine RNG check).
const RNG_SEEDS := [1, 42, 12345, 4294967295]
const RNG_DRAWS := 5

## Runs one case and returns its hashes, or {} if it cannot be built.
static func run_case(c: Dictionary) -> Dictionary:
	var ts := U.load_set(c["path"])
	if ts == null:
		return {}
	if not (c["overrides"] as Dictionary).is_empty():
		ts = U.with_overrides(ts, c["overrides"])
	var engine := U.run(ts, SimConst.policy_from_name(c["policy"]))
	return {
		"task_set_hash": ts.hash_hex(),
		"trace_hash": engine.trace.hash_hex(),
		"log_hash": engine.event_log.hash_hex(),
	}

## First RNG_DRAWS outputs of RandStream for each pinned seed, keyed by seed string.
static func rng_known_answers() -> Dictionary:
	var out := {}
	for s: int in RNG_SEEDS:
		var stream := RandStream.new(s)
		var draws: Array = []
		for _i in RNG_DRAWS:
			draws.append(stream.next_u32())
		out[str(s)] = draws
	return out
