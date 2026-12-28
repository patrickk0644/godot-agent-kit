extends Node
## AgentCLI: drive a running Godot project from the command line.
##
## Registered as an autoload. Everything after `--` on the Godot command line is read here; with no arguments this
## node does nothing, so it is safe to ship enabled. Each switch prints one machine-readable line that a script, a CI
## job or an AI coding agent can grep for.
##
##   --scene=res://levels/a.tscn   open this scene instead of the main scene
##   --quit-after=SEC              quit after SEC seconds of real time (smoke test: did it boot without errors?)
##   --orphans                     with --quit-after: print the orphan node count before quitting (debug builds)
##   --seed=N                      seed the global random number generator
##   --window=WxH                  resize the window (borderless) before doing anything else
##   --no-focus                    the window never takes keyboard focus (useful while a person uses the machine)
##   --tree[=DEPTH]                print the scene tree (name, class, script) down to DEPTH levels (default 3)
##
##   --screenshot=PATH             save a PNG or JPG of the viewport and quit (exit code 0 = saved)
##     --frames=N                  frames to wait before the shot (default 30)
##     --delay=SEC                 wait real time instead of frames (to catch an animation at a given moment)
##     --cam=x,y,z --look=x,y,z    place a temporary Camera3D there and look at the target
##     --fov=DEG                   field of view of that camera
##     --cam2d=x,y[,zoom]          place a temporary Camera2D instead
##     --hide=NameA,Roof*          hide every node whose name matches (wildcards allowed) before the shot
##     --no-ui                     hide every CanvasLayer (world only)
##     --shot-size=WxH             render the 3D view at this size, whatever the window size is
##   --shots=FILE                  take many 3D screenshots in one start and quit. One shot per line, # starts a comment:
##                                 OUTPUT.png  camera x,y,z  target x,y,z  [fov]
##                                 --frames counts before every shot, --delay only before the first; --hide, --no-ui and
##                                 --shot-size work as above. Ends with a SHOTS line.
##                                 Exit code 0 = all saved, 1 = some failed, 2 = bad list
##
##   --perf[=SEC]                  measure frame times for SEC seconds (default 6), print PERF lines and quit
##     --perf-warmup=SEC           warm-up before measuring (default 3)
##     --perf-vsync                keep vsync on (default: off, so the number is not capped by the display)
##     --cam / --look / --hide     same as above: measure from a fixed, repeatable viewpoint
##
## Lines printed: SCREENSHOT_SAVED, PERF, PERFMS, TREE, NODES, ORPHANS, AGENT_ERROR.

var _args: Dictionary = {}


func _ready() -> void:
	for a: String in OS.get_cmdline_user_args():
		if not a.begins_with("--"):
			continue
		var kv := a.trim_prefix("--").split("=", true, 1)
		_args[kv[0]] = kv[1] if kv.size() > 1 else ""
	if _args.is_empty():
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	_run.call_deferred()


func _run() -> void:
	if _args.has("seed"):
		seed(int(_args["seed"]))
	if not _headless():
		if _args.has("no-focus"):
			DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
		if _args.has("window"):
			var wh := _size(String(_args["window"]))
			if wh != Vector2i.ZERO:
				var w := get_window()
				w.borderless = true
				w.size = wh
				w.position = DisplayServer.screen_get_position(w.current_screen)
	if _args.has("scene"):
		await _open_scene(String(_args["scene"]))
	if _args.has("quit-after"):
		_quit_after(float(_args["quit-after"]))
	if _args.has("tree"):
		await get_tree().process_frame
		_print_tree(int(_args["tree"]) if String(_args["tree"]) != "" else 3)
	if _args.has("shots"):
		await _shots()
	elif _args.has("screenshot"):
		await _screenshot()
	elif _args.has("perf"):
		await _perf()


func _headless() -> bool:
	return DisplayServer.get_name() == "headless"


func _open_scene(path: String) -> void:
	var err := get_tree().change_scene_to_file(path)
	if err != OK:
		printerr("AGENT_ERROR cannot open scene %s (error %d)" % [path, err])
		get_tree().quit(2)
		return
	for i in 600:
		await get_tree().process_frame
		var cs := get_tree().current_scene
		if cs != null and cs.scene_file_path == path:
			return


func _quit_after(sec: float) -> void:
	await get_tree().create_timer(maxf(sec, 0.0), true, false, true).timeout
	if _args.has("orphans"):
		print("ORPHANS %d" % int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)))
	get_tree().quit()


