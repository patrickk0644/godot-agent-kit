extends SceneTree
## dump_scene.gd: write every visible triangle of a running scene to disk, in world space, for offline analysis.
## The companion script tools/zfight_scan.py reads the dump and reports z-fighting (overlapping coplanar surfaces).
##
## The scene is instantiated and left to run until its node count stops changing, so geometry that is built from code
## at startup is included. That is the point: a z-fight between two procedurally placed meshes is not visible in any
## source file, only in the running game.
##
## Usage (arguments go AFTER `--`):
##   godot --path . -s res://addons/agent_kit/dump_scene.gd -- --out=zfight_dump
##     --scene=res://levels/a.tscn   scene to dump (default: the project's main scene)
##     --out=DIR                     output folder (default: user://agent_kit/dump)
##     --rect=x0,z0,x1,z1            only geometry inside this world-space rectangle on the XZ plane
##     --y=y0,y1                     only geometry inside this height range
##     --skip=grass,npc              skip nodes whose path contains one of these (case-insensitive)
##     --settle=N                    frames the node count must stay unchanged before dumping (default 30)
##     --mm-max=N                    skip MultiMeshes with more instances than this (default 6000: grass, leaves)
##
## Run it WITH a window if the scene uses MultiMeshInstance3D: with --headless the engine does not keep MultiMesh
## instance transforms, so those instances are skipped (a warning says how many).
## Skipped by design: hidden nodes, skinned meshes, shadow-only casters, distance-faded LODs, non-triangle surfaces.
##
## Output: DIR/triangles.bin (raw vertex / index / colour buffers) + DIR/surfaces.json (one record per mesh surface).

var _out := ""
var _scene := ""
var _rect := Rect2(-1.0e9, -1.0e9, 2.0e9, 2.0e9)
var _y0 := -1.0e9
var _y1 := 1.0e9
var _settle := 30
var _mm_max := 6000
var _skip: PackedStringArray = []


func _initialize() -> void:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out = a.trim_prefix("--out=")
		elif a.begins_with("--scene="):
			_scene = a.trim_prefix("--scene=")
		elif a.begins_with("--rect="):
			var p := a.trim_prefix("--rect=").split_floats(",")
			if p.size() == 4:
				_rect = Rect2(p[0], p[1], p[2] - p[0], p[3] - p[1])
		elif a.begins_with("--y="):
			var q := a.trim_prefix("--y=").split_floats(",")
			if q.size() == 2:
				_y0 = q[0]
				_y1 = q[1]
		elif a.begins_with("--skip="):
			_skip = a.trim_prefix("--skip=").to_lower().split(",", false)
		elif a.begins_with("--settle="):
			_settle = maxi(int(a.trim_prefix("--settle=")), 1)
		elif a.begins_with("--mm-max="):
			_mm_max = int(a.trim_prefix("--mm-max="))
	if _scene == "":
		_scene = String(ProjectSettings.get_setting("application/run/main_scene", ""))
	if _out == "":
		_out = "user://agent_kit/dump"
	if _out.begins_with("res://") or _out.begins_with("user://"):
		_out = ProjectSettings.globalize_path(_out)
	var ps: PackedScene = null
	if _scene != "":
		ps = load(_scene) as PackedScene
	if ps == null:
		printerr("DUMP_ERROR cannot load scene '%s'" % _scene)
		quit(2)
		return
	var scene := ps.instantiate()
	root.add_child(scene)
	current_scene = scene
	create_timer(900.0).timeout.connect(func() -> void: quit(125))  # watchdog
	_run.call_deferred()


func _mat_desc(m: Material) -> String:
	if m == null:
		return "-"
	if m.resource_name != "":
		return m.resource_name
	if m.resource_path != "" and not m.resource_path.contains("::"):
		return m.resource_path.get_file()
	if m is ShaderMaterial and (m as ShaderMaterial).shader != null:
		return "shader:" + (m as ShaderMaterial).shader.resource_path.get_file() + "#" + str(m.get_instance_id() % 100000)
	if m is BaseMaterial3D:
		var s := m as BaseMaterial3D
		var tx := s.albedo_texture
		return "std:%s%s" % [s.albedo_color.to_html(false),
			("," + tx.resource_path.get_file()) if tx != null and tx.resource_path != "" else ""]
	return m.get_class()


func _inside(ab: AABB) -> bool:
	var r := Rect2(ab.position.x, ab.position.z, maxf(ab.size.x, 0.001), maxf(ab.size.z, 0.001))
	if not _rect.intersects(r):
		return false
	return ab.position.y <= _y1 and ab.end.y >= _y0


func _mat_of(gi: GeometryInstance3D, mesh: Mesh, s: int) -> Material:
	if gi.material_override != null:
		return gi.material_override
	if gi is MeshInstance3D and (gi as MeshInstance3D).get_surface_override_material(s) != null:
		return (gi as MeshInstance3D).get_surface_override_material(s)
	return mesh.surface_get_material(s)


