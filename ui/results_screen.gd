class_name ResultsScreen
extends Control
## Results screen: one comparison row per scheduler, then the details of the
## selected row (metrics, analysis, Gantt chart, event log).
##
## The Gantt chart and event log are filled only when their tab is open (and
## then once per selected row), so long runs do not slow down row selection.
##
## Everything shown comes from one RunService.RunBatch: Metrics for the
## numbers, Analysis.Result for the verdicts, and the validator outcome for the
## "Validated" column. The screen never runs a simulation itself.
##
## All schedulers in a batch replayed the same trace, so the rows differ only
## because of the schedulers (paired comparison).
##
## Like SetupScreen, the UI is built in _init() (the headless test runner does
## not call _ready() for nodes added while it is starting up).
##
## Use cases:
##     results.show_batch(batch)   # from SetupScreen.batch_ready
##     results.back_requested.connect(show_setup)

signal back_requested

## Comparison columns: [key, title, explanation (cell tooltip), min width].
## "migrations" is shown only with more than one core, "overhead" only when the
## context-switch cost is above 0 (see _visible_columns()).
const COLUMNS := [
	["scheduler", "Scheduler", "", 190],
	["verdict", "Analysis", "Schedulability verdict from the analysis (covers every allowed trace, not only this one)", 170],
	["misses", "Misses", "Deadline misses in this run", 100],
	["miss_ratio", "Miss ratio", "Misses / jobs whose deadline has passed", 110],
	["max_tardiness", "Max tardiness", "Largest (finish - deadline) over completed jobs, in ticks", 130],
	["worst_response", "Worst response", "Largest (finish - release) over completed jobs, in ticks", 140],
	["switches", "Ctx switches", "A core changing from one job to a different job (idle -> job is free)", 120],
	["preemptions", "Preemptions", "A job losing its core before it finished", 120],
	["migrations", "Migrations", "A job resuming on a different core than it last ran on", 110],
	["u_observed", "Observed U", "Busy core-ticks / (cores x ticks simulated)", 110],
	["idle", "Idle", "Idle core-ticks / (cores x ticks simulated)", 90],
	["overhead", "Fits overhead", "Would the schedule still fit if every context switch cost the switch cost in ticks? Checked per core", 130],
	["validated", "Validated", "Independent check of the event log against the scheduling rules", 110],
]

## Per-task table: [title, tooltip, min width].
const TASK_COLUMNS := [
	["Task", "Task id and name", 130],
	["C / T / D", "Worst-case execution time, period (minimum gap for sporadic tasks), relative deadline", 140],
	["D - C", "Laxity at release: the slack a job has if it starts at release and runs alone", 80],
	["Released", "Jobs released", 90],
	["Completed", "Jobs completed", 100],
	["Misses", "Deadline misses (aborted jobs count too)", 80],
	["Miss ratio", "Misses / jobs whose deadline has passed", 100],
	["Worst resp.", "Largest response time (finish - release), ticks", 110],
	["Mean resp.", "Mean response time over completed jobs, ticks", 110],
	["Max tard.", "Largest tardiness max(0, finish - deadline), ticks", 100],
	["Min laxity", "Lowest laxity any job reached, d - t - remaining work; below 0 means a miss was already certain", 100],
	["Aborted", "Jobs removed at their deadline (miss policy: abort)", 90],
	["Pending", "Unfinished jobs whose deadline lies after the horizon (not counted as misses)", 90],
]

## Per-core table (multi-core only): [title, tooltip, min width].
const CORE_COLUMNS := [
	["Core", "Core number", 80],
	["Busy", "Ticks this core ran a job", 100],
	["Idle", "Ticks this core was idle", 100],
	["Ctx switches", "Context switches on this core", 120],
	["Busy share", "Busy / ticks simulated", 110],
	["Fits overhead", "Busy + switches x switch cost <= ticks simulated", 130],
]

const NO_VALUE := "–" # en dash for "no value"
## Detail tabs, in order.
const TAB_METRICS := 0
const TAB_ANALYSIS := 1
const TAB_GANTT := 2
const TAB_LOG := 3

var batch: RunService.RunBatch = null
var selected_index: int = -1 # index into batch.results; -1 = none
var column_keys: Array[String] = [] # visible comparison columns, in order
var system_values: Dictionary = {} # summary label -> text for the selected run (tests read it)

var comparison_tree: Tree
var task_tree: Tree
var core_tree: Tree
var tabs: TabContainer
var detail_title: Label
var detail_error: Label
var gantt: GanttView
var log_view: EventLogView
var _gantt_for := -1 # result index the Gantt chart shows, -1 = none
var _log_for := -1 # result index the event log shows, -1 = none
var _sort_key := "" # "" = run order
var _sort_desc := false
var _updating := false # true while the selection is set from code
var _header_label: Label
var _note_label: Label
var _system_grid: GridContainer
var _overhead_label: Label
var _core_header: Label
var _analysis_label: RichTextLabel
var _analysis_source := ""

