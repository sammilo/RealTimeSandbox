extends "res://tests/test_case.gd"
## Gantt chart (ui/gantt_canvas.gd, ui/gantt_view.gd): bars and markers come
## from the log and agree with Metrics; zoom, culling, hover and view keeping.

const U := preload("res://tests/test_util.gd")
const MIGRATION_PATH := "res://data/tasksets/migration_2core.json"
const PLOT_W := 1000.0

## G1 on one core: results 0 FIFO, 1 RM, 2 EDF, 3 LLF.
func _g1_batch() -> RunService.RunBatch:
	return RunService.run(U.load_set(U.G1_PATH), RunService.available_runs(1, RunService.MODE_SINGLE))

## A canvas in the tree with a 1000-pixel plot, showing batch.results[i].
func _canvas(batch: RunService.RunBatch, i: int, mode: int = GanttCanvas.LANES_BY_TASK) -> GanttCanvas:
	var c := GanttCanvas.new()
	(Engine.get_main_loop() as SceneTree).root.add_child(c)
	c.size = Vector2(GanttCanvas.LABEL_W + PLOT_W, 400)
	c.lane_mode = mode
	c.set_run(batch.task_set, batch.results[i].event_log, batch.horizon, batch.cores)
	return c

func _marker_count(lanes: Array[GanttCanvas.Lane], kind: int) -> int:
	var n := 0
	for lane: GanttCanvas.Lane in lanes:
		n += lane.mk_ticks[kind].size()
	return n

## Every scheduler: bar ticks = busy ticks in both layouts; one release marker
## per released job, one miss marker per miss.
func test_bars_and_markers_match_metrics() -> void:
	var batch := _g1_batch()
	for i in batch.results.size():
		var r := batch.results[i]
		var c := _canvas(batch, i)
		var total := 0
		for lane: GanttCanvas.Lane in c.task_lanes:
			total += lane.bar_ticks()
		check_eq(total, r.metrics.busy_ticks, "%s: task lanes = busy ticks" % r.label)
		check_eq(c.core_lanes.size(), 1, "%s: one core lane" % r.label)
		check_eq(c.core_lanes[0].bar_ticks(), r.metrics.busy_ticks, "%s: core lane = busy ticks" % r.label)
		check_eq(_marker_count(c.task_lanes, GanttCanvas.MK_RELEASE), r.metrics.released, "%s: releases" % r.label)
		check_eq(_marker_count(c.task_lanes, GanttCanvas.MK_MISS), r.metrics.misses, "%s: misses" % r.label)
		c.queue_free()

## RM on G1 misses once; hovering the miss tick in that task's lane says so.
func test_rm_miss_marker_and_hover() -> void:
	var batch := _g1_batch()
	var c := _canvas(batch, 1)
	var ev := batch.results[1].event_log
	var miss_tick := -1
	var miss_task := -1
	for i in ev.size():
		if ev.at(i, EventLog.F_TYPE) == SimConst.EV_MISS:
			miss_tick = ev.at(i, EventLog.F_TICK)
			miss_task = ev.at(i, EventLog.F_TASK)
			break
	check(miss_tick >= 0, "RM log has a miss")
	var li := -1
	for k in c.task_lanes.size():
		if c.task_lanes[k].task_id == miss_task:
			li = k
	check_eq(c.task_lanes[li].mk_ticks[GanttCanvas.MK_MISS], PackedInt32Array([miss_tick]), "marker at the miss tick")
	var txt := c.describe(li, miss_tick)
	check(txt.contains("miss of job"), "hover names the miss: %s" % txt)
	check(c.describe(0, 0).contains("ran 0 to"), "hover on the first bar: %s" % c.describe(0, 0))
	check_eq(c.describe(0, batch.horizon), "", "nothing after the horizon")
	c.queue_free()

