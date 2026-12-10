extends Node
## Goblins scattered around the whole world.
## Add this to a plain Node in your main scene. It picks spots all over the world (the same spots for a given game; a few in every
## square), but a goblin only EXISTS while you are within render_distance of its spot. Walk away and it is removed, come back
## and it is there again. A goblin you kill stays dead (its spot stays empty) for respawn_after_death seconds.
## Every enemy that is already placed in your scene is removed when the game starts (one of them is used as the template).
## Goblin camps are separate (goblin_camps.gd).

@export var enemy_scene: PackedScene                   # leave empty to copy the enemy already in the scene
@export var terrain: Node                              # the ground_chunks node (leave empty to find it)
@export var player: Node3D                             # leave empty to use the node in group "player"
@export var cell_size := 150.0                         # the world is divided into squares of this size
@export_range(0.0, 1.0) var spawn_chance := 0.0        # chance that a square holds a lone goblin (0: goblins live only in goblin camps)
@export var render_distance := 170.0                   # a goblin only exists while you are this close to its spot
@export var despawn_distance := 220.0                  # ...and is removed again once you are further than this
@export var min_start_distance := 110.0                # no goblins this close to the world origin / your start
@export var respawn_after_death := 240.0               # seconds a killed goblin's spot stays empty
@export var max_spawns_per_check := 2                  # keeps the game smooth: at most this many goblins are created at once
@export var type_weights := {"goblin": 0.72, "goblin_runt": 0.16, "goblin_brute": 0.12}   # which enemy types appear and how often (names from enemy.gd's ENEMY_TYPES)
@export var world_seed := 0                            # 0 = different spots every time you play; any other number = the same spots

var _template: PackedScene
var _template_node: Node3D
var _active := {}                                      # square -> goblin
var _dead_until := {}                                  # square -> time it may spawn again
var _timer := 0.5
var _seed := 0


func _ready() -> void:
	add_to_group("enemy_spawner")
	_seed = world_seed if world_seed != 0 else randi()
	_resolve.call_deferred()


func _resolve() -> void:
	if enemy_scene != null:
		_template = enemy_scene
	for e in get_tree().get_nodes_in_group("enemy"):
		if _template == null and _template_node == null:
			if e.scene_file_path != "":
				_template = load(e.scene_file_path) as PackedScene
			else:
				_template_node = e.duplicate() as Node3D
		e.queue_free()                                  # nothing is pre-placed any more
	if _template == null and _template_node == null:
		push_warning("enemy_spawner: no enemy_scene set and no enemy found in the scene to copy")


func _process(delta: float) -> void:
	if _template == null and _template_node == null:
		return
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = 0.5
	var p := _get_player()
	var t := _get_terrain()
	if p == null or t == null:
		return
	var now := Time.get_ticks_msec() / 1000.0
	var pp := p.global_position
	# 1. remove goblins that are far away, note the ones that died
	for key in _active.keys():
		var g = _active[key]
		if g == null or not is_instance_valid(g) or g.is_queued_for_deletion():
			_active.erase(key)
			continue
		if g.get("is_dead") == true:
			_dead_until[key] = now + respawn_after_death
			_active.erase(key)                          # the body fades and removes itself
			continue
		var d := Vector2(g.global_position.x - pp.x, g.global_position.z - pp.z).length()
		if d > despawn_distance:
			g.queue_free()
			_active.erase(key)
	# 2. create goblins for squares that came within render_distance
	var made := 0
	var c0 := Vector2i(floori((pp.x - render_distance) / cell_size), floori((pp.z - render_distance) / cell_size))
	var c1 := Vector2i(floori((pp.x + render_distance) / cell_size), floori((pp.z + render_distance) / cell_size))
	for i in range(c0.x, c1.x + 1):
		for j in range(c0.y, c1.y + 1):
			var key := Vector2i(i, j)
			if _active.has(key) or (_dead_until.has(key) and float(_dead_until[key]) > now):
				continue
			var rng := RandomNumberGenerator.new()
			rng.seed = hash(Vector3i(_seed, i, j))
			if rng.randf() > spawn_chance:
				continue
			var x := (float(i) + rng.randf_range(0.1, 0.9)) * cell_size
			var z := (float(j) + rng.randf_range(0.1, 0.9)) * cell_size
			if Vector2(x - pp.x, z - pp.z).length() > render_distance:
				continue
			if made >= max_spawns_per_check:
				return
			if _try_spawn(key, x, z, rng.randf() * TAU, p, t):
				made += 1


func _try_spawn(key: Vector2i, x: float, z: float, yaw: float, p: Node3D, t: Node) -> bool:
	if Vector2(x, z).length() < min_start_distance:
		return false
	if t.has_method("is_wet_at") and t.call("is_wet_at", x, z, 3.0):
		return false                                    # not in water, beside a river, or in a camp
	var h: float = t.call("height_at", x, z)
	var slope := absf(float(t.call("height_at", x + 2.0, z)) - float(t.call("height_at", x - 2.0, z))) + absf(float(t.call("height_at", x, z + 2.0)) - float(t.call("height_at", x, z - 2.0)))
	if slope > 3.0:
		return false
	# only when the real ground exists there (so it doesn't fall through): ask the physics world
	var space := p.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, h + 30.0, z), Vector3(x, h - 30.0, z))
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return false
	var e: Node3D = null
	if _template != null:
		e = _template.instantiate() as Node3D
	else:
		e = _template_node.duplicate() as Node3D
	if e.get("auto_respawn") != null:
		e.set("auto_respawn", false)                    # it is removed after it dies, not revived where it started
	var trng := RandomNumberGenerator.new()
	trng.seed = hash(key) ^ int(Time.get_ticks_msec())
	if e.get("enemy_type") != null:
		e.set("enemy_type", _pick_type(trng))
		e.set("stat_seed", int(trng.randi() | 1))
	get_parent().add_child(e)
	e.global_position = (hit["position"] as Vector3) + Vector3(0.0, 0.4, 0.0)
	e.rotation.y = yaw
	_active[key] = e
	return true


func _get_player() -> Node3D:
	if player and is_instance_valid(player):
		return player
	player = get_tree().get_first_node_in_group("player") as Node3D
	return player


func _get_terrain() -> Node:
	if terrain and is_instance_valid(terrain):
		return terrain
	for n in get_tree().root.find_children("*", "Node", true, false):
		if n.has_method("height_at"):
			terrain = n
			break
	return terrain


func _pick_type(rng: RandomNumberGenerator) -> String:
	var total := 0.0
	for k in type_weights:
		total += float(type_weights[k])
	var r := rng.randf() * total
	for k in type_weights:
		r -= float(type_weights[k])
		if r <= 0.0:
			return String(k)
	return "goblin"