func _init() -> void:
	theme = UiTheme.build()
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build()

## Escape goes back to the setup screen.
func _unhandled_key_input(event: InputEvent) -> void:
	if is_visible_in_tree() and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		back_requested.emit()

# Public API (also used by tests)
## Shows a new batch: header, comparison table, and the first row's details.
func show_batch(b: RunService.RunBatch) -> void:
	batch = b
	selected_index = -1
	_sort_key = ""
	_sort_desc = false
	_gantt_for = -1
	_log_for = -1
	gantt.reset_view()
	log_view.reset_filters()
	_fill_header()
	column_keys = _visible_columns()
	_rebuild_comparison()
	tabs.current_tab = TAB_METRICS
	if batch.ok() and not batch.results.is_empty():
		select_row(0)
	else:
		_clear_details()

## Selects batch.results[i] in the table and shows its details.
func select_row(i: int) -> void:
	if batch == null or i < 0 or i >= batch.results.size():
		return
	selected_index = i
	var item := _item_for(i)
	if item != null:
		_updating = true
		comparison_tree.set_selected(item, 0)
		_updating = false
	_show_details(batch.results[i])

## Sorts the comparison table by a column key ("" = run order).
## Rows that could not run always go last.
func sort_by(key: String, descending: bool = false) -> void:
	_sort_key = key
	_sort_desc = descending
	_rebuild_comparison()

## Result indices in the order the table shows them.
func row_order() -> Array:
	var out: Array = []
	var root := comparison_tree.get_root()
	if root == null:
		return out
	for item: TreeItem in root.get_children():
		out.append(int(item.get_metadata(0)))
	return out

## The text shown for batch.results[result_index] in column `key`
## ("" if that column is not visible).
func cell_text(result_index: int, key: String) -> String:
	var col := column_keys.find(key)
	var item := _item_for(result_index)
	if col < 0 or item == null:
		return ""
	return item.get_text(col)

## The analysis tab's text (BBCode source).
func analysis_text() -> String:
	return _analysis_source

## Opens a detail tab (TAB_*) and fills it for the selected row if needed.
func open_tab(i: int) -> void:
	tabs.current_tab = i
	_refresh_lazy_tabs()

## Opens the Gantt chart on `tick` (used by the event log's double-click).
func show_in_gantt(tick: int) -> void:
	open_tab(TAB_GANTT)
	gantt.show_tick(tick)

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
	page.add_theme_constant_override("separation", 14)
	margin.add_child(page)

	# Top bar: back button, title, task-set identity.
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 20)
	page.add_child(top)
	var back := Button.new()
	back.text = "Back to setup"
	back.tooltip_text = "Return to the task set (Esc)"
	back.custom_minimum_size = Vector2(180, 44)
	back.pressed.connect(func() -> void: back_requested.emit())
	top.add_child(back)
	var title := Label.new()
	title.text = "Results"
	title.theme_type_variation = "TitleLabel"
	top.add_child(title)
	_header_label = Label.new()
	_header_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_header_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_header_label.mouse_filter = Control.MOUSE_FILTER_STOP # so the tooltip shows
	top.add_child(_header_label)

	_note_label = _hint("")
	_note_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	page.add_child(_note_label)

	page.add_child(_build_comparison_panel())

	# Details of the selected row.
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 20)
	page.add_child(head)
	detail_title = _header("DETAILS")
	head.add_child(detail_title)
	detail_error = Label.new()
	detail_error.add_theme_color_override("font_color", UiTheme.ERROR)
	detail_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail_error.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail_error.visible = false
	head.add_child(detail_error)

	tabs = TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	page.add_child(tabs)
	_add_tab(_build_metrics_tab(), "Metrics")
	_add_tab(_build_analysis_tab(), "Analysis")
	gantt = GanttView.new()
	_add_tab(gantt, "Gantt chart")
	log_view = EventLogView.new()
	log_view.tick_activated.connect(show_in_gantt)
	_add_tab(log_view, "Event log")
	tabs.tab_changed.connect(func(_i: int) -> void: _refresh_lazy_tabs())

func _build_comparison_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	panel.add_child(box)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 16)
	box.add_child(head)
	head.add_child(_header("COMPARISON"))
	head.add_child(_hint("Click a row for its details. Click a column title to sort, again to reverse. Hover a cell for an explanation."))
	comparison_tree = Tree.new()
	comparison_tree.hide_root = true
	comparison_tree.column_titles_visible = true
	comparison_tree.select_mode = Tree.SELECT_ROW
	comparison_tree.custom_minimum_size.y = 200
	comparison_tree.item_selected.connect(_on_row_selected)
	comparison_tree.column_title_clicked.connect(_on_column_title_clicked)
	box.add_child(comparison_tree)
	return panel

