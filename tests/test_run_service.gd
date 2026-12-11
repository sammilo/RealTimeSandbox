extends "res://tests/test_case.gd"
## Run service: scheduler lists, shared trace, metrics, validation, analysis.

const U := preload("res://tests/test_util.gd")
const DHALL_PATH := "res://data/tasksets/dhall_2core.json"

func _labels(entries: Array[Dictionary]) -> Array:
	var out: Array = []
	for e: Dictionary in entries:
		out.append(e["label"])
	return out

func test_available_runs() -> void:
	check_eq(_labels(RunService.available_runs(1, RunService.MODE_COMPARE)), ["FIFO", "RM", "EDF", "LLF"], "1 core")
	check_eq(_labels(RunService.available_runs(2, RunService.MODE_GLOBAL)),
			["Global EDF", "Global RM", "Global LLF", "Global Tuned"], "global")
	check_eq(_labels(RunService.available_runs(4, RunService.MODE_PARTITIONED)), ["Partitioned EDF"], "partitioned")
	check_eq(_labels(RunService.available_runs(3, RunService.MODE_COMPARE)),
			["Global EDF", "Global RM", "Global LLF", "Global Tuned", "Partitioned EDF"], "compare")
	var tuned: Dictionary = RunService.available_runs(2, RunService.MODE_GLOBAL)[3]
	check(TunedWeights.is_valid(tuned["weights"]), "tuned entry carries valid weights")

## G1 on one core: four rows on one trace, each identical to a direct run,
## each validated, each with its analysis.
func test_single_core_batch() -> void:
	var ts := U.load_set(U.G1_PATH)
	var batch := RunService.run(ts, RunService.available_runs(1, RunService.MODE_SINGLE))
	check(batch.ok(), batch.error)
	check_eq(batch.results.size(), 4, "four schedulers")
	check_eq(batch.task_set_hash, ts.hash_hex(), "task-set hash in the header")
	check_eq(batch.master_seed, ts.master_seed, "seed in the header")
	check_eq(batch.horizon, 35, "horizon")
	for r: RunService.RunResult in batch.results:
		check(r.ok, "%s ran: %s" % [r.label, r.error])
		check_eq(r.validation, RunService.VALIDATION_PASSED, "%s validated: %s" % [r.label, str(r.validation_errors)])
		var direct := U.run(ts, r.policy)
		check_eq(r.event_log.hash_hex(), direct.event_log.hash_hex(), "%s same log as a direct run" % r.label)
		check_eq(r.metrics.busy_ticks, 34, "%s metrics attached" % r.label)
	var verdicts := {}
	for r: RunService.RunResult in batch.results:
		verdicts[r.label] = r.analysis.verdict()
	check_eq(verdicts["EDF"], Analysis.VERDICT_SCHEDULABLE, "EDF verdict")
	check_eq(verdicts["RM"], Analysis.VERDICT_NOT_SCHEDULABLE, "RM verdict")

## Dhall, compare mode, H = 22: global EDF 1 miss, global RM 2, partitioned 0.
## Global LLF and Tuned (whatever weights are saved) must run and validate.
func test_compare_mode_dhall() -> void:
	var ts := U.with_overrides(U.load_set(DHALL_PATH), {"horizon": 22})
	var batch := RunService.run(ts, RunService.available_runs(2, RunService.MODE_COMPARE))
	var misses := {}
	for r: RunService.RunResult in batch.results:
		check(r.ok, "%s ran: %s" % [r.label, r.error])
		check_eq(r.validation, RunService.VALIDATION_PASSED, "%s validated: %s" % [r.label, str(r.validation_errors)])
		misses[r.label] = r.metrics.misses if r.ok else -1
	check_eq([misses["Global EDF"], misses["Global RM"], misses["Partitioned EDF"]], [1, 2, 0], "misses per scheduler")

## When no partition exists, that row carries the reason; the others still run.
func test_partition_failure_row() -> void:
	var tasks := []
	for i in 3:
		tasks.append({"id": i + 1, "type": "periodic", "C": 3, "T": 5})
	var res := TaskSetIO.parse_dict({"version": 1, "seed": 0, "config": {"cores": 2}, "tasks": tasks})
	var batch := RunService.run(res.task_set, RunService.available_runs(2, RunService.MODE_COMPARE))
	check_eq(batch.results.size(), 5, "five rows")
	for i in 4:
		check(batch.results[i].ok, "%s ran" % batch.results[i].label)
	var part: RunService.RunResult = batch.results[4]
	check(not part.ok, "partitioned row did not run")
	check(part.error.begins_with("not partitionable"), "reason: %s" % part.error)
	check(part.analysis != null, "analysis still attached")

## Above the interactive horizon the UI must ask, and validation is skipped.
func test_long_horizon_skips_validation() -> void:
	var ts := U.with_overrides(U.load_set(U.G1_PATH), {"horizon": RunService.INTERACTIVE_HORIZON + 5})
	check(RunService.needs_confirmation(ts), "needs confirmation")
	var entries: Array[Dictionary] = [RunService.available_runs(1, RunService.MODE_SINGLE)[2]] # EDF only, to keep it quick
	var batch := RunService.run(ts, entries)
	check_eq(batch.results[0].validation, RunService.VALIDATION_SKIPPED, "validation skipped")
	check(batch.results[0].ok, "run still completed")
	check(not RunService.needs_confirmation(U.load_set(U.G1_PATH)), "G1 needs no confirmation")

## Filtering entries (the UI's checkboxes) runs only the chosen schedulers.
func test_filtered_entries() -> void:
	var all := RunService.available_runs(1, RunService.MODE_SINGLE)
	var chosen: Array[Dictionary] = [all[1], all[3]] # RM and LLF
	var batch := RunService.run(U.load_set(U.G1_PATH), chosen)
	check_eq([batch.results[0].label, batch.results[1].label], ["RM", "LLF"], "only the chosen rows")
