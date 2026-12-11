class_name TaskSetForm
extends RefCounted
## Model behind the setup screen's task editor. No nodes: the scenes read and
## write this object, and the headless tests check it directly.
##
## The form keeps every field as the text the user typed. A blank field means
## "use default", so it is left out of the dictionary and TaskSetIO fills
## it in, exactly as for a file. Validation is TaskSetIO.parse_dict() itself:
## the form has no rules of its own, so the UI can never disagree with the
## engine. Each loader error is mapped back to a (row, field) pair so the
## screen can outline that field and show the message as its tooltip.
##
## Use cases:
##     var form := TaskSetForm.new()
##     var row := form.add_row()
##     row.set_value("C", "2"); row.set_value("T", "5")
##     var v := form.validate()
##     if v.ok: RunService.run(v.task_set, entries)
##     else: for e: TaskSetForm.FieldError in v.errors: print(e.row, " ", e.field, " ", e.text)

const MAX_ROWS := SimConst.MAX_TASKS
const PRESET_DIR := "res://data/tasksets"
const SETTINGS_ROW := -1 # FieldError.row for settings and whole-form errors

## Numeric fields every row has.
const NUMBER_FIELDS := ["C", "T", "D", "phase"]
## Parameter fields per model kind, in the order the row shows them.
const ARRIVAL_FIELDS := {"worst_case": [], "uniform_extra": ["max_extra"], "geometric": ["p_permille", "max_extra"]}
const EXEC_FIELDS := {"constant": [], "uniform": ["min", "max"], "mostly_low": ["p_high_permille", "min", "low_max"]}

## One task row, as typed. Kinds use the JSON spellings; "" means default.
class TaskRow extends RefCounted:
	var name: String = "" # "" = t<id>
	var type: String = "periodic" # "periodic" or "sporadic"
	var arrival_kind: String = "" # sporadic only; "" = worst_case
	var exec_kind: String = "" # "" = constant
	var values: Dictionary = {} # field name -> text as typed; missing or "" = blank

	func value(field: String) -> String:
		return values.get(field, "")

	func set_value(field: String, text: String) -> void:
		values[field] = text

	func copy() -> TaskRow:
		var r := TaskRow.new()
		r.name = name
		r.type = type
		r.arrival_kind = arrival_kind
		r.exec_kind = exec_kind
		r.values = values.duplicate()
		return r

## One loader error, located in the form.
class FieldError extends RefCounted:
	var row: int = -1 # task row index, or SETTINGS_ROW
	var field: String = "" # main field to outline; "" = the whole row (or form)
	var fields: PackedStringArray = PackedStringArray() # every field to outline
	var message: String = "" # full loader message, e.g. "tasks[1].C: 0 is outside [1, 1000000]"
	var text: String = "" # the message without its path, for a tooltip

## Result of validate().
class Validation extends RefCounted:
	var ok: bool = false
	var task_set: TaskSet = null # set only if ok
	var errors: Array[FieldError] = []
	var warnings: Array[String] = []

	func errors_for(row: int, field: String) -> Array[FieldError]:
		var out: Array[FieldError] = []
		for e: FieldError in errors:
			if e.row == row and (e.field == field or e.fields.has(field)):
				out.append(e)
		return out

	func row_has_errors(row: int) -> bool:
		for e: FieldError in errors:
			if e.row == row:
				return true
		return false

# --- Form state (settings) ---
var set_name: String = "custom"
var cores: int = 1 # the user's choice; overrides a preset's cores
var horizon_text: String = "" # "" = auto
var seed_text: String = "" # "" = 0
var miss_policy: String = "continue" # "continue" or "abort"
var sticky_ties: bool = true
var ctx_switch_cost_text: String = "" # "" = 0
var rows: Array[TaskRow] = []

## Adds an empty periodic row. Returns null if the form already has MAX_ROWS.
func add_row() -> TaskRow:
	if rows.size() >= MAX_ROWS:
		return null
	var r := TaskRow.new()
	rows.append(r)
	return r

func remove_row(i: int) -> void:
	if i >= 0 and i < rows.size():
		rows.remove_at(i)