func test_zoom_keeps_anchor_and_limits() -> void:
	var c := _canvas(_g1_batch(), 2)
	var fit := c.fit_ppt()
	check(absf(c.ppt - fit) < 1e-6, "starts fitted")
	var ax := GanttCanvas.LABEL_W + 500.0
	var before := c.tick_at(ax)
	c.zoom_by(2.0, ax)
	check(absf(c.ppt - 2.0 * fit) < 1e-6, "zoomed in 2x")
	check(absf(c.tick_at(ax) - before) < 1e-6, "tick under the pointer stays put")
	c.zoom_by(0.01)
	check(absf(c.ppt - fit) < 1e-6, "cannot zoom out past the whole horizon")
	check_eq(c.view_start, 0.0, "fitted view starts at 0")
	c.zoom_by(1000.0)
	check(absf(c.ppt - c.max_ppt()) < 1e-6, "zoom-in limit")
	c.queue_free()

## Zoomed in, only the bars near the window are visited.
func test_visible_window_culling() -> void:
	var c := _canvas(_g1_batch(), 2)
	c.zoom_by(1000.0) # 64 px per tick: about 16 of 35 ticks visible
	c.set_view_start(0.0)
	var lane := c.task_lanes[0]
	var r := c.visible_range(lane, c.view_start, c.view_start + c.visible_ticks())
	check_eq(r.x, 0, "window at 0 starts with the first bar")
	check(r.y < lane.starts.size(), "later bars skipped (%d of %d)" % [r.y - r.x, lane.starts.size()])
	c.set_view_start(1000.0) # clamped to the end
	r = c.visible_range(lane, c.view_start, c.view_start + c.visible_ticks())
	check(r.x > 0, "earlier bars skipped")
	check_eq(r.y, lane.starts.size(), "last bar included")
	c.queue_free()

## Multi-core: per-core lanes add up to busy time, migration markers match Metrics.
func test_core_lanes_and_migrations() -> void:
	var ts := U.load_set(MIGRATION_PATH)
	var batch := RunService.run(ts, RunService.available_runs(2, RunService.MODE_COMPARE))
	for i in batch.results.size():
		var r := batch.results[i]
		if not r.ok:
			continue
		var c := _canvas(batch, i, GanttCanvas.LANES_BY_CORE)
		check_eq(c.lanes().size(), 2, "%s: two core lanes" % r.label)
		var total := 0
		for lane: GanttCanvas.Lane in c.core_lanes:
			total += lane.bar_ticks()
		check_eq(total, r.metrics.busy_ticks, "%s: core lanes = busy ticks" % r.label)
		check_eq(_marker_count(c.task_lanes, GanttCanvas.MK_MIGRATION), r.metrics.migrations,
				"%s: migration markers (task lanes)" % r.label)
		check_eq(_marker_count(c.core_lanes, GanttCanvas.MK_MIGRATION), r.metrics.migrations,
				"%s: migration markers (core lanes)" % r.label)
		c.queue_free()

func test_center_on_marks_tick() -> void:
	var c := _canvas(_g1_batch(), 2)
	c.center_on(20)
	check_eq(c.marked_tick, 20, "tick marked")
	check(c.view_start <= 20.0 and 21.0 <= c.view_start + c.visible_ticks(), "tick visible")
	c.queue_free()

## Switching rows keeps the zoom; a new batch (reset_view) fits again.
## A run that could not start shows a message and no bars.
func test_view_kept_between_rows() -> void:
	var batch := _g1_batch()
	var v := GanttView.new()
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	v.canvas.size = Vector2(GanttCanvas.LABEL_W + PLOT_W, 400)
	v.show_run(batch.task_set, batch.results[1], batch.horizon, batch.cores)
	v.canvas.zoom_by(2.0)
	var zoomed := v.canvas.ppt
	v.show_run(batch.task_set, batch.results[2], batch.horizon, batch.cores)
	check(absf(v.canvas.ppt - zoomed) < 1e-6, "zoom kept for another row")
	v.reset_view()
	v.show_run(batch.task_set, batch.results[2], batch.horizon, batch.cores)
	check(absf(v.canvas.ppt - v.canvas.fit_ppt()) < 1e-6, "fitted after reset")
	var failed := RunService.RunResult.new()
	failed.error = "not partitionable: test"
	v.show_run(batch.task_set, failed, batch.horizon, batch.cores)
	check_eq(v.canvas.task_lanes[0].starts.size(), 0, "no bars for a run that could not start")
	v.queue_free()
