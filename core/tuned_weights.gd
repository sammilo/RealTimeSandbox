class_name TunedWeights
extends RefCounted
## The weight vector of the tuned scheduler: what it means, where it is saved,
## and how it is read back.
##
## Order: [deadline, laxity, period, remaining] (see TunedScheduler). Each
## weight is an int in [W_MIN, W_MAX]. tools/train_tuned.gd writes the trained
## weights to PATH; the app and the experiments read them from there. Without a
## valid file the default is EDF's weights, so "Global Tuned" then behaves
## exactly like Global EDF until it has been trained.
##
## Use case:
##     var w := TunedWeights.read_weights()
##     print(TunedWeights.describe(w))   # "1*(d-t) + 0*laxity + 0*T + 1*rem"

const PATH := "res://data/tuned_weights.json"
const COUNT := 4
const FEATURES := ["deadline", "laxity", "period", "remaining"]
const SYMBOLS := ["(d-t)", "laxity", "T", "rem"]
const W_MIN := -10
const W_MAX := 10
const EDF_WEIGHTS := [1, 0, 0, 0]
const LLF_WEIGHTS := [0, 1, 0, 0]

static func default_weights() -> PackedInt32Array:
	return PackedInt32Array(EDF_WEIGHTS)

## The priority key shared by TunedScheduler and the experiments. Each feature
## is at most 2,000,000 in size and each weight at most 10, so the sum stays
## far inside 64-bit ints.
static func key(w: PackedInt32Array, to_deadline: int, lax: int, period: int, rem: int) -> int:
	return w[0] * to_deadline + w[1] * lax + w[2] * period + w[3] * rem

static func is_valid(w: PackedInt32Array) -> bool:
	if w.size() != COUNT:
		return false
	for v in w:
		if v < W_MIN or v > W_MAX:
			return false
	return true

## Reads the weights from `path`. Falls back to EDF's weights if the file is
## missing or invalid (the fallback is silent: the app must start without it).
static func read_weights(path: String = PATH) -> PackedInt32Array:
	if not FileAccess.file_exists(path):
		return default_weights()
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY or not (parsed as Dictionary).has("weights"):
		return default_weights()
	var raw: Variant = parsed["weights"]
	if typeof(raw) != TYPE_ARRAY or (raw as Array).size() != COUNT:
		return default_weights()
	var w := PackedInt32Array()
	for v: Variant in raw:
		# JSON numbers arrive as floats; only exact integers are accepted.
		if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
			return default_weights()
		var f := float(v)
		if f != floorf(f):
			return default_weights()
		w.append(int(f))
	return w if is_valid(w) else default_weights()

## Writes {"weights": [...], ...info} to `path`. Returns the file error code.
static func save(path: String, w: PackedInt32Array, info: Dictionary = {}) -> Error:
	var doc := info.duplicate(true)
	doc["weights"] = Array(w)
	doc["features"] = FEATURES
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(doc, "  ", false) + "\n")
	f.close()
	return OK

## "1*(d-t) + 0*laxity + 0*T + 1*rem"
static func describe(w: PackedInt32Array) -> String:
	if w.size() != COUNT:
		return "?"
	var parts := PackedStringArray()
	for i in COUNT:
		parts.append("%d*%s" % [w[i], SYMBOLS[i]])
	return " + ".join(parts)

## "1,0,0,1" (CSV cells and cache keys).
static func to_text(w: PackedInt32Array) -> String:
	var parts := PackedStringArray()
	for v in w:
		parts.append(str(v))
	return ",".join(parts)
