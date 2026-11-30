extends RefCounted
## Base class for test suites: minimal assertions, no external framework.
##
## The runner creates a fresh instance for every test_* method, calls it, then
## reads `failures` and `skips`. A test passes if it records no failure.

var failures := PackedStringArray()
var skips := PackedStringArray()

func check(cond: bool, msg: String) -> void:
	if not cond:
		failures.append(msg)

## Equality with a readable message. Ints and floats compare numerically;
## everything else (including nested Arrays) uses ==.
func check_eq(actual: Variant, expected: Variant, msg: String) -> void:
	var numeric := (typeof(actual) == TYPE_INT or typeof(actual) == TYPE_FLOAT) \
			and (typeof(expected) == TYPE_INT or typeof(expected) == TYPE_FLOAT)
	var same: bool
	if numeric:
		same = float(actual) == float(expected)
	else:
		same = typeof(actual) == typeof(expected) and actual == expected
	if not same:
		failures.append("%s: expected %s, got %s" % [msg, str(expected), str(actual)])

func check_contains(errors: Array, fragment: String, msg: String) -> void:
	for e: String in errors:
		if e.contains(fragment):
			return
	failures.append("%s: no error containing \"%s\" in %s" % [msg, fragment, str(errors)])

## Marks the test as skipped (reported separately, not counted as a pass).
func skip(reason: String) -> void:
	skips.append(reason)
