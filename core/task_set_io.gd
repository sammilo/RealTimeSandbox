class_name TaskSetIO
extends RefCounted
## Loads, validates and saves task-set JSON.
##
## Validation is strict on purpose: unknown keys, non-integral numbers, values
## out of range and reserved features are all rejected with a message that
## prints the offending field, e.g. "tasks[1].C: 0 is outside [1, 1000000]".
## Every error is collected, so one load reports all problems in a file.

## Result of a load. task_set is null whenever errors is non-empty.
class LoadResult extends RefCounted:
	var task_set: TaskSet = null
	# Arrays (not PackedStringArray) so helper functions can append in place.
	var errors: Array[String] = []
	var warnings: Array[String] = []

	func ok() -> bool:
		return task_set != null and errors.is_empty()

	func error_text() -> String:
		return "\n".join(PackedStringArray(errors))

const ROOT_KEYS := ["version", "name", "seed", "config", "tasks"]
const CONFIG_KEYS := ["horizon", "max_horizon", "miss_policy", "ctx_switch_cost",
		"sticky_ties", "cores", "tick_us"]
const TASK_KEYS := ["id", "name", "type", "C", "T", "D", "phase", "arrival_model",
		"exec_model", "core_affinity", "server"]

const TYPE_NAMES := {"periodic": SimConst.TASK_PERIODIC, "sporadic": SimConst.TASK_SPORADIC}
const MISS_POLICY_NAMES := {"continue": SimConst.MISS_CONTINUE, "abort": SimConst.MISS_ABORT}
const ARRIVAL_NAMES := {"worst_case": SimConst.ARR_WORST_CASE,
		"uniform_extra": SimConst.ARR_UNIFORM_EXTRA, "geometric": SimConst.ARR_GEOMETRIC}
const EXEC_NAMES := {"constant": SimConst.EXEC_CONSTANT, "uniform": SimConst.EXEC_UNIFORM,
		"mostly_low": SimConst.EXEC_MOSTLY_LOW}

# Largest integer a float represents is 2^53.
const FLOAT_EXACT_LIMIT := 9007199254740992.0

## Reads file and performs safety checks. Errors are reported and text is passed
## on to parse_text.
static func load_file(path: String) -> LoadResult:
	if not FileAccess.file_exists(path):
		var missing := LoadResult.new()
		missing.errors.append("%s: file not found" % path)
		return missing
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty() and FileAccess.get_open_error() != OK:
		var unreadable := LoadResult.new()
		unreadable.errors.append("%s: could not read file (error %d)" % [path, FileAccess.get_open_error()])
		return unreadable
	return parse_text(text, path)

## Turns the JSON text into a dictionary. Parsing errors are reported, and the
## dictionary is passed on to parse_dict.
static func parse_text(text: String, source: String = "<text>") -> LoadResult:
	var json := JSON.new()
	var err := json.parse(text)
	if err != OK:
		var bad := LoadResult.new()
		bad.errors.append("%s: JSON parse error at line %d: %s"
				% [source, json.get_error_line(), json.get_error_message()])
		return bad
	if typeof(json.data) != TYPE_DICTIONARY:
		var not_obj := LoadResult.new()
		not_obj.errors.append("%s: top level must be a JSON object" % source)
		return not_obj
	return parse_dict(json.data, source)