func _build_metrics_tab() -> Control:
	var tab := HBoxContainer.new()
	tab.add_theme_constant_override("separation", 20)

	# Left: summary of the selected run.
	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 470
	left.add_theme_constant_override("separation", 8)
	tab.add_child(left)
	left.add_child(_header("RUN SUMMARY"))
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left.add_child(scroll)
	_system_grid = GridContainer.new()
	_system_grid.columns = 2
	_system_grid.add_theme_constant_override("h_separation", 16)
	_system_grid.add_theme_constant_override("v_separation", 4)
	scroll.add_child(_system_grid)
	_overhead_label = Label.new()
	_overhead_label.add_theme_color_override("font_color", UiTheme.WARNING)
	_overhead_label.add_theme_font_size_override("font_size", UiTheme.FONT_SIZE_SMALL)
	_overhead_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_overhead_label.visible = false
	left.add_child(_overhead_label)

	# Right: per-task and per-core tables.
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 8)
	tab.add_child(right)
	right.add_child(_header("PER TASK"))
	task_tree = _make_table(TASK_COLUMNS)
	task_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(task_tree)
	_core_header = _header("PER CORE")
	right.add_child(_core_header)
	core_tree = _make_table(CORE_COLUMNS)
	right.add_child(core_tree)
	return tab

func _build_analysis_tab() -> Control:
	_analysis_label = RichTextLabel.new()
	_analysis_label.bbcode_enabled = true
	_analysis_label.scroll_active = true
	_analysis_label.selection_enabled = true # lets the user copy the numbers
	_analysis_label.add_theme_font_size_override("normal_font_size", UiTheme.FONT_SIZE)
	_analysis_label.add_theme_font_size_override("bold_font_size", UiTheme.FONT_SIZE)
	return _analysis_label

# Small builders
func _add_tab(c: Control, tab_title: String) -> void:
	tabs.add_child(c)
	tabs.set_tab_title(tabs.get_tab_count() - 1, tab_title)

## A read-only table with titled columns: cols = [[title, tooltip, width], ...].
func _make_table(cols: Array) -> Tree:
	var t := Tree.new()
	t.hide_root = true
	t.column_titles_visible = true
	t.select_mode = Tree.SELECT_ROW
	t.columns = cols.size()
	for i in cols.size():
		t.set_column_title(i, cols[i][0])
		_set_title_tooltip(t, i, cols[i][1])
		t.set_column_custom_minimum_width(i, cols[i][2])
		t.set_column_expand(i, true)
		t.set_column_clip_content(i, true)
	return t

## Column-title tooltips exist only in newer Godot versions, so call by name.
func _set_title_tooltip(t: Tree, col: int, tip: String) -> void:
	if tip != "" and t.has_method("set_column_title_tooltip_text"):
		t.call("set_column_title_tooltip_text", col, tip)

func _header(txt: String) -> Label:
	var l := Label.new()
	l.text = txt
	l.theme_type_variation = "HeaderLabel"
	return l

func _hint(txt: String) -> Label:
	var l := Label.new()
	l.text = txt
	l.theme_type_variation = "HintLabel"
	return l

# Header and comparison table
func _fill_header() -> void:
	var ts := batch.task_set
	var set_title := ts.name if ts.name != "" else "Untitled task set"
	var short_hash := batch.task_set_hash.substr(0, 12)
	_header_label.text = "%s   |   %d core(s)   |   horizon %d ticks   |   seed %d   |   hash %s…" \
			% [set_title, batch.cores, ts.config.horizon, batch.master_seed, short_hash]
	_header_label.tooltip_text = ("Task-set hash (SHA-256): %s\n"
			+ "The same hash and seed always give the same trace and the same results.") % batch.task_set_hash

	if not batch.ok():
		_note_label.text = "Nothing could run: %s" % batch.error
		_note_label.add_theme_color_override("font_color", UiTheme.ERROR)
		return
	_note_label.remove_theme_color_override("font_color")
	var note := ("U = %s on %d core(s). All %d scheduler(s) replayed the same trace, so the rows differ "
			+ "only because of the schedulers. A run without misses is evidence, not proof: only the "
			+ "analysis verdict speaks for every allowed arrival pattern and execution time.") \
			% [_u_text(ts), batch.cores, batch.results.size()]
	if batch.horizon > RunService.INTERACTIVE_HORIZON:
		note += " Validation was skipped (horizon above %d ticks)." % RunService.INTERACTIVE_HORIZON
	_note_label.text = note

func _visible_columns() -> Array[String]:
	var out: Array[String] = []
	var multi := batch.cores > 1
	var with_cost := batch.task_set.config.ctx_switch_cost > 0
	for col: Array in COLUMNS:
		var key: String = col[0]
		if key == "migrations" and not multi:
			continue
		if key == "overhead" and not with_cost:
			continue
		out.append(key)
	return out

