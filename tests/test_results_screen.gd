extends "res://tests/test_case.gd"
## Smoke tests for the results screen and the setup -> results -> setup flow.

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

func _open() -> ResultsScreen:
	var s := ResultsScreen.new()
	(Engine.get_main_loop() as SceneTree).root.add_child(s)
	return s

## G1 on one core: FIFO, RM, EDF, LLF.
func _g1_batch() -> RunService.RunBatch:
	return RunService.run(U.load_set(U.G1_PATH), RunService.available_runs(1, RunService.MODE_SINGLE))

func test_single_core_rows() -> void:
	var s := _open()
	s.show_batch(_g1_batch())
	check_eq(s.row_order(), [0, 1, 2, 3], "four rows in run order")
	check_eq([s.cell_text(0, "scheduler"), s.cell_text(3, "scheduler")], ["FIFO", "LLF"], "labels")
	check_eq(s.cell_text(1, "misses"), "1", "RM misses once")
	check_eq(s.cell_text(1, "verdict"), "not schedulable", "RM verdict")
	check_eq(s.cell_text(2, "verdict"), "schedulable", "EDF verdict")
	for i in 4:
		check_eq(s.cell_text(i, "validated"), "passed", "row %d validated" % i)
	check(not s.column_keys.has("migrations"), "no migrations column on one core")
	check(not s.column_keys.has("overhead"), "no overhead column without a switch cost")
	check_eq(s.selected_index, 0, "first row selected")
	s.queue_free()

func test_selecting_row_updates_details() -> void:
	var s := _open()
	s.show_batch(_g1_batch())
	s.select_row(1)
	check(s.detail_title.text.contains("RM"), "title names RM")
	check(String(s.system_values.get("Misses", "")).begins_with("1"), "RM summary: 1 miss")
	check_eq(s.task_tree.get_root().get_child_count(), 2, "one row per task")
	check(s.analysis_text().contains("RM response-time analysis"), "RTA listed")
	check(s.analysis_text().contains("the first at tick"), "first miss reported")
	check(not s.core_tree.visible, "no per-core table on one core")
	s.select_row(2)
	check(String(s.system_values.get("Misses", "")).begins_with("0"), "EDF summary: 0 misses")
	check(s.analysis_text().contains("No deadline misses"), "EDF: no misses")
	s.queue_free()

## Clicking a title sorts ascending, clicking again reverses; ties keep run
## order, and the selected row stays selected.
func test_sort_by_misses() -> void:
	var s := _open()
	s.show_batch(_g1_batch())
	s.select_row(1)
	var col := s.column_keys.find("misses")
	s._on_column_title_clicked(col, MOUSE_BUTTON_LEFT)
	check_eq(s.row_order(), [0, 2, 3, 1], "ascending")
	s._on_column_title_clicked(col, MOUSE_BUTTON_LEFT)
	check_eq(s.row_order(), [1, 0, 2, 3], "descending")
	check_eq(s.selected_index, 1, "selection kept")
	var sel := s.comparison_tree.get_selected()
	check(sel != null and int(sel.get_metadata(0)) == 1, "tree selection follows the row")
	s.sort_by("")
	check_eq(s.row_order(), [0, 1, 2, 3], "back to run order")
	s.queue_free()

## Dhall, compare mode, H = 22: global EDF 1 miss, global RM 2, partitioned 0.
func test_multicore_columns() -> void:
	var s := _open()
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	s.show_batch(RunService.run(ts, RunService.available_runs(2, RunService.MODE_COMPARE)))
	check(s.column_keys.has("migrations"), "migrations column on 2 cores")
	# Rows: Global EDF, Global RM, Global LLF, Global Tuned, Partitioned EDF.
	check_eq([s.cell_text(0, "misses"), s.cell_text(1, "misses"), s.cell_text(4, "misses")], ["1", "2", "0"],
			"misses per scheduler")
	check(s.core_tree.visible, "per-core table shown")
	check_eq(s.core_tree.get_root().get_child_count(), 2, "one row per core")
	s.queue_free()

## No partition exists: that row says so, its details show the reason, and
## its analysis is still shown.
func test_partition_failure_row() -> void:
	var tasks := []
	for i in 3:
		tasks.append({"id": i + 1, "type": "periodic", "C": 3, "T": 5})
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"cores": 2}, "tasks": tasks})
	var s := _open()
	s.show_batch(RunService.run(res.task_set, RunService.available_runs(2, RunService.MODE_COMPARE)))
	check_eq(s.cell_text(4, "misses"), "could not run", "partitioned row")
	check_eq(s.cell_text(0, "validated"), "passed", "global rows still ran")
	s.select_row(4)
	check(s.detail_error.visible and s.detail_error.text.contains("not partitionable"), "reason shown")
	check(s.analysis_text().contains("First-Fit Decreasing partition"), "partition check listed")
	check(s.task_tree.get_root() == null, "no per-task rows")
	s.queue_free()

## The overhead column appears only when the switch cost is above 0.
func test_overhead_column() -> void:
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"ctx_switch_cost": 1},
			"tasks": [{"id": 1, "type": "periodic", "C": 2, "T": 5}, {"id": 2, "type": "periodic", "C": 4, "T": 7}]})
	var s := _open()
	s.show_batch(RunService.run(res.task_set, RunService.available_runs(1, RunService.MODE_SINGLE)))
	check(s.column_keys.has("overhead"), "overhead column shown")
	for i in 4:
		check(["yes", "no"].has(s.cell_text(i, "overhead")), "row %d: %s" % [i, s.cell_text(i, "overhead")])
	check(s.system_values.has("Effective U"), "effective U in the summary")
	s.queue_free()

## Main scene: load a preset, run, see results, go back with the task set kept.
func test_main_flow() -> void:
	var screen := MainScreen.new()
	(Engine.get_main_loop() as SceneTree).root.add_child(screen)
	check(screen.setup.load_preset_path(U.G1_PATH).is_empty(), "G1 loads")
	var batch := screen.setup.run_now()
	check(batch != null and batch.ok(), "batch produced")
	check(screen.results.visible and not screen.setup.visible, "results shown")
	check_eq(screen.results.row_order().size(), 4, "four rows")
	screen.results.back_requested.emit()
	check(screen.setup.visible and not screen.results.visible, "back on setup")
	check_eq(screen.setup.row_views.size(), 2, "task set kept")
	screen.queue_free()

## The Gantt chart and event log fill only when opened; double-clicking a log
## row opens the Gantt chart on that tick.
func test_gantt_and_log_tabs() -> void:
	var s := _open()
	s.show_batch(_g1_batch())
	s.select_row(1)
	check_eq(s.gantt.canvas.horizon, 0, "Gantt not filled before it is opened")
	s.open_tab(ResultsScreen.TAB_LOG)
	check_eq(s.log_view.matches.size(), s.batch.results[1].event_log.size(), "log filled for RM")
	s.log_view.tick_activated.emit(7)
	check_eq(s.tabs.current_tab, ResultsScreen.TAB_GANTT, "Gantt tab opened")
	check_eq(s.gantt.canvas.horizon, 35, "Gantt filled")
	check_eq(s.gantt.canvas.marked_tick, 7, "tick 7 marked")
	s.select_row(2) # while the Gantt tab is open: it follows the selection
	var total := 0
	for lane: GanttCanvas.Lane in s.gantt.canvas.task_lanes:
		total += lane.bar_ticks()
	check_eq(total, s.batch.results[2].metrics.busy_ticks, "Gantt shows EDF now")
	s.queue_free()
