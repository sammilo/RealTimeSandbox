extends RefCounted
## Run descriptors whose hashes are pinned in tests/baselines/baselines.json.
## Shared by tests/test_baselines.gd (checks) and tools/make_baselines.gd (writes).
##
## A changed hash means a result changed. That is ONLY fine when intended (a bug
## fix, a spec change, an engine upgrade).
const U := preload("res://tests/test_util.gd")
const G1 := "res://data/tasksets/g1_ll_counterexample.json"
const SPORADIC := "res://data/tasksets/sporadic_demo.json"
const HARMONIC := "res://data/tasksets/harmonic_full.json"
const DHALL := "res://data/tasksets/dhall_2core.json"
const MIGRATION := "res://data/tasksets/migration_2core.json"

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
	# Multi-core. Dhall set (2 cores): Dhall's effect under both global
	# policies, no misses when partitioned.
	{"name": "dhall_global_edf", "path": DHALL, "policy": "EDF", "mode": "global", "overrides": {}},
	{"name": "dhall_global_rm", "path": DHALL, "policy": "RM", "mode": "global", "overrides": {}},
	{"name": "dhall_partitioned_edf", "path": DHALL, "policy": "EDF", "mode": "partitioned", "overrides": {}},
	# One migration under global EDF.
	{"name": "migration_global_edf", "path": MIGRATION, "policy": "EDF", "mode": "global", "overrides": {}},
	# Sporadic arrivals and random execution times on 2 cores; abort and
	# non-sticky variants cover the other config paths.
	{"name": "sporadic_global_edf_2core", "path": SPORADIC, "policy": "EDF", "mode": "global",
			"overrides": {"cores": 2}},
	{"name": "sporadic_global_rm_2core_abort", "path": SPORADIC, "policy": "RM", "mode": "global",
			"overrides": {"cores": 2, "miss_policy": "abort"}},
	{"name": "sporadic_partitioned_edf_2core", "path": SPORADIC, "policy": "EDF", "mode": "partitioned",
			"overrides": {"cores": 2, "sticky_ties": false}},
]

## Seeds whose first RNG_DRAWS RandStream outputs are pinned (engine RNG check).
const RNG_SEEDS := [1, 42, 12345, 4294967295]
const RNG_DRAWS := 5

## Runs one case and returns its hashes, or {} if it cannot be built
## (missing file, invalid overrides, unsupported policy, not partitionable).
## The mode is not part of task_set_hash (it is a run choice, like the
## policy), so cases that differ only in mode share that hash; their logs differ.
static func run_case(c: Dictionary) -> Dictionary:
	var ts := U.load_set(c["path"])
	if ts == null:
		return {}
	if not (c["overrides"] as Dictionary).is_empty():
		ts = U.with_overrides(ts, c["overrides"])
		if ts == null:
			return {}
	var policy := SimConst.policy_from_name(c["policy"])
	var mode: String = c.get("mode", "single")
	var tr: Trace = null
	var ev_log: EventLog = null
	if mode == "global":
		var g := GlobalEngine.create(ts, policy)
		if not g.ok():
			push_error("%s: %s" % [c["name"], g.error])
			return {}
		g.run_to_end()
		tr = g.trace
		ev_log = g.event_log
	elif mode == "partitioned":
		var p := PartitionedRunner.create(ts, policy)
		if not p.ok():
			push_error("%s: %s" % [c["name"], p.error])
			return {}
		p.run_to_end()
		tr = p.trace
		ev_log = p.event_log
	else:
		var engine := U.run(ts, policy)
		tr = engine.trace
		ev_log = engine.event_log
	return {
		"task_set_hash": ts.hash_hex(),
		"trace_hash": tr.hash_hex(),
		"log_hash": ev_log.hash_hex(),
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