func _column_def(key: String) -> Array:
	for col: Array in COLUMNS:
		if col[0] == key:
			return col
	return [key, key, "", 100]

## Rebuilds every row in the current sort order; the selection is kept.
func _rebuild_comparison() -> void:
	_updating = true
	comparison_tree.clear()
	comparison_tree.columns = maxi(column_keys.size(), 1)
	for c in column_keys.size():
		var def := _column_def(column_keys[c])
		var col_title: String = def[1]
		if column_keys[c] == _sort_key:
			col_title += " ↓" if _sort_desc else " ↑"
		comparison_tree.set_column_title(c, col_title)
		_set_title_tooltip(comparison_tree, c, def[2])
		comparison_tree.set_column_custom_minimum_width(c, def[3])
		comparison_tree.set_column_expand(c, true)
		comparison_tree.set_column_clip_content(c, true)
	var root := comparison_tree.create_item()
	for idx: int in _sorted_indices():
		var item := comparison_tree.create_item(root)
		item.set_metadata(0, idx)
		for c in column_keys.size():
			var key := column_keys[c]
			var cell := _cell(idx, key)
			item.set_text(c, cell[0])
			item.set_custom_color(c, cell[2])
			var tip: String = cell[3]
			item.set_tooltip_text(c, tip if tip != "" else String(_column_def(key)[2]))
			item.set_text_alignment(c, HORIZONTAL_ALIGNMENT_LEFT if c == 0 else HORIZONTAL_ALIGNMENT_CENTER)
		if idx == selected_index:
			comparison_tree.set_selected(item, 0)
	comparison_tree.custom_minimum_size.y = 52 + 38 * maxi(batch.results.size(), 1)
	_updating = false

func _sorted_indices() -> Array[int]:
	var order: Array[int] = []
	for i in batch.results.size():
		order.append(i)
	if _sort_key == "":
		return order
	var values := {}
	for i: int in order:
		values[i] = float(_cell(i, _sort_key)[1])
	var desc := _sort_desc
	order.sort_custom(func(a: int, b: int) -> bool:
		var va: float = values[a]
		var vb: float = values[b]
		if va == vb:
			return a < b # ties keep run order (sort_custom is not stable)
		if is_inf(va):
			return false # rows without a value go last either way
		if is_inf(vb):
			return true
		return va > vb if desc else va < vb)
	return order

## One cell: [text, sort value (float; INF = no value), color, tooltip ("" = column explanation)].
func _cell(idx: int, key: String) -> Array:
	var r := batch.results[idx]
	if key == "scheduler":
		if not r.ok:
			return [r.label, float(idx), UiTheme.ERROR, "Could not run: %s" % r.error]
		return [r.label, float(idx), UiTheme.TEXT, _mode_text(r)]
	if key == "verdict":
		if r.analysis == null:
			return [NO_VALUE, INF, UiTheme.TEXT_DIM, ""]
		var v := r.analysis.verdict()
		return [r.analysis.verdict_text(), float(_verdict_rank(v)), verdict_color(v), _verdict_reason(r.analysis)]
	if not r.ok:
		if key == "misses":
			return ["could not run", INF, UiTheme.ERROR, r.error]
		return [NO_VALUE, INF, UiTheme.TEXT_DIM, r.error]

	var m := r.metrics
	match key:
		"misses":
			return [str(m.misses), float(m.misses), UiTheme.ERROR if m.misses > 0 else UiTheme.TEXT,
					"%d of %d job(s) whose deadline has passed missed it" % [m.misses, m.resolved]]
		"miss_ratio":
			return [_pct(m.miss_ratio()), m.miss_ratio(), UiTheme.ERROR if m.misses > 0 else UiTheme.TEXT,
					"Misses / jobs whose deadline has passed = %d / %d" % [m.misses, m.resolved]]
		"max_tardiness":
			return [str(m.max_tardiness), float(m.max_tardiness), UiTheme.TEXT, ""]
		"worst_response":
			if m.worst_response < 0:
				return [NO_VALUE, INF, UiTheme.TEXT_DIM, "No job completed"]
			return [str(m.worst_response), float(m.worst_response), UiTheme.TEXT, ""]
		"switches":
			return [str(m.context_switches), float(m.context_switches), UiTheme.TEXT, ""]
		"preemptions":
			return [str(m.preemptions), float(m.preemptions), UiTheme.TEXT, ""]
		"migrations":
			return [str(m.migrations), float(m.migrations), UiTheme.TEXT, ""]
		"u_observed":
			return ["%.3f" % m.u_observed, m.u_observed, UiTheme.TEXT,
					"%d busy core-ticks / %d core-ticks" % [m.busy_ticks, m.cores * m.elapsed]]
		"idle":
			return [_pct(m.idle_ratio()), m.idle_ratio(), UiTheme.TEXT,
					"%d idle core-ticks / %d core-ticks" % [m.idle_ticks, m.cores * m.elapsed]]
		"overhead":
			if m.fits_with_overhead:
				return ["yes", 0.0, UiTheme.SUCCESS,
						"Fits: effective U = %.3f with %d tick(s) per switch (%d overhead ticks in total)"
						% [m.u_effective, m.ctx_switch_cost, m.switch_overhead_ticks]]
			return ["no", 1.0, UiTheme.WARNING, m.overhead_note()]
		"validated":
			return _validation_cell(r)
	return [NO_VALUE, INF, UiTheme.TEXT_DIM, ""]

