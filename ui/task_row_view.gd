class_name TaskRowView
extends HBoxContainer
## One task row in the setup screen's table. Shows and edits a
## TaskSetForm.TaskRow; it never validates on its own. Every edit updates the
## row model and emits `changed`; the screen then validates the whole form and
## calls set_errors() on each row.
##
## Fields that don't apply (arrival model for periodic tasks, model parameters
## for other kinds) stay in place but become read-only, so the columns line up
## with the header. Their values are kept but ignored by TaskSetForm.to_dict().

signal changed
signal remove_requested(view: TaskRowView)
signal duplicate_requested(view: TaskRowView)

## Drop-down choices, as TaskSetForm kinds ("" = the default).
const TYPES := ["periodic", "sporadic"]
const TYPE_LABELS := ["Periodic", "Sporadic"]
const ARRIVAL_KINDS := ["", "uniform_extra", "geometric"]
const ARRIVAL_LABELS := ["Worst case", "Uniform extra", "Geometric"]
const EXEC_KINDS := ["", "uniform", "mostly_low"]
const EXEC_LABELS := ["Constant", "Uniform", "Mostly low"]

## Columns, shared with the header: [field, header, width, placeholder, tooltip].
## Field names match TaskSetForm and its error mapping.
const COLUMNS := [
	["#", "#", 44, "", "Task number (its id)"],
	["name", "Name", 150, "t1", "Optional name; default t<number>"],
	["type", "Type", 130, "", "Periodic: released exactly every T. Sporadic: at least T apart"],
	["C", "C", 80, "required", "Worst-case execution time (WCET), ticks. 1 <= C <= D"],
	["T", "T", 80, "required", "Period, or minimum inter-arrival time for sporadic tasks"],
	["D", "D", 80, "= T", "Relative deadline, C <= D <= T. Blank = T"],
	["phase", "Phase", 80, "0", "Offset of the first release. Blank = 0"],
	["arrival_kind", "Arrival", 160, "", "Sporadic only: how much later than T each release comes"],
	["max_extra", "Max extra", 100, "", "Largest extra gap beyond T (uniform extra, geometric)"],
	["p_permille", "Stop p", 90, "", "Geometric: chance per tick (in 1/1000) that the gap stops growing, 1 to 999"],
	["exec_kind", "Execution", 150, "", "How long each job actually runs (never more than C)"],
	["min", "Min", 80, "1", "Shortest execution time (uniform, mostly low). Blank = 1"],
	["max", "Max", 80, "= C", "Longest execution time (uniform). Blank = C"],
	["p_high_permille", "High p", 90, "", "Mostly low: chance (in 1/1000) that a job takes exactly C, 0 to 1000"],
	["low_max", "Low max", 90, "", "Mostly low: longest 'low' execution time"],
]

const ACTION_WIDTH := 64
var row: TaskSetForm.TaskRow
var index: int = 0
var _index_label: Label
var _name_edit: LineEdit
var _type_opt: OptionButton
var _arrival_opt: OptionButton
var _exec_opt: OptionButton
var _edits: Dictionary = {} # number field -> LineEdit
var _tooltips: Dictionary = {} # field -> default tooltip

## A header row whose columns line up with the task rows.
static func make_header() -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	for col: Array in COLUMNS:
		var l := Label.new()
		l.text = col[1]
		l.tooltip_text = col[4]
		l.mouse_filter = Control.MOUSE_FILTER_STOP # so the tooltip shows
		l.theme_type_variation = "ColumnLabel"
		l.custom_minimum_size.x = col[2]
		h.add_child(l)
	return h

## Builds the controls for `p_row` at position `p_index` (0-based).
func setup(p_row: TaskSetForm.TaskRow, p_index: int) -> void:
	row = p_row
	add_theme_constant_override("separation", 8)
	for col: Array in COLUMNS:
		var field: String = col[0]
		_tooltips[field] = col[4]
		var width: int = col[2]
		match field:
			"#":
				_index_label = Label.new()
				_index_label.custom_minimum_size.x = width
				_index_label.mouse_filter = Control.MOUSE_FILTER_STOP
				add_child(_index_label)
			"name":
				_name_edit = LineEdit.new()
				_name_edit.custom_minimum_size.x = width
				_name_edit.text = row.name
				_name_edit.tooltip_text = col[4]
				_name_edit.text_changed.connect(_on_name_changed)
				add_child(_name_edit)
			"type":
				_type_opt = _make_option(TYPE_LABELS, width, col[4])
				_type_opt.select(maxi(TYPES.find(row.type), 0))
				_type_opt.item_selected.connect(_on_type_selected)
				add_child(_type_opt)
			"arrival_kind":
				_arrival_opt = _make_option(ARRIVAL_LABELS, width, col[4])
				_arrival_opt.select(_kind_index(ARRIVAL_KINDS, row.arrival_kind, "worst_case"))
				_arrival_opt.item_selected.connect(_on_arrival_selected)
				add_child(_arrival_opt)
			"exec_kind":
				_exec_opt = _make_option(EXEC_LABELS, width, col[4])
				_exec_opt.select(_kind_index(EXEC_KINDS, row.exec_kind, "constant"))
				_exec_opt.item_selected.connect(_on_exec_selected)
				add_child(_exec_opt)
			_:
				var e := LineEdit.new()
				e.custom_minimum_size.x = width
				e.placeholder_text = col[3]
				e.tooltip_text = col[4]
				e.text = row.value(field)
				e.text_changed.connect(_on_number_changed.bind(field, e))
				_edits[field] = e
				add_child(e)
	var dup := Button.new()
	dup.text = "Copy"
	dup.tooltip_text = "Duplicate this task"
	dup.custom_minimum_size.x = ACTION_WIDTH
	dup.pressed.connect(func() -> void: duplicate_requested.emit(self))
	add_child(dup)
	var rem := Button.new()
	rem.text = "Del"
	rem.tooltip_text = "Remove this task"
	rem.custom_minimum_size.x = ACTION_WIDTH
	rem.pressed.connect(func() -> void: remove_requested.emit(self))
	add_child(rem)
	set_index(p_index)
	_refresh_enabled()

