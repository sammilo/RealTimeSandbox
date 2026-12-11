class_name GanttCanvas
extends Control
## Gantt chart of one run, drawn from its event log: EventLog.segments() for
## the bars, the log records for the markers. Like Metrics, it only reads the
## log, so drawing can never change a result.
##
## Two lane layouts:
##   LANES_BY_TASK  one lane per task. Bars are that task's jobs, labelled
##                  "J<job>" (plus "c<core>" on multi-core runs). Markers:
##                  release, deadline, miss, abort, migration.
##   LANES_BY_CORE  one lane per core. Bars are the jobs that core ran,
##                  labelled "J<task>,<job>" and colored by task. Markers:
##                  migration. Empty space is idle time.
##
## Only the visible window is drawn. Each lane keeps its bars sorted by start
## and knows its longest bar, so a binary search finds the first bar that can
## reach the window; a redraw costs what is on screen, not the whole horizon.
## When zoomed far out, bars thinner than a pixel are merged into the previous
## one, and release/deadline markers are hidden (misses always stay visible).
##
## Mouse: Ctrl + wheel zooms at the pointer; wheel scrolls the lanes when they
## do not fit, otherwise time; Shift + wheel scrolls time; drag pans.
## GanttView adds the toolbar, legend and scroll bars around this canvas.

signal view_changed # zoom, scroll or size changed (GanttView syncs its scroll bars)
signal hover_changed(text: String) # description of what is under the pointer

const LANES_BY_TASK := 0
const LANES_BY_CORE := 1
const LABEL_W := 170 # lane-name column on the left
const AXIS_H := 30 # tick ruler on top
const LANE_H := 36
const BAR_TOP := 9 # bar position inside a lane; markers use the gaps above and below
const BAR_H := 18
const BAR_FONT := 13
const MAX_PPT := 64.0 # most pixels per tick when zoomed in
const DENSE_PPT := 2.5 # below this, release and deadline markers are hidden
const GRID_MIN_PX := 70.0 # smallest gap between labelled grid lines

## Marker kinds (index into Lane.mk_*).
const MK_RELEASE := 0
const MK_DEADLINE := 1
const MK_MISS := 2
const MK_ABORT := 3
const MK_MIGRATION := 4
const MK_COUNT := 5
const MARKER_NAMES := ["release", "deadline", "miss", "abort", "migration"]

## Task colors (dark text on top stays readable). Red is left out: it means a miss.
const PALETTE := [Color("#7FB3FF"), Color("#F4B860"), Color("#B79CFF"), Color("#6FD6C8"),
		Color("#C8D86A"), Color("#E8A0D8"), Color("#A9C1D9"), Color("#E0C3A0"),
		Color("#8FE3A6"), Color("#D9D27A")]
const STRIPE := Color(0.14, 0.137, 0.31, 0.55) # every other lane, a shade of UiTheme.PANEL
const GRID := Color(0.44, 0.537, 0.576, 0.25) # UiTheme.ACCENT, faint