func _validation_cell(r: RunService.RunResult) -> Array:
	if r.validation == RunService.VALIDATION_PASSED:
		return ["passed", 0.0, UiTheme.SUCCESS, "The event log passed every validator check"]
	if r.validation == RunService.VALIDATION_FAILED:
		var shown := r.validation_errors.slice(0, 8)
		var tip := "The validator found problems in the event log:\n" + "\n".join(PackedStringArray(shown))
		if r.validation_errors.size() > shown.size():
			tip += "\n... and %d more" % (r.validation_errors.size() - shown.size())
		return ["FAILED", 2.0, UiTheme.ERROR, tip]
	return ["skipped", 1.0, UiTheme.TEXT_DIM,
			"Validation is skipped above %d ticks to keep long runs fast" % RunService.INTERACTIVE_HORIZON]

func _item_for(result_index: int) -> TreeItem:
	var root := comparison_tree.get_root()
	if root == null:
		return null
	for item: TreeItem in root.get_children():
		if int(item.get_metadata(0)) == result_index:
			return item
	return null

# Details
func _clear_details() -> void:
	detail_title.text = "DETAILS"
	detail_error.visible = false
	_clear_grid()
	_overhead_label.visible = false
	task_tree.clear()
	core_tree.clear()
	core_tree.visible = false
	_core_header.visible = false
	_set_analysis("")
	gantt.clear_run()
	log_view.clear_run()
	_gantt_for = -1
	_log_for = -1

func _show_details(r: RunService.RunResult) -> void:
	detail_title.text = "DETAILS: %s" % r.label.to_upper()
	detail_error.visible = not r.ok
	detail_error.text = "%s could not run: %s" % [r.label, r.error]
	_fill_system(r)
	_fill_task_table(r)
	_fill_core_table(r)
	_fill_analysis(r)
	_refresh_lazy_tabs()

## Fills the Gantt chart or event log for the selected row, but only the one
## whose tab is open, and only if it does not already show that row.
func _refresh_lazy_tabs() -> void:
	if batch == null or selected_index < 0 or selected_index >= batch.results.size():
		return
	var r := batch.results[selected_index]
	if tabs.current_tab == TAB_GANTT and _gantt_for != selected_index:
		_gantt_for = selected_index
		gantt.show_run(batch.task_set, r, batch.horizon, batch.cores)
	elif tabs.current_tab == TAB_LOG and _log_for != selected_index:
		_log_for = selected_index
		if r.ok:
			log_view.show_run(batch.task_set, r.event_log, batch.cores)
		else:
			log_view.clear_run("%s could not run: %s" % [r.label, r.error])

func _clear_grid() -> void:
	for c in _system_grid.get_children():
		_system_grid.remove_child(c)
		c.queue_free()
	system_values.clear()

func _add_value(key: String, val: String, color: Color = UiTheme.TEXT, tip: String = "") -> void:
	var k := _hint(key)
	var v := Label.new()
	v.text = val
	v.add_theme_color_override("font_color", color)
	if tip != "":
		for l: Label in [k, v]:
			l.tooltip_text = tip
			l.mouse_filter = Control.MOUSE_FILTER_STOP
	_system_grid.add_child(k)
	_system_grid.add_child(v)
	system_values[key] = val

