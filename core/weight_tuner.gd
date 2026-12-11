class_name WeightTuner
extends RefCounted
## Learns the tuned scheduler's weights by hill climbing on training task sets.
##
## Objective (smaller is better), summed over every training set run under
## global Tuned scheduling: first the number of deadline misses, then, on a
## tie, the total tardiness (sum of f - d over late completions). Comparing
## the pair in that order is the Score's better_than().
##
## Search (steepest-ascent hill climbing with restarts):
##   starts: EDF's weights, LLF's weights, then `restarts` random vectors
##   from one start: try all 8 neighbours (each weight +1 or -1, kept inside
##   [W_MIN, W_MAX]); move to the best one if it beats the current vector;
##   stop at a local optimum or after max_steps moves
##   result: the best vector over all starts (earlier start wins a tie)
## Neighbours are tried in a fixed order and only a strictly better score
## moves, so the search is deterministic. Scores are cached per vector, so
## a vector is simulated once however often the search returns to it.
##
## Each training set is replayed on one pre-generated trace (paired
## comparison), like the run service does.
##
## Use case:
##     var tuner := WeightTuner.new(train_sets)
##     var w := tuner.search(4, 2026)
##     print(TunedWeights.describe(w), " ", tuner.score(w).text())

## Objective value; smaller is better.
class Score extends RefCounted:
	var misses: int = 0
	var tardiness: int = 0
	var miss_free_sets: int = 0 # sets with no miss (reported, not optimized)
	var sets: int = 0

	func better_than(o: Score) -> bool:
		if misses != o.misses:
			return misses < o.misses
		return tardiness < o.tardiness

	func add(o: Score) -> void:
		misses += o.misses
		tardiness += o.tardiness
		miss_free_sets += o.miss_free_sets
		sets += o.sets

	func text() -> String:
		return "%d misses, tardiness %d, %d/%d sets miss-free" % [misses, tardiness, miss_free_sets, sets]

var sets: Array[TaskSet] = []
var traces: Array[Trace] = []
var max_steps: int = 30
var progress: Callable = Callable() # optional: called with one line of text per move
var evaluations: int = 0 # weight vectors actually simulated (cache misses)
## One row per accepted move: {start, step, weights, misses, tardiness, evaluations}.
var log_rows: Array[Dictionary] = []

var _cache: Dictionary = {} # TunedWeights.to_text(w) -> Score (lookup only)

func _init(p_sets: Array[TaskSet]) -> void:
	for ts: TaskSet in p_sets:
		var tr := TraceGenerator.generate(ts)
		if not tr.ok():
			push_error("WeightTuner: %s: %s" % [ts.name, tr.error])
			continue
		sets.append(ts)
		traces.append(tr)

## Misses and tardiness of one finished log.
static func score_log(ev: EventLog) -> Score:
	var s := Score.new()
	s.sets = 1
	for i in ev.size():
		var ty := ev.at(i, EventLog.F_TYPE)
		if ty == SimConst.EV_MISS:
			s.misses += 1
		elif ty == SimConst.EV_COMPLETE and ev.at(i, EventLog.F_AUX) > 0:
			s.tardiness += ev.at(i, EventLog.F_AUX)
	s.miss_free_sets = 1 if s.misses == 0 else 0
	return s

## One global run; `weights` only matters for POLICY_TUNED.
static func run_score(ts: TaskSet, trace: Trace, policy: int, weights: PackedInt32Array) -> Score:
	var e := GlobalEngine.create(ts, policy, trace, weights)
	if not e.ok():
		push_error("WeightTuner: %s" % e.error)
		var bad := Score.new()
		bad.misses = 1 << 40 # never better than a run that worked
		bad.sets = 1
		return bad
	e.run_to_end()
	return score_log(e.event_log)

## Total score of a weight vector over every set (cached).
func score(w: PackedInt32Array) -> Score:
	var k := TunedWeights.to_text(w)
	if _cache.has(k):
		return _cache[k]
	var total := Score.new()
	for i in sets.size():
		total.add(run_score(sets[i], traces[i], SimConst.POLICY_TUNED, w))
	evaluations += 1
	_cache[k] = total
	return total

## Total score of a fixed policy (EDF, LLF, RM) over every set.
func score_policy(policy: int) -> Score:
	var total := Score.new()
	for i in sets.size():
		total.add(run_score(sets[i], traces[i], policy, PackedInt32Array()))
	return total

## Per-set scores, in set order (for the held-out comparison table).
func per_set_scores(policy: int, w: PackedInt32Array) -> Array[Score]:
	var out: Array[Score] = []
	for i in sets.size():
		out.append(run_score(sets[i], traces[i], policy, w))
	return out

## Hill climbing from one start. Returns the local optimum it reaches.
func climb(start: PackedInt32Array, start_index: int) -> PackedInt32Array:
	var cur := start.duplicate()
	var cur_s := score(cur)
	_record(start_index, 0, cur, cur_s)
	for step in range(1, max_steps + 1):
		var best := PackedInt32Array()
		var best_s: Score = null
		for i in TunedWeights.COUNT:
			for delta: int in [-1, 1]:
				var nb := cur.duplicate()
				nb[i] += delta
				if nb[i] < TunedWeights.W_MIN or nb[i] > TunedWeights.W_MAX:
					continue
				var s := score(nb)
				if best_s == null or s.better_than(best_s):
					best = nb
					best_s = s
		if best_s == null or not best_s.better_than(cur_s):
			break # no neighbour is strictly better
		cur = best
		cur_s = best_s
		_record(start_index, step, cur, cur_s)
	return cur

## Climbs from EDF's weights, LLF's weights and `restarts` random vectors
## (drawn from `seed`), and returns the best local optimum.
func search(restarts: int, seed_value: int) -> PackedInt32Array:
	var starts: Array[PackedInt32Array] = [
		PackedInt32Array(TunedWeights.EDF_WEIGHTS),
		PackedInt32Array(TunedWeights.LLF_WEIGHTS),
	]
	var rs := RandStream.new(RandStream.derive_seed(seed_value, SimConst.PURPOSE_TASKGEN, 0x7E57))
	for _r in restarts:
		var w := PackedInt32Array()
		for _i in TunedWeights.COUNT:
			w.append(rs.range_int(TunedWeights.W_MIN, TunedWeights.W_MAX))
		starts.append(w)
	var best := PackedInt32Array()
	var best_s: Score = null
	for si in starts.size():
		var w := climb(starts[si], si)
		var s := score(w)
		if best_s == null or s.better_than(best_s):
			best = w
			best_s = s
	return best

func _record(start_index: int, step: int, w: PackedInt32Array, s: Score) -> void:
	log_rows.append({"start": start_index, "step": step, "weights": w.duplicate(),
			"misses": s.misses, "tardiness": s.tardiness, "evaluations": evaluations})
	if progress.is_valid():
		progress.call("start %d step %d: [%s] %s (%d vectors simulated)"
				% [start_index, step, TunedWeights.to_text(w), s.text(), evaluations])