## One lane: its bars (sorted by start) and its markers (sorted by tick).
class Lane extends RefCounted:
	var title: String = ""
	var task_id: int = 0 # task lanes
	var core: int = -1 # core lanes; -1 for task lanes
	var starts := PackedInt32Array()
	var ends := PackedInt32Array()
	var tasks := PackedInt32Array()
	var jobs := PackedInt32Array()
	var cores := PackedInt32Array()
	var max_len: int = 0 # longest bar: bounds the search for bars reaching the window
	# Markers per kind, sorted by tick (filled by finish()).
	var mk_ticks: Array[PackedInt32Array] = []
	var mk_tasks: Array[PackedInt32Array] = []
	var mk_jobs: Array[PackedInt32Array] = []
	# While loading, markers go into plain Arrays: a packed array stored
	# inside an Array is safest to replace, not to append to in place.
	var _mk_build: Array = [] # per kind: [ticks, tasks, jobs]

	func _init() -> void:
		for k in GanttCanvas.MK_COUNT:
			mk_ticks.append(PackedInt32Array())
			mk_tasks.append(PackedInt32Array())
			mk_jobs.append(PackedInt32Array())
			_mk_build.append([[], [], []])

	func add_bar(s: int, e: int, task: int, job: int, c: int) -> void:
		starts.append(s)
		ends.append(e)
		tasks.append(task)
		jobs.append(job)
		cores.append(c)
		max_len = maxi(max_len, e - s)

	func add_marker(kind: int, tick: int, task: int, job: int) -> void:
		var b: Array = _mk_build[kind]
		b[0].append(tick)
		b[1].append(task)
		b[2].append(job)

	## Busy ticks in this lane (tests compare it with Metrics).
	func bar_ticks() -> int:
		var total := 0
		for i in starts.size():
			total += ends[i] - starts[i]
		return total

	## Packs the markers and sorts bars and markers. Bars come out of
	## segments() in closing order, which is start order on one core but not
	## across cores; markers are almost always in order. Sorting only happens
	## when needed.
	func finish() -> void:
		for k in GanttCanvas.MK_COUNT:
			var b: Array = _mk_build[k]
			mk_ticks[k] = PackedInt32Array(b[0])
			mk_tasks[k] = PackedInt32Array(b[1])
			mk_jobs[k] = PackedInt32Array(b[2])
			_mk_build[k] = [[], [], []]
		if not _is_sorted(starts):
			var order := _order(starts)
			starts = _pick(starts, order)
			ends = _pick(ends, order)
			tasks = _pick(tasks, order)
			jobs = _pick(jobs, order)
			cores = _pick(cores, order)
		for k in GanttCanvas.MK_COUNT:
			if not _is_sorted(mk_ticks[k]):
				var mo := _order(mk_ticks[k])
				mk_ticks[k] = _pick(mk_ticks[k], mo)
				mk_tasks[k] = _pick(mk_tasks[k], mo)
				mk_jobs[k] = _pick(mk_jobs[k], mo)

	static func _is_sorted(a: PackedInt32Array) -> bool:
		for i in range(1, a.size()):
			if a[i] < a[i - 1]:
				return false
		return true

	## Indices of `a` in ascending order (ties keep their order).
	static func _order(a: PackedInt32Array) -> Array:
		var order: Array = range(a.size())
		order.sort_custom(func(x: int, y: int) -> bool: return a[x] < a[y] or (a[x] == a[y] and x < y))
		return order

	static func _pick(a: PackedInt32Array, order: Array) -> PackedInt32Array:
		var out := PackedInt32Array()
		out.resize(order.size())
		for i in order.size():
			out[i] = a[order[i]]
		return out

var horizon: int = 0
var cores: int = 1
var lane_mode: int = LANES_BY_TASK
var ppt: float = 4.0 # pixels per tick
var view_start: float = 0.0 # tick at the left edge of the plot
var scroll_y: float = 0.0 # pixels the lanes are scrolled up
var marked_tick: int = -1 # highlighted tick (set by center_on), -1 = none
var task_lanes: Array[Lane] = []
var core_lanes: Array[Lane] = []
var miss_ticks := PackedInt32Array() # every MISS, for the ruler in core mode

var _jobs: Dictionary = {} # (task << 32 | job) -> [release, deadline, finish or -1, miss tick or -1]
var _task_names: Dictionary = {} # task id -> name
var _color_of: Dictionary = {} # task id -> palette index
var _message := "No run selected."
var _fit_pending := true
var _pending_center := -1
var _hover_lane := -1
var _hover_seg := -1
var _hover_tick := -1
var _dragging := false
var _drag_from := Vector2.ZERO
var _drag_view := Vector2.ZERO # view_start, scroll_y when the drag began

func _init() -> void:
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE

