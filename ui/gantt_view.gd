class_name GanttView
extends VBoxContainer
## Gantt tab of the results screen: toolbar and legend, the GanttCanvas with
## its scroll bars, and a line describing what is under the pointer.
##
## The zoom and scroll position are kept when another scheduler of the same
## batch is selected, so the same time window can be compared row by row.
## reset_view() (called for a new batch) makes the next run fit the window.

const HELP := ("Hover a bar for details.   Ctrl + wheel: zoom at the pointer.   Wheel: scroll.   "
		+ "Shift + wheel: scroll time.   Drag: pan.   J i,k = job k of task i.")

var canvas: GanttCanvas
var _lane_opt: OptionButton
var _goto_edit: LineEdit
var _hbar: HScrollBar
var _vbar: VScrollBar
var _info: Label
var _reset_pending := true
var _syncing := false

## A row of marker samples drawn with GanttCanvas.draw_marker().
class Legend extends Control:
	func _init() -> void:
		custom_minimum_size = Vector2(560, GanttCanvas.LANE_H)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var font := get_theme_default_font()
		var fs := UiTheme.FONT_SIZE_SMALL
		var x := 8.0
		var kinds := [GanttCanvas.MK_RELEASE, GanttCanvas.MK_DEADLINE, GanttCanvas.MK_MISS,
				GanttCanvas.MK_ABORT, GanttCanvas.MK_MIGRATION]
		for kind: int in kinds:
			GanttCanvas.draw_marker(self, kind, x, 0.0)
			var label: String = GanttCanvas.MARKER_NAMES[kind]
			draw_string(font, Vector2(x + 10, GanttCanvas.LANE_H * 0.5 + 5), label,
					HORIZONTAL_ALIGNMENT_LEFT, -1, fs, UiTheme.TEXT_DIM)
			x += 30.0 + font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x

## Built in _init() like the screens (see SetupScreen).
func _init() -> void:
	add_theme_constant_override("separation", 8)
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 12)
	add_child(bar)
	bar.add_child(_label("Lanes"))
	_lane_opt = OptionButton.new()
	_lane_opt.add_item("One per task", GanttCanvas.LANES_BY_TASK)
	_lane_opt.add_item("One per core", GanttCanvas.LANES_BY_CORE)
	_lane_opt.tooltip_text = "Per task: releases, deadlines and misses of each task. Per core: what each core ran."
	_lane_opt.item_selected.connect(func(i: int) -> void: canvas.set_lane_mode(_lane_opt.get_item_id(i)))
	bar.add_child(_lane_opt)
	bar.add_child(_button("Zoom in", "Show fewer ticks", func() -> void: canvas.zoom_by(1.5)))
	bar.add_child(_button("Zoom out", "Show more ticks", func() -> void: canvas.zoom_by(1.0 / 1.5)))
	bar.add_child(_button("Fit", "Show the whole horizon", func() -> void: canvas.fit()))
	bar.add_child(_label("Go to tick"))
	_goto_edit = LineEdit.new()
	_goto_edit.custom_minimum_size.x = 110
	_goto_edit.placeholder_text = "tick"
	_goto_edit.text_changed.connect(_on_goto_text_changed)
	_goto_edit.text_submitted.connect(func(_t: String) -> void: _on_goto())
	bar.add_child(_goto_edit)
	bar.add_child(_button("Go", "Center the chart on this tick", _on_goto))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(spacer)
	bar.add_child(Legend.new())

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 0)
	add_child(body)
	canvas = GanttCanvas.new()
	canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas.custom_minimum_size.y = 200
	canvas.view_changed.connect(_sync_scroll_bars)
	canvas.hover_changed.connect(_on_hover_changed)
	body.add_child(canvas)
	_vbar = VScrollBar.new()
	_vbar.value_changed.connect(func(v: float) -> void:
		if not _syncing:
			canvas.set_scroll_y(v))
	body.add_child(_vbar)

	# The horizontal bar starts under the plot, not under the lane names.
	var hrow := HBoxContainer.new()
	hrow.add_theme_constant_override("separation", 0)
	add_child(hrow)
	var pad := Control.new()
	pad.custom_minimum_size.x = GanttCanvas.LABEL_W
	hrow.add_child(pad)
	_hbar = HScrollBar.new()
	_hbar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hbar.step = 0.0
	_hbar.value_changed.connect(func(v: float) -> void:
		if not _syncing:
			canvas.set_view_start(v))
	hrow.add_child(_hbar)

	_info = Label.new()
	_info.theme_type_variation = "HintLabel"
	_info.clip_text = true
	_info.text = HELP
	add_child(_info)

## Makes the next show_run() fit the whole horizon and pick the default lanes.
func reset_view() -> void:
	_reset_pending = true

## Shows one scheduler's run. A run that could not start shows its error.
func show_run(ts: TaskSet, r: RunService.RunResult, horizon: int, cores: int) -> void:
	if _reset_pending:
		# Per core is the natural view of a multi-core schedule; per task otherwise.
		var mode := GanttCanvas.LANES_BY_CORE if cores > 1 else GanttCanvas.LANES_BY_TASK
		canvas.lane_mode = mode
		_lane_opt.select(_lane_opt.get_item_index(mode))
	if r == null or not r.ok or r.event_log == null:
		var why := r.error if r != null else "no run"
		canvas.set_message(ts, "This scheduler could not run: %s" % why, horizon, cores)
	else:
		canvas.set_run(ts, r.event_log, horizon, cores, not _reset_pending)
	_reset_pending = false
	_info.text = HELP

func clear_run() -> void:
	canvas.clear_run()
	_reset_pending = true

## Centers the chart on `tick` and highlights it.
func show_tick(tick: int) -> void:
	_goto_edit.text = str(tick)
	canvas.center_on(tick)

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

func _sync_scroll_bars() -> void:
	_syncing = true
	_hbar.max_value = maxf(float(canvas.horizon), 1.0)
	_hbar.page = minf(canvas.visible_ticks(), _hbar.max_value)
	_hbar.value = canvas.view_start
	var content := canvas.content_height()
	var view := canvas.view_height()
	_vbar.visible = content > view
	_vbar.max_value = maxf(content, 1.0)
	_vbar.page = minf(view, _vbar.max_value)
	_vbar.value = canvas.scroll_y
	_syncing = false

func _on_hover_changed(txt: String) -> void:
	_info.text = txt if txt != "" else HELP

func _on_goto_text_changed(new_text: String) -> void:
	var clean := ""
	for ch in new_text:
		if ch >= "0" and ch <= "9":
			clean += ch
	if clean != new_text:
		var caret := _goto_edit.caret_column
		_goto_edit.text = clean
		_goto_edit.caret_column = mini(caret, clean.length())

func _on_goto() -> void:
	if _goto_edit.text.is_empty() or canvas.horizon <= 0:
		return
	canvas.center_on(clampi(_goto_edit.text.to_int(), 0, canvas.horizon - 1))
