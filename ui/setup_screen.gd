class_name SetupScreen
extends Control
## Setup screen: processor, task set, run settings, task table, Run button.
##
## All state lives in a TaskSetForm. Every edit queues one validation (at most
## one per frame); validation is TaskSetForm.validate(), i.e. the loader
## itself. Errors outline the fields they belong to, and the summary at the
## bottom lists them all. Run stays disabled until the set is valid and at
## least one scheduler is ticked.
##
## Pressing Run calls RunService.run() and emits batch_ready(batch). Until the
## results screen exists, a short summary of the batch is shown at the bottom.
##
## Layout is built in code for a 1920x1080 window; the .tscn only holds the
## root node and this script.

signal batch_ready(batch: RunService.RunBatch)
const USER_DIR := "user://tasksets"
const MODE_ITEMS := [
	[RunService.MODE_COMPARE, "Compare global and partitioned"],
	[RunService.MODE_GLOBAL, "Global"],
	[RunService.MODE_PARTITIONED, "Partitioned"],
]

var form := TaskSetForm.new()
var row_views: Array[TaskRowView] = []
var last_validation: TaskSetForm.Validation = null
var run_button: Button
var mode: int = RunService.MODE_COMPARE

var _checked: Dictionary = {} # scheduler label -> ticked (kept across list rebuilds)
var _validate_pending := false
var _syncing := false # true while controls are filled from the form
var _cores_spin: SpinBox
var _mode_label: Label
var _mode_opt: OptionButton
var _sched_box: HFlowContainer
var _sched_boxes: Array[CheckBox] = []
var _preset_opt: OptionButton
var _presets: PackedStringArray
var _name_edit: LineEdit
var _horizon_edit: LineEdit
var _seed_edit: LineEdit
var _miss_opt: OptionButton
var _sticky_check: CheckBox
var _ctx_edit: LineEdit
var _rows_box: VBoxContainer
var _rows_scroll: ScrollContainer
var _add_button: Button
var _count_label: Label
var _info_label: Label
var _errors_text: RichTextLabel
var _status_label: Label
var _save_dialog: FileDialog
var _load_dialog: FileDialog
var _confirm: ConfirmationDialog
var _settings_tooltips: Dictionary = {}

##UI is built in _init(), not _ready(): creating controls needs no scene tree
func _init() -> void:
	theme = UiTheme.build()
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build()
	# Starts with no tasks: Run stays disabled until a preset is chosen or a task is added.
	_sync_controls_from_form()
	_rebuild_rows()
	_rebuild_schedulers()
	validate_now()

# Public API (also used by tests)
## Loads a preset or saved task set into the form, keeping the cores choice.
func load_preset_path(path: String) -> Array[String]:
	var errors := form.load_preset(path)
	if errors.is_empty():
		_sync_controls_from_form()
		_rebuild_rows()
		_set_status("Loaded %s" % path.get_file(), UiTheme.TEXT)
	else:
		_set_status("Could not load %s: %s" % [path.get_file(), errors[0]], UiTheme.ERROR)
	validate_now()
	return errors

func set_cores(n: int) -> void:
	# Update the control without its signal, then apply the change directly,
	# so this never depends on when (or whether) the signal is delivered.
	_cores_spin.set_value_no_signal(n)
	_on_cores_changed(n)

## Validates now and updates every error display and the Run button.
func validate_now() -> TaskSetForm.Validation:
	_validate_pending = false
	var v := form.validate()
	last_validation = v
	for view: TaskRowView in row_views:
		view.set_errors(v)
	_mark_setting(_horizon_edit, v, "horizon")
	_mark_setting(_seed_edit, v, "seed")
	_mark_setting(_ctx_edit, v, "ctx_switch_cost")
	_mark_setting(_name_edit, v, "name")
	_update_summary(v)
	_update_info(v)
	run_button.disabled = not v.ok or selected_entries().is_empty()
	return v