# Data
## Loads a run. keep_view = true keeps the zoom and scroll position (used when
## switching between schedulers of the same batch, which share the horizon).
func set_run(ts: TaskSet, ev: EventLog, p_horizon: int, p_cores: int, keep_view: bool = false) -> void:
	var same_horizon := p_horizon == horizon
	_reset_data(ts, p_horizon, p_cores)
	_message = ""
	if ev == null:
		_message = "No event log for this run."
	else:
		_load_bars(ev)
		_load_markers(ev)
		for lane: Lane in task_lanes:
			lane.finish()
		for lane: Lane in core_lanes:
			lane.finish()
	if not keep_view or not same_horizon:
		_fit_pending = true
		marked_tick = -1
	_apply_pending()
	_clamp()
	_clear_hover()
	queue_redraw()
	view_changed.emit()

## Shows a message instead of a chart (for example, a scheduler that could not run).
func set_message(ts: TaskSet, msg: String, p_horizon: int, p_cores: int) -> void:
	_reset_data(ts, p_horizon, p_cores)
	_message = msg
	_clear_hover()
	queue_redraw()
	view_changed.emit()

func clear_run() -> void:
	horizon = 0
	task_lanes.clear()
	core_lanes.clear()
	_jobs.clear()
	miss_ticks = PackedInt32Array()
	_message = "No run selected."
	_fit_pending = true
	marked_tick = -1
	_clear_hover()
	queue_redraw()
	view_changed.emit()

## The lanes of the current layout.
func lanes() -> Array[Lane]:
	return core_lanes if lane_mode == LANES_BY_CORE else task_lanes

func set_lane_mode(mode: int) -> void:
	lane_mode = mode
	_clamp()
	_clear_hover()
	queue_redraw()
	view_changed.emit()

func _reset_data(ts: TaskSet, p_horizon: int, p_cores: int) -> void:
	horizon = p_horizon
	cores = maxi(p_cores, 1)
	task_lanes.clear()
	core_lanes.clear()
	_jobs.clear()
	_task_names.clear()
	_color_of.clear()
	miss_ticks = PackedInt32Array()
	if ts != null:
		for i in ts.tasks.size():
			var t := ts.tasks[i]
			var lane := Lane.new()
			lane.task_id = t.id
			lane.title = "%d  %s" % [t.id, t.name] if t.name != "" else "task %d" % t.id
			task_lanes.append(lane)
			_task_names[t.id] = t.name
			_color_of[t.id] = i
	for c in cores:
		var cl := Lane.new()
		cl.core = c
		cl.title = "Core %d" % c
		core_lanes.append(cl)

func _task_lane(task_id: int) -> Lane:
	for lane: Lane in task_lanes:
		if lane.task_id == task_id:
			return lane
	return null

func _core_lane(c: int) -> Lane:
	return core_lanes[c] if c >= 0 and c < core_lanes.size() else null

func _load_bars(ev: EventLog) -> void:
	var by_task := {} # task id -> Lane (lookup only)
	for lane: Lane in task_lanes:
		by_task[lane.task_id] = lane
	for seg: PackedInt32Array in ev.segments():
		var task := seg[EventLog.SEG_TASK]
		if task == 0:
			continue # idle: drawn as empty space
		var s := seg[EventLog.SEG_START]
		var e := seg[EventLog.SEG_END]
		var job := seg[EventLog.SEG_JOB]
		var c := seg[EventLog.SEG_CORE]
		var tl: Lane = by_task.get(task, null)
		if tl != null:
			tl.add_bar(s, e, task, job, c)
		var cl := _core_lane(c)
		if cl != null:
			cl.add_bar(s, e, task, job, c)