func _fill_system(r: RunService.RunResult) -> void:
	_clear_grid()
	_overhead_label.visible = false
	if not r.ok:
		_add_value("Status", "could not run", UiTheme.ERROR, r.error)
		return
	var m := r.metrics
	var multi := m.cores > 1
	var ticks := str(m.elapsed)
	if multi:
		ticks += " x %d cores = %d core-ticks" % [m.cores, m.cores * m.elapsed]
	_add_value("Ticks simulated", ticks)
	_add_value("Jobs released", str(m.released))
	_add_value("Jobs completed", str(m.completed))
	_add_value("Pending at horizon", str(m.pending_at_horizon), UiTheme.TEXT,
			"Unfinished jobs whose deadline lies after the horizon; not counted as misses")
	_add_value("Aborted", str(m.aborts), UiTheme.TEXT, "Jobs removed at their deadline (miss policy: abort)")
	_add_value("Misses", "%d  (%s of %d resolved)" % [m.misses, _pct(m.miss_ratio()), m.resolved],
			UiTheme.ERROR if m.misses > 0 else UiTheme.TEXT,
			"Resolved jobs: jobs whose deadline has passed")
	_add_value("Max tardiness", "%d ticks" % m.max_tardiness)
	_add_value("Worst response", NO_VALUE if m.worst_response < 0 else "%d ticks" % m.worst_response)
	if m.has_laxity:
		_add_value("Min laxity", "%d ticks" % m.min_laxity, UiTheme.ERROR if m.min_laxity < 0 else UiTheme.TEXT,
				"Lowest laxity any job reached (d - t - remaining work); below 0 means a miss was already certain")
	else:
		_add_value("Min laxity", NO_VALUE)
	_add_value("Context switches", str(m.context_switches))
	_add_value("Preemptions", str(m.preemptions))
	if multi:
		_add_value("Migrations", str(m.migrations))
	_add_value("Dispatches", str(m.dispatches), UiTheme.TEXT, "Times a job was started or resumed on a core")
	_add_value("Busy / idle", "%d / %d core-ticks" % [m.busy_ticks, m.idle_ticks])
	_add_value("Observed U", "%.3f" % m.u_observed, UiTheme.TEXT, "Busy core-ticks / (cores x ticks simulated)")
	var u_static := _u_text(batch.task_set)
	if multi:
		u_static += ", %.3f per core" % m.u_static_per_core
	_add_value("Static U", u_static, UiTheme.TEXT, "Sum of C/T: the worst-case load the task set can demand")
	if m.u_demand >= 0.0:
		_add_value("Trace demand U", "%.3f" % m.u_demand, UiTheme.TEXT,
				"Actual execution times in this trace / core-ticks; below the static U when jobs run shorter than C or arrive later than T")
	_add_value("Switch cost", "%d tick(s) per switch" % m.ctx_switch_cost, UiTheme.TEXT,
			"Accounting only: the schedule itself was simulated with free switches")
	if m.ctx_switch_cost > 0:
		_add_value("Switch overhead", "%d ticks" % m.switch_overhead_ticks)
		_add_value("Effective U", "%.3f" % m.u_effective,
				UiTheme.TEXT if m.fits_with_overhead else UiTheme.WARNING,
				"(busy + switch overhead) / core-ticks")
	var vcell := _validation_cell(r)
	_add_value("Validation", vcell[0], vcell[2], vcell[3])
	var log_hash := r.event_log.hash_hex()
	_add_value("Event log", "%d records, hash %s…" % [r.event_log.size(), log_hash.substr(0, 12)],
			UiTheme.TEXT, "Event-log hash (SHA-256): %s" % log_hash)
	if not m.fits_with_overhead:
		_overhead_label.text = m.overhead_note()
		_overhead_label.visible = true

func _fill_task_table(r: RunService.RunResult) -> void:
	task_tree.clear()
	if not r.ok:
		return
	var root := task_tree.create_item()
	for s: Metrics.TaskStats in r.metrics.per_task:
		var t := batch.task_set.get_task(s.task_id)
		var item := task_tree.create_item(root)
		var cells: Array = [
			str(s.task_id) if t.name == "" else "%d  %s" % [s.task_id, t.name],
			"%d / %d / %d" % [t.wcet, t.period, t.deadline],
			str(s.laxity_at_release),
			str(s.released),
			str(s.completed),
			str(s.misses),
			_pct(s.miss_ratio()),
			NO_VALUE if s.worst_response < 0 else str(s.worst_response),
			NO_VALUE if s.completed == 0 else "%.1f" % s.mean_response(),
			str(s.max_tardiness),
			str(s.min_laxity) if s.has_laxity else NO_VALUE,
			str(s.aborted),
			str(s.pending),
		]
		for c in cells.size():
			item.set_text(c, cells[c])
			item.set_tooltip_text(c, TASK_COLUMNS[c][1])
			item.set_text_alignment(c, HORIZONTAL_ALIGNMENT_LEFT if c == 0 else HORIZONTAL_ALIGNMENT_CENTER)
		if s.misses > 0:
			item.set_custom_color(5, UiTheme.ERROR)
			item.set_custom_color(6, UiTheme.ERROR)
		if s.has_laxity and s.min_laxity < 0:
			item.set_custom_color(10, UiTheme.ERROR)
		if t.is_sporadic():
			item.set_tooltip_text(1, "Sporadic: T is the minimum gap between releases")

