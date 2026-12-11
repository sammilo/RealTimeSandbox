class_name EventLogView
extends VBoxContainer
## Event-log tab of the results screen: the selected run's log records,
## filtered, one page (PAGE_SIZE records) at a time.
##
## Filtering builds `matches`, the record indices that pass every filter, in
## log order (so ticks never decrease). Only the current page is put into the
## Tree, so long logs stay fast. The Meaning column spells out each record's
## aux field:
##   RELEASE   aux = absolute deadline
##   DISPATCH  aux = ticks the job had executed before (0 = first start)
##   PREEMPT   aux = 0
##   COMPLETE  aux = finish - deadline (<= 0 on time)
##   MISS      aux = WCET budget not yet executed (C - executed)
##   ABORT     aux = ticks executed
##   IDLE_BEGIN, END  aux = 0
##
## Filters are kept when another scheduler of the same batch is selected, so
## the same events can be compared row by row; reset_filters() clears them.
## Double-clicking a row emits tick_activated (the results screen then shows
## that tick in the Gantt chart).

signal tick_activated(tick: int)
const PAGE_SIZE := 200

## Event types in the order of the filter check boxes.
const TYPES := [SimConst.EV_RELEASE, SimConst.EV_DISPATCH, SimConst.EV_PREEMPT, SimConst.EV_COMPLETE,
		SimConst.EV_MISS, SimConst.EV_ABORT, SimConst.EV_IDLE_BEGIN, SimConst.EV_END]

## Events that happen on a core. With a core filter, only these are shown
## (RELEASE, MISS and END are not tied to a core).
const CORE_EVENTS := [SimConst.EV_DISPATCH, SimConst.EV_PREEMPT, SimConst.EV_COMPLETE,
		SimConst.EV_ABORT, SimConst.EV_IDLE_BEGIN]

## Columns: [title, tooltip, min width].
const COLUMNS := [
	["#", "Record number in the log (0-based)", 80],
	["Tick", "When the event happened", 80],
	["Event", "Record type", 130],
	["Task", "Task id and name", 170],
	["Job", "Job number within its task (1-based)", 70],
	["Core", "Core the event happened on (0 for events not tied to a core)", 70],
	["Aux", "Raw aux field; its meaning depends on the event (see Meaning)", 80],
	["Meaning", "The record in words", 560],
]

var tree: Tree
var matches := PackedInt32Array() # record indices passing the filters, in log order
var page: int = 0
var type_enabled: Dictionary = {} # event type -> shown
var task_filter: int = 0 # 0 = all tasks
var job_filter: int = 0 # 0 = all jobs
var core_filter: int = -1 # -1 = all cores
var tick_from: int = -1 # -1 = no lower limit
var tick_to: int = -1 # -1 = no upper limit

var _ev: EventLog = null
var _ts: TaskSet = null
var _cores: int = 1
var _prev_core := PackedInt32Array() # per record: for a migrating DISPATCH the core the job left, else -1
var _type_boxes: Dictionary = {} # event type -> CheckBox
var _task_opt: OptionButton
var _core_label: Label
var _core_opt: OptionButton
var _job_edit: LineEdit
var _from_edit: LineEdit
var _to_edit: LineEdit
var _goto_edit: LineEdit
var _prev_btn: Button
var _next_btn: Button
var _page_label: Label
var _apply_pending := false
var _syncing := false