func _load_markers(ev: EventLog) -> void:
	var by_task := {}
	for lane: Lane in task_lanes:
		by_task[lane.task_id] = lane
	var last_core := {} # job key -> core of its latest DISPATCH
	for i in ev.size():
		var ty := ev.at(i, EventLog.F_TYPE)
		var t := ev.at(i, EventLog.F_TICK)
		var task := ev.at(i, EventLog.F_TASK)
		var job := ev.at(i, EventLog.F_JOB)
		var aux := ev.at(i, EventLog.F_AUX)
		var key := job_key(task, job)
		var tl: Lane = by_task.get(task, null)
		if ty == SimConst.EV_RELEASE:
			_jobs[key] = [t, aux, -1, -1] # RELEASE aux = absolute deadline
			if tl != null:
				tl.add_marker(MK_RELEASE, t, task, job)
				tl.add_marker(MK_DEADLINE, aux, task, job)
		elif ty == SimConst.EV_COMPLETE:
			if _jobs.has(key):
				_jobs[key][2] = t
		elif ty == SimConst.EV_MISS:
			miss_ticks.append(t)
			if _jobs.has(key):
				_jobs[key][3] = t
			if tl != null:
				tl.add_marker(MK_MISS, t, task, job)
		elif ty == SimConst.EV_ABORT:
			if tl != null:
				tl.add_marker(MK_ABORT, t, task, job)
		elif ty == SimConst.EV_DISPATCH:
			# Migration: the job already ran (aux = ticks executed > 0), last on another core.
			var c := ev.at(i, EventLog.F_CORE)
			var prev: int = last_core.get(key, -1)
			if aux > 0 and prev >= 0 and prev != c:
				if tl != null:
					tl.add_marker(MK_MIGRATION, t, task, job)
				var cl := _core_lane(c)
				if cl != null:
					cl.add_marker(MK_MIGRATION, t, task, job)
			last_core[key] = c

static func job_key(task: int, job: int) -> int:
	return (task << 32) | job

# View: zoom and scroll
func plot_width() -> float:
	return maxf(size.x - LABEL_W, 1.0)

func view_height() -> float:
	return maxf(size.y - AXIS_H, 1.0)

func content_height() -> float:
	return float(lanes().size() * LANE_H)

func visible_ticks() -> float:
	return plot_width() / ppt

## Pixels per tick that show the whole horizon (also the most zoomed-out view).
func fit_ppt() -> float:
	return plot_width() / float(maxi(horizon, 1))

func max_ppt() -> float:
	return maxf(MAX_PPT, fit_ppt())

func x_of(tick: float) -> float:
	return LABEL_W + (tick - view_start) * ppt

func tick_at(x: float) -> float:
	return view_start + (x - LABEL_W) / ppt

func lane_y(li: int) -> float:
	return AXIS_H + li * LANE_H - scroll_y

## Lane index under y, or -1.
func lane_at(y: float) -> int:
	if y < AXIS_H:
		return -1
	var li := floori((y - AXIS_H + scroll_y) / LANE_H)
	return li if li >= 0 and li < lanes().size() else -1

func fit() -> void:
	_fit_pending = false
	ppt = fit_ppt()
	view_start = 0.0
	_clamp()
	queue_redraw()
	view_changed.emit()

## Zooms by `factor` keeping the tick under anchor_x in place (-1 = plot center).
func zoom_by(factor: float, anchor_x: float = -1.0) -> void:
	if anchor_x < LABEL_W:
		anchor_x = LABEL_W + plot_width() * 0.5
	var anchor_tick := tick_at(anchor_x)
	ppt = clampf(ppt * factor, fit_ppt(), max_ppt())
	view_start = anchor_tick - (anchor_x - LABEL_W) / ppt
	_clamp()
	queue_redraw()
	view_changed.emit()

func set_view_start(tick: float) -> void:
	view_start = tick
	_clamp()
	queue_redraw()
	view_changed.emit()

func set_scroll_y(y: float) -> void:
	scroll_y = y
	_clamp()
	queue_redraw()
	view_changed.emit()

## Marks `tick` and scrolls so it is in the middle, zooming in so single ticks
## can be told apart. Waits for a size if the canvas has not been laid out yet.
func center_on(tick: int) -> void:
	marked_tick = tick
	if size.x <= LABEL_W + 1.0:
		_pending_center = tick
		queue_redraw()
		return
	_pending_center = -1
	_fit_pending = false
	ppt = clampf(maxf(ppt, plot_width() / 80.0), fit_ppt(), max_ppt())
	view_start = tick + 0.5 - visible_ticks() * 0.5
	_clamp()
	queue_redraw()
	view_changed.emit()

