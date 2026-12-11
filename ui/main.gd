class_name MainScreen
extends Control
## Top-level scene: switches between the setup screen and the results screen.
##
## Both screens are built once and kept. While results are shown, the setup
## screen is only hidden, so "Back to setup" returns to the same task set,
## settings and scheduler choices.
##
## Set as the project's Main Scene: res://ui/main.tscn.

var setup: SetupScreen
var results: ResultsScreen

## Built in _init() like the screens themselves (see SetupScreen).
func _init() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	setup = SetupScreen.new()
	add_child(setup)
	results = ResultsScreen.new()
	results.visible = false
	add_child(results)
	setup.batch_ready.connect(_on_batch_ready)
	results.back_requested.connect(show_setup)

func show_setup() -> void:
	results.visible = false
	setup.visible = true

func show_results() -> void:
	setup.visible = false
	results.visible = true

## A batch whose trace could not be generated stays on the setup screen,
## which already shows the error in its status line.
func _on_batch_ready(batch: RunService.RunBatch) -> void:
	if not batch.ok():
		return
	results.show_batch(batch)
	show_results()