func _init() -> void:
	add_theme_constant_override("separation", 8)
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	for ty: int in TYPES:
		type_enabled[ty] = true

	# Row 1: event types.
	var types_row := HBoxContainer.new()
	types_row.add_theme_constant_override("separation", 14)
	add_child(types_row)
	types_row.add_child(_label("Events"))
	for ty: int in TYPES:
		var cb := CheckBox.new()
		cb.text = SimConst.event_name(ty)
		cb.button_pressed = true
		cb.toggled.connect(func(on: bool) -> void:
			if _syncing:
				return
			type_enabled[ty] = on
			_queue_apply())
		types_row.add_child(cb)
		_type_boxes[ty] = cb
	types_row.add_child(_button("All", "Show every event type", func() -> void: _set_all_types(true)))
	types_row.add_child(_button("None", "Hide every event type (then tick the ones you want)",
			func() -> void: _set_all_types(false)))

	# Row 2: task, job, core, tick range.
	var filt := HBoxContainer.new()
	filt.add_theme_constant_override("separation", 12)
	add_child(filt)
	filt.add_child(_label("Task"))
	_task_opt = OptionButton.new()
	_task_opt.custom_minimum_size.x = 220
	_task_opt.item_selected.connect(func(i: int) -> void:
		if _syncing:
			return
		task_filter = _task_opt.get_item_id(i)
		_queue_apply())
	filt.add_child(_task_opt)
	filt.add_child(_label("Job"))
	_job_edit = _number_edit("all", "Job number (1-based); blank = all jobs")
	filt.add_child(_job_edit)
	_core_label = _label("Core")
	filt.add_child(_core_label)
	_core_opt = OptionButton.new()
	_core_opt.tooltip_text = "Only events on this core (release, miss and end are hidden: they are not tied to a core)"
	_core_opt.item_selected.connect(func(i: int) -> void:
		if _syncing:
			return
		core_filter = _core_opt.get_item_id(i) - 1
		_queue_apply())
	filt.add_child(_core_opt)
	filt.add_child(_label("Ticks from"))
	_from_edit = _number_edit("0", "First tick to show; blank = from the start")
	filt.add_child(_from_edit)
	filt.add_child(_label("to"))
	_to_edit = _number_edit("end", "Last tick to show; blank = to the end")
	filt.add_child(_to_edit)
	filt.add_child(_button("Reset filters", "Show every record", func() -> void:
		reset_filters()
		apply_filters()))

	# Row 3: pages.
	var pager := HBoxContainer.new()
	pager.add_theme_constant_override("separation", 12)
	add_child(pager)
	_prev_btn = _button("Previous", "Previous page", func() -> void: set_page(page - 1))
	pager.add_child(_prev_btn)
	_next_btn = _button("Next", "Next page", func() -> void: set_page(page + 1))
	pager.add_child(_next_btn)
	_page_label = Label.new()
	pager.add_child(_page_label)
	pager.add_child(_label("Go to tick"))
	_goto_edit = _number_edit("tick", "Jump to the first shown record at or after this tick")
	_goto_edit.text_submitted.connect(func(_t: String) -> void: _on_goto())
	pager.add_child(_goto_edit)
	pager.add_child(_button("Go", "Jump to this tick", _on_goto))
	var hint := Label.new()
	hint.text = "Double-click a row to show it in the Gantt chart."
	hint.theme_type_variation = "HintLabel"
	pager.add_child(hint)

	tree = Tree.new()
	tree.hide_root = true
	tree.column_titles_visible = true
	tree.select_mode = Tree.SELECT_ROW
	tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tree.columns = COLUMNS.size()
	for i in COLUMNS.size():
		tree.set_column_title(i, COLUMNS[i][0])
		if tree.has_method("set_column_title_tooltip_text"):
			tree.call("set_column_title_tooltip_text", i, COLUMNS[i][1])
		tree.set_column_custom_minimum_width(i, COLUMNS[i][2])
		tree.set_column_expand(i, i == COLUMNS.size() - 1) # Meaning takes the spare width
		tree.set_column_clip_content(i, true)
	tree.item_activated.connect(_on_item_activated)
	add_child(tree)

	_rebuild_task_options()
	_rebuild_core_options()
	_fill_page()

# Public API (also used by tests)
## Shows one run's log with the current filters.
func show_run(ts: TaskSet, ev: EventLog, cores: int) -> void:
	var new_set := ts != _ts or cores != _cores
	_ts = ts
	_ev = ev
	_cores = maxi(cores, 1)
	if new_set:
		_rebuild_task_options()
		_rebuild_core_options()
	_find_migrations()
	apply_filters()

## Shows a message instead of records (a scheduler that could not run).
func clear_run(msg: String = "No run selected.") -> void:
	_ev = null
	matches = PackedInt32Array()
	page = 0
	_fill_page()
	_page_label.text = msg

## Every filter back to "show all" (controls included). Does not re-filter.
func reset_filters() -> void:
	for ty: int in TYPES:
		type_enabled[ty] = true
	task_filter = 0
	job_filter = 0
	core_filter = -1
	tick_from = -1
	tick_to = -1
	_sync_controls()

## Rebuilds `matches` from the filters and shows the first page.
func apply_filters() -> void:
	_apply_pending = false
	matches = PackedInt32Array()
	page = 0
	if _ev == null:
		_fill_page()
		return
	var d := _ev.data
	var w := EventLog.WIDTH
	for i in _ev.size():
		var b := i * w
		var tk := d[b + EventLog.F_TICK]
		if tick_to >= 0 and tk > tick_to:
			break # ticks never decrease along the log
		if tick_from >= 0 and tk < tick_from:
			continue
		var ty := d[b + EventLog.F_TYPE]
		if not type_enabled.get(ty, true):
			continue
		if task_filter > 0 and d[b + EventLog.F_TASK] != task_filter:
			continue
		if job_filter > 0 and d[b + EventLog.F_JOB] != job_filter:
			continue
		if core_filter >= 0 and (not CORE_EVENTS.has(ty) or d[b + EventLog.F_CORE] != core_filter):
			continue
		matches.append(i)
	_fill_page()