func _clamp() -> void:
	ppt = clampf(ppt, fit_ppt(), max_ppt())
	view_start = clampf(view_start, 0.0, maxf(0.0, float(horizon) - visible_ticks()))
	scroll_y = clampf(scroll_y, 0.0, maxf(0.0, content_height() - view_height()))

func _apply_pending() -> void:
	if size.x <= LABEL_W + 1.0:
		return
	if _fit_pending:
		fit()
	if _pending_center >= 0:
		center_on(_pending_center)

func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_apply_pending()
		_clamp()
		queue_redraw()
		view_changed.emit()
	elif what == NOTIFICATION_MOUSE_EXIT:
		_clear_hover()

## Bars of `lane` that can intersect [t0, t1): Vector2i(first, end) indices.
func visible_range(lane: Lane, t0: float, t1: float) -> Vector2i:
	var first := lane.starts.bsearch(floori(t0) - lane.max_len, true)
	var last := lane.starts.bsearch(ceili(t1), true)
	return Vector2i(first, maxi(first, last))

## Index of the bar in `lane` running during `tick`, or -1.
func segment_at(lane: Lane, tick: int) -> int:
	var i := lane.starts.bsearch(tick - lane.max_len, true)
	var found := -1
	while i < lane.starts.size() and lane.starts[i] <= tick:
		if lane.ends[i] > tick:
			found = i
		i += 1
	return found

## Distance between labelled grid lines: 1, 2, 5, 10, 20, 50, ... ticks.
func grid_step() -> int:
	var base := 1
	while base < 1_000_000_000:
		for m: int in [1, 2, 5]:
			if base * m * ppt >= GRID_MIN_PX:
				return base * m
		base *= 10
	return base

# Hover description
## What is in lane `li` at `tick`, as one line of text ("" if nothing).
func describe(li: int, tick: int) -> String:
	var ls := lanes()
	if li < 0 or li >= ls.size() or tick < 0 or tick >= horizon:
		return ""
	var lane := ls[li]
	var parts := PackedStringArray()
	parts.append("Tick %d" % tick)
	var seg := segment_at(lane, tick)
	if seg >= 0:
		var task := lane.tasks[seg]
		var job := lane.jobs[seg]
		var bar := "%s, job %d ran %d to %d" % [_task_text(task), job, lane.starts[seg], lane.ends[seg]]
		if cores > 1:
			bar += " on core %d" % lane.cores[seg]
		parts.append(bar)
		var info: Array = _jobs.get(job_key(task, job), [])
		if not info.is_empty():
			var js := "released %d, deadline %d" % [info[0], info[1]]
			if int(info[2]) >= 0:
				js += ", finished %d (response %d)" % [info[2], int(info[2]) - int(info[0])]
			else:
				js += ", not finished"
			if int(info[3]) >= 0:
				js += ", MISSED at %d" % info[3]
			parts.append(js)
	elif lane.core >= 0:
		parts.append("core %d idle" % lane.core)
	else:
		parts.append("%s not running" % _task_text(lane.task_id))
	for kind in MK_COUNT:
		var ticks: PackedInt32Array = lane.mk_ticks[kind]
		var i := ticks.bsearch(tick, true)
		while i < ticks.size() and ticks[i] == tick:
			var who := "job %d" % lane.mk_jobs[kind][i]
			if lane.core >= 0:
				who = "%s, %s" % [_task_text(lane.mk_tasks[kind][i]), who]
			parts.append("%s of %s" % [MARKER_NAMES[kind], who])
			i += 1
	return "   |   ".join(parts)

func _task_text(task_id: int) -> String:
	var n: String = _task_names.get(task_id, "")
	return "task %d" % task_id if n == "" else "task %d (%s)" % [task_id, n]

func task_color(task_id: int) -> Color:
	return PALETTE[int(_color_of.get(task_id, task_id)) % PALETTE.size()]