## Validates a dictionary shaped like the JSON file. Also used to validate task
## sets in code (tests, experiment generators).
static func parse_dict(d: Dictionary, source: String = "<dict>") -> LoadResult:
	var res := LoadResult.new()
	var e := res.errors # all errors are compiled here
	_check_keys(d, ROOT_KEYS, "root", e) # reports any invalid top-level key

	var ts := TaskSet.new()
	# Only version 1 exists; the range check doubles as the "unsupported version" error.
	ts.format_version = _read_int(d, "version", "root", e, true, 0,
			SimConst.FORMAT_VERSION, SimConst.FORMAT_VERSION)
	ts.name = _read_string(d, "name", "root", e, source.get_file().get_basename())
	# Seeds are 32-bit, stored as a JSON number, exact as a float.
	ts.master_seed = _read_int(d, "seed", "root", e, true, 0, 0, IntMath.M32)

	# Checks that config is an object, otherwise reported.
	var cfg_raw: Variant = d.get("config", null)
	if cfg_raw != null and typeof(cfg_raw) != TYPE_DICTIONARY:
		e.append("root.config: must be an object")
		cfg_raw = null
	var cfg_dict: Dictionary = cfg_raw if cfg_raw != null else {}
	ts.config = _parse_config(cfg_dict, e)

	# Exits if tasks is missing or isn't an array.
	var tasks_raw: Variant = d.get("tasks", null)
	if typeof(tasks_raw) != TYPE_ARRAY:
		e.append("root.tasks: required, must be an array")
		return res
	var task_list: Array = tasks_raw
	if task_list.is_empty() or task_list.size() > SimConst.MAX_TASKS:
		e.append("root.tasks: must hold 1 to %d tasks (got %d)" % [SimConst.MAX_TASKS, task_list.size()])
	# Each task must be an object. Task with errors are added to list with fallback
	# values so remaning checks can continue, but their errors are reported.
	for i in task_list.size():
		var path := "tasks[%d]" % i
		if typeof(task_list[i]) != TYPE_DICTIONARY:
			e.append("%s: must be an object" % path)
			continue
		ts.tasks.append(_parse_task(task_list[i], path, e))

	# Canonicalise: sort by id. Ids are unique in any accepted file, so the 
	# comparator is a strict total order and sort stability is irrelevant.
	# Duplicates are reported right after and the set is rejected.
	ts.tasks.sort_custom(func(a: TaskSpec, b: TaskSpec) -> bool: return a.id < b.id)
	for i in range(1, ts.tasks.size()):
		if ts.tasks[i].id == ts.tasks[i - 1].id:
			e.append("root.tasks: duplicate task id %d" % ts.tasks[i].id)

	if e.is_empty():
		_resolve_horizon(ts, e, res.warnings)
	if e.is_empty():
		ts.rebuild_index()
		res.task_set = ts
	return res

## Writes the task set as JSON with LF line endings. Saving and loading again
## yields the same task_set_hash (tested in test_task_set_io.gd).
static func save_file(ts: TaskSet, path: String) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	# sort_keys = false keeps the field order of to_dict(), which reads naturally.
	f.store_string(JSON.stringify(ts.to_dict(), "  ", false) + "\n")
	f.close()
	return OK

## Returns a re-validated copy with config fields (or "seed") replaced, e.g.
## {"sticky_ties": false} or {"miss_policy": "abort"}. Values use JSON
## spellings. The copy's task_set_hash differs, because config is part of the
## canonical encoding: a different config is a different run descriptor.
static func with_overrides(ts: TaskSet, overrides: Dictionary) -> LoadResult:
	var d := ts.to_dict()
	var cfg: Dictionary = d["config"]
	for key: String in overrides.keys():
		if key == "seed":
			d["seed"] = overrides[key]
		else:
			cfg[key] = overrides[key]
	return parse_dict(d, ts.name)

## Sections parse one part of the doc each and append their errors to e.
## This section validates the scheduler configurations.
static func _parse_config(cd: Dictionary, e: Array[String]) -> SimConfig:
	var c := SimConfig.new()
	var p := "config"
	_check_keys(cd, CONFIG_KEYS, p, e)

	c.max_horizon = _read_int(cd, "max_horizon", p, e, false, SimConst.DEFAULT_MAX_HORIZON,
			1, SimConst.MAX_HORIZON_LIMIT)

	# horizon: "auto" (default) or a positive integer.
	var h_raw: Variant = cd.get("horizon", null)
	if h_raw == null or (typeof(h_raw) == TYPE_STRING and h_raw == "auto"):
		c.horizon_auto = true
	elif typeof(h_raw) == TYPE_STRING:
		e.append("%s.horizon: must be \"auto\" or a positive integer" % p)
	else:
		c.horizon_auto = false
		c.horizon = _read_int(cd, "horizon", p, e, true, 1, 1, SimConst.MAX_HORIZON_LIMIT)

	c.miss_policy = _read_enum(cd, "miss_policy", p, e, false, MISS_POLICY_NAMES, SimConst.MISS_CONTINUE)

	# Context-switch cost kappa in ticks (default 0). It is used for overhead
	# accounting in Metrics only; the simulated schedule does not change.
	c.ctx_switch_cost = _read_int(cd, "ctx_switch_cost", p, e, false, 0, 0, SimConst.MAX_PARAM)

	c.sticky_ties = _read_bool(cd, "sticky_ties", p, e, true)

	# Number of cores m, from 1 to MAX_CORES (default 1). More cores than tasks
	# is allowed: the extra cores simply stay idle.
	c.cores = _read_int(cd, "cores", p, e, false, 1, 1, SimConst.MAX_CORES)

	c.tick_us = _read_int(cd, "tick_us", p, e, false, 0, 1, SimConst.MAX_PARAM)
	return c