func page_count() -> int:
	return maxi(1, ceili(float(matches.size()) / PAGE_SIZE))

func set_page(p: int) -> void:
	page = clampi(p, 0, page_count() - 1)
	_fill_page()

## Record indices shown on the current page.
func page_rows() -> Array:
	var out: Array = []
	var root := tree.get_root()
	if root == null:
		return out
	for item: TreeItem in root.get_children():
		out.append(int(item.get_metadata(0)))
	return out

## Goes to the first matching record at or after `tick`, selects it and
## returns its record index (-1 if there is none).
func go_to_tick(tick: int) -> int:
	if _ev == null or matches.is_empty():
		return -1
	var lo := 0
	var hi := matches.size()
	while lo < hi: # first k with tick(matches[k]) >= tick
		var mid := (lo + hi) >> 1
		if _ev.at(matches[mid], EventLog.F_TICK) < tick:
			lo = mid + 1
		else:
			hi = mid
	if lo >= matches.size():
		return -1
	page = IntMath.div(lo, PAGE_SIZE)
	_fill_page()
	var item := tree.get_root().get_child(lo - page * PAGE_SIZE)
	tree.set_selected(item, 0)
	tree.scroll_to_item(item)
	return matches[lo]

## Record `rec` in words.
func meaning(rec: int) -> String:
	var ty := _ev.at(rec, EventLog.F_TYPE)
	var aux := _ev.at(rec, EventLog.F_AUX)
	if ty == SimConst.EV_RELEASE:
		return "released; absolute deadline %d" % aux
	if ty == SimConst.EV_DISPATCH:
		var s := "starts running" if aux == 0 else "resumes after %d tick(s) of work" % aux
		if _prev_core[rec] >= 0:
			s += "; migrated from core %d" % _prev_core[rec]
		return s
	if ty == SimConst.EV_PREEMPT:
		return "preempted: loses its core to a more urgent job"
	if ty == SimConst.EV_COMPLETE:
		if aux < 0:
			return "completes %d tick(s) before its deadline" % -aux
		if aux == 0:
			return "completes exactly at its deadline"
		return "completes %d tick(s) after its deadline (tardiness %d)" % [aux, aux]
	if ty == SimConst.EV_MISS:
		return "misses its deadline with %d tick(s) of its WCET not yet executed" % aux
	if ty == SimConst.EV_ABORT:
		return "aborted at its deadline after %d tick(s) of execution" % aux
	if ty == SimConst.EV_IDLE_BEGIN:
		return "core becomes idle"
	if ty == SimConst.EV_END:
		return "end of the run (horizon)"
	return ""

# Internals
func _queue_apply() -> void:
	if _apply_pending:
		return
	_apply_pending = true
	apply_filters.call_deferred()

## For each DISPATCH of a job that already ran, the core it last ran on if
## that differs (a migration), else -1. Same rule as Metrics.
func _find_migrations() -> void:
	_prev_core = PackedInt32Array()
	if _ev == null:
		return
	_prev_core.resize(_ev.size())
	_prev_core.fill(-1)
	var last := {} # job key -> core of its latest DISPATCH
	for i in _ev.size():
		if _ev.at(i, EventLog.F_TYPE) != SimConst.EV_DISPATCH:
			continue
		var key := GanttCanvas.job_key(_ev.at(i, EventLog.F_TASK), _ev.at(i, EventLog.F_JOB))
		var c := _ev.at(i, EventLog.F_CORE)
		var lc: int = last.get(key, -1)
		if _ev.at(i, EventLog.F_AUX) > 0 and lc >= 0 and lc != c:
			_prev_core[i] = lc
		last[key] = c

func _fill_page() -> void:
	tree.clear()
	var root := tree.create_item()
	var first := page * PAGE_SIZE
	var last := mini(first + PAGE_SIZE, matches.size())
	for k in range(first, last):
		var rec := matches[k]
		var item := tree.create_item(root)
		item.set_metadata(0, rec)
		var ty := _ev.at(rec, EventLog.F_TYPE)
		var task := _ev.at(rec, EventLog.F_TASK)
		var cells := [
			str(rec),
			str(_ev.at(rec, EventLog.F_TICK)),
			SimConst.event_name(ty),
			_task_text(task),
			str(_ev.at(rec, EventLog.F_JOB)) if task > 0 else "–",
			str(_ev.at(rec, EventLog.F_CORE)),
			str(_ev.at(rec, EventLog.F_AUX)),
			meaning(rec),
		]
		var col := _row_color(ty, _ev.at(rec, EventLog.F_AUX))
		for c in cells.size():
			item.set_text(c, cells[c])
			item.set_custom_color(c, col)
			item.set_text_alignment(c, HORIZONTAL_ALIGNMENT_LEFT if c >= 3 else HORIZONTAL_ALIGNMENT_RIGHT)
	var total := _ev.size() if _ev != null else 0
	if matches.is_empty():
		_page_label.text = "No matching records (%d in the log)" % total
	else:
		_page_label.text = "Page %d of %d   |   records %d to %d of %d matching (%d in the log)" \
				% [page + 1, page_count(), first + 1, last, matches.size(), total]
	_prev_btn.disabled = page <= 0
	_next_btn.disabled = page >= page_count() - 1

