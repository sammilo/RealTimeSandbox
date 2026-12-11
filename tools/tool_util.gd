extends RefCounted
## Shared helpers for the headless tools (static functions only):
## command-line options, output folders and CSV files.

## Options after "--" on the command line, as {"name": "value"}.
## "--sets=50" -> {"sets": "50"}; a bare "--quick" -> {"quick": "true"}.
static func parse_args() -> Dictionary:
	var out := {}
	for a: String in OS.get_cmdline_user_args():
		if not a.begins_with("--"):
			continue
		var body := a.substr(2)
		var eq := body.find("=")
		if eq < 0:
			out[body] = "true"
		else:
			out[body.substr(0, eq)] = body.substr(eq + 1)
	return out

static func int_arg(args: Dictionary, key: String, default_value: int) -> int:
	return (args[key] as String).to_int() if args.has(key) else default_value

## "2,4" -> [2, 4]
static func int_list_arg(args: Dictionary, key: String, default_value: Array) -> Array[int]:
	var out: Array[int] = []
	if not args.has(key):
		for v: int in default_value:
			out.append(v)
		return out
	for part: String in (args[key] as String).split(",", false):
		out.append(part.strip_edges().to_int())
	return out

static func str_arg(args: Dictionary, key: String, default_value: String) -> String:
	return args[key] if args.has(key) else default_value

## Creates the folder (res:// or user:// paths work when run from the project).
static func ensure_dir(dir: String) -> bool:
	var err := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	if err != OK and err != ERR_ALREADY_EXISTS:
		printerr("could not create %s (error %d)" % [dir, err])
		return false
	return true

## Writes a CSV file: one header row, then one row per array of cells.
## Cells are written with str(); none of the tools' cells contain commas.
static func write_csv(path: String, header: Array, rows: Array) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		printerr("could not write %s (error %d)" % [path, FileAccess.get_open_error()])
		return false
	f.store_line(",".join(PackedStringArray(header)))
	for row: Array in rows:
		var cells := PackedStringArray()
		for v: Variant in row:
			cells.append(_cell(v))
		f.store_line(",".join(cells))
	f.close()
	print("wrote %s" % ProjectSettings.globalize_path(path))
	return true

static func write_json(path: String, doc: Dictionary) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		printerr("could not write %s (error %d)" % [path, FileAccess.get_open_error()])
		return false
	f.store_string(JSON.stringify(doc, "  ", false) + "\n")
	f.close()
	print("wrote %s" % ProjectSettings.globalize_path(path))
	return true

## Floats with 4 decimals, everything else as str().
static func _cell(v: Variant) -> String:
	if typeof(v) == TYPE_FLOAT:
		return "%.4f" % v
	return str(v)

## Elapsed wall-clock time for progress lines only (never used by the core).
static func elapsed_text(start_ms: int) -> String:
	var s := IntMath.div(Time.get_ticks_msec() - start_ms, 1000)
	return "%dm%02ds" % [IntMath.div(s, 60), s % 60]