# This section validates the task parameters.
static func _parse_task(td: Dictionary, path: String, e: Array[String]) -> TaskSpec:
	var t := TaskSpec.new()
	_check_keys(td, TASK_KEYS, path, e)

	t.id = _read_int(td, "id", path, e, true, 0, 1, SimConst.MAX_TASK_ID)
	t.name = _read_string(td, "name", path, e, "t%d" % t.id)
	t.type = _read_enum(td, "type", path, e, true, TYPE_NAMES, SimConst.TASK_PERIODIC)
	t.wcet = _read_int(td, "C", path, e, true, 1, 1, SimConst.MAX_PARAM)
	t.period = _read_int(td, "T", path, e, true, 1, 1, SimConst.MAX_PARAM)
	t.deadline = _read_int(td, "D", path, e, false, t.period, 1, SimConst.MAX_PARAM)  # D defaults to T
	t.phase = _read_int(td, "phase", path, e, false, 0, 0, SimConst.MAX_PARAM)

	# Constrained deadlines with C <= D.
	if t.wcet > t.deadline:
		e.append("%s: requires C <= D (C=%d, D=%d)" % [path, t.wcet, t.deadline])
	if t.deadline > t.period:
		e.append("%s: requires D <= T (D=%d, T=%d)" % [path, t.deadline, t.period])

	# Reserved fields must be absent or null.
	for key: String in ["core_affinity", "server"]:
		if td.get(key, null) != null:
			e.append("%s.%s: reserved for a later version; must be null or absent" % [path, key])

	if t.type == SimConst.TASK_PERIODIC:
		if td.get("arrival_model", null) != null:
			e.append("%s.arrival_model: periodic tasks must not have an arrival_model" % path)
		t.arrival_kind = SimConst.ARR_NONE
	else:
		_parse_arrival(td.get("arrival_model", null), t, path + ".arrival_model", e)

	_parse_exec(td.get("exec_model", null), t, path + ".exec_model", e)
	return t
## This section validates the arrival times for sporadic tasks.
static func _parse_arrival(raw: Variant, t: TaskSpec, p: String, e: Array[String]) -> void:
	if raw == null:
		t.arrival_kind = SimConst.ARR_WORST_CASE   # sporadic default
		return
	if typeof(raw) != TYPE_DICTIONARY:
		e.append("%s: must be an object" % p)
		return
	var ad: Dictionary = raw
	t.arrival_kind = _read_enum(ad, "kind", p, e, true, ARRIVAL_NAMES, SimConst.ARR_WORST_CASE)
	if t.arrival_kind == SimConst.ARR_WORST_CASE:
		_check_keys(ad, ["kind"], p, e)
	elif t.arrival_kind == SimConst.ARR_UNIFORM_EXTRA:
		_check_keys(ad, ["kind", "max_extra"], p, e)
		t.max_extra = _read_int(ad, "max_extra", p, e, true, 0, 0, SimConst.MAX_PARAM)
	elif t.arrival_kind == SimConst.ARR_GEOMETRIC:
		_check_keys(ad, ["kind", "p_permille", "max_extra"], p, e)
		# 1..999: 0 would never stop early, 1000 would always stop (= worst_case).
		t.p_permille = _read_int(ad, "p_permille", p, e, true, 500, 1, 999)
		t.max_extra = _read_int(ad, "max_extra", p, e, true, 0, 0, SimConst.MAX_PARAM)
## This section validates the task execution times.
static func _parse_exec(raw: Variant, t: TaskSpec, p: String, e: Array[String]) -> void:
	if raw == null:
		t.exec_kind = SimConst.EXEC_CONSTANT # default: every job takes exactly C
		return
	if typeof(raw) != TYPE_DICTIONARY:
		e.append("%s: must be an object" % p)
		return
	var xd: Dictionary = raw
	# Upper bound for every execution parameter is C, so 1 <= e <= C always holds.
	# max(1, ...) keeps the range valid if C itself was invalid.
	var c_hi := maxi(1, t.wcet)
	t.exec_kind = _read_enum(xd, "kind", p, e, true, EXEC_NAMES, SimConst.EXEC_CONSTANT)
	if t.exec_kind == SimConst.EXEC_CONSTANT:
		_check_keys(xd, ["kind"], p, e)
	elif t.exec_kind == SimConst.EXEC_UNIFORM:
		_check_keys(xd, ["kind", "min", "max"], p, e)
		t.exec_min = _read_int(xd, "min", p, e, false, 1, 1, c_hi)
		t.exec_max = _read_int(xd, "max", p, e, false, c_hi, 1, c_hi)
		if t.exec_min > t.exec_max:
			e.append("%s: requires min <= max (min=%d, max=%d)" % [p, t.exec_min, t.exec_max])
	elif t.exec_kind == SimConst.EXEC_MOSTLY_LOW:
		_check_keys(xd, ["kind", "p_high_permille", "min", "low_max"], p, e)
		t.p_high_permille = _read_int(xd, "p_high_permille", p, e, true, 0, 0, 1000)
		t.exec_min = _read_int(xd, "min", p, e, false, 1, 1, c_hi)
		t.exec_low_max = _read_int(xd, "low_max", p, e, true, 1, 1, c_hi)
		if t.exec_min > t.exec_low_max:
			e.append("%s: requires min <= low_max (min=%d, low_max=%d)" % [p, t.exec_min, t.exec_low_max])