func _row_color(ty: int, aux: int) -> Color:
	if ty == SimConst.EV_MISS or ty == SimConst.EV_ABORT:
		return UiTheme.ERROR
	if ty == SimConst.EV_COMPLETE and aux > 0:
		return UiTheme.WARNING # completed late
	if ty == SimConst.EV_RELEASE:
		return UiTheme.ACCENT_LIGHT
	if ty == SimConst.EV_IDLE_BEGIN or ty == SimConst.EV_END:
		return UiTheme.TEXT_DIM
	return UiTheme.TEXT

func _task_text(task_id: int) -> String:
	if task_id <= 0:
		return "–"
	var t: TaskSpec = _ts.get_task(task_id) if _ts != null else null
	if t == null or t.name == "":
		return str(task_id)
	return "%d  %s" % [task_id, t.name]

func _rebuild_task_options() -> void:
	_syncing = true
	_task_opt.clear()
	_task_opt.add_item("All tasks", 0)
	if _ts != null:
		for t: TaskSpec in _ts.tasks:
			_task_opt.add_item(_task_text(t.id), t.id)
	var idx := _task_opt.get_item_index(task_filter)
	if idx < 0:
		task_filter = 0
		idx = 0
	_task_opt.select(idx)
	_syncing = false

## Item id = core + 1, so "All cores" can use id 0.
func _rebuild_core_options() -> void:
	_syncing = true
	_core_opt.clear()
	_core_opt.add_item("All cores", 0)
	for c in _cores:
		_core_opt.add_item("Core %d" % c, c + 1)
	if core_filter >= _cores:
		core_filter = -1
	_core_opt.select(_core_opt.get_item_index(core_filter + 1))
	_core_label.visible = _cores > 1
	_core_opt.visible = _cores > 1
	_syncing = false

func _sync_controls() -> void:
	_syncing = true
	for ty: int in TYPES:
		(_type_boxes[ty] as CheckBox).button_pressed = type_enabled[ty]
	var ti := _task_opt.get_item_index(task_filter)
	_task_opt.select(maxi(ti, 0))
	_core_opt.select(maxi(_core_opt.get_item_index(core_filter + 1), 0))
	_job_edit.text = "" if job_filter <= 0 else str(job_filter)
	_from_edit.text = "" if tick_from < 0 else str(tick_from)
	_to_edit.text = "" if tick_to < 0 else str(tick_to)
	_syncing = false

func _set_all_types(on: bool) -> void:
	for ty: int in TYPES:
		type_enabled[ty] = on
	_sync_controls()
	_queue_apply()

func _label(txt: String) -> Label:
	var l := Label.new()
	l.text = txt
	return l

func _button(txt: String, tip: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = txt
	b.tooltip_text = tip
	b.pressed.connect(action)
	return b

## A LineEdit that keeps digits only; editing it re-filters.
func _number_edit(placeholder: String, tip: String) -> LineEdit:
	var e := LineEdit.new()
	e.custom_minimum_size.x = 90
	e.placeholder_text = placeholder
	e.tooltip_text = tip
	e.text_changed.connect(_on_number_changed.bind(e))
	return e

func _on_number_changed(new_text: String, edit: LineEdit) -> void:
	var clean := ""
	for ch in new_text:
		if ch >= "0" and ch <= "9":
			clean += ch
	if clean != new_text:
		var caret := edit.caret_column
		edit.text = clean
		edit.caret_column = mini(caret, clean.length())
	if _syncing or edit == _goto_edit:
		return
	var v := clean.to_int() if clean != "" else -1
	if edit == _job_edit:
		job_filter = maxi(v, 0)
	elif edit == _from_edit:
		tick_from = v
	elif edit == _to_edit:
		tick_to = v
	_queue_apply()

func _on_goto() -> void:
	if _goto_edit.text != "":
		go_to_tick(_goto_edit.text.to_int())

func _on_item_activated() -> void:
	var item := tree.get_selected()
	if item == null or _ev == null:
		return
	tick_activated.emit(_ev.at(int(item.get_metadata(0)), EventLog.F_TICK))
