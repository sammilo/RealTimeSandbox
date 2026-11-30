extends "res://tests/test_case.gd"
## Test task-set JSON: loading, defaults, validation errors, hashing, and saving.

const U := preload("res://tests/test_util.gd")

## A small valid document used as the starting point for the error cases.
func _base() -> Dictionary:
	return {
		"version": 1,
		"name": "base",
		"seed": 7,
		"config": {"horizon": 40},
		"tasks": [
			{"id": 1, "type": "periodic", "C": 2, "T": 5, "D": 5},
			{"id": 2, "type": "sporadic", "C": 1, "T": 10, "D": 8,
				"arrival_model": {"kind": "uniform_extra", "max_extra": 5}},
		],
	}

func test_load_g1() -> void:
	var res := TaskSetIO.load_file(U.G1_PATH)
	check(res.ok(), "G1 loads: %s" % res.error_text())
	if not res.ok():
		return
	var ts := res.task_set
	check_eq(ts.name, "g1_ll_counterexample", "name")
	check_eq(ts.master_seed, 12345, "seed")
	check_eq(ts.config.horizon, 35, "horizon")
	check_eq(ts.config.miss_policy, SimConst.MISS_CONTINUE, "miss policy")
	check_eq(ts.config.sticky_ties, true, "sticky ties")
	check_eq(ts.tasks.size(), 2, "task count")
	check_eq([ts.tasks[0].wcet, ts.tasks[0].period, ts.tasks[0].deadline], [2, 5, 5], "task 1 C, T, D")
	check_eq([ts.tasks[1].wcet, ts.tasks[1].period, ts.tasks[1].deadline], [4, 7, 7], "task 2 C, T, D")
	check(ts.get_task(2) == ts.tasks[1], "lookup by id")

## JSON numbers arrive as floats; integral ones must load as ints.
func test_json_numbers_become_ints() -> void:
	var res := TaskSetIO.parse_text('{"version": 1, "seed": 3, "tasks": [{"id": 1, "type": "periodic", "C": 2.0, "T": 4}]}')
	check(res.ok(), "integral float accepted: %s" % res.error_text())
	if res.ok():
		check_eq(typeof(res.task_set.tasks[0].wcet), TYPE_INT, "C stored as int")
		check_eq(res.task_set.tasks[0].wcet, 2, "C value")

func test_defaults_are_filled() -> void:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0,
			"tasks": [{"id": 1, "type": "periodic", "C": 1, "T": 4}]})
	check(res.ok(), "minimal set loads: %s" % res.error_text())
	if not res.ok():
		return
	var t := res.task_set.tasks[0]
	check_eq(t.deadline, 4, "D defaults to T")
	check_eq(t.phase, 0, "phase defaults to 0")
	check_eq(t.name, "t1", "name defaults to t<id>")
	check_eq(t.exec_kind, SimConst.EXEC_CONSTANT, "exec model defaults to constant")
	check_eq(res.task_set.config.horizon, 8, "auto horizon = max(phase) + 2*Hp = 0 + 2*4")
	check_eq(res.task_set.config.miss_policy, SimConst.MISS_CONTINUE, "miss policy default")

func test_sporadic_defaults_to_worst_case_arrivals() -> void:
	var d := _base()
	(d["tasks"][1] as Dictionary).erase("arrival_model")
	var res := TaskSetIO.parse_dict(d)
	check(res.ok(), "loads: %s" % res.error_text())
	if res.ok():
		check_eq(res.task_set.tasks[1].arrival_kind, SimConst.ARR_WORST_CASE, "arrival kind")

