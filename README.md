# Real-Time Sandbox

A deterministic, discrete-time simulator for real-time CPU scheduling, built in Godot 4.7. You can build a task set, run several scheduling algorithms on exactly the same workload, see where and why deadlines are missed, and compare the result with a schedulability analysis.

📄 **Related Research Paper:** [Final_Report.pdf](https://github.com/user-attachments/files/36203213/Final_Report.pdf)

<img width="1865" height="1046" alt="image" src="https://github.com/user-attachments/assets/4b83aacd-90ad-4efb-a094-82a612a93264" />

## Features

- **Single-core scheduling:** FIFO (non-preemptive), Rate Monotonic (RM), Earliest Deadline First (EDF) and Least Laxity First (LLF).
- **Multi-core scheduling (up to 16 cores):** Global EDF, Global RM, Global LLF, Global Tuned, and Partitioned EDF (First-Fit Decreasing).
- **Tuned scheduler:** a priority rule that weights four job features (deadline, laxity, period and remaining work). Hill climbing learns the weights on generated task sets, and the result is tested on held-out sets.
- **Paired comparison:** every scheduler replays the same pre-generated trace of releases and execution times, so any difference comes from the policy alone.
- **Determinism:**
  - Integer ticks and seeded random streams.
  - A canonical event log with a SHA-256 hash.
  - The same inputs produce the same log, whether run in the app at any speed or headless.
- **Independent validators:** each run is rebuilt from the trace and the log and checked against 11 invariants.
- **Schedulability analysis:** each run is shown next to the tests that apply to it. Each verdict is labelled *exact*, *sufficient* or *necessary*.
  - Utilization bound and EDF density test.
  - Liu–Layland bound and RM response-time analysis.
  - The Goossens–Funk–Baruah bound (global EDF) and the Andersson–Baruah–Jonsson bound (global RM).
  - First-Fit Decreasing partitioning (partitioned EDF).
- **Metrics:** misses, miss ratio, tardiness, response time, laxity, context switches, preemptions, migrations and utilization. Context-switch cost is also accounted after the run.
- **Interface:** setup screen, results comparison table, Gantt chart and event log view.
- **Headless tools:** a weight tuner, an experiment runner (UUniFast task sets, schedulability, switch cost, sporadic arrivals) and a plotting script.

## Requirements

| **Godot** | **4.7.2-stable**. Developed and tested with the Steam release on Windows. |
| **Python** *(plots only)* | Python 3 with matplotlib (`pip install matplotlib`) |

## ⚠️ Important considerations

- **Use Godot 4.7.2-stable only.**
  - The traces come from Godot's built-in random-number generator, which isn't guaranteed to stay the same across engine versions.
  - On another version, the same task set and seed can give a different trace, log hash and results.
  - The pinned baseline tests (`tests/baselines/baselines.json`) will then fail.
  - Opening the project in a newer editor may also convert it to that version's format.
- **Results are reproducible only on the same build.** Each tool records its parameters and the Godot version with its results, so check `results/experiment_info.json` before comparing runs.
- **This is a teaching and research tool.** It is not a certified analysis tool, please don't use it to validate safety-critical systems.
- **What the model assumes:**
  - Identical cores and independent jobs: no shared resources, locks or precedence.
  - No overruns: a job never runs longer than its WCET.
  - Free migrations.
  - Context-switch cost κ is accounted after the run rather than simulated.
- **Reading the verdicts:**
  - A *sufficient* test that fails is **inconclusive**; it does not mean the task set is unschedulable.
  - For global scheduling, the synchronous release used in the experiments is not always the worst case. Read a "no misses" result there as an upper estimate.
- **Tuned scheduler:** the shipped weights `(1, 0, 0, −1)` rank jobs exactly like LLF. That is what the search found, not a bug; see the paper. If `data/tuned_weights.json` is missing or invalid, the scheduler falls back to EDF weights.

## Getting started

1. Clone the repository, open the project folder in **Godot 4.7.2**, and Press **F5** (Run Project).
2. On the setup screen, load a preset from `data/tasksets/` or build your own task set. Then choose single-core, global or partitioned mode and set the number of cores, the horizon and the seed.
3. Run the comparison. The results screen shows each scheduler's metrics and analysis verdict, and you can open the Gantt chart and event log for any run.

### Included task sets

| File | What it shows |
|---|---|
| `g1_ll_counterexample.json` | RM misses a deadline at U = 34/35 < 1, while EDF meets every deadline. |
| `dhall_2core.json` | Dhall's effect: global EDF and RM miss at U ≈ 1.31 on 2 cores; LLF and partitioned EDF don't. |
| `harmonic_full.json` | Harmonic periods at U = 1: RM meets every deadline, well above the Liu–Layland bound. |
| `migration_2core.json` | Job migrations under global scheduling. |
| `sporadic_demo.json` | Sporadic arrivals, variable execution times and constrained deadlines. |

### Task-set format

Task sets are JSON files and are validated strictly when loaded. A minimal example:

```json
{
  "version": 1,
  "name": "example",
  "seed": 1,
  "config": { "horizon": "auto", "miss_policy": "continue", "sticky_ties": true, "cores": 2 },
  "tasks": [
    { "id": 1, "name": "a", "type": "periodic", "C": 2,  "T": 10, "D": 10, "phase": 0 },
    { "id": 2, "name": "b", "type": "periodic", "C": 10, "T": 11 }
  ]
}
```

- All times are integer ticks, with 1 ≤ C ≤ D ≤ T.
- `D` defaults to `T` and `phase` defaults to 0.
- `"horizon": "auto"` runs for twice the hyperperiod.
- Sporadic tasks and variable execution times use `arrival_model` and `exec_model`; see `sporadic_demo.json` for examples.

## Command-line use

Everything below runs headless from the project folder. Replace `godot` with the path to your Godot executable.

> **Options must come after a bare `--`.** Godot passes only those to the script; anything before it is ignored without a warning.

```bash
# Run all tests
godot --headless --path . --script res://tests/run_tests.gd

# Train the tuned scheduler (writes data/tuned_weights.json and results/tuning_*.csv)
godot --headless --path . --script res://tools/train_tuned.gd

# Run the experiments, re-checking every run with the validators
godot --headless --path . --script res://tools/run_experiments.gd -- --validate

# Draw the figures from the CSVs (writes PNGs into results/)
python tools/plot_results.py results
```

## Folder structure

```
core/              Simulation core: no UI, scene tree, clock or global RNG
  schedulers/      FIFO, RM, EDF, LLF and Tuned priority rules + factory
  sim_engine.gd        Single-core engine
  global_engine.gd     Global multi-core engine
  partitioned_runner.gd, partitioner.gd   Partitioned EDF (First-Fit Decreasing)
  trace_generator.gd   Pre-generates releases and execution times from seeds
  event_log.gd, metrics.gd, analysis.gd
  *_validator.gd       Independent validators
  run_service.gd       Runs every scheduler on one trace for the UI
  task_set_generator.gd, weight_tuner.gd, tuned_weights.gd   Experiments and tuning
data/
  tasksets/        Preset task sets (JSON)
  tuned_weights.json   Learned weights (written by the tuner)
ui/                Setup screen, results screen, Gantt chart, event log view
tests/             Test runner and suites
  golden/          Hand-derived expected schedules
  baselines/       Pinned RNG output and log hashes for this Godot build
tools/             Headless tuner, experiment runner, baseline generator, plot script
results/           CSV and PNG output of the tools
```

## Tests

`tests/run_tests.gd` runs 183 tests across 23 suites. They cover:
- Golden schedules derived by hand.
- Property tests of the engines.
- The validators and the analysis.
- Pinned regression hashes.
- The UI screens.

Run the tests after any change to the core. If the baseline suite fails right after you change Godot versions, that is the version warning above in action, not a bug in your change.

## Author

Samantha Milo, for CIS5931: Real-Time Systems, 2026. KFSCIS at Florida International University. 

## License
Please credit me if you reference my work :]
MIT