func _update_hover(pos: Vector2) -> void:
	var li := lane_at(pos.y)
	var tk := -1
	var seg := -1
	if li >= 0 and pos.x >= LABEL_W:
		tk = floori(tick_at(pos.x))
		seg = segment_at(lanes()[li], tk)
	if li == _hover_lane and seg == _hover_seg and tk == _hover_tick:
		return
	_hover_lane = li
	_hover_seg = seg
	_hover_tick = tk
	hover_changed.emit(describe(li, tk))
	queue_redraw()

func _clear_hover() -> void:
	if _hover_lane == -1 and _hover_tick == -1:
		return
	_hover_lane = -1
	_hover_seg = -1
	_hover_tick = -1
	hover_changed.emit("")
	queue_redraw()

# Input
func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if not mb.pressed:
			if mb.button_index == MOUSE_BUTTON_LEFT:
				_dragging = false
			return
		var lanes_overflow := content_height() > view_height()
		var bi := mb.button_index
		if bi == MOUSE_BUTTON_WHEEL_UP or bi == MOUSE_BUTTON_WHEEL_DOWN:
			var up := bi == MOUSE_BUTTON_WHEEL_UP
			if mb.ctrl_pressed:
				zoom_by(1.25 if up else 0.8, mb.position.x)
			elif mb.shift_pressed or not lanes_overflow:
				set_view_start(view_start + visible_ticks() * (-0.1 if up else 0.1))
			else:
				set_scroll_y(scroll_y + (-LANE_H if up else LANE_H))
			accept_event()
		elif bi == MOUSE_BUTTON_WHEEL_LEFT or bi == MOUSE_BUTTON_WHEEL_RIGHT:
			var left := bi == MOUSE_BUTTON_WHEEL_LEFT
			set_view_start(view_start + visible_ticks() * (-0.1 if left else 0.1))
			accept_event()
		elif bi == MOUSE_BUTTON_LEFT:
			_dragging = true
			_drag_from = mb.position
			_drag_view = Vector2(view_start, scroll_y)
			accept_event()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _dragging:
			var d := mm.position - _drag_from
			view_start = _drag_view.x - d.x / ppt
			scroll_y = _drag_view.y - d.y
			_clamp()
			queue_redraw()
			view_changed.emit()
		_update_hover(mm.position)