# ---------------------------------------------------------------------------------------------------------------------
# camera, hiding
# ---------------------------------------------------------------------------------------------------------------------

func _vec(s: String, n: int) -> PackedFloat64Array:
	var p := s.split_floats(",", false)
	while p.size() < n:
		p.append(0.0)
	return p


func _size(s: String) -> Vector2i:
	var p := s.to_lower().split("x", false)
	if p.size() != 2 or int(p[0]) <= 0 or int(p[1]) <= 0:
		printerr("AGENT_ERROR bad size '%s' (expected WxH, e.g. 1920x1080)" % s)
		return Vector2i.ZERO
	return Vector2i(int(p[0]), int(p[1]))


func _place_camera() -> void:
	if _args.has("cam"):
		var p := _vec(String(_args["cam"]), 3)
		var pos := Vector3(p[0], p[1], p[2])
		var old := get_viewport().get_camera_3d()
		var cam := Camera3D.new()
		cam.name = "AgentCamera"
		if old != null:  # keep the game's lens and environment so the shot matches what the player sees
			cam.fov = old.fov
			cam.near = old.near
			cam.far = old.far
			cam.environment = old.environment
			cam.attributes = old.attributes
			cam.cull_mask = old.cull_mask
		add_child(cam)
		cam.global_position = pos
		if _args.has("look"):
			var t := _vec(String(_args["look"]), 3)
			var target := Vector3(t[0], t[1], t[2])
			if not target.is_equal_approx(pos):
				var dir := (target - pos).normalized()
				cam.look_at(target, Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.999 else Vector3.FORWARD)
		if _args.has("fov"):
			cam.fov = float(_args["fov"])
		cam.make_current()
	if _args.has("cam2d"):
		var q := _vec(String(_args["cam2d"]), 2)
		var cam2 := Camera2D.new()
		cam2.name = "AgentCamera2D"
		add_child(cam2)
		cam2.global_position = Vector2(q[0], q[1])
		if q.size() > 2 and q[2] > 0.0:
			cam2.zoom = Vector2(q[2], q[2])
		cam2.make_current()


func _apply_hide() -> void:
	if _args.has("hide"):
		for pat: String in String(_args["hide"]).split(",", false):
			var hit := 0
			for n in get_tree().root.find_children(pat.strip_edges(), "", true, false):
				if n is Node3D or n is CanvasItem or n is CanvasLayer:
					n.set("visible", false)
					hit += 1
			if hit == 0:
				print("AGENT_WARNING --hide: no node named '%s'" % pat)
	if _args.has("no-ui"):
		for cl in get_tree().root.find_children("*", "CanvasLayer", true, false):
			(cl as CanvasLayer).visible = false


# ---------------------------------------------------------------------------------------------------------------------
# --screenshot
# ---------------------------------------------------------------------------------------------------------------------

func _screenshot() -> void:
	var path := String(_args["screenshot"])
	if _headless():
		printerr("AGENT_ERROR --screenshot needs a window: --headless has no renderer")
		get_tree().quit(2)
		return
	_place_camera()
	if _args.has("delay"):
		await get_tree().create_timer(float(_args["delay"]), true, false, true).timeout
	else:
		for i in maxi(int(_args.get("frames", "30")), 1):
			await get_tree().process_frame
	_apply_hide()
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_tree().quit(0 if await _save_shot(path) else 1)


## Saves what the viewport shows now (or the 3D view at --shot-size). Prints the result; true = saved.
func _save_shot(path: String) -> bool:
	var img: Image
	if _args.has("shot-size") and _size(String(_args["shot-size"])) != Vector2i.ZERO:
		img = await _render_at(_size(String(_args["shot-size"])))
	else:
		img = get_viewport().get_texture().get_image()
	if path.begins_with("res://") or path.begins_with("user://"):
		path = ProjectSettings.globalize_path(path)
	if path.get_base_dir() != "":
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var ext := path.get_extension().to_lower()
	var err := img.save_jpg(path, 0.92) if ext == "jpg" or ext == "jpeg" else img.save_png(path)
	if err == OK:
		print("SCREENSHOT_SAVED %s %dx%d" % [path, img.get_width(), img.get_height()])
	else:
		printerr("AGENT_ERROR screenshot not saved (error %d): %s" % [err, path])
	return err == OK


