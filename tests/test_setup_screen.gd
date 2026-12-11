extends "res://tests/test_case.gd"
## Smoke tests for the setup screen: it builds, validates live, and runs.
## The screen is added to the running SceneTree so _ready() builds the UI.

const U := preload("res://tests/test_util.gd")
const SCENE := "res://ui/setup_screen.tscn"

func _open() -> SetupScreen:
	var s: SetupScreen = load(SCENE).instantiate()
	(Engine.get_main_loop() as SceneTree).root.add_child(s)
	return s

## queue_free (not free) so any validation already queued with call_deferred
## still finds the screen alive when it runs.
func _close(s: SetupScreen) -> void:
	s.queue_free()

func test_starts_empty() -> void:
	var s := _open()
	check_eq(s.row_views.size(), 0, "no rows")
	check(s.run_button.disabled, "Run disabled: no tasks")
	var v := s.validate_now()
	check(v.errors_for(TaskSetForm.SETTINGS_ROW, "tasks").size() > 0, "'no tasks' error")
	_close(s)

## A new row has C and T empty, and both are required.
func test_new_row_needs_c_and_t() -> void:
	var s := _open()
	s._on_add_row()
	check_eq(s.row_views.size(), 1, "one row")
	var v := s.validate_now()
	check(v.errors_for(0, "C").size() > 0, "error on C")
	check(v.errors_for(0, "T").size() > 0, "error on T")
	check(s.run_button.disabled, "Run disabled")
	_close(s)

func test_preset_enables_run() -> void:
	var s := _open()
	check(s.load_preset_path(U.G1_PATH).is_empty(), "G1 loads")
	s.validate_now()
	check_eq(s.row_views.size(), 2, "two rows")
	check(not s.run_button.disabled, "Run enabled")
	_close(s)

## Typing C = 9 into G1's first task makes C > D = 5: Run is disabled again.
func test_editing_revalidates() -> void:
	var s := _open()
	s.load_preset_path(U.G1_PATH)
	s.row_views[0].set_field_text("C", "9")
	var v := s.validate_now()
	check(not v.ok, "invalid")
	check(s.run_button.disabled, "Run disabled")
	check(v.errors_for(0, "C").size() > 0, "C outlined")
	check(v.errors_for(0, "D").size() > 0, "D outlined")
	s.row_views[0].set_field_text("C", "2")
	check(s.validate_now().ok, "valid again")
	_close(s)

## Letters are filtered out of number fields as they are typed.
func test_number_fields_keep_digits_only() -> void:
	var s := _open()
	s._on_add_row()
	s.row_views[0].set_field_text("C", "1a2")
	check_eq(s.form.rows[0].value("C"), "12", "digits kept")
	_close(s)

func test_scheduler_list_follows_cores() -> void:
	var s := _open()
	check_eq(s.selected_entries().size(), 4, "1 core: FIFO, RM, EDF, LLF")
	s.set_cores(2)
	check_eq(s.selected_entries().size(), 5, "2 cores, compare mode: 5 schedulers")
	s.set_cores(1)
	check_eq(s.selected_entries().size(), 4, "back to 1 core")
	_close(s)

func test_run_produces_batch() -> void:
	var s := _open()
	s.load_preset_path(U.G1_PATH)
	var batch := s.run_now()
	check(batch != null and batch.ok(), "batch produced")
	if batch != null:
		check_eq(batch.results.size(), 4, "four schedulers")
	_close(s)
