extends SceneTree
## check_scripts.gd: compile-check many GDScript files in ONE engine process.
##
## `godot --check-only --script x.gd` starts a new process per script and recompiles the script's whole dependency
## closure every time. On a large project that is tens of seconds per file. This tool reloads every requested script
## in a single process, so shared dependencies are compiled once. Errors are the engine's own "Parse Error" /
## "Compile Error" lines (same compiler, same messages). Scripts are parsed and compiled, never run.
##
## Usage (from the project root; arguments go AFTER `--`):
##   godot --headless --path . -s res://addons/agent_kit/check_scripts.gd -- scripts/a.gd res://scripts/b.gd
##   ... -- --changed           .gd files that git reports as modified or untracked (working tree vs HEAD)
##   ... -- --since=main        .gd files changed since that branch / commit, plus the working tree
##   ... -- --all               every .gd file under res:// (folders starting with "." or holding .gdignore are skipped)
##   ... -- --all=res://scripts,res://tools    only these folders
##
## Output: one "CHECK OK <path>" or "CHECK FAIL <path>" line per script, then "CHECK RESULT <ok>/<total> (<ms> ms)".
## Exit code = number of failing scripts (0 = clean, capped at 100; 125 = watchdog timeout).

const WATCHDOG_S := 600.0
var _paths: PackedStringArray = []


func _initialize() -> void:
	var t0 := Time.get_ticks_msec()
	# Watchdog: if anything stalls before `quit`, do not leave an idle engine process behind.
	create_timer(WATCHDOG_S).timeout.connect(func() -> void:
		print("CHECK TIMEOUT after %d s" % int(WATCHDOG_S))
		quit(125))
	for a: String in OS.get_cmdline_user_args():
		if a == "--changed":
			_add_git(["status", "--porcelain", "--untracked-files=all"], true)
		elif a.begins_with("--since="):
			_add_git(["diff", "--name-only", "--diff-filter=ACMR", a.trim_prefix("--since=") + "...HEAD"], false)
			_add_git(["status", "--porcelain", "--untracked-files=all"], true)
		elif a == "--all":
			_walk("res://")
		elif a.begins_with("--all="):
			for dir: String in a.trim_prefix("--all=").split(",", false):
				_walk(dir.strip_edges())
		elif a.ends_with(".gd"):
			_add(a)
	var bad := 0
	var n := 0
	var me: String = (get_script() as Script).resource_path
	for p in _paths:
		if p == me:
			continue  # reloading the running script without cache breaks it
		if not FileAccess.file_exists(p):
			print("CHECK MISSING %s" % p)
			continue
		n += 1
		var ok := _check_one(p)
		if not ok:
			bad += 1
		print("CHECK %s %s" % ["OK" if ok else "FAIL", p])
	print("CHECK RESULT %d/%d (%d ms)" % [n - bad, n, Time.get_ticks_msec() - t0])
	quit(mini(bad, 100))


func _check_one(p: String) -> bool:
	var s := ResourceLoader.load(p, "GDScript", ResourceLoader.CACHE_MODE_IGNORE) as GDScript
	if s == null:
		return false
	if s.can_instantiate():
		return true
	# An abstract class compiles fine but cannot be instantiated (Script.is_abstract exists from Godot 4.5).
	return s.has_method("is_abstract") and bool(s.call("is_abstract"))


func _add(p: String) -> void:
	p = p.strip_edges().replace("\\", "/")
	if not p.begins_with("res://"):
		p = "res://" + p.trim_prefix("./")
	if p.ends_with(".gd") and not _paths.has(p):
		_paths.append(p)


## Adds the .gd paths found in git output (`porcelain`: first 3 characters are the status; deleted files are skipped).
func _add_git(args: Array, porcelain: bool) -> void:
	var out: Array = []
	var root_dir := ProjectSettings.globalize_path("res://")
	if OS.execute("git", ["-C", root_dir, "-c", "core.quotepath=off"] + args, out, true) != 0:
		print("CHECK git failed: %s" % " ".join(args))
		return
	# git prints paths relative to the repository root, which may sit above the Godot project folder.
	var top: Array = []
	var prefix := ""
	if OS.execute("git", ["-C", root_dir, "rev-parse", "--show-prefix"], top, true) == 0 and not top.is_empty():
		prefix = String(top[0]).strip_edges()
	for line: String in String(out[0]).split("\n", false):
		var p := line
		if porcelain:
			if line.length() < 4 or line[0] == "D" or line[1] == "D":
				continue
			p = line.substr(3)
			if p.contains(" -> "):
				p = p.get_slice(" -> ", 1)
		p = p.strip_edges().trim_prefix("\"").trim_suffix("\"")
		if prefix != "":
			if not p.begins_with(prefix):
				continue  # changed file outside the Godot project
			p = p.trim_prefix(prefix)
		_add(p)


func _walk(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	if d.file_exists(".gdignore"):
		return
	for f in d.get_files():
		if f.ends_with(".gd"):
			_add(dir.path_join(f))
	for sub in d.get_directories():
		if not sub.begins_with("."):
			_walk(dir.path_join(sub))