# Drawing
func _draw() -> void:
	var w := size.x
	var h := size.y
	draw_rect(Rect2(Vector2.ZERO, size), UiTheme.BG)
	var font := get_theme_default_font()
	var fs := UiTheme.FONT_SIZE_SMALL
	if horizon <= 0 or _message != "":
		var msg := _message if _message != "" else "No run selected."
		draw_string(font, Vector2(24, AXIS_H + 30), msg, HORIZONTAL_ALIGNMENT_LEFT, -1, UiTheme.FONT_SIZE, UiTheme.TEXT_DIM)
		return
	var ls := lanes()
	var t0 := view_start
	var t1 := view_start + visible_ticks()
	var step := grid_step()

	# Lane stripes, then the area after the horizon.
	for li in ls.size():
		var y := lane_y(li)
		if li % 2 == 1 and y + LANE_H >= AXIS_H and y <= h:
			draw_rect(Rect2(LABEL_W, y, w - LABEL_W, LANE_H), STRIPE)
	var xh := maxf(x_of(horizon), LABEL_W)
	if xh < w:
		draw_rect(Rect2(xh, AXIS_H, w - xh, h - AXIS_H), UiTheme.PANEL)

	# Grid lines.
	var g := ceili(t0 / step) * step
	while g <= t1:
		var gx := x_of(g)
		draw_line(Vector2(gx, AXIS_H), Vector2(gx, h), GRID, 1.0)
		g += step

	# Bars and markers, lane by lane.
	for li in ls.size():
		var y := lane_y(li)
		if y + LANE_H < AXIS_H or y > h:
			continue
		_draw_bars(ls[li], li, y, t0, t1, font)
		_draw_markers(ls[li], y, t0, t1)

	# Highlighted tick (from the event log) and the pointer.
	if marked_tick >= 0:
		var mx0 := x_of(marked_tick)
		draw_rect(Rect2(mx0, AXIS_H, maxf(ppt, 2.0), h - AXIS_H), Color(UiTheme.ACCENT_LIGHT, 0.18))
		draw_line(Vector2(mx0, AXIS_H), Vector2(mx0, h), UiTheme.ACCENT_LIGHT, 2.0)
	if _hover_tick >= 0:
		var hx := x_of(_hover_tick)
		draw_line(Vector2(hx, AXIS_H), Vector2(hx, h), Color(UiTheme.TEXT, 0.35), 1.0)

	# Ruler (drawn after the lanes, so lanes scrolled up slide under it).
	draw_rect(Rect2(0, 0, w, AXIS_H), UiTheme.PANEL)
	g = ceili(t0 / step) * step
	while g <= t1:
		var lx := x_of(g)
		if lx >= LABEL_W:
			draw_line(Vector2(lx, AXIS_H - 6), Vector2(lx, AXIS_H), UiTheme.ACCENT_LIGHT, 1.0)
			draw_string(font, Vector2(lx + 3, AXIS_H - 9), str(g), HORIZONTAL_ALIGNMENT_LEFT, -1, fs, UiTheme.TEXT_DIM)
		g += step
	if lane_mode == LANES_BY_CORE:
		# Misses belong to tasks, not cores: show them on the ruler.
		var i := miss_ticks.bsearch(floori(t0), true)
		var last_px := -1
		while i < miss_ticks.size() and miss_ticks[i] <= t1:
			var mx := x_of(miss_ticks[i])
			if mx >= LABEL_W and int(mx) != last_px:
				draw_colored_polygon(PackedVector2Array([Vector2(mx, AXIS_H), Vector2(mx - 5, AXIS_H - 9),
						Vector2(mx + 5, AXIS_H - 9)]), UiTheme.ERROR)
				last_px = int(mx)
			i += 1
	draw_line(Vector2(0, AXIS_H), Vector2(w, AXIS_H), UiTheme.ACCENT, 1.0)

	# Lane names (drawn last, over any bar that started left of the window).
	draw_rect(Rect2(0, AXIS_H, LABEL_W, h - AXIS_H), UiTheme.PANEL)
	draw_string(font, Vector2(10, AXIS_H - 9), "tick", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, UiTheme.TEXT_DIM)
	for li in ls.size():
		var y := lane_y(li)
		if y + LANE_H < AXIS_H or y > h:
			continue
		var lane := ls[li]
		var tx := 10.0
		if lane.core < 0:
			draw_rect(Rect2(10, y + LANE_H * 0.5 - 6, 12, 12), task_color(lane.task_id))
			tx = 30.0
		var title := _fit_text(font, lane.title, LABEL_W - tx - 8, fs)
		var col := UiTheme.TEXT if li == _hover_lane else UiTheme.ACCENT_LIGHT
		draw_string(font, Vector2(tx, y + LANE_H * 0.5 + 5), title, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)
	draw_line(Vector2(LABEL_W, AXIS_H), Vector2(LABEL_W, h), UiTheme.ACCENT, 1.0)

func _draw_bars(lane: Lane, li: int, y: float, t0: float, t1: float, font: Font) -> void:
	var r := visible_range(lane, t0, t1)
	var w := size.x
	var by := y + BAR_TOP
	var last_x1 := -INF
	for i in range(r.x, r.y):
		if lane.ends[i] <= t0:
			continue
		var x0 := maxf(x_of(lane.starts[i]), LABEL_W)
		var x1 := minf(x_of(lane.ends[i]), w)
		if x1 - x0 < 1.0:
			x1 = x0 + 1.0
		if x1 <= last_x1:
			continue # hidden under the previous bar at this zoom
		x0 = maxf(x0, last_x1)
		last_x1 = x1
		var rect := Rect2(x0, by, x1 - x0, BAR_H)
		draw_rect(rect, task_color(lane.tasks[i]))
		if rect.size.x >= 3.0:
			draw_line(Vector2(x0, by), Vector2(x0, by + BAR_H), UiTheme.BG, 1.0) # edge between jobs
		if rect.size.x >= 20.0:
			var label := _bar_label(lane, i)
			var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, BAR_FONT).x
			if tw + 6.0 <= rect.size.x:
				draw_string(font, Vector2(x0 + 3, by + BAR_H - 4), label, HORIZONTAL_ALIGNMENT_LEFT, -1, BAR_FONT, UiTheme.BG)
		if li == _hover_lane and i == _hover_seg:
			draw_rect(rect.grow(1.0), UiTheme.TEXT, false, 2.0)