## Inserts a copy of row i right after it. Returns null if full or out of range.
func duplicate_row(i: int) -> TaskRow:
	if i < 0 or i >= rows.size() or rows.size() >= MAX_ROWS:
		return null
	var r := rows[i].copy()
	rows.insert(i + 1, r)
	return r

## The dictionary TaskSetIO.parse_dict() validates. Task ids are the row
## numbers (1, 2, ...), so duplicates cannot occur. Blank fields are left out.
## Text that is not a whole number is passed through as a string, so the
## loader reports it ("must be an integer") on the right field.
func to_dict() -> Dictionary:
	var cfg := {"cores": cores, "miss_policy": miss_policy, "sticky_ties": sticky_ties}
	cfg["horizon"] = "auto"
	if not _blank(horizon_text):
		cfg["horizon"] = _number(horizon_text)
	if not _blank(ctx_switch_cost_text):
		cfg["ctx_switch_cost"] = _number(ctx_switch_cost_text)
	var tasks: Array = []
	for i in rows.size():
		var row: TaskRow = rows[i]
		var d := {"id": i + 1, "type": row.type}
		if not _blank(row.name):
			d["name"] = row.name.strip_edges()
		for f: String in NUMBER_FIELDS:
			if not _blank(row.value(f)):
				d[f] = _number(row.value(f))
		# Arrival model only for sporadic rows: a periodic row may still hold
		# values from before its type was changed, and they must not be sent.
		if row.type == "sporadic" and row.arrival_kind != "":
			var am := {"kind": row.arrival_kind}
			for f: String in ARRIVAL_FIELDS.get(row.arrival_kind, []):
				if not _blank(row.value(f)):
					am[f] = _number(row.value(f))
			d["arrival_model"] = am
		if row.exec_kind != "":
			var em := {"kind": row.exec_kind}
			for f: String in EXEC_FIELDS.get(row.exec_kind, []):
				if not _blank(row.value(f)):
					em[f] = _number(row.value(f))
			d["exec_model"] = em
		tasks.append(d)
	var doc := {
		"version": SimConst.FORMAT_VERSION,
		"name": set_name,
		"seed": 0,
		"config": cfg,
		"tasks": tasks,
	}
	if not _blank(seed_text):
		doc["seed"] = _number(seed_text)
	return doc

## Validates the form with the loader and maps every error to a field.
func validate() -> Validation:
	var v := Validation.new()
	var res := TaskSetIO.parse_dict(to_dict(), set_name)
	for msg: String in res.errors:
		v.errors.append(map_error(msg))
	v.warnings = res.warnings
	v.ok = res.ok()
	if v.ok:
		v.task_set = res.task_set
	return v

## Fills the form from a task set. Keeps the user's current cores choice.
func load_task_set(ts: TaskSet) -> void:
	set_name = ts.name
	horizon_text = "" if ts.config.horizon_auto else str(ts.config.horizon)
	seed_text = str(ts.master_seed)
	miss_policy = "abort" if ts.config.miss_policy == SimConst.MISS_ABORT else "continue"
	sticky_ties = ts.config.sticky_ties
	ctx_switch_cost_text = "" if ts.config.ctx_switch_cost == 0 else str(ts.config.ctx_switch_cost)
	rows.clear()
	for t: TaskSpec in ts.tasks:
		var r := TaskRow.new()
		r.name = t.name
		r.type = "sporadic" if t.is_sporadic() else "periodic"
		r.set_value("C", str(t.wcet))
		r.set_value("T", str(t.period))
		r.set_value("D", str(t.deadline))
		r.set_value("phase", str(t.phase))
		if t.is_sporadic():
			r.arrival_kind = _name_of(TaskSetIO.ARRIVAL_NAMES, t.arrival_kind)
			if t.arrival_kind == SimConst.ARR_UNIFORM_EXTRA or t.arrival_kind == SimConst.ARR_GEOMETRIC:
				r.set_value("max_extra", str(t.max_extra))
			if t.arrival_kind == SimConst.ARR_GEOMETRIC:
				r.set_value("p_permille", str(t.p_permille))
		r.exec_kind = _name_of(TaskSetIO.EXEC_NAMES, t.exec_kind)
		if t.exec_kind == SimConst.EXEC_UNIFORM:
			r.set_value("min", str(t.exec_min))
			r.set_value("max", str(t.exec_max))
		elif t.exec_kind == SimConst.EXEC_MOSTLY_LOW:
			r.set_value("p_high_permille", str(t.p_high_permille))
			r.set_value("min", str(t.exec_min))
			r.set_value("low_max", str(t.exec_low_max))
		rows.append(r)