func _fill_core_table(r: RunService.RunResult) -> void:
	var multi := batch.cores > 1
	core_tree.visible = multi
	_core_header.visible = multi
	core_tree.clear()
	if not multi or not r.ok:
		return
	var m := r.metrics
	var root := core_tree.create_item()
	for c in m.core_busy.size():
		var item := core_tree.create_item(root)
		var busy := m.core_busy[c]
		var overhead := m.core_context_switches[c] * m.ctx_switch_cost
		var fits := busy + overhead <= m.elapsed
		var share := float(busy) / float(m.elapsed) if m.elapsed > 0 else 0.0
		var cells: Array = [str(c), str(busy), str(m.core_idle[c]), str(m.core_context_switches[c]),
				_pct(share), "yes" if fits else "no"]
		for i in cells.size():
			item.set_text(i, cells[i])
			item.set_tooltip_text(i, CORE_COLUMNS[i][1])
			item.set_text_alignment(i, HORIZONTAL_ALIGNMENT_CENTER)
		item.set_custom_color(5, UiTheme.SUCCESS if fits else UiTheme.WARNING)
	core_tree.custom_minimum_size.y = mini(48 + 34 * m.core_busy.size(), 240)

# Analysis tab
func _fill_analysis(r: RunService.RunResult) -> void:
	var lines := PackedStringArray()
	var a := r.analysis
	if a == null:
		_set_analysis(_c("No analysis is available for %s." % r.label, UiTheme.TEXT_DIM))
		return
	var v := a.verdict()
	lines.append("[b]%s[/b]   verdict: [b]%s[/b]" % [_esc(r.label), _c(a.verdict_text(), verdict_color(v))])
	lines.append(_c("Exact tests decide both ways. Sufficient tests can only prove schedulability; "
			+ "necessary tests can only disprove it. If no test decides, the verdict is inconclusive.",
			UiTheme.TEXT_DIM))
	lines.append("")
	lines.append(_c("CHECKS", UiTheme.ACCENT_LIGHT))
	for chk: Analysis.Check in a.checks:
		var outcome := "passed" if chk.passed else "failed"
		lines.append("• [b]%s[/b] (%s): %s, %s" % [_esc(chk.name), chk.kind_name(),
				_c(outcome, UiTheme.SUCCESS if chk.passed else UiTheme.ERROR),
				_c(Analysis.VERDICT_NAMES[chk.verdict], verdict_color(chk.verdict))])
		if chk.name == "RM response-time analysis" and not a.response_times.is_empty():
			# One line per task instead of the long one-line detail.
			for rt: Dictionary in a.response_times:
				var t := batch.task_set.get_task(int(rt["task_id"]))
				if rt["schedulable"]:
					lines.append("      %s: R = %d <= D = %d" % [_task_name(t), rt["response"], t.deadline])
				else:
					lines.append(_c("      %s: R >= %d > D = %d" % [_task_name(t), rt["response"], t.deadline],
							UiTheme.ERROR))
			if chk.detail.contains("(phases"):
				lines.append(_c("      Phases are not all 0, so this test is sufficient only.", UiTheme.TEXT_DIM))
		else:
			lines.append("      " + _esc(chk.detail))
	lines.append("")
	lines.append(_c("THIS RUN", UiTheme.ACCENT_LIGHT))
	if not r.ok:
		lines.append(_c("Could not run: %s" % _esc(r.error), UiTheme.ERROR))
	else:
		lines.append(_esc(_observed_text(r)))
	lines.append("")
	lines.append(_c("WHAT THIS MEANS", UiTheme.ACCENT_LIGHT))
	lines.append(_esc(_interpretation(r)))
	_set_analysis("\n".join(lines))

func _set_analysis(src: String) -> void:
	_analysis_source = src
	_analysis_label.text = src

## "No deadline misses in N ticks." or "M miss(es); the first at tick t (task, job j)."
func _observed_text(r: RunService.RunResult) -> String:
	var m := r.metrics
	if m.misses == 0:
		return "No deadline misses in %d ticks (%d job(s) completed, %d pending at the horizon)." \
				% [m.elapsed, m.completed, m.pending_at_horizon]
	var ev := r.event_log
	for i in ev.size():
		if ev.at(i, EventLog.F_TYPE) == SimConst.EV_MISS:
			var t := batch.task_set.get_task(ev.at(i, EventLog.F_TASK))
			return "%d miss(es) in %d ticks; the first at tick %d (%s, job %d)." \
					% [m.misses, m.elapsed, ev.at(i, EventLog.F_TICK), _task_name(t), ev.at(i, EventLog.F_JOB)]
	return "%d miss(es) in %d ticks." % [m.misses, m.elapsed]