func set_index(i: int) -> void:
	index = i
	_index_label.text = str(i + 1)

## Sets a number field as if the user typed it (used by tests and by code).
func set_field_text(field: String, text: String) -> void:
	var e: LineEdit = _edits[field]
	e.text = text
	_on_number_changed(text, field, e)

## Outlines fields that have errors and puts the messages in their tooltips.
## Errors on the whole row (no field) color the row number instead.
func set_errors(v: TaskSetForm.Validation) -> void:
	for field: String in _edits.keys():
		_mark(_edits[field], v.errors_for(index, field), field, false)
	_mark(_name_edit, v.errors_for(index, "name"), "name", false)
	_mark(_type_opt, v.errors_for(index, "type"), "type", true)
	_mark(_arrival_opt, v.errors_for(index, "arrival_kind"), "arrival_kind", true)
	_mark(_exec_opt, v.errors_for(index, "exec_kind"), "exec_kind", true)
	var row_texts := PackedStringArray()
	for e: TaskSetForm.FieldError in v.errors:
		if e.row == index and e.field == "" and e.fields.is_empty():
			row_texts.append(e.text)
	if row_texts.is_empty():
		_index_label.remove_theme_color_override("font_color")
		_index_label.tooltip_text = _tooltips["#"]
	else:
		_index_label.add_theme_color_override("font_color", UiTheme.ERROR)
		_index_label.tooltip_text = "\n".join(row_texts)

func _make_option(labels: Array, width: int, tip: String) -> OptionButton:
	var o := OptionButton.new()
	for l: String in labels:
		o.add_item(l)
	o.custom_minimum_size.x = width
	o.tooltip_text = tip
	o.fit_to_longest_item = false
	return o

## Index of `kind` in `kinds`; the explicit default name maps to "" (index 0).
func _kind_index(kinds: Array, kind: String, default_name: String) -> int:
	if kind == default_name:
		return 0
	return maxi(kinds.find(kind), 0)

func _mark(c: Control, errs: Array[TaskSetForm.FieldError], field: String, is_button: bool) -> void:
	if errs.is_empty():
		c.remove_theme_stylebox_override("normal")
		c.tooltip_text = _tooltips[field]
		return
	var style := UiTheme.error_button_style() if is_button else UiTheme.error_field_style()
	c.add_theme_stylebox_override("normal", style)
	var texts := PackedStringArray()
	for e: TaskSetForm.FieldError in errs:
		texts.append(e.text)
	c.tooltip_text = "\n".join(texts)

## Only digits are kept: every number field is a whole number >= 0, and a
## blank field means "use the default".
func _on_number_changed(new_text: String, field: String, edit: LineEdit) -> void:
	var clean := ""
	for ch in new_text:
		if ch >= "0" and ch <= "9":
			clean += ch
	if clean != new_text:
		var caret := edit.caret_column
		edit.text = clean
		edit.caret_column = mini(caret, clean.length())
	row.set_value(field, clean)
	changed.emit()

func _on_name_changed(new_text: String) -> void:
	row.name = new_text
	changed.emit()

func _on_type_selected(i: int) -> void:
	row.type = TYPES[i]
	_refresh_enabled()
	changed.emit()

func _on_arrival_selected(i: int) -> void:
	row.arrival_kind = ARRIVAL_KINDS[i]
	_refresh_enabled()
	changed.emit()

func _on_exec_selected(i: int) -> void:
	row.exec_kind = EXEC_KINDS[i]
	_refresh_enabled()
	changed.emit()

## Makes only the fields that apply editable (see TaskSetForm.ARRIVAL_FIELDS
## and EXEC_FIELDS).
func _refresh_enabled() -> void:
	var sporadic := row.type == "sporadic"
	_arrival_opt.disabled = not sporadic
	var arrival: String = row.arrival_kind if row.arrival_kind != "" else "worst_case"
	var arrival_fields: Array = TaskSetForm.ARRIVAL_FIELDS.get(arrival, [])
	var exec: String = row.exec_kind if row.exec_kind != "" else "constant"
	var exec_fields: Array = TaskSetForm.EXEC_FIELDS.get(exec, [])
	for f: String in ["max_extra", "p_permille"]:
		(_edits[f] as LineEdit).editable = sporadic and arrival_fields.has(f)
	for f: String in ["min", "max", "p_high_permille", "low_max"]:
		(_edits[f] as LineEdit).editable = exec_fields.has(f)