## Loads a preset or saved file into the form. Returns the loader's errors
## (empty on success); the form is unchanged if loading fails.
func load_preset(path: String) -> Array[String]:
	var res := TaskSetIO.load_file(path)
	if res.ok():
		load_task_set(res.task_set)
	return res.errors

## Preset file names in PRESET_DIR, sorted (e.g. "g1_ll_counterexample.json").
static func list_presets() -> PackedStringArray:
	var out := PackedStringArray()
	for f: String in DirAccess.get_files_at(PRESET_DIR):
		if f.ends_with(".json"):
			out.append(f)
	out.sort()
	return out

## Maps one loader message to a form location. Message shapes:
##   "tasks[2].C: ..."                      -> row 2, field "C"
##   "tasks[2].arrival_model.max_extra: ..." -> row 2, field "max_extra"
##   "tasks[2].exec_model.kind: ..."        -> row 2, field "exec_kind"
##   "tasks[2]: requires C <= D (...)"      -> row 2, fields "C" and "D"
##   "tasks[2].exec_model: requires min <= max (...)" -> row 2, fields "min", "max"
##   "config.horizon: ..."                  -> settings, field "horizon"
##   "root.seed: ..." / "root.tasks: ..."   -> settings, field "seed" / "tasks"
static func map_error(msg: String) -> FieldError:
	var e := FieldError.new()
	e.message = msg
	e.text = msg
	var task_re := RegEx.new()
	task_re.compile("^tasks\\[(\\d+)\\](?:\\.([A-Za-z_]+))?(?:\\.([A-Za-z_]+))?: (.*)$")
	var m := task_re.search(msg)
	if m != null:
		e.row = m.get_string(1).to_int()
		var part := m.get_string(2)
		var sub := m.get_string(3)
		e.text = m.get_string(4)
		if part == "arrival_model" or part == "exec_model":
			if sub == "kind" or sub == "":
				e.field = "arrival_kind" if part == "arrival_model" else "exec_kind"
			else:
				e.field = sub
		else:
			e.field = part
		e.fields = _related_fields(e.text)
		if e.field != "" and not e.fields.has(e.field):
			e.fields.insert(0, e.field)
		return e
	var cfg_re := RegEx.new()
	cfg_re.compile("^(?:config|root)\\.([A-Za-z_]+): (.*)$")
	m = cfg_re.search(msg)
	if m != null:
		e.row = SETTINGS_ROW
		e.field = m.get_string(1)
		e.fields = PackedStringArray([e.field])
		e.text = m.get_string(2)
	return e

## Constraint messages name two fields; outline both.
static func _related_fields(text: String) -> PackedStringArray:
	if text.begins_with("requires C <= D"):
		return PackedStringArray(["C", "D"])
	if text.begins_with("requires D <= T"):
		return PackedStringArray(["D", "T"])
	if text.begins_with("requires min <= max"):
		return PackedStringArray(["min", "max"])
	if text.begins_with("requires min <= low_max"):
		return PackedStringArray(["min", "low_max"])
	return PackedStringArray()

static func _blank(text: String) -> bool:
	return text.strip_edges().is_empty()

## Whole numbers become ints; anything else stays text for the loader to reject.
static func _number(text: String) -> Variant:
	var t := text.strip_edges()
	if t.is_valid_int():
		return t.to_int()
	return t

## Reverse lookup in a name -> code table such as TaskSetIO.EXEC_NAMES.
static func _name_of(names: Dictionary, code: int) -> String:
	for key: String in names.keys():
		if names[key] == code:
			return key
	return ""