## Compares the verdict with what this run showed.
func _interpretation(r: RunService.RunResult) -> String:
	if not r.ok:
		return "This scheduler could not run, so there is no run to compare with the analysis."
	var v := r.analysis.verdict()
	var missed := r.metrics.misses > 0
	if v == Analysis.VERDICT_NOT_SCHEDULABLE:
		if missed:
			return "Consistent: the analysis says a deadline can be missed, and this run shows a miss."
		return ("The analysis says a deadline can be missed in the worst case (for example every task "
				+ "released at once, every job running for its full C, sporadic tasks arriving as early as "
				+ "allowed). This trace did not hit that case, or the horizon ended first, so the run shows "
				+ "no miss. 'Not schedulable' means that some allowed trace misses, not that every trace does.")
	if v == Analysis.VERDICT_SCHEDULABLE:
		if missed:
			return ("Unexpected: the analysis proves that no job can miss, yet this run missed. Check the "
					+ "Validated column; if the log passed validation, the analysis or the model has a bug "
					+ "worth reporting.")
		return "Consistent: the analysis proves that no job can miss, and none did."
	if missed:
		return ("The analysis could not decide, but this run settles it: the trace is an allowed one, so the "
				+ "miss is a concrete counterexample. This task set is not schedulable by %s." % r.label)
	return ("The analysis could not decide, and this run shows no miss. That is evidence, not proof: "
			+ "another allowed trace (different sporadic gaps or execution times, a longer horizon) "
			+ "might still miss.")

# Helpers
static func verdict_color(v: int) -> Color:
	if v == Analysis.VERDICT_SCHEDULABLE:
		return UiTheme.SUCCESS
	if v == Analysis.VERDICT_NOT_SCHEDULABLE:
		return UiTheme.ERROR
	return UiTheme.WARNING

## Sort order for verdicts: schedulable, inconclusive, not schedulable.
static func _verdict_rank(v: int) -> int:
	if v == Analysis.VERDICT_SCHEDULABLE:
		return 0
	if v == Analysis.VERDICT_INCONCLUSIVE:
		return 1
	return 2

## The check that decided the verdict, for the verdict cell's tooltip.
static func _verdict_reason(a: Analysis.Result) -> String:
	var v := a.verdict()
	if v == Analysis.VERDICT_NOT_SCHEDULABLE:
		var f := a.failing_check()
		return "%s (%s): %s" % [f.name, f.kind_name(), f.detail]
	if v == Analysis.VERDICT_SCHEDULABLE:
		for chk: Analysis.Check in a.checks:
			if chk.verdict == Analysis.VERDICT_SCHEDULABLE:
				return "%s (%s): %s" % [chk.name, chk.kind_name(), chk.detail]
	var names := PackedStringArray()
	for chk: Analysis.Check in a.checks:
		names.append(chk.name)
	return "No test decides this case (checked: %s). See the Analysis tab." % ", ".join(names)

func _mode_text(r: RunService.RunResult) -> String:
	if r.mode == RunService.MODE_GLOBAL and r.policy == SimConst.POLICY_TUNED:
		return ("Global, tuned priority: smallest %s first (weights found by tools/train_tuned.gd; "
				+ "EDF's weights until it has been run)") % TunedWeights.describe(r.weights)
	if r.mode == RunService.MODE_GLOBAL:
		return "Global: one shared ready set; the %d most urgent jobs run on the %d cores" % [batch.cores, batch.cores]
	if r.mode == RunService.MODE_PARTITIONED:
		return "Partitioned: tasks are assigned to cores before the run (First-Fit Decreasing); each core schedules its own tasks"
	return "Single core"

func _task_name(t: TaskSpec) -> String:
	if t == null:
		return "unknown task"
	if t.name == "":
		return "task %d" % t.id
	return "task %d (%s)" % [t.id, t.name]

## "34/35 (0.971)", or "0.971" when the exact fraction was not kept.
static func _u_text(ts: TaskSet) -> String:
	var u := Analysis.utilization(ts)
	if u["exact"]:
		if int(u["den"]) == 1:
			return str(u["num"])
		return "%d/%d (%.3f)" % [u["num"], u["den"], u["value"]]
	return "%.3f" % u["value"]

static func _pct(x: float) -> String:
	return "%.1f%%" % (x * 100.0)

## BBCode color span.
static func _c(txt: String, color: Color) -> String:
	return "[color=#%s]%s[/color]" % [color.to_html(false), txt]

## Escapes "[" so task names and details (which contain lists like [1, 3])
## are never read as BBCode tags.
static func _esc(txt: String) -> String:
	return txt.replace("[", "[lb]")

# Handlers
func _on_row_selected() -> void:
	if _updating:
		return
	var item := comparison_tree.get_selected()
	if item == null:
		return
	var i := int(item.get_metadata(0))
	if i != selected_index:
		select_row(i)

func _on_column_title_clicked(column: int, mouse_button_index: int) -> void:
	if mouse_button_index != MOUSE_BUTTON_LEFT or column < 0 or column >= column_keys.size():
		return
	var key := column_keys[column]
	if key == _sort_key:
		_sort_desc = not _sort_desc
	else:
		_sort_key = key
		_sort_desc = false
	_rebuild_comparison()