## [transparent, double_sided]
func _flags(mat: Material) -> Array:
	var transparent := false
	var double_sided := false
	if mat is BaseMaterial3D:
		transparent = (mat as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		double_sided = (mat as BaseMaterial3D).cull_mode == BaseMaterial3D.CULL_DISABLED
	elif mat is ShaderMaterial and (mat as ShaderMaterial).shader != null:
		var code := (mat as ShaderMaterial).shader.code
		double_sided = code.contains("cull_disabled")
		transparent = code.contains("blend_mix") and code.contains("depth_draw_never")
	return [transparent, double_sided]


func _mesh_name(m: Mesh) -> String:
	var path := m.resource_path
	var k := path.find("::")
	if k >= 0:
		path = path.left(k)
	return (m.resource_name + "|" + path.get_file()).left(96)


func _xf_array(g: Transform3D) -> Array:
	return [g.basis.x.x, g.basis.x.y, g.basis.x.z, g.basis.y.x, g.basis.y.y, g.basis.y.z,
		g.basis.z.x, g.basis.z.y, g.basis.z.z, g.origin.x, g.origin.y, g.origin.z]


func _skipped(path: String) -> bool:
	var low := path.to_lower()
	for s in _skip:
		if low.contains(s):
			return true
	return false


func _run() -> void:
	# Startup may be spread over many frames: wait until the geometry count has been stable for `_settle` frames.
	var before := -1
	var stable := 0
	for i in 1500:
		await process_frame
		var n := current_scene.find_children("*", "GeometryInstance3D", true, false).size()
		if n == before:
			stable += 1
			if stable >= _settle:
				break
		else:
			stable = 0
			before = n
	var headless := DisplayServer.get_name() == "headless"
	DirAccess.make_dir_recursive_absolute(_out)
	var f := FileAccess.open(_out.path_join("triangles.bin"), FileAccess.WRITE)
	if f == null:
		printerr("DUMP_ERROR cannot write to '%s'" % _out)
		quit(2)
		return
	var records: Array = []
	var offset := 0
	var tris := 0
	var mm_instances := 0
	var mm_skipped := 0
	for n in current_scene.find_children("*", "GeometryInstance3D", true, false):
		var gi := n as GeometryInstance3D
		if not gi.is_visible_in_tree() or gi.layers == 0 or gi.visibility_range_begin > 0.0 \
				or gi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue
		var node_path := str(current_scene.get_path_to(gi))
		if _skipped(node_path):
			continue
		var mesh: Mesh = null
		var xfs: Array = []
		if gi is MeshInstance3D:
			var mi := gi as MeshInstance3D
			if mi.mesh == null or mi.skin != null:
				continue
			mesh = mi.mesh
			if not _inside(mi.global_transform * mi.get_aabb()):
				continue
			xfs.append(mi.global_transform)
		elif gi is MultiMeshInstance3D:
			var mmi := gi as MultiMeshInstance3D
			var mm := mmi.multimesh
			if mm == null or mm.mesh == null or mm.transform_format != MultiMesh.TRANSFORM_3D:
				continue
			var cnt := mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
			if cnt == 0 or cnt > _mm_max:
				continue
			if headless:
				mm_skipped += cnt
				continue
			mesh = mm.mesh
			var mab := mesh.get_aabb()
			for i in cnt:
				var xf := mmi.global_transform * mm.get_instance_transform(i)
				if _inside(xf * mab):
					xfs.append(xf)
			if xfs.is_empty():
				continue
			mm_instances += xfs.size()
		else:
			continue
		var xfl: Array = []
		for xf: Transform3D in xfs:
			xfl.append(_xf_array(xf))
		for s in mesh.get_surface_count():
			if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
				continue
			var arr: Array = mesh.surface_get_arrays(s)
			if arr.is_empty() or arr[Mesh.ARRAY_VERTEX] == null:
				continue
			var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			if v.is_empty():
				continue
			var ix := PackedInt32Array()
			if arr[Mesh.ARRAY_INDEX] != null:
				ix = arr[Mesh.ARRAY_INDEX]
			var c := PackedColorArray()
			if arr[Mesh.ARRAY_COLOR] != null:
				c = arr[Mesh.ARRAY_COLOR]
			var mat := _mat_of(gi, mesh, s)
			var fl := _flags(mat)
			var bv := v.to_byte_array()
			var bi := ix.to_byte_array()
			var bc := c.to_byte_array()
			f.store_buffer(bv)
			f.store_buffer(bi)
			f.store_buffer(bc)
			records.append({"path": node_path, "material": _mat_desc(mat), "surface": s, "nv": v.size(), "ni": ix.size(),
				"nc": c.size(), "offset": offset, "transparent": fl[0], "double_sided": fl[1],
				"multimesh": gi is MultiMeshInstance3D, "mesh": _mesh_name(mesh), "xforms": xfl})
			offset += bv.size() + bi.size() + bc.size()
			tris += ((ix.size() if not ix.is_empty() else v.size()) / 3) * xfs.size()
	f.close()
	var jf := FileAccess.open(_out.path_join("surfaces.json"), FileAccess.WRITE)
	jf.store_string(JSON.stringify({"format": 1, "scene": _scene, "headless": headless,
		"godot": Engine.get_version_info()["string"], "multimesh_instances_skipped": mm_skipped, "surfaces": records}))
	jf.close()
	if mm_skipped > 0:
		print("DUMP_WARNING %d MultiMesh instances skipped: run without --headless to include them" % mm_skipped)
	print("DUMP_SAVED %s surfaces=%d triangles=%d multimesh_instances=%d bytes=%d" % [
		_out, records.size(), tris, mm_instances, offset])
	quit()
