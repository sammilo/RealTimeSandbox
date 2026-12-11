extends "res://tests/test_case.gd"
## Task-set form model (ui/task_set_form.gd): dictionary building, error
## mapping, presets.

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

## A form with one valid periodic row: C = 2, T = 5.
func _form() -> TaskSetForm:
	var f := TaskSetForm.new()
	var r := f.add_row()
	r.set_value("C", "2")
	r.set_value("T", "5")
	return f

func _has_error(v: TaskSetForm.Validation, row: int, field: String, fragment: String = "") -> bool:
	for e: TaskSetForm.FieldError in v.errors:
		if e.row == row and (e.field == field or e.fields.has(field)) and e.text.contains(fragment):
			return true
	return false

func test_blank_fields_are_left_out() -> void:
	var d := _form().to_dict()
	var t: Dictionary = d["tasks"][0]
	check_eq(t, {"id": 1, "type": "periodic", "C": 2, "T": 5}, "only typed fields")
	check_eq(d["config"]["horizon"], "auto", "blank horizon = auto")
	check_eq(d["seed"], 0, "blank seed = 0")
	check(not (d["config"] as Dictionary).has("ctx_switch_cost"), "blank kappa omitted")

func test_minimal_form_is_valid_with_defaults() -> void:
	var v := _form().validate()
	check(v.ok, "valid: %s" % str(v.errors.size()))
	if v.ok:
		var t := v.task_set.tasks[0]
		check_eq([t.deadline, t.phase, t.exec_kind], [5, 0, SimConst.EXEC_CONSTANT], "defaults filled")
		check_eq(v.task_set.config.horizon, 10, "auto horizon = 2 * 5")

func test_non_numeric_text_maps_to_field() -> void:
	var f := _form()
	f.rows[0].set_value("C", "abc")
	var v := f.validate()
	check(not v.ok, "rejected")
	check(_has_error(v, 0, "C", "must be an integer"), "error on row 0, C")

func test_constraint_errors_outline_both_fields() -> void:
	var f := _form()
	f.rows[0].set_value("D", "1") # C = 2 > D = 1
	var v := f.validate()
	check(_has_error(v, 0, "C", "requires C <= D"), "C outlined")
	check(_has_error(v, 0, "D", "requires C <= D"), "D outlined")

## Errors point at the right row even when it is not the first.
func test_error_row_index() -> void:
	var f := _form()
	f.add_row().set_value("C", "1") # row 1: T missing
	var r2 := f.add_row()
	r2.set_value("C", "1")
	r2.set_value("T", "0") # row 2: T out of range
	var v := f.validate()
	check(_has_error(v, 1, "T", "required"), "row 1: T required")
	check(_has_error(v, 2, "T", "outside"), "row 2: T out of range")
	check(v.row_has_errors(1) and v.row_has_errors(2) and not v.row_has_errors(0), "rows with errors")

func test_model_parameter_errors() -> void:
	var f := _form()
	var r := f.rows[0]
	r.type = "sporadic"
	r.arrival_kind = "geometric"
	r.set_value("max_extra", "5") # p_permille missing
	r.exec_kind = "uniform"
	r.set_value("min", "2")
	r.set_value("max", "1") # min > max
	f.horizon_text = "50"
	var v := f.validate()
	check(_has_error(v, 0, "p_permille", "required"), "geometric p_permille required")
	check(_has_error(v, 0, "min", "requires min <= max"), "min outlined")
	check(_has_error(v, 0, "max", "requires min <= max"), "max outlined")

## A periodic row never sends an arrival model, even if one was set earlier.
func test_periodic_row_ignores_arrival_fields() -> void:
	var f := _form()
	f.rows[0].arrival_kind = "uniform_extra"
	f.rows[0].set_value("max_extra", "3")
	check(not (f.to_dict()["tasks"][0] as Dictionary).has("arrival_model"), "no arrival model sent")
	check(f.validate().ok, "still valid")

func test_settings_errors() -> void:
	var f := _form()
	f.rows[0].type = "sporadic" # auto horizon not allowed with sporadic tasks
	check(_has_error(f.validate(), TaskSetForm.SETTINGS_ROW, "horizon", "needs all-periodic"), "auto + sporadic")
	f.horizon_text = "0"
	check(_has_error(f.validate(), TaskSetForm.SETTINGS_ROW, "horizon", "outside"), "horizon 0")
	f.horizon_text = "40"
	f.ctx_switch_cost_text = "-1"
	check(_has_error(f.validate(), TaskSetForm.SETTINGS_ROW, "ctx_switch_cost", "outside"), "negative kappa")
	f.ctx_switch_cost_text = ""
	f.seed_text = "x"
	check(_has_error(f.validate(), TaskSetForm.SETTINGS_ROW, "seed", "must be an integer"), "bad seed")

func test_no_tasks_is_an_error() -> void:
	var v := TaskSetForm.new().validate()
	check(not v.ok, "empty form rejected")
	check(_has_error(v, TaskSetForm.SETTINGS_ROW, "tasks", "must hold 1 to"), "tasks error")

func test_row_limit_and_editing() -> void:
	var f := TaskSetForm.new()
	for i in TaskSetForm.MAX_ROWS:
		check(f.add_row() != null, "row %d added" % i)
	check(f.add_row() == null, "row 33 refused")
	check(f.duplicate_row(0) == null, "duplicate refused when full")
	f.remove_row(0)
	check_eq(f.rows.size(), TaskSetForm.MAX_ROWS - 1, "row removed")
	f.rows[0].set_value("C", "7")
	var copy := f.duplicate_row(0)
	check(copy != null and copy.value("C") == "7", "duplicate copies values")
	copy.set_value("C", "8")
	check_eq(f.rows[0].value("C"), "7", "copy is independent")

## Loading a preset and validating it gives back the same task set.
func test_preset_round_trip() -> void:
	for path: String in [U.G1_PATH, U.HARMONIC_PATH, U.SPORADIC_PATH]:
		var f := TaskSetForm.new()
		check(f.load_preset(path).is_empty(), "%s loads" % path.get_file())
		var v := f.validate()
		check(v.ok, "%s valid" % path.get_file())
		if v.ok:
			check_eq(v.task_set.hash_hex(), U.load_set(path).hash_hex(), "%s same hash" % path.get_file())

## The user's cores choice overrides the preset's.
func test_cores_override_preset() -> void:
	var f := TaskSetForm.new()
	f.cores = 3
	f.load_preset(DHALL_PATH)
	var v := f.validate()
	check(v.ok, "valid")
	if v.ok:
		check_eq(v.task_set.config.cores, 3, "cores = 3, not the file's 2")

func test_list_presets() -> void:
	var presets := TaskSetForm.list_presets()
	check(presets.has("g1_ll_counterexample.json"), "G1 listed")
	check(presets.has("dhall_2core.json"), "Dhall listed")

func test_map_error_shapes() -> void:
	var e := TaskSetForm.map_error("tasks[3].arrival_model.kind: must be one of [...]")
	check_eq([e.row, e.field], [3, "arrival_kind"], "arrival kind")
	e = TaskSetForm.map_error("tasks[0].exec_model.low_max: required")
	check_eq([e.row, e.field, e.text], [0, "low_max", "required"], "exec parameter")
	e = TaskSetForm.map_error("config.cores: 17 is outside [1, 16]")
	check_eq([e.row, e.field], [TaskSetForm.SETTINGS_ROW, "cores"], "config field")
	e = TaskSetForm.map_error("something unexpected")
	check_eq([e.row, e.field, e.text], [TaskSetForm.SETTINGS_ROW, "", "something unexpected"], "fallback")