## Each case: [description, key path into the document, new value, expected
## error fragment]. The value ERASE removes the key instead of setting it.
const ERASE := "__erase__"
const INVALID_CASES := [
	["C > D", ["tasks", 0, "C"], 6, "requires C <= D"],
	["D > T", ["tasks", 0, "D"], 9, "requires D <= T"],
	["duplicate id", ["tasks", 1, "id"], 1, "duplicate task id 1"],
	["unknown root key", ["extra"], 1, "unknown key \"extra\""],
	["unknown task key", ["tasks", 0, "WCET"], 1, "unknown key \"WCET\""],
	["fractional C", ["tasks", 0, "C"], 2.5, "must be an integer"],
	["string C", ["tasks", 0, "C"], "2", "must be an integer"],
	["missing T", ["tasks", 0, "T"], ERASE, "tasks[0].T: required"],
	["bad type", ["tasks", 0, "type"], "aperiodic", "must be one of"],
	["periodic with arrival model", ["tasks", 0, "arrival_model"], {"kind": "worst_case"}, "must not have an arrival_model"],
	["auto horizon with sporadic", ["config", "horizon"], "auto", "needs all-periodic"],
	["horizon 0", ["config", "horizon"], 0, "config.horizon: 0 is outside"],
	["horizon over max_horizon", ["config", "max_horizon"], 10, "exceeds max_horizon"],
	["zero cores", ["config", "cores"], 0, "config.cores: 0 is outside"],
	["too many cores", ["config", "cores"], 17, "config.cores: 17 is outside"],
	["negative context-switch cost", ["config", "ctx_switch_cost"], -1, "config.ctx_switch_cost: -1 is outside"],
	["fractional context-switch cost", ["config", "ctx_switch_cost"], 0.5, "must be an integer"],
	["negative seed", ["seed"], -1, "root.seed: -1 is outside"],
	["seed above 2^32 - 1", ["seed"], 4294967296, "root.seed: 4294967296 is outside"],
	["version 2", ["version"], 2, "root.version: 2 is outside"],
	["no tasks", ["tasks"], [], "must hold 1 to"],
	["uniform max > C", ["tasks", 0, "exec_model"], {"kind": "uniform", "min": 1, "max": 3}, "max: 3 is outside"],
	["uniform min > max", ["tasks", 0, "exec_model"], {"kind": "uniform", "min": 2, "max": 1}, "requires min <= max"],
	["reserved core_affinity", ["tasks", 0, "core_affinity"], 0, "reserved for a later version"],
	["bad miss policy", ["config", "miss_policy"], "skip", "must be one of"],
	["geometric p_permille 0", ["tasks", 1, "arrival_model"], {"kind": "geometric", "p_permille": 0, "max_extra": 5}, "p_permille: 0 is outside"],
]

func test_rejects_invalid_documents() -> void:
	for c: Array in INVALID_CASES:
		var d := _base()
		_set_path(d, c[1], c[2])
		var res := TaskSetIO.parse_dict(d)
		check(not res.ok(), "%s: should be rejected" % c[0])
		check_contains(res.errors, c[3], c[0])

## Walks `path` (keys and array indices) and sets or erases the last element.
## Values are deep-copied so the constant table is never modified.
func _set_path(doc: Dictionary, path: Array, value: Variant) -> void:
	var node: Variant = doc
	for i in path.size() - 1:
		node = node[path[i]]
	var last: Variant = path[path.size() - 1]
	if typeof(value) == TYPE_STRING and value == ERASE:
		(node as Dictionary).erase(last)
	elif typeof(value) == TYPE_DICTIONARY or typeof(value) == TYPE_ARRAY:
		node[last] = value.duplicate(true)
	else:
		node[last] = value

func test_reports_json_syntax_errors() -> void:
	var res := TaskSetIO.parse_text("{ \"version\": 1, ", "broken.json")
	check(not res.ok(), "broken JSON rejected")
	check_contains(res.errors, "JSON parse error", "syntax error message")

## The hash covers content, not formatting: key order, whitespace, CRLF line
## endings, names and task order in the file must not change it.
func test_hash_ignores_formatting() -> void:
	var compact := '{"version":1,"seed":5,"config":{"horizon":20},"tasks":[{"id":1,"type":"periodic","C":1,"T":4},{"id":2,"type":"periodic","C":2,"T":5}]}'
	var pretty := '{\r\n  "tasks": [\r\n    {"T": 5, "C": 2, "type": "periodic", "id": 2, "name": "second"},\r\n    {"id": 1, "C": 1, "T": 4, "type": "periodic", "name": "first"}\r\n  ],\r\n  "config": {"horizon": 20},\r\n  "seed": 5,\r\n  "version": 1,\r\n  "name": "other name"\r\n}\r\n'
	var a := TaskSetIO.parse_text(compact)
	var b := TaskSetIO.parse_text(pretty)
	check(a.ok() and b.ok(), "both load")
	if a.ok() and b.ok():
		check_eq(b.task_set.tasks[0].id, 1, "tasks sorted by id")
		check_eq(a.task_set.hash_hex(), b.task_set.hash_hex(), "hash equal across formatting")

func test_hash_changes_with_content() -> void:
	var base := TaskSetIO.parse_dict(_base()).task_set
	var h0 := base.hash_hex()
	var d1 := _base()
	d1["tasks"][0]["C"] = 3
	check(TaskSetIO.parse_dict(d1).task_set.hash_hex() != h0, "C change changes hash")
	var d2 := _base()
	d2["seed"] = 8
	check(TaskSetIO.parse_dict(d2).task_set.hash_hex() != h0, "seed change changes hash")
	var d3 := _base()
	d3["config"]["sticky_ties"] = false
	check(TaskSetIO.parse_dict(d3).task_set.hash_hex() != h0, "config change changes hash")

