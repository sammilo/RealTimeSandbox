extends SceneTree
## Headless test runner.
##
##   godot --headless --path <project> --script res://tests/run_tests.gd
##
## Runs every test_* method of every suite listed below, in alphabetical order
## within each suite, each on a fresh suite instance. Exit code 0 = all
## passed, 1 = at least one failure (skips do not fail the run).

const SUITES := [
	"res://tests/test_int_math.gd",
	"res://tests/test_rand_stream.gd",
	"res://tests/test_task_set_io.gd",
	"res://tests/test_trace_generator.gd",
	"res://tests/test_schedulers.gd",
	"res://tests/test_engine_golden.gd",
	"res://tests/test_engine_properties.gd",
	"res://tests/test_metrics.gd",
	"res://tests/test_baselines.gd",
	"res://tests/test_event_log.gd",
	"res://tests/test_partitioned.gd",
	"res://tests/test_global_engine.gd",
	"res://tests/test_multicore_checks.gd",
	"res://tests/test_analysis.gd",
	"res://tests/test_run_service.gd",
	"res://tests/test_task_set_form.gd",
	"res://tests/test_setup_screen.gd",
	"res://tests/test_results_screen.gd",
	"res://tests/test_gantt_view.gd",
	"res://tests/test_event_log_view.gd",
	"res://tests/test_tuned_scheduler.gd",
	"res://tests/test_task_set_generator.gd",
	"res://tests/test_weight_tuner.gd",
]

func _initialize() -> void:
	var info := Engine.get_version_info()
	print("Scheduler Sandbox tests | spec %s | Godot %s | %s" % [SimConst.SPEC_VERSION, info["string"], OS.get_name()])
	var start_ms := Time.get_ticks_msec()   # wall clock for the summary only; never used by the core
	var passed := 0
	var failed := 0
	var skipped := 0

	for path: String in SUITES:
		var script: GDScript = load(path)
		if script == null:
			printerr("FAIL  could not load %s" % path)
			failed += 1
			continue
		var names: Array[String] = []
		for m: Dictionary in script.get_script_method_list():
			var method_name: String = m["name"]
			if method_name.begins_with("test_") and not names.has(method_name):
				names.append(method_name)
		names.sort()

		print("\n%s" % path.get_file())
		for method_name in names:
			var suite: Object = script.new()
			suite.call(method_name)
			var failures: PackedStringArray = suite.get("failures")
			var skips: PackedStringArray = suite.get("skips")
			if not failures.is_empty():
				failed += 1
				printerr("  FAIL  %s" % method_name)
				for f in failures:
					printerr("        - %s" % f)
			elif not skips.is_empty():
				skipped += 1
				print("  SKIP  %s  (%s)" % [method_name, "; ".join(skips)])
			else:
				passed += 1
				print("  ok    %s" % method_name)

	print("\n%d passed, %d failed, %d skipped  (%.1f s)"
			% [passed, failed, skipped, (Time.get_ticks_msec() - start_ms) / 1000.0])
	quit(1 if failed > 0 else 0)