## The ticked schedulers, in display order.
func selected_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e: Dictionary in RunService.available_runs(form.cores, mode):
		if _checked.get(e["label"], true):
			out.append(e)
	return out

## Runs the current task set (no long-horizon confirmation). Returns the batch.
func run_now() -> RunService.RunBatch:
	var v := validate_now()
	if not v.ok:
		return null
	var batch := RunService.run(v.task_set, selected_entries())
	_show_batch_summary(batch)
	batch_ready.emit(batch)
	return batch

# Layout
func _build() -> void:
	var bg := Panel.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 32)
	add_child(margin)

	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", 16)
	margin.add_child(page)

	var title := Label.new()
	title.text = "Scheduler Sandbox"
	title.theme_type_variation = "TitleLabel"
	page.add_child(title)
	page.add_child(_hint("Set up the processor and the task set, then run every selected scheduler on the same trace."))

	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 16)
	page.add_child(top)
	top.add_child(_build_processor_panel())
	top.add_child(_build_task_set_panel())
	top.add_child(_build_settings_panel())

	page.add_child(_build_tasks_panel())
	page.add_child(_build_bottom_bar())

	_build_dialogs()

func _build_processor_panel() -> PanelContainer:
	var panel := _panel(560)
	var box := panel.get_child(0) as VBoxContainer
	box.add_child(_header("PROCESSOR"))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	box.add_child(row)
	row.add_child(_label("Cores"))
	_cores_spin = SpinBox.new()
	_cores_spin.min_value = 1
	_cores_spin.max_value = SimConst.MAX_CORES
	_cores_spin.step = 1
	_cores_spin.rounded = true
	_cores_spin.custom_minimum_size.x = 100
	_cores_spin.tooltip_text = "1 = single core; up to %d cores" % SimConst.MAX_CORES
	_cores_spin.value_changed.connect(_on_cores_changed)
	row.add_child(_cores_spin)
	_mode_label = _label("Mode")
	row.add_child(_mode_label)
	_mode_opt = OptionButton.new()
	for item: Array in MODE_ITEMS:
		_mode_opt.add_item(item[1], item[0])
	_mode_opt.tooltip_text = "Global: one shared ready set. Partitioned: tasks fixed to cores. Compare: both on the same trace."
	_mode_opt.item_selected.connect(_on_mode_selected)
	row.add_child(_mode_opt)
	box.add_child(_header("SCHEDULERS"))
	_sched_box = HFlowContainer.new()
	_sched_box.add_theme_constant_override("h_separation", 20)
	box.add_child(_sched_box)
	return panel

func _build_task_set_panel() -> PanelContainer:
	var panel := _panel(560)
	var box := panel.get_child(0) as VBoxContainer
	box.add_child(_header("TASK SET"))
	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 12)
	box.add_child(row1)
	row1.add_child(_label("Preset"))
	_preset_opt = OptionButton.new()
	_preset_opt.custom_minimum_size.x = 300
	_preset_opt.add_item("New task set")
	_presets = TaskSetForm.list_presets()
	for f: String in _presets:
		_preset_opt.add_item(f.get_basename())
	_preset_opt.tooltip_text = "Loads a preset into the editor; your cores choice is kept"
	_preset_opt.item_selected.connect(_on_preset_selected)
	row1.add_child(_preset_opt)
	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 12)
	box.add_child(row2)
	row2.add_child(_label("Name"))
	_name_edit = LineEdit.new()
	_name_edit.custom_minimum_size.x = 300
	_name_edit.text_changed.connect(func(t: String) -> void:
		form.set_name = t
		_queue_validate())
	row2.add_child(_name_edit)
	var row3 := HBoxContainer.new()
	row3.add_theme_constant_override("separation", 12)
	box.add_child(row3)
	var save_btn := Button.new()
	save_btn.text = "Save..."
	save_btn.tooltip_text = "Save this task set as JSON in %s" % USER_DIR
	save_btn.pressed.connect(_on_save_pressed)
	row3.add_child(save_btn)
	var load_btn := Button.new()
	load_btn.text = "Load..."
	load_btn.tooltip_text = "Load a saved task set"
	load_btn.pressed.connect(func() -> void: _load_dialog.popup_centered_ratio(0.6))
	row3.add_child(load_btn)
	return panel