## One shot per element: {path, cam, look, fov}. Empty (after AGENT_ERROR) when any line cannot be read: finding a typo
## before the first shot is cheaper than finding a missing picture after the last one.
func _read_shots(list: String) -> Array[Dictionary]:
	var shots: Array[Dictionary] = []
	var none: Array[Dictionary] = []
	var f := FileAccess.open(list, FileAccess.READ)
	if f == null:
		printerr("AGENT_ERROR --shots: cannot open '%s' (error %d)" % [list, FileAccess.get_open_error()])
		return none
	var line_no := 0
	while not f.eof_reached():
		line_no += 1
		var line := f.get_line().get_slice("#", 0).replace("\t", " ").strip_edges()
		if line == "":
			continue
		var w := line.split(" ", false)
		if w.size() < 3 or w.size() > 4 or not _is_vec3(w[1]) or not _is_vec3(w[2]) \
				or (w.size() == 4 and not (w[3].is_valid_float() and float(w[3]) >= 1.0 and float(w[3]) <= 179.0)):
			printerr("AGENT_ERROR %s:%d: expected 'OUTPUT.png x,y,z x,y,z [fov]', got '%s'" % [list, line_no, line])
			return none
		shots.append({"path": w[0], "cam": w[1], "look": w[2], "fov": w[3] if w.size() == 4 else ""})
	if shots.is_empty():
		printerr("AGENT_ERROR --shots: no shot in '%s'" % list)
	return shots


func _is_vec3(s: String) -> bool:
	var p := s.split(",")
	return p.size() == 3 and p[0].is_valid_float() and p[1].is_valid_float() and p[2].is_valid_float()


func _shots() -> void:
	if _headless():
		printerr("AGENT_ERROR --shots needs a window: --headless has no renderer")
		get_tree().quit(2)
		return
	var shots := _read_shots(String(_args["shots"]))
	if shots.is_empty():
		get_tree().quit(2)
		return
	var t0 := Time.get_ticks_msec()
	if _args.has("delay"):
		await get_tree().create_timer(float(_args["delay"]), true, false, true).timeout
	var game_cam := get_viewport().get_camera_3d()
	var saved := 0
	for i in shots.size():
		_args["cam"] = shots[i]["cam"]
		_args["look"] = shots[i]["look"]
		_args.erase("fov")
		if String(shots[i]["fov"]) != "":
			_args["fov"] = shots[i]["fov"]
		_place_camera()
		var cam := get_viewport().get_camera_3d()
		for k in maxi(int(_args.get("frames", "30")), 1):
			await get_tree().process_frame
		if i == 0:
			_apply_hide()
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		if await _save_shot(String(shots[i]["path"])):
			saved += 1
		if is_instance_valid(game_cam):  # the next camera copies its lens from the game's camera, not from this one
			game_cam.make_current()
		cam.free()
	print("SHOTS saved=%d/%d sec=%.1f" % [saved, shots.size(), (Time.get_ticks_msec() - t0) / 1000.0])
	get_tree().quit(0 if saved == shots.size() else 1)


## Renders the active 3D camera's view into a separate SubViewport of the requested size. The world and the
## environment are shared; anti-aliasing and shadow atlas settings are copied from the root viewport.
func _render_at(size: Vector2i) -> Image:
	var root := get_viewport()
	var cam := root.get_camera_3d()
	var sv := SubViewport.new()
	sv.size = size
	sv.world_3d = root.world_3d
	sv.msaa_3d = root.msaa_3d
	sv.screen_space_aa = root.screen_space_aa
	sv.use_taa = root.use_taa
	sv.positional_shadow_atlas_size = root.positional_shadow_atlas_size
	sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var c := Camera3D.new()
	if cam != null:
		c.fov = cam.fov
		c.near = cam.near
		c.far = cam.far
		c.environment = cam.environment
		c.attributes = cam.attributes
		c.cull_mask = cam.cull_mask
	sv.add_child(c)
	add_child(sv)
	c.current = true
	for i in 4:
		if cam != null:
			c.global_transform = cam.global_transform
		await RenderingServer.frame_post_draw
	var img := sv.get_texture().get_image()
	sv.queue_free()
	return img


# ---------------------------------------------------------------------------------------------------------------------
# --perf
# ---------------------------------------------------------------------------------------------------------------------

