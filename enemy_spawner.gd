extends Node
## Spawns enemies at random spots near the player instead of having them placed in the scene.
## Add this to a plain Node in your main scene. On start it takes the enemy that is already in the scene as the template
## (or use the enemy_scene slot), removes every pre-placed enemy, and from then on keeps `max_enemies` alive near you.
## Any enemy that ends up further than despawn_distance from the player is removed at once.

@export var enemy_scene: PackedScene                   # leave empty to copy the enemy already in the scene
@export var terrain: Node                              # the ground_chunks node (leave empty to find a node with height_at)
@export var player: Node3D                             # leave empty to use the node in group "player"
@export var max_enemies := 1                           # how many living enemies to keep around you
@export var min_spawn_distance := 25.0                 # never closer than this to the player (metres)
@export var max_spawn_distance := 60.0                 # never further than this
@export var despawn_distance := 90.0                   # any enemy further away than this is removed immediately
@export var respawn_delay := 20.0                      # seconds after one DIES before a new one appears somewhere else
@export var despawn_replace_delay := 3.0               # seconds before a replacement appears after one is removed for being too far away
@export var min_spot_change := 30.0                    # a new enemy never appears within this distance of where the last one appeared
@export var spawn_on_land_only := true                 # skip spots that are in water
@export var remove_corpses := true                     # dead enemies are also cleaned up once they are far away

var _template: PackedScene
var _template_node: Node3D                             # fallback copy when the placed enemy is not its own scene file
var _timer := 0.5
var _check := 0.0
var _last_alive := 0
var _removed_far := false
var _last_spot := Vector3(1e9, 0.0, 1e9)


func _ready() -> void:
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
		e.queue_free()                                  # nothing is pre-spawned any more
	if _template == null and _template_node == null:
		push_warning("enemy_spawner: no enemy_scene set and no enemy found in the scene to copy")


func _process(delta: float) -> void:
	if _template == null and _template_node == null:
		return
	var p := _get_player()
	if p == null:
		return
	_check -= delta
	if _check <= 0.0:
		_check = 0.25
		_despawn_far(p)
	var alive := _alive_count()
	if alive < _last_alive and not _removed_far:
		_timer = respawn_delay                          # one died: nothing new for a good while
	_removed_far = false
	_last_alive = alive
	_timer -= delta
	if _timer > 0.0:
		return
	if _alive_count() >= max_enemies:
		_timer = 0.5
		return
	if _spawn_near(p):
		_timer = 0.3
	else:
		_timer = 0.2                                    # no good spot found, try again soon


func _get_player() -> Node3D:
	if player and is_instance_valid(player):
		return player
	player = get_tree().get_first_node_in_group("player") as Node3D
	return player


func _terrain() -> Node:
	if terrain and is_instance_valid(terrain):
		return terrain
	for n in get_tree().root.find_children("*", "Node", true, false):
		if n.has_method("height_at"):
			terrain = n
			break
	return terrain


func _alive_count() -> int:
	var c := 0
	for e in get_tree().get_nodes_in_group("enemy"):
		if e.is_queued_for_deletion():
			continue
		if e.get("is_dead") != true:
			c += 1
	return c


func _despawn_far(p: Node3D) -> void:
	var limit2 := despawn_distance * despawn_distance
	for e in get_tree().get_nodes_in_group("enemy"):
		var n := e as Node3D
		if n == null or n.is_queued_for_deletion():
			continue
		if n.get("is_dead") == true and not remove_corpses:
			continue
		var d := n.global_position - p.global_position
		d.y = 0.0
		if d.length_squared() > limit2:
			if n.get("is_dead") != true:
				_removed_far = true
				_timer = maxf(_timer, despawn_replace_delay)
			n.queue_free()


func _spawn_near(p: Node3D) -> bool:
	var t := _terrain()
	for i in 12:
		var ang := randf() * TAU
		var dist := randf_range(min_spawn_distance, max_spawn_distance)
		var x := p.global_position.x + cos(ang) * dist
		var z := p.global_position.z + sin(ang) * dist
		var y := p.global_position.y
		if Vector2(x - _last_spot.x, z - _last_spot.z).length() < min_spot_change:
			continue
		if t != null:
			if spawn_on_land_only and t.has_method("water_depth_at") and float(t.call("water_depth_at", x, z)) > 0.0:
				continue
			y = float(t.call("height_at", x, z))
		var e: Node3D = null
		if _template != null:
			e = _template.instantiate() as Node3D
		else:
			e = _template_node.duplicate() as Node3D
		if e.get("auto_respawn") != null:
			e.set("auto_respawn", false)                # it is removed after it dies, not revived where it started
		get_parent().add_child(e)
		_last_spot = Vector3(x, y, z)
		e.global_position = Vector3(x, y + 0.5, z)
		e.rotation.y = randf() * TAU
		return true
	return false