func _build_settings_panel() -> PanelContainer:
	var panel := _panel(0)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var box := panel.get_child(0) as VBoxContainer
	box.add_child(_header("RUN SETTINGS"))
	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 8)
	box.add_child(grid)

	grid.add_child(_label("Horizon"))
	_horizon_edit = _number_edit(140, "auto",
			"Ticks to simulate. Blank = auto (max phase + 2 x hyperperiod), allowed only if every task is periodic")
	_horizon_edit.text_changed.connect(_on_setting_number_changed.bind("horizon", _horizon_edit))
	grid.add_child(_horizon_edit)

	grid.add_child(_label("Seed"))
	var seed_row := HBoxContainer.new()
	_seed_edit = _number_edit(140, "0", "Random seed for sporadic arrivals and random execution times")
	_seed_edit.text_changed.connect(_on_setting_number_changed.bind("seed", _seed_edit))
	seed_row.add_child(_seed_edit)
	var new_seed := Button.new()
	new_seed.text = "New"
	new_seed.tooltip_text = "Pick a new random seed"
	new_seed.pressed.connect(_on_new_seed)
	seed_row.add_child(new_seed)
	grid.add_child(seed_row)

	grid.add_child(_label("Miss policy"))
	_miss_opt = OptionButton.new()
	_miss_opt.add_item("Continue")
	_miss_opt.add_item("Abort")
	_miss_opt.tooltip_text = "Continue: a late job keeps running. Abort: it is removed at its deadline."
	_miss_opt.item_selected.connect(func(i: int) -> void:
		form.miss_policy = "abort" if i == 1 else "continue"
		_queue_validate())
	grid.add_child(_miss_opt)

	grid.add_child(_label("Switch cost"))
	_ctx_edit = _number_edit(140, "0", "Context-switch cost in ticks (overhead accounting only)")
	_ctx_edit.text_changed.connect(_on_setting_number_changed.bind("ctx_switch_cost", _ctx_edit))
	grid.add_child(_ctx_edit)

	_sticky_check = CheckBox.new()
	_sticky_check.text = "Sticky ties"
	_sticky_check.tooltip_text = "On a tie, the running job keeps the CPU (EDF and LLF only)"
	_sticky_check.toggled.connect(func(on: bool) -> void:
		form.sticky_ties = on
		_queue_validate())
	grid.add_child(_sticky_check)
	return panel

func _build_tasks_panel() -> PanelContainer:
	var panel := _panel(0)
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var box := panel.get_child(0) as VBoxContainer
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 16)
	box.add_child(head)
	head.add_child(_header("TASKS"))
	_count_label = _hint("")
	head.add_child(_count_label)
	box.add_child(TaskRowView.make_header())
	_rows_scroll = ScrollContainer.new()
	_rows_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# Never collapse to zero height when the window is short; it scrolls instead.
	_rows_scroll.custom_minimum_size.y = 300
	_rows_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(_rows_scroll)
	_rows_box = VBoxContainer.new()
	_rows_box.add_theme_constant_override("separation", 6)
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_scroll.add_child(_rows_box)
	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 16)
	box.add_child(foot)
	_add_button = Button.new()
	_add_button.text = "+ Add task"
	_add_button.pressed.connect(_on_add_row)
	foot.add_child(_add_button)
	_info_label = _hint("")
	foot.add_child(_info_label)
	return panel