## Headless runs have no draw step, so only script + physics + animation time is measured there.
func _next_frame() -> void:
	if _headless() or not RenderingServer.render_loop_enabled:
		await get_tree().process_frame
	else:
		await RenderingServer.frame_post_draw


func _perf() -> void:
	var secs := float(_args["perf"]) if String(_args["perf"]) != "" else 6.0
	var warm := float(_args.get("perf-warmup", "3"))
	if not _headless():
		DisplayServer.window_set_vsync_mode(
			DisplayServer.VSYNC_ENABLED if _args.has("perf-vsync") else DisplayServer.VSYNC_DISABLED)
	var vp := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	_place_camera()
	await get_tree().create_timer(maxf(warm, 0.1), true, false, true).timeout
	_apply_hide()
	await get_tree().process_frame
	var times: Array[float] = []
	var proc := 0.0
	var phys := 0.0
	var rcpu := 0.0
	var rgpu := 0.0
	var setup := 0.0
	var t0 := Time.get_ticks_usec()
	var last := t0
	var pf0 := Engine.get_physics_frames()
	while Time.get_ticks_usec() - t0 < int(secs * 1e6):
		await _next_frame()
		var now := Time.get_ticks_usec()
		times.append((now - last) / 1000.0)
		last = now
		proc += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
		phys += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
		rcpu += RenderingServer.viewport_get_measured_render_time_cpu(vp)
		rgpu += RenderingServer.viewport_get_measured_render_time_gpu(vp)
		setup += RenderingServer.get_frame_setup_time_cpu()
	var n := times.size()
	if n == 0:
		printerr("AGENT_ERROR --perf: no frame was measured")
		get_tree().quit(1)
		return
	var steps := float(Engine.get_physics_frames() - pf0) / float(n)
	var avg := 0.0
	for t in times:
		avg += t
	avg /= n
	times.sort()
	var lights := 0
	for l in get_tree().root.find_children("*", "Light3D", true, false):
		if (l as Light3D).is_visible_in_tree():
			lights += 1
	print("PERF fps=%.1f avg_ms=%.2f p50_ms=%.2f p99_ms=%.2f max_ms=%.2f frames=%d draw_calls=%d objects=%d primitives=%d lights=%d renderer=%s" % [
		1000.0 / avg, avg, times[n / 2], times[mini(n - 1, int(n * 0.99))], times[n - 1], n,
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME),
		lights, "headless" if _headless() else String(ProjectSettings.get_setting("rendering/renderer/rendering_method", "?"))])
	# `process` and `physics_step` are the engine's own monitors, which hold the WORST value of the last second, so
	# they can exceed avg_ms. `physics_step` is one physics step; `physics_total` scales it by the steps per frame.
	print("PERFMS process=%.2f physics_step=%.2f steps_per_frame=%.2f physics_total=%.2f render_cpu=%.2f render_gpu=%.2f setup=%.2f" % [
		proc / n, phys / n, steps, phys / n * steps, rcpu / n, rgpu / n, setup / n])
	get_tree().quit()


# ---------------------------------------------------------------------------------------------------------------------
# --tree
# ---------------------------------------------------------------------------------------------------------------------

func _print_tree(depth: int) -> void:
	var cs := get_tree().current_scene
	if cs == null:
		print("TREE (no current scene)")
		return
	_tree_line(cs, 0, depth)
	var root := get_tree().root
	print("NODES total=%d mesh=%d multimesh=%d light=%d body=%d anim_player=%d control=%d" % [
		int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		root.find_children("*", "MeshInstance3D", true, false).size(),
		root.find_children("*", "MultiMeshInstance3D", true, false).size(),
		root.find_children("*", "Light3D", true, false).size(),
		root.find_children("*", "PhysicsBody3D", true, false).size() + root.find_children("*", "PhysicsBody2D", true, false).size(),
		root.find_children("*", "AnimationPlayer", true, false).size(),
		root.find_children("*", "Control", true, false).size()])


func _tree_line(n: Node, level: int, depth: int) -> void:
	var scr := n.get_script() as Script
	print("TREE %s%s (%s)%s%s" % ["  ".repeat(level), n.name, n.get_class(),
		(" [" + scr.resource_path.get_file() + "]") if scr != null and scr.resource_path != "" else "",
		(" +%d children" % n.get_child_count()) if level >= depth and n.get_child_count() > 0 else ""])
	if level >= depth:
		return
	for c in n.get_children():
		_tree_line(c, level + 1, depth)