## This section calculates the hyperperiod. Turns horizon "auto" into a number, 
## or checks an explicit one.
static func _resolve_horizon(ts: TaskSet, e: Array[String], w: Array[String]) -> void:
	var c := ts.config
	if not c.horizon_auto:
		if c.horizon > c.max_horizon:
			e.append("config.horizon: %d exceeds max_horizon %d" % [c.horizon, c.max_horizon])
		return

	for t: TaskSpec in ts.tasks:
		if t.is_sporadic():
			e.append("config.horizon: \"auto\" needs all-periodic tasks (task %d is sporadic); give an integer horizon" % t.id)
			return
	var hp := ts.hyperperiod(c.max_horizon)
	if hp < 0:
		e.append("config.horizon: hyperperiod exceeds max_horizon (%d); give an integer horizon" % c.max_horizon)
		return
	var max_phase := 0
	for t: TaskSpec in ts.tasks:
		max_phase = maxi(max_phase, t.phase)
	# max(phi) + 2*H_p covers the transient after the last offset plus one full
	# repetition of the steady-state schedule.
	var h := max_phase + 2 * hp
	if h > c.max_horizon:
		w.append("config.horizon: auto horizon %d capped to max_horizon %d" % [h, c.max_horizon])
		h = c.max_horizon
	c.horizon = h

## Field readers. Each appends a precise message to `e` on failure and returns
## a harmless fallback, so validation can continue and report everything.
# Reports keys not in allowed.
static func _check_keys(d: Dictionary, allowed: Array, path: String, e: Array[String]) -> void:
	for key: Variant in d.keys():
		if not allowed.has(key):
			e.append("%s: unknown key \"%s\"" % [path, str(key)])

## Checks all int fields are valid. Float and int values are both are accepted
## when the value is exactly integral and within float's exact range (|v| <= 2^53).
## Absent or null means "use the default" unless the field is required.
static func _read_int(d: Dictionary, key: String, path: String, e: Array[String],
		required: bool, default_value: int, lo: int, hi: int) -> int:
	var v: Variant = d.get(key, null)
	if v == null:
		if required:
			e.append("%s.%s: required" % [path, key])
		return default_value

	var out := 0
	if typeof(v) == TYPE_INT:
		out = v
	elif typeof(v) == TYPE_FLOAT:
		var f: float = v
		if not is_finite(f) or f != floorf(f) or absf(f) > FLOAT_EXACT_LIMIT:
			e.append("%s.%s: must be an integer, got %s" % [path, key, str(v)])
			return default_value
		out = int(f)
	else:
		e.append("%s.%s: must be an integer, got %s" % [path, key, type_string(typeof(v))])
		return default_value

	if out < lo or out > hi:
		e.append("%s.%s: %d is outside [%d, %d]" % [path, key, out, lo, hi])
		return default_value
	return out

# Validates boolean values.
static func _read_bool(d: Dictionary, key: String, path: String, e: Array[String],
		default_value: bool) -> bool:
	var v: Variant = d.get(key, null)
	if v == null:
		return default_value
	if typeof(v) != TYPE_BOOL:
		e.append("%s.%s: must be true or false" % [path, key])
		return default_value
	return v
# Validates string values.
static func _read_string(d: Dictionary, key: String, path: String, e: Array[String],
		default_value: String) -> String:
	var v: Variant = d.get(key, null)
	if v == null:
		return default_value
	if typeof(v) != TYPE_STRING:
		e.append("%s.%s: must be a string" % [path, key])
		return default_value
	return v

## Reads a string and maps it through `names` (e.g. "periodic" -> 1).
static func _read_enum(d: Dictionary, key: String, path: String, e: Array[String],
		required: bool, names: Dictionary, default_value: int) -> int:
	var v: Variant = d.get(key, null)
	if v == null:
		if required:
			e.append("%s.%s: required" % [path, key])
		return default_value
	if typeof(v) != TYPE_STRING or not names.has(v):
		e.append("%s.%s: must be one of %s" % [path, key, str(names.keys())])
		return default_value
	return names[v]
