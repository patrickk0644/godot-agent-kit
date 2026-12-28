extends Node3D
## Demo scene for --hitch. Every 1.5 seconds it stalls the main thread for a known time, in this order, over and over:
##
##   30 ms                          -> below the default threshold of 50 ms, not reported
##   60 ms                          -> HITCH
##   120 ms, and 50 nodes are added -> HITCH with nodes=+50 (they are freed again at the next stall)

const STALLS_MS: Array[int] = [30, 60, 120]
const EVERY_S := 1.5

var _wait := EVERY_S
var _next := 0
var _spawned: Node = null


func _ready() -> void:
	var cam := Camera3D.new()
	cam.name = "Camera"
	add_child(cam)


func _process(delta: float) -> void:
	_wait -= delta
	if _wait > 0.0:
		return
	_wait += EVERY_S
	if _spawned != null:
		_spawned.queue_free()
		_spawned = null
	var ms := STALLS_MS[_next]
	_next = (_next + 1) % STALLS_MS.size()
	OS.delay_msec(ms)
	if ms == 120:
		_spawned = Node.new()
		_spawned.name = "Spawned"
		for i in 49:
			_spawned.add_child(Node.new())
		add_child(_spawned)