func _draw_markers(lane: Lane, y: float, t0: float, t1: float) -> void:
	var dense := ppt < DENSE_PPT
	for kind in MK_COUNT:
		if dense and (kind == MK_RELEASE or kind == MK_DEADLINE):
			continue
		var ticks: PackedInt32Array = lane.mk_ticks[kind]
		var i := ticks.bsearch(floori(t0), true)
		var last_px := -1
		while i < ticks.size() and ticks[i] <= t1:
			var x := x_of(ticks[i])
			if x >= LABEL_W and int(x) != last_px:
				draw_marker(self, kind, x, y)
				last_px = int(x)
			i += 1

func _bar_label(lane: Lane, i: int) -> String:
	if lane.core >= 0:
		return "J%d,%d" % [lane.tasks[i], lane.jobs[i]]
	if cores > 1:
		return "J%d c%d" % [lane.jobs[i], lane.cores[i]]
	return "J%d" % lane.jobs[i]

## Draws one marker for a lane whose top edge is at y. Static so the legend
## in GanttView draws exactly the same shapes.
static func draw_marker(ci: CanvasItem, kind: int, x: float, y: float) -> void:
	var top := y + 1.0
	var bar_top := y + BAR_TOP
	var bar_bot := y + BAR_TOP + BAR_H
	var bot := y + LANE_H - 1.0
	if kind == MK_RELEASE: # up arrowhead under the bar
		ci.draw_colored_polygon(PackedVector2Array([Vector2(x, bar_bot + 1), Vector2(x - 4, bot),
				Vector2(x + 4, bot)]), UiTheme.ACCENT_LIGHT)
	elif kind == MK_DEADLINE: # down arrowhead over the bar
		ci.draw_colored_polygon(PackedVector2Array([Vector2(x, bar_top - 1), Vector2(x - 4, top),
				Vector2(x + 4, top)]), UiTheme.TEXT)
	elif kind == MK_MISS: # red line through the lane, bigger arrowhead
		ci.draw_line(Vector2(x, top), Vector2(x, bot), UiTheme.ERROR, 2.0)
		ci.draw_colored_polygon(PackedVector2Array([Vector2(x, bar_top + 3), Vector2(x - 6, top),
				Vector2(x + 6, top)]), UiTheme.ERROR)
	elif kind == MK_ABORT: # cross on the bar
		var cy := y + BAR_TOP + BAR_H * 0.5
		ci.draw_line(Vector2(x - 5, cy - 5), Vector2(x + 5, cy + 5), UiTheme.ERROR, 2.5)
		ci.draw_line(Vector2(x - 5, cy + 5), Vector2(x + 5, cy - 5), UiTheme.ERROR, 2.5)
	elif kind == MK_MIGRATION: # diamond under the bar
		var my := bar_bot + 4.5
		ci.draw_colored_polygon(PackedVector2Array([Vector2(x, my - 4), Vector2(x + 4, my),
				Vector2(x, my + 4), Vector2(x - 4, my)]), UiTheme.WARNING)

## Shortens `txt` with an ellipsis until it fits in max_w pixels.
static func _fit_text(font: Font, txt: String, max_w: float, fs: int) -> String:
	if font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x <= max_w:
		return txt
	var s := txt
	while s.length() > 1 and font.get_string_size(s + "…", HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > max_w:
		s = s.left(-1)
	return s + "…"