func _build_bottom_bar() -> HBoxContainer:
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 16)
	bar.custom_minimum_size.y = 150
	var left := VBoxContainer.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(left)
	_errors_text = RichTextLabel.new()
	_errors_text.bbcode_enabled = true
	_errors_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_errors_text.scroll_active = true
	left.add_child(_errors_text)
	_status_label = Label.new()
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(_status_label)
	run_button = Button.new()
	run_button.text = "Run"
	run_button.custom_minimum_size = Vector2(220, 64)
	run_button.add_theme_font_size_override("font_size", 24)
	run_button.size_flags_vertical = Control.SIZE_SHRINK_END
	run_button.pressed.connect(_on_run_pressed)
	bar.add_child(run_button)
	return bar

func _build_dialogs() -> void:
	DirAccess.make_dir_recursive_absolute(USER_DIR)
	_save_dialog = FileDialog.new()
	_save_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_save_dialog.access = FileDialog.ACCESS_USERDATA
	_save_dialog.current_dir = USER_DIR
	_save_dialog.filters = PackedStringArray(["*.json ; Task sets"])
	_save_dialog.title = "Save task set"
	_save_dialog.theme = theme
	_save_dialog.file_selected.connect(_on_save_file)
	add_child(_save_dialog)
	_load_dialog = FileDialog.new()
	_load_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_load_dialog.access = FileDialog.ACCESS_USERDATA
	_load_dialog.current_dir = USER_DIR
	_load_dialog.filters = PackedStringArray(["*.json ; Task sets"])
	_load_dialog.title = "Load task set"
	_load_dialog.theme = theme
	_load_dialog.file_selected.connect(func(path: String) -> void: load_preset_path(path))
	add_child(_load_dialog)
	_confirm = ConfirmationDialog.new()
	_confirm.title = "Long run"
	_confirm.theme = theme
	_confirm.confirmed.connect(run_now)
	add_child(_confirm)

# Small builders. 
## A panel with a VBox inside; width 0 = natural width.
func _panel(width: int) -> PanelContainer:
	var p := PanelContainer.new()
	if width > 0:
		p.custom_minimum_size.x = width
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	p.add_child(box)
	return p

