extends Node3D
## Demo scene for the z-fight scan. Everything is built from code, the way a procedural level would be, with one
## deliberate case per grade. Expected result of dump_scene.gd + zfight_scan.py:
##
##   CoplanarDecal     same plane as the floor, other material          -> TIGHT
##   NearDecal         2 mm above the floor                              -> NEAR
##   WideDecal         10 mm above the floor                             -> WIDE
##   SameMaterial      same plane, same material as the floor            -> ignored (looks identical whichever wins)
##   CoveredDecal      same plane, but a plate 5 cm above hides it       -> dropped as covered
##   Crate             a box resting on the floor                        -> not reported (faces point away from each other)
##   DoubleSidedCard   a downward-facing, double-sided card on the floor -> BACK TO BACK
##   Tiles (MultiMesh) three coplanar tiles                              -> TIGHT (only when run with a window)
##
## For --keys and --click: M opens and closes a menu, and its button paints the crate red.

var _menu: CanvasLayer = null
var _crate_mat: StandardMaterial3D = null


func _ready() -> void:
	var floor_mat := _mat("floor", Color(0.55, 0.55, 0.5))
	_plane("Floor", Vector3.ZERO, Vector2(30, 14), floor_mat)
	_plane("CoplanarDecal", Vector3(-9, 0.0, 0), Vector2(1.5, 1.5), _mat("red", Color(0.85, 0.2, 0.2)))
	_plane("NearDecal", Vector3(-6, 0.002, 0), Vector2(1.5, 1.5), _mat("blue", Color(0.2, 0.35, 0.85)))
	_plane("WideDecal", Vector3(-3, 0.010, 0), Vector2(1.5, 1.5), _mat("green", Color(0.2, 0.7, 0.3)))
	_plane("SameMaterial", Vector3(0, 0.0, 0), Vector2(1.5, 1.5), floor_mat)
	_plane("CoveredDecal", Vector3(3, 0.0, 0), Vector2(1.5, 1.5), _mat("yellow", Color(0.9, 0.8, 0.2)))
	_plane("CoverPlate", Vector3(3, 0.05, 0), Vector2(2.0, 2.0), _mat("plate", Color(0.3, 0.3, 0.32)))

	var crate := MeshInstance3D.new()
	crate.name = "Crate"
	var box := BoxMesh.new()
	_crate_mat = _mat("wood", Color(0.6, 0.42, 0.25))
	box.material = _crate_mat
	crate.mesh = box
	crate.position = Vector3(6, 0.5, 0)
	add_child(crate)

	var card_mat := _mat("card", Color(0.8, 0.3, 0.75))
	card_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var card := _plane("DoubleSidedCard", Vector3(9, 0.0, 0), Vector2(1.5, 1.5), card_mat)
	card.rotation.x = PI  # faces down, lying exactly on the floor

	var tile := PlaneMesh.new()
	tile.size = Vector2(0.8, 0.8)
	tile.material = _mat("tile", Color(0.95, 0.55, 0.15))
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = tile
	mm.instance_count = 3
	for i in 3:
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, Vector3(-9 + i * 1.5, 0.0, 4)))
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "Tiles"
	mmi.multimesh = mm
	add_child(mmi)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-55, 30, 0)
	sun.shadow_enabled = true
	add_child(sun)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.62, 0.74, 0.86)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.8, 0.85, 0.9)
	env.ambient_light_energy = 0.6
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	add_child(we)
	var cam := Camera3D.new()
	cam.name = "Camera"
	cam.position = Vector3(0, 9, 13)
	add_child(cam)
	cam.look_at(Vector3(0, 0, 1))
	cam.make_current()
	_build_menu()


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and not key.echo and key.keycode == KEY_M:
		_menu.visible = not _menu.visible


func _build_menu() -> void:
	_menu = CanvasLayer.new()
	_menu.name = "Menu"
	_menu.visible = false
	add_child(_menu)
	var panel := Panel.new()
	panel.name = "Panel"
	panel.position = Vector2(480, 240)
	panel.size = Vector2(320, 160)
	_menu.add_child(panel)
	var button := Button.new()
	button.name = "PaintCrate"
	button.text = "Paint the crate red"
	button.position = Vector2(40, 50)
	button.size = Vector2(240, 60)
	button.pressed.connect(func() -> void: _crate_mat.albedo_color = Color(0.9, 0.1, 0.1))
	panel.add_child(button)


func _mat(mat_name: String, colour: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.resource_name = mat_name
	m.albedo_color = colour
	return m


func _plane(node_name: String, pos: Vector3, size: Vector2, mat: Material) -> MeshInstance3D:
	var pm := PlaneMesh.new()
	pm.size = size
	pm.material = mat
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = pm
	mi.position = pos
	add_child(mi)
	return mi
