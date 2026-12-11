extends "res://tests/test_case.gd"
## Event log view (ui/event_log_view.gd): filters, paging, meanings, jump to Gantt.

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

## G1 on one core: results 0 FIFO, 1 RM, 2 EDF, 3 LLF.
func _g1_batch() -> RunService.RunBatch:
	return RunService.run(U.load_set(U.G1_PATH), RunService.available_runs(1, RunService.MODE_SINGLE))

func _view(batch: RunService.RunBatch, i: int) -> EventLogView:
	var v := EventLogView.new()
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	v.show_run(batch.task_set, batch.results[i].event_log, batch.cores)
	return v

func test_unfiltered_shows_every_record() -> void:
	var batch := _g1_batch()
	var v := _view(batch, 1)
	var n := batch.results[1].event_log.size()
	check_eq(v.matches.size(), n, "every record matches")
	check(n <= EventLogView.PAGE_SIZE, "G1 fits one page")
	check_eq(v.page_count(), 1, "one page")
	check_eq(v.page_rows(), range(n), "rows in log order")
	v.queue_free()

func test_type_filter() -> void:
	var batch := _g1_batch()
	var v := _view(batch, 1)
	for ty: int in EventLogView.TYPES:
		v.type_enabled[ty] = ty == SimConst.EV_MISS
	v.apply_filters()
	check_eq(v.matches.size(), batch.results[1].metrics.misses, "one row per miss")
	check(v.meaning(v.matches[0]).contains("misses its deadline"), "meaning of a MISS")
	v.queue_free()

func test_task_and_tick_filters() -> void:
	var batch := _g1_batch()
	var v := _view(batch, 2)
	var ev := batch.results[2].event_log
	v.task_filter = 2
	v.tick_from = 5
	v.tick_to = 20
	v.apply_filters()
	check(v.matches.size() > 0, "some records left")
	for rec: int in v.matches:
		check_eq(ev.at(rec, EventLog.F_TASK), 2, "record %d is task 2" % rec)
		var tk := ev.at(rec, EventLog.F_TICK)
		check(tk >= 5 and tk <= 20, "record %d inside the tick range" % rec)
	v.queue_free()

## A core filter keeps only events on that core; release, miss and end are hidden.
func test_core_filter() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	var batch := RunService.run(ts, RunService.available_runs(2, RunService.MODE_COMPARE))
	var v := _view(batch, 0)
	var ev := batch.results[0].event_log
	v.core_filter = 1
	v.apply_filters()
	check(v.matches.size() > 0, "core 1 has events")
	for rec: int in v.matches:
		check_eq(ev.at(rec, EventLog.F_CORE), 1, "record %d on core 1" % rec)
		check(EventLogView.CORE_EVENTS.has(ev.at(rec, EventLog.F_TYPE)), "record %d is tied to a core" % rec)
	v.queue_free()

## sporadic_demo (400 ticks) needs more than one page.
func test_paging_and_go_to_tick() -> void:
	var ts := U.load_set(U.SPORADIC_PATH)
	var entries: Array[Dictionary] = [RunService.available_runs(1, RunService.MODE_SINGLE)[2]] # EDF only
	var batch := RunService.run(ts, entries)
	var v := _view(batch, 0)
	var ev := batch.results[0].event_log
	check(v.page_count() >= 2, "several pages (%d records)" % ev.size())
	v.set_page(1)
	check_eq(v.page_rows()[0], v.matches[EventLogView.PAGE_SIZE], "page 2 starts at record 200")
	v.set_page(99)
	check_eq(v.page, v.page_count() - 1, "page clamped")
	var rec := v.go_to_tick(300)
	check(rec >= 0 and ev.at(rec, EventLog.F_TICK) >= 300, "found a record at or after 300")
	check(rec == 0 or ev.at(rec - 1, EventLog.F_TICK) < 300, "and it is the first one")
	check(v.page_rows().has(rec), "its page is shown")
	check_eq(v.go_to_tick(100000), -1, "nothing after the horizon")
	v.queue_free()

func test_meanings() -> void:
	var batch := _g1_batch()
	var v := _view(batch, 2)
	var ev := batch.results[2].event_log
	for i in ev.size():
		var ty := ev.at(i, EventLog.F_TYPE)
		var aux := ev.at(i, EventLog.F_AUX)
		if ty == SimConst.EV_RELEASE:
			check(v.meaning(i).contains("deadline %d" % aux), "release names its deadline")
		elif ty == SimConst.EV_DISPATCH and aux == 0:
			check_eq(v.meaning(i), "starts running", "first dispatch")
		elif ty == SimConst.EV_COMPLETE and aux <= 0:
			check(v.meaning(i).begins_with("completes"), "on-time completion")
	v.queue_free()

## Filters stay when another scheduler of the same batch is shown.
func test_filters_kept_between_rows() -> void:
	var batch := _g1_batch()
	var v := _view(batch, 1)
	v.task_filter = 1
	v.apply_filters()
	v.show_run(batch.task_set, batch.results[2].event_log, batch.cores)
	var ev := batch.results[2].event_log
	check(v.matches.size() > 0, "rows shown")
	for rec: int in v.matches:
		check_eq(ev.at(rec, EventLog.F_TASK), 1, "still task 1 only")
	v.reset_filters()
	v.apply_filters()
	check_eq(v.matches.size(), ev.size(), "reset shows everything")
	v.queue_free()

func test_double_click_emits_tick() -> void:
	var batch := _g1_batch()
	var v := _view(batch, 2)
	var got: Array = []
	v.tick_activated.connect(func(t: int) -> void: got.append(t))
	var rec := v.go_to_tick(10) # selects the row
	v._on_item_activated()
	check_eq(got, [batch.results[2].event_log.at(rec, EventLog.F_TICK)], "tick of the selected row")
	v.queue_free()