func test_large_seed_encodes() -> void:
	var d := _base()
	d["seed"] = 4294967295
	var res := TaskSetIO.parse_dict(d)
	check(res.ok(), "max seed accepted: %s" % res.error_text())
	if res.ok():
		check_eq(res.task_set.master_seed, 4294967295, "seed kept as unsigned value")
		check_eq(res.task_set.canonical_ints()[2], -1, "seed encoded as two's-complement int32")

func test_save_and_reload_round_trip() -> void:
	for path in [U.G1_PATH, U.SPORADIC_PATH, U.HARMONIC_PATH]:
		var ts := U.load_set(path)
		check(ts != null, "%s loads" % path)
		if ts == null:
			continue
		var out_path := "user://roundtrip_%s" % path.get_file()
		check_eq(TaskSetIO.save_file(ts, out_path), OK, "save %s" % path.get_file())
		var again := TaskSetIO.load_file(out_path)
		check(again.ok(), "reload %s: %s" % [path.get_file(), again.error_text()])
		if again.ok():
			check_eq(again.task_set.hash_hex(), ts.hash_hex(), "hash after round trip (%s)" % path.get_file())
		DirAccess.remove_absolute(ProjectSettings.globalize_path(out_path))

func test_with_overrides() -> void:
	var ts := U.load_set(U.G1_PATH)
	var res := TaskSetIO.with_overrides(ts, {"sticky_ties": false, "miss_policy": "abort"})
	check(res.ok(), "overrides valid: %s" % res.error_text())
	if res.ok():
		check_eq(res.task_set.config.sticky_ties, false, "sticky overridden")
		check_eq(res.task_set.config.miss_policy, SimConst.MISS_ABORT, "miss policy overridden")
		check(res.task_set.hash_hex() != ts.hash_hex(), "a different config is a different run descriptor")
		check_eq(ts.config.sticky_ties, true, "original task set unchanged")

## ctx_switch_cost defaults to 0 and accepts any non-negative integer. It is
## part of the run descriptor, so it changes task_set_hash.
func test_context_switch_cost() -> void:
	var ts := U.load_set(U.G1_PATH)
	check_eq(ts.config.ctx_switch_cost, 0, "default kappa")
	var res := TaskSetIO.with_overrides(ts, {"ctx_switch_cost": 2})
	check(res.ok(), "kappa = 2 accepted: %s" % res.error_text())
	if res.ok():
		check_eq(res.task_set.config.ctx_switch_cost, 2, "kappa stored")
		check(res.task_set.hash_hex() != ts.hash_hex(), "kappa changes task_set_hash")
		check_eq(ts.config.ctx_switch_cost, 0, "original task set unchanged")

## cores defaults to 1 and accepts 1 to MAX_CORES, even more cores than tasks.
## It is part of the run descriptor, so it changes task_set_hash.
func test_cores() -> void:
	var ts := U.load_set(U.G1_PATH)
	check_eq(ts.config.cores, 1, "default cores")
	for m: int in [2, 4, SimConst.MAX_CORES]:
		var res := TaskSetIO.with_overrides(ts, {"cores": m})
		check(res.ok(), "cores = %d accepted: %s" % [m, res.error_text()])
		if res.ok():
			check_eq(res.task_set.config.cores, m, "cores = %d stored" % m)
			check(res.task_set.hash_hex() != ts.hash_hex(), "cores = %d changes task_set_hash" % m)

func test_auto_horizon_limits() -> void:
	# Coprime large periods: hyperperiod far above max_horizon -> error.
	var big := TaskSetIO.parse_dict({"version": 1, "seed": 0, "tasks": [
		{"id": 1, "type": "periodic", "C": 1, "T": 999983},
		{"id": 2, "type": "periodic", "C": 1, "T": 999979}]})
	check_contains(big.errors, "hyperperiod exceeds max_horizon", "huge hyperperiod")
	# Auto horizon 20 + 2*20 = 60 > max_horizon 50 -> capped with a warning.
	var capped := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"max_horizon": 50}, "tasks": [
		{"id": 1, "type": "periodic", "C": 1, "T": 10},
		{"id": 2, "type": "periodic", "C": 1, "T": 20, "phase": 20}]})
	check(capped.ok(), "capped set loads: %s" % capped.error_text())
	if capped.ok():
		check_eq(capped.task_set.config.horizon, 50, "horizon capped")
		check_eq(capped.warnings.size(), 1, "one warning")