func _header(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = "HeaderLabel"
	return l

func _label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	return l

func _hint(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = "HintLabel"
	return l

func _number_edit(width: int, placeholder: String, tip: String) -> LineEdit:
	var e := LineEdit.new()
	e.custom_minimum_size.x = width
	e.placeholder_text = placeholder
	e.tooltip_text = tip
	_settings_tooltips[e] = tip
	return e

# Syncing between the form and the controls
## Fills every settings control from the form (after loading a task set).
func _sync_controls_from_form() -> void:
	_syncing = true
	_cores_spin.value = form.cores
	_name_edit.text = form.set_name
	_horizon_edit.text = form.horizon_text
	_seed_edit.text = form.seed_text
	_miss_opt.select(1 if form.miss_policy == "abort" else 0)
	_sticky_check.button_pressed = form.sticky_ties
	_ctx_edit.text = form.ctx_switch_cost_text
	_mode_opt.select(_mode_index(mode))
	_update_mode_visibility()
	_syncing = false

func _rebuild_rows() -> void:
	for c in _rows_box.get_children():
		c.queue_free()
		_rows_box.remove_child(c)
	row_views.clear()
	for i in form.rows.size():
		var view := TaskRowView.new()
		_rows_box.add_child(view)
		view.setup(form.rows[i], i)
		view.changed.connect(_queue_validate)
		view.remove_requested.connect(_on_remove_row)
		view.duplicate_requested.connect(_on_duplicate_row)
		row_views.append(view)
	_add_button.disabled = form.rows.size() >= TaskSetForm.MAX_ROWS
	_count_label.text = "%d / %d tasks" % [form.rows.size(), TaskSetForm.MAX_ROWS]
	_queue_validate()

func _rebuild_schedulers() -> void:
	for c in _sched_box.get_children():
		c.queue_free()
		_sched_box.remove_child(c)
	_sched_boxes.clear()
	for e: Dictionary in RunService.available_runs(form.cores, mode):
		var cb := CheckBox.new()
		var label: String = e["label"]
		cb.text = label
		cb.button_pressed = _checked.get(label, true)
		cb.toggled.connect(func(on: bool) -> void:
			_checked[label] = on
			_queue_validate())
		_sched_box.add_child(cb)
		_sched_boxes.append(cb)

func _update_mode_visibility() -> void:
	var multi := form.cores > 1
	_mode_label.visible = multi
	_mode_opt.visible = multi

func _mode_index(m: int) -> int:
	for i in MODE_ITEMS.size():
		if MODE_ITEMS[i][0] == m:
			return i
	return 0

# Validation display
func _queue_validate() -> void:
	if _syncing or _validate_pending:
		return
	_validate_pending = true
	validate_now.call_deferred()

func _mark_setting(edit: LineEdit, v: TaskSetForm.Validation, field: String) -> void:
	var errs := v.errors_for(TaskSetForm.SETTINGS_ROW, field)
	if errs.is_empty():
		edit.remove_theme_stylebox_override("normal")
		edit.tooltip_text = _settings_tooltips.get(edit, "")
		return
	edit.add_theme_stylebox_override("normal", UiTheme.error_field_style())
	var texts := PackedStringArray()
	for e: TaskSetForm.FieldError in errs:
		texts.append(e.text)
	edit.tooltip_text = "\n".join(texts)

## Error summary: "Task 2, C: ..." per error, then warnings.
func _update_summary(v: TaskSetForm.Validation) -> void:
	var lines := PackedStringArray()
	var err_hex := UiTheme.ERROR.to_html(false)
	var warn_hex := UiTheme.WARNING.to_html(false)
	var ok_hex := UiTheme.SUCCESS.to_html(false)
	if v.ok:
		lines.append("[color=#%s]Task set is valid.[/color]" % ok_hex)
	else:
		lines.append("[color=#%s]%d problem(s) to fix before running:[/color]" % [err_hex, v.errors.size()])
		for e: TaskSetForm.FieldError in v.errors:
			if e.row == TaskSetForm.SETTINGS_ROW and e.field == "tasks":
				lines.append("[color=#%s]\u2022 Add at least one task (up to %d), or choose a preset.[/color]"
						% [err_hex, TaskSetForm.MAX_ROWS])
				continue
			var where := "Settings" if e.row == TaskSetForm.SETTINGS_ROW else "Task %d" % (e.row + 1)
			var field := e.field if e.field != "" else ", ".join(e.fields)
			if field != "":
				where += ", " + field
			lines.append("[color=#%s]• %s: %s[/color]" % [err_hex, where, e.text])
	for w: String in v.warnings:
		lines.append("[color=#%s]Warning: %s[/color]" % [warn_hex, w])
	if selected_entries().is_empty():
		lines.append("[color=#%s]Tick at least one scheduler.[/color]" % err_hex)
	_errors_text.text = "\n".join(lines)

## Utilization, horizon and the auto-horizon placeholder.
func _update_info(v: TaskSetForm.Validation) -> void:
	if not v.ok:
		_info_label.text = ""
		_horizon_edit.placeholder_text = "auto"
		return
	var ts := v.task_set
	var u := Analysis.utilization(ts)
	var u_text := "%.3f" % u["value"]
	if u["exact"]:
		u_text = "%d/%d (%.3f)" % [u["num"], u["den"], u["value"]]
	_info_label.text = "%d task(s)   U = %s   horizon %d ticks   seed %d" \
			% [ts.tasks.size(), u_text, ts.config.horizon, ts.master_seed]
	_horizon_edit.placeholder_text = "auto (= %d)" % ts.config.horizon if ts.config.horizon_auto else "auto"

func _set_status(text: String, color: Color) -> void:
	_status_label.text = text
	_status_label.add_theme_color_override("font_color", color)

## Temporary until the results screen exists: one line per scheduler.
func _show_batch_summary(batch: RunService.RunBatch) -> void:
	if not batch.ok():
		_set_status("Run failed: %s" % batch.error, UiTheme.ERROR)
		return
	var parts := PackedStringArray()
	for r: RunService.RunResult in batch.results:
		if not r.ok:
			parts.append("%s: could not run (%s)" % [r.label, r.error])
			continue
		var check := ""
		if r.validation == RunService.VALIDATION_PASSED:
			check = ", validated"
		elif r.validation == RunService.VALIDATION_FAILED:
			check = ", VALIDATION FAILED"
		parts.append("%s: %d miss(es), %s%s" % [r.label, r.metrics.misses, r.analysis.verdict_text(), check])
	_set_status("Ran %d scheduler(s) over %d ticks.  " % [batch.results.size(), batch.horizon]
			+ "   |   ".join(parts), UiTheme.TEXT)

# Handlers
func _on_cores_changed(value: float) -> void:
	form.cores = int(value)
	_update_mode_visibility()
	_rebuild_schedulers()
	_queue_validate()

func _on_mode_selected(i: int) -> void:
	mode = MODE_ITEMS[i][0]
	_rebuild_schedulers()
	_queue_validate()

func _on_preset_selected(i: int) -> void:
	if i == 0:
		var cores := form.cores
		form = TaskSetForm.new()
		form.cores = cores
		_sync_controls_from_form()
		_rebuild_rows()
		_set_status("New task set", UiTheme.TEXT)
		return
	load_preset_path(TaskSetForm.PRESET_DIR.path_join(_presets[i - 1]))

func _on_setting_number_changed(new_text: String, field: String, edit: LineEdit) -> void:
	var clean := ""
	for ch in new_text:
		if ch >= "0" and ch <= "9":
			clean += ch
	if clean != new_text:
		var caret := edit.caret_column
		edit.text = clean
		edit.caret_column = mini(caret, clean.length())
	match field:
		"horizon":
			form.horizon_text = clean
		"seed":
			form.seed_text = clean
		"ctx_switch_cost":
			form.ctx_switch_cost_text = clean
	_queue_validate()

func _on_new_seed() -> void:
	# UI-side randomness only picks the seed; the simulation itself stays seeded.
	_seed_edit.text = str(randi() % 1_000_000)
	_on_setting_number_changed(_seed_edit.text, "seed", _seed_edit)

func _on_add_row() -> void:
	if form.add_row() != null:
		_rebuild_rows()
		_scroll_to_bottom.call_deferred()

func _on_remove_row(view: TaskRowView) -> void:
	form.remove_row(view.index)
	_rebuild_rows()

func _on_duplicate_row(view: TaskRowView) -> void:
	if form.duplicate_row(view.index) != null:
		_rebuild_rows()

func _scroll_to_bottom() -> void:
	_rows_scroll.scroll_vertical = int(_rows_scroll.get_v_scroll_bar().max_value)

func _on_save_pressed() -> void:
	var v := validate_now()
	if not v.ok:
		_set_status("Fix the errors before saving.", UiTheme.ERROR)
		return
	_save_dialog.current_file = (form.set_name if form.set_name != "" else "task_set") + ".json"
	_save_dialog.popup_centered_ratio(0.6)

func _on_save_file(path: String) -> void:
	var v := validate_now()
	if not v.ok:
		return
	var err := TaskSetIO.save_file(v.task_set, path)
	if err == OK:
		_set_status("Saved %s" % path, UiTheme.SUCCESS)
	else:
		_set_status("Could not save %s (error %d)" % [path, err], UiTheme.ERROR)

func _on_run_pressed() -> void:
	var v := validate_now()
	if not v.ok:
		return
	if RunService.needs_confirmation(v.task_set):
		_confirm.dialog_text = ("The horizon is %d ticks. Running %d scheduler(s) may take a while, "
				+ "and results will not be validated above %d ticks. Run anyway?") \
				% [v.task_set.config.horizon, selected_entries().size(), RunService.INTERACTIVE_HORIZON]
		_confirm.popup_centered()
		return
	run_now()
