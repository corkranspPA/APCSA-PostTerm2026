extends Node3D
## Goblin encampments around the world.
## Attach this to a plain Node3D in your main scene (one per game). It asks the terrain where the camp clearings are (the ground
## is flattened there by ground_chunks.gd), and builds each camp only while you are within build_distance: a straw-covered
## ground, a campfire, tents, a chest (with room for loot later), wooden walls with gates, and a group of goblins who guard it.
## Walk away and the whole camp is removed again; come back and it is rebuilt. Goblins that you killed stay dead for a while.
##
## Models: tent.glb, chest.glb and straw_ground.glb in the project folder are used automatically. For the campfire and the
## wooden walls, drop your models in the slots below or name them campfire.glb / wooden_wall.glb in the project folder; if
## there are none, a simple campfire and a log palisade are built in code.

@export var terrain: Node                              # the ground_chunks node (leave empty to find it)
@export var player: Node3D                             # leave empty to use the node in group "player"
@export var enemy_scene: PackedScene                   # the goblin; leave empty to copy the enemy that is in the scene
@export_group("Models")
@export var tent_scene: PackedScene
@export var chest_scene: PackedScene
@export var straw_scene: PackedScene
@export var campfire_scene: PackedScene
@export var wall_scene: PackedScene
@export var rocks_scene: PackedScene                     # the campfire's stones (leave empty to load rocks.glb)
@export var log_scene: PackedScene                       # the campfire's logs and the log seats round it (leave empty to load log.glb)
@export_group("Distances")
@export var build_distance := 320.0                    # a camp (and its goblins) exists only while you are this close
@export var remove_distance := 400.0                   # ...and is removed again once you are further than this
@export_group("Camp look")
@export var tent_scale := 1.3
@export var chest_scale := 1.0
@export var straw_scale := 1.0                         # the straw tile is about 11 m wide; camps tile it 2x2 or 3x3
@export var wall_height := 3.2
@export var wall_panel_length := 4.5
@export var campfire_light := true
@export var props_enabled := true                       # extra camp detail: barrels, crates, weapon racks, drying meat, bedrolls, bones, torches, banners, cooking pot
@export_range(0.0, 3.0) var prop_density := 1.5        # how much extra detail each camp gets
@export_group("Goblins")
@export var goblins_small := Vector2i(2, 3)            # goblins in a small / medium / large camp (min, max)
@export var goblins_medium := Vector2i(4, 5)
@export var goblins_large := Vector2i(6, 7)
@export var type_weights := {"goblin": 0.78, "goblin_runt": 0.14, "goblin_brute": 0.08}   # enemy types in a camp (names from enemy.gd's ENEMY_TYPES)
@export var leader_type := "goblin_leader"            # the rare giant archer who can warp through shadow ("" for none)
@export_range(0.0, 1.0) var leader_chance := 0.1       # chance a camp has one: about one camp in ten
@export var chief_type := "goblin_chief"                 # a large camp has one of these; a medium camp sometimes has a brute (set to "" for none)
@export var leash := 70.0                              # a goblin that chases you this far from its camp gives up and goes home
@export var camp_respawn_time := 600.0                 # seconds before a goblin you killed is back at its camp

const _TENT_PATHS := ["res://tent.glb"]
const _CHEST_PATHS := ["res://chest.glb"]
const _STRAW_PATHS := ["res://straw_ground.glb"]
const _FIRE_PATHS := ["res://campfire.glb", "res://camp_fire.glb", "res://campfire.tscn", "res://fire_pit.glb"]
const _WALL_PATHS := ["res://wooden_wall.glb", "res://wooden_walls.glb", "res://wall.glb", "res://palisade.glb", "res://wooden_fence.glb", "res://fence.glb"]

var _tent: PackedScene
var _chest: PackedScene
var _straw: PackedScene
var _fire: PackedScene
var _wall: PackedScene
var _enemy: PackedScene
var _warned_enemy := false
var _retry := 0.0
var _enemy_node: Node3D
var _active := {}                                      # camp key -> {root, goblins, lights, site}
var _dead := {}                                        # camp key -> {goblin index: time it comes back}
var _timer := 0.5
var _t := 0.0
var _glow_tex: GradientTexture2D
var _fx_ramp_fire: GradientTexture1D
var _fx_ramp_smoke: GradientTexture1D
var _bark: StandardMaterial3D
var _fire_mat: StandardMaterial3D
var _smoke_mat: StandardMaterial3D
var _stone_mat: StandardMaterial3D
var _rock_parts: Array = []                           # [{mesh, aabb}] from rocks.glb
var _log_part: Mesh = null
var _log_box := AABB()
var _log_mesh: ArrayMesh
var _rail_mesh: BoxMesh


func _ready() -> void:
	_tent = _pick(tent_scene, _TENT_PATHS)
	_chest = _pick(chest_scene, _CHEST_PATHS)
	_straw = _pick(straw_scene, _STRAW_PATHS)
	_fire = _pick(campfire_scene, _FIRE_PATHS)
	_wall = _pick(wall_scene, _WALL_PATHS)
	_load_fire_models()
	_make_resources()
	_resolve_enemy.call_deferred()


func _pick(slot: PackedScene, paths: Array) -> PackedScene:
	if slot != null:
		return slot
	for p in paths:
		if ResourceLoader.exists(p):
			return load(p) as PackedScene
	# not in the project root: look through every folder for a file with the same name
	for p in paths:
		var found := _find_file("res://", String(p).get_file(), 0)
		if found != "":
			return load(found) as PackedScene
	if paths.size() > 0:
		push_warning("goblin_camps: could not find %s anywhere in the project; using the built-in stand-in or skipping it" % String(paths[0]).get_file())
	return null


func _find_file(dir_path: String, file_name: String, depth: int) -> String:
	if depth > 6:
		return ""
	var d := DirAccess.open(dir_path)
	if d == null:
		return ""
	for f in d.get_files():
		var n := f.trim_suffix(".import")
		if n.to_lower() == file_name.to_lower():
			return dir_path.path_join(n)
	for sub in d.get_directories():
		if sub.begins_with("."):
			continue
		var r := _find_file(dir_path.path_join(sub), file_name, depth + 1)
		if r != "":
			return r
	return ""


func _resolve_enemy() -> void:
	if enemy_scene != null:
		_enemy = enemy_scene
		return
	for sp in get_tree().get_nodes_in_group("enemy_spawner"):
		if sp.get("_template") != null:
			_enemy = sp.get("_template") as PackedScene
			return
		if sp.get("_template_node") != null:
			_enemy_node = (sp.get("_template_node") as Node3D).duplicate() as Node3D
			return
	var e := get_tree().get_first_node_in_group("enemy")
	if e == null:
		for n in ["enemy.tscn", "goblin.tscn", "Enemy.tscn", "Goblin.tscn"]:
			var found := _find_file("res://", n, 0)
			if found != "":
				_enemy = load(found) as PackedScene
				return
		if not _warned_enemy:
			_warned_enemy = true
			push_warning("goblin_camps: no enemy_scene set and no enemy found to copy; camps will have no goblins. Set enemy_scene in the inspector.")
		return
	if e.scene_file_path != "":
		_enemy = load(e.scene_file_path) as PackedScene
	else:
		_enemy_node = e.duplicate() as Node3D


func _process(delta: float) -> void:
	_t += delta
	if _enemy == null and _enemy_node == null:
		_retry += delta
		if _retry > 1.0:
			_retry = 0.0
			_resolve_enemy()
	for k in _active:
		var d: Dictionary = _active[k]
		for li in d["lights"]:
			var l: OmniLight3D = li
			if is_instance_valid(l):
				l.light_energy = 2.2 * (0.82 + 0.1 * sin(_t * 13.1 + l.position.x) + 0.08 * sin(_t * 7.3 + 1.7) + 0.06 * sin(_t * 23.0))
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = 0.6
	if terrain == null:
		for n in get_tree().root.find_children("*", "Node", true, false):
			if n.has_method("camp_sites_near"):
				terrain = n
				break
		if terrain == null:
			return
	if player == null or not is_instance_valid(player):
		player = get_tree().get_first_node_in_group("player") as Node3D
		if player == null:
			return
	var pp := player.global_position
	_track_deaths()
	for st in terrain.call("camp_sites_near", pp.x, pp.z, build_distance):
		var site: PackedFloat32Array = st
		var key := Vector2i(int(site[0]), int(site[1]))
		if _active.has(key):
			continue
		if Vector2(site[0] - pp.x, site[1] - pp.z).length() > build_distance:
			continue
		if not _ground_ready(site):
			continue
		if _enemy == null and _enemy_node == null:
			_resolve_enemy()
			if _enemy == null and _enemy_node == null:
				continue                                       # wait for the goblin to be found: a camp is never built empty
		_build(key, site)
	for key in _active.keys():
		var s: PackedFloat32Array = (_active[key] as Dictionary)["site"]
		if Vector2(s[0] - pp.x, s[1] - pp.z).length() > remove_distance:
			_remove(key)


## True once the real ground under the camp exists (so nothing is built hanging in the air or falls through).
func _ground_ready(site: PackedFloat32Array) -> bool:
	var space := player.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(Vector3(site[0], site[2] + 40.0, site[1]), Vector3(site[0], site[2] - 40.0, site[1]))
	return not space.intersect_ray(q).is_empty()


func _track_deaths() -> void:
	for key in _active:
		var d: Dictionary = _active[key]
		var gl: Array = d["goblins"]
		for i in gl.size():
			var g = gl[i]
			if g != null and is_instance_valid(g) and g.get("is_dead") == true:
				if not _dead.has(key):
					_dead[key] = {}
				(_dead[key] as Dictionary)[i] = Time.get_ticks_msec() / 1000.0 + camp_respawn_time


func _remove(key: Vector2i) -> void:
	_track_deaths()
	var d: Dictionary = _active[key]
	var root: Node = d["root"]
	if is_instance_valid(root):
		root.queue_free()
	_active.erase(key)


# ---------------------------------------------------------------- building a camp
func _build(key: Vector2i, site: PackedFloat32Array) -> void:
	var gy := site[2]
	var radius := site[3]
	var kind := int(site[4])
	var yaw := site[5]
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(key)
	var root := Node3D.new()
	root.name = "GoblinCamp_%d_%d" % [key.x, key.y]
	root.position = Vector3(site[0], gy, site[1])
	add_child(root)
	var lights: Array = []
	var solid: Array = []                              # [local position, clear radius] of things goblins must not stand in

	# ---- straw ground
	if _straw != null:
		var probe := _straw.instantiate() as Node3D
		var ab := _aabb(probe)
		probe.free()
		var base := maxf(maxf(ab.size.x, ab.size.z), 0.5)
		var rw := radius - 4.5                                   # the wooden walls stand here: the straw stays inside them
		var tile := clampf(rw / 4.5, 3.0, base * straw_scale)     # smaller tiles than before, so they follow the circle of the wall
		var sc := tile / base
		var n := clampi(ceili(rw * 2.0 / tile), 2, 11)
		for i in n:
			for j in n:
				var cx := (float(i) - float(n - 1) * 0.5) * tile
				var cz := (float(j) - float(n - 1) * 0.5) * tile
				if Vector2(cx, cz).length() + tile * 0.7072 > rw - 0.2:
					continue                                      # this tile would stick out through the wall
				var s := _straw.instantiate() as Node3D
				s.scale = Vector3.ONE * sc
				s.position = Vector3(cx, 0.04, cz)
				s.rotation.y = float(rng.randi_range(0, 3)) * PI * 0.5
				root.add_child(s)
				_far_cull(s, build_distance * 1.3)

	# ---- campfire in the middle
	var fire := _make_campfire()
	root.add_child(fire)
	if campfire_light:
		var l := OmniLight3D.new()
		l.position = Vector3(0, 1.3, 0)
		l.light_color = Color(1.0, 0.62, 0.28)
		l.light_energy = 2.2
		l.omni_range = 18.0
		l.shadow_enabled = false
		root.add_child(l)
		lights.append(l)
	solid.append([Vector2.ZERO, 2.2])
	# ---- tents in a ring, doors toward the fire
	var tent_count := 2 if kind == 0 else (3 if kind == 1 else 4)
	var tent_ring := radius * 0.42
	var tent_pos: Array = []
	for i in tent_count:
		var a := yaw + TAU * (float(i) + rng.randf_range(-0.12, 0.12)) / float(tent_count)
		var p := Vector2(cos(a), sin(a)) * tent_ring
		tent_pos.append(p)
		solid.append([p, 3.6 * tent_scale])
		if _tent != null:
			var tn := _tent.instantiate() as Node3D
			tn.scale = Vector3.ONE * tent_scale
			tn.position = Vector3(p.x, 0.0, p.y)
			tn.rotation.y = atan2(-p.x, -p.y)
			root.add_child(tn)
			_add_box_collider(tn, _aabb(tn))
			_far_cull(tn, build_distance * 1.2)

	# ---- chest(s), tucked between tents
	var chest_count := 2 if kind == 2 else 1
	for i in chest_count:
		var a2 := yaw + TAU * (float(i) + 0.5) / float(maxi(tent_count, 1)) + float(i) * PI
		var cp := Vector2(cos(a2), sin(a2)) * radius * 0.3
		solid.append([cp, 1.6])
		if _chest != null:
			var ch := _chest.instantiate() as Node3D
			ch.scale = Vector3.ONE * chest_scale
			ch.position = Vector3(cp.x, 0.0, cp.y)
			ch.rotation.y = atan2(-cp.x, -cp.y)
			root.add_child(ch)
			_hide_vfx(ch)
			var body := _add_box_collider(ch, _aabb(ch))
			ch.add_to_group("loot_chest")
			ch.set_meta("loot", [])                    # put items here later (an Array of whatever your inventory uses)
			ch.set_meta("opened", false)
			if body != null:
				body.set_meta("chest", ch)
			_far_cull(ch, build_distance * 1.0)

	# ---- the small things that make a camp look lived in
	if props_enabled:
		_build_props(root, rng, radius, kind, yaw, solid, tent_pos)

	# ---- wooden walls (a full ring with gates on big camps, broken barricades on small ones)
	_build_walls(root, rng, radius - 4.5, kind, yaw)

	# ---- the goblins
	var gcount := _goblin_count(kind, rng)
	var goblins: Array = []
	var dead_for: Dictionary = _dead.get(key, {})
	var now := Time.get_ticks_msec() / 1000.0
	for i in gcount:
		goblins.append(null)
		if dead_for.has(i) and float(dead_for[i]) > now:
			continue
		var gp := Vector2.ZERO
		for attempt in 10:
			var ang := rng.randf() * TAU
			var rr := rng.randf_range(2.6, radius * 0.5)
			gp = Vector2(cos(ang), sin(ang)) * rr
			var clear := true
			for sd in solid:
				if gp.distance_to(sd[0]) < float(sd[1]) + 0.9:
					clear = false
					break
			if clear:
				break
		var g := _spawn_goblin()
		if g == null:
			continue
		g.set("auto_respawn", false)
		g.set("leash_radius", leash)
		if g.get("enemy_type") != null:
			g.set("enemy_type", _camp_type(rng, i, int(site[4])))
			g.set("stat_seed", int(rng.randi() | 1))
		root.add_child(g)
		var wp := root.to_global(Vector3(gp.x, 0.8, gp.y))
		g.global_position = wp
		g.set("home_position", Vector3(wp.x, wp.y - 0.8, wp.z))
		var look := Vector3(root.global_position.x, wp.y, root.global_position.z)
		if wp.distance_to(look) > 0.5:
			g.look_at(look, Vector3.UP)
		goblins[i] = g
	_active[key] = {"root": root, "goblins": goblins, "lights": lights, "site": site}


# ---------------------------------------------------------------- camp props
var _pm := {}                                          # shared prop materials

func _pmat(name: String, col: Color, rough := 0.9, emit := 0.0) -> StandardMaterial3D:
	if _pm.has(name):
		return _pm[name]
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = rough
	if emit > 0.0:
		m.emission_enabled = true
		m.emission = col
		m.emission_energy_multiplier = emit
	_pm[name] = m
	return m


func _add_mesh(root: Node3D, mesh: Mesh, mat: Material, pos: Vector3, rot := Vector3.ZERO, sc := Vector3.ONE) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	mi.scale = sc
	mi.visibility_range_end = build_distance * 0.7
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if pos.distance_to(Vector3.ZERO) > 12.0 else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	root.add_child(mi)
	return mi


func _cyl(r_top: float, r_bot: float, h: float, seg := 10) -> CylinderMesh:
	var c := CylinderMesh.new()
	c.top_radius = r_top
	c.bottom_radius = r_bot
	c.height = h
	c.radial_segments = seg
	c.rings = 1
	return c


func _box(x: float, y: float, z: float) -> BoxMesh:
	var b := BoxMesh.new()
	b.size = Vector3(x, y, z)
	return b


func _sph(r: float, seg := 10) -> SphereMesh:
	var m := SphereMesh.new()
	m.radius = r
	m.height = r * 2.0
	m.radial_segments = seg
	m.rings = seg / 2
	return m


## A free spot in the camp: between the fire and the walls, clear of tents and other props.
func _free_spot(rng: RandomNumberGenerator, solid: Array, rmin: float, rmax: float, clear: float) -> Variant:
	for attempt in 14:
		var a := rng.randf() * TAU
		var r := rng.randf_range(rmin, rmax)
		var p := Vector2(cos(a), sin(a)) * r
		var ok := true
		for sd in solid:
			if p.distance_to(sd[0]) < float(sd[1]) + clear:
				ok = false
				break
		if ok:
			return p
	return null


func _ground_y(root: Node3D, p: Vector2) -> float:
	if terrain != null and terrain.has_method("height_at"):
		return float(terrain.call("height_at", root.global_position.x + p.x, root.global_position.z + p.y)) - root.global_position.y
	return 0.0


var _pbody: StaticBody3D


## Solid shapes for the camp's props (one body per camp), so you and the goblins can't walk through them.
func _coll_box(pos: Vector3, size: Vector3, yaw := 0.0) -> void:
	if _pbody == null:
		return
	var cs := CollisionShape3D.new()
	var b := BoxShape3D.new()
	b.size = size
	cs.shape = b
	cs.transform = Transform3D(Basis(Vector3.UP, yaw), pos + Vector3(0, size.y * 0.5, 0))
	_pbody.add_child(cs)


func _coll_cyl(pos: Vector3, r: float, h: float) -> void:
	if _pbody == null:
		return
	var cs := CollisionShape3D.new()
	var c := CylinderShape3D.new()
	c.radius = r
	c.height = h
	cs.shape = c
	cs.position = pos + Vector3(0, h * 0.5, 0)
	_pbody.add_child(cs)


func _build_props(root: Node3D, rng: RandomNumberGenerator, radius: float, kind: int, yaw: float, solid: Array, tent_pos: Array) -> void:
	_pbody = StaticBody3D.new()
	_pbody.collision_layer = 1
	root.add_child(_pbody)
	_add_fire_hazard(root)
	var wood := _pmat("wood", Color(0.36, 0.24, 0.14))
	var dark_wood := _pmat("dark_wood", Color(0.22, 0.15, 0.09))
	var iron := _pmat("iron", Color(0.18, 0.18, 0.2), 0.55)
	var cloth := _pmat("cloth", Color(0.45, 0.12, 0.1))
	var hide := _pmat("hide", Color(0.5, 0.36, 0.22))
	var bone := _pmat("bone", Color(0.86, 0.82, 0.7))
	var dirt := _pmat("dirt", Color(0.16, 0.11, 0.07, 0.7), 1.0)
	dirt.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dirt.albedo_texture = _glow_tex                          # soft-edged, so it reads as worn ground rather than a disc
	var meat := _pmat("meat", Color(0.55, 0.16, 0.12), 0.6)
	var flame := _pmat("flame", Color(1.0, 0.55, 0.15), 0.5, 3.0)
	var d := prop_density
	# --- trampled earth round the fire and in front of each tent (flat dark discs)
	var patch_mesh := PlaneMesh.new()
	patch_mesh.size = Vector2(2.2, 2.2)
	_add_mesh(root, patch_mesh, dirt, Vector3(0, 0.09, 0), Vector3.ZERO, Vector3(3.2, 1.0, 3.2))
	for tp in tent_pos:
		var q: Vector2 = (tp as Vector2) * 0.62
		_add_mesh(root, patch_mesh, dirt, Vector3(q.x, 0.09, q.y), Vector3(0, rng.randf() * TAU, 0), Vector3(2.0 + rng.randf() * 0.6, 1.0, 1.6))
	# --- the cooking pot, sitting on the ground beside the fire
	var pp := Vector2(1.9, 1.2).rotated(yaw)
	solid.append([pp, 1.0])
	var pg := _ground_y(root, pp)
	for i in 5:                                              # a ring of stones round its base
		var sa := TAU * float(i) / 5.0
		_add_mesh(root, _sph(0.13, 6), _pmat("pot_stone", Color(0.34, 0.33, 0.31), 0.9), Vector3(pp.x + cos(sa) * 0.36, pg + 0.07, pp.y + sin(sa) * 0.36), Vector3.ZERO, Vector3(1.0, 0.6, 1.0))
	_coll_cyl(Vector3(pp.x, pg, pp.y), 0.45, 0.72)
	_add_mesh(root, _sph(0.38, 12), iron, Vector3(pp.x, pg + 0.3, pp.y), Vector3.ZERO, Vector3(1.0, 0.8, 1.0))
	_add_mesh(root, _cyl(0.36, 0.36, 0.06, 12), iron, Vector3(pp.x, pg + 0.5, pp.y))
	_add_mesh(root, _cyl(0.31, 0.31, 0.03, 12), _pmat("stew", Color(0.35, 0.22, 0.1), 0.4), Vector3(pp.x, pg + 0.52, pp.y))
	# --- barrels and crates: little clusters
	var clusters := clampi(int(round((2.0 + float(kind)) * d)), 0, 8)
	for c in clusters:
		var p = _free_spot(rng, solid, radius * 0.28, radius * 0.62, 1.4)
		if p == null:
			continue
		solid.append([p, 1.1])
		var g := _ground_y(root, p)
		var nb := rng.randi_range(1, 3)
		for i in nb:
			var o := Vector2(rng.randf_range(-0.7, 0.7), rng.randf_range(-0.7, 0.7))
			var bp := Vector3(p.x + o.x, g, p.y + o.y)
			if rng.randf() < 0.55:
				_coll_cyl(bp, 0.38, 0.9)
				_add_mesh(root, _cyl(0.38, 0.34, 0.9, 12), wood, bp + Vector3(0, 0.45, 0))      # barrel
				for hy in [0.22, 0.68]:
					_add_mesh(root, _cyl(0.405, 0.4, 0.05, 12), iron, bp + Vector3(0, hy, 0))
				_add_mesh(root, _cyl(0.33, 0.33, 0.02, 12), dark_wood, bp + Vector3(0, 0.9, 0))
			else:
				var sz := rng.randf_range(0.55, 0.85)
				var cyaw := rng.randf() * TAU
				_coll_box(bp, Vector3(sz, sz, sz), cyaw)
				var cr := _add_mesh(root, _box(sz, sz, sz), wood, bp + Vector3(0, sz * 0.5, 0), Vector3(0, cyaw, 0))
				for sl in 2:                                                                  # slats
					_add_mesh(cr, _box(sz * 1.04, 0.06, 0.06), dark_wood, Vector3(0, (float(sl) - 0.5) * sz * 0.6, sz * 0.5))
				if rng.randf() < 0.4:
					_add_mesh(root, _box(sz * 0.7, sz * 0.7, sz * 0.7), wood, bp + Vector3(0.05, sz + sz * 0.35, 0), Vector3(0, rng.randf() * TAU, 0))
		# a sack or two
		if rng.randf() < 0.7:
			var sp := Vector3(p.x + 0.9, g + 0.28, p.y - 0.5)
			_add_mesh(root, _sph(0.34, 8), hide, sp, Vector3.ZERO, Vector3(1.0, 0.85, 0.8))
	# --- weapon racks: two posts, a bar, spears and clubs leaning
	var racks := clampi(int(round(float(kind + 1) * d)), 0, 5)
	for r in racks:
		var p = _free_spot(rng, solid, radius * 0.35, radius * 0.6, 1.6)
		if p == null:
			continue
		solid.append([p, 1.3])
		var g := _ground_y(root, p)
		var rr := Node3D.new()
		rr.position = Vector3(p.x, g, p.y)
		rr.rotation.y = rng.randf() * TAU
		root.add_child(rr)
		_coll_box(Vector3(p.x, g, p.y), Vector3(1.8, 1.6, 0.35), rr.rotation.y)
		for sx in [-0.8, 0.8]:
			_add_mesh(rr, _cyl(0.06, 0.07, 1.5, 6), dark_wood, Vector3(sx, 0.75, 0))
		_add_mesh(rr, _cyl(0.05, 0.05, 1.7, 6), wood, Vector3(0, 1.25, 0), Vector3(0, 0, PI * 0.5))
		_add_mesh(rr, _cyl(0.05, 0.05, 1.7, 6), wood, Vector3(0, 0.7, 0), Vector3(0, 0, PI * 0.5))
		for w in rng.randi_range(2, 4):
			var wx := -0.65 + float(w) * 0.4
			if rng.randf() < 0.6:
				_add_mesh(rr, _cyl(0.018, 0.022, 1.9, 5), wood, Vector3(wx, 1.0, 0.1), Vector3(0.12, 0, 0))
				_add_mesh(rr, _cyl(0.0, 0.05, 0.22, 5), iron, Vector3(wx, 1.97, 0.1), Vector3(0.12, 0, 0))          # spear head
			else:
				_add_mesh(rr, _cyl(0.07, 0.03, 0.8, 6), dark_wood, Vector3(wx, 1.0, 0.12), Vector3(0.1, 0, 0))     # club
	# --- a meat drying rack
	if kind >= 1 or rng.randf() < 0.5:
		var p = _free_spot(rng, solid, radius * 0.3, radius * 0.55, 2.0)
		if p != null:
			solid.append([p, 1.5])
			var g := _ground_y(root, p)
			var rr := Node3D.new()
			rr.position = Vector3(p.x, g, p.y)
			rr.rotation.y = rng.randf() * TAU
			root.add_child(rr)
			_coll_box(Vector3(p.x, g, p.y), Vector3(2.2, 2.1, 0.4), rr.rotation.y)
			for sx in [-1.0, 1.0]:
				_add_mesh(rr, _cyl(0.06, 0.08, 2.1, 6), dark_wood, Vector3(sx, 1.05, 0))
			_add_mesh(rr, _cyl(0.05, 0.05, 2.2, 6), wood, Vector3(0, 2.0, 0), Vector3(0, 0, PI * 0.5))
			for m in 5:
				var mx := -0.8 + float(m) * 0.4
				var ln := rng.randf_range(0.4, 0.8)
				_add_mesh(rr, _cyl(0.06, 0.1, ln, 6), meat, Vector3(mx, 2.0 - ln * 0.5, 0.0))
	# --- bedrolls beside the tents
	for tp in tent_pos:
		if rng.randf() < 0.7 * minf(d, 1.0):
			var q: Vector2 = (tp as Vector2).normalized() * ((tp as Vector2).length() * 0.55) + Vector2(rng.randf_range(-1.4, 1.4), rng.randf_range(-1.4, 1.4))
			var g := _ground_y(root, q)
			var ang := rng.randf() * TAU
			_add_mesh(root, _box(0.8, 0.1, 1.9), cloth, Vector3(q.x, g + 0.08, q.y), Vector3(0, ang, 0))
			_add_mesh(root, _cyl(0.12, 0.12, 0.8, 8), hide, Vector3(q.x, g + 0.16, q.y) + Vector3(sin(ang), 0, cos(ang)) * 0.85, Vector3(0, ang, PI * 0.5))
	# --- bones and skulls: a pile or two, and skulls on spikes toward the edge
	var piles := clampi(int(round(float(kind + 1) * d)), 0, 6)
	for b in piles:
		var p = _free_spot(rng, solid, radius * 0.3, radius * 0.7, 0.8)
		if p == null:
			continue
		var g := _ground_y(root, p)
		for i in rng.randi_range(4, 8):
			var bpos := Vector3(p.x + rng.randf_range(-0.5, 0.5), g + 0.05, p.y + rng.randf_range(-0.5, 0.5))
			_add_mesh(root, _cyl(0.03, 0.03, rng.randf_range(0.25, 0.5), 5), bone, bpos, Vector3(PI * 0.5, rng.randf() * TAU, rng.randf_range(-0.3, 0.3)))
		_add_mesh(root, _sph(0.14, 8), bone, Vector3(p.x, g + 0.12, p.y), Vector3.ZERO, Vector3(1.0, 0.9, 1.1))
	var skulls := clampi(int(round((2.0 + float(kind) * 2.0) * d)), 0, 10)
	for s in skulls:
		var a := yaw + TAU * float(s) / float(maxi(skulls, 1)) + 0.3
		var p := Vector2(cos(a), sin(a)) * (radius - 6.5)
		var g := _ground_y(root, p)
		var h := rng.randf_range(1.4, 2.0)
		_coll_cyl(Vector3(p.x, g, p.y), 0.12, h)
		_add_mesh(root, _cyl(0.03, 0.05, h, 5), dark_wood, Vector3(p.x, g + h * 0.5, p.y))
		_add_mesh(root, _sph(0.15, 8), bone, Vector3(p.x, g + h + 0.1, p.y), Vector3(0, a, 0), Vector3(0.9, 1.0, 1.1))
		_add_mesh(root, _box(0.16, 0.08, 0.12), bone, Vector3(p.x, g + h - 0.05, p.y) + Vector3(cos(a), 0, sin(a)) * -0.05)
	# --- torches along the wall (a glowing flame, no light: lights are expensive)
	var torches := clampi(int(round((3.0 + float(kind) * 2.0) * d)), 0, 12)
	for t in torches:
		var a := yaw + TAU * (float(t) + 0.5) / float(maxi(torches, 1))
		var p := Vector2(cos(a), sin(a)) * (radius - 8.0)
		var g := _ground_y(root, p)
		_coll_cyl(Vector3(p.x, g, p.y), 0.12, 1.8)
		_add_mesh(root, _cyl(0.04, 0.05, 1.8, 6), dark_wood, Vector3(p.x, g + 0.9, p.y))
		_add_mesh(root, _cyl(0.07, 0.04, 0.2, 6), iron, Vector3(p.x, g + 1.85, p.y))
		var fl := _add_mesh(root, _sph(0.11, 8), flame, Vector3(p.x, g + 2.0, p.y), Vector3.ZERO, Vector3(0.8, 1.5, 0.8))
		fl.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# --- a banner on a tall pole (large camps)
	if kind >= 1:
		var p := Vector2(cos(yaw + 0.8), sin(yaw + 0.8)) * radius * 0.5
		var g := _ground_y(root, p)
		_coll_cyl(Vector3(p.x, g, p.y), 0.2, 4.2)
		_add_mesh(root, _cyl(0.07, 0.09, 4.2, 6), dark_wood, Vector3(p.x, g + 2.1, p.y))
		_add_mesh(root, _box(0.05, 1.3, 0.9), cloth, Vector3(p.x, g + 3.4, p.y + 0.5), Vector3(0, yaw, 0))
		_add_mesh(root, _sph(0.14, 8), bone, Vector3(p.x, g + 4.3, p.y), Vector3.ZERO, Vector3(0.9, 1.0, 1.1))
		solid.append([p, 1.0])
	# --- stumps and a chopping block with an axe
	var sp = _free_spot(rng, solid, radius * 0.3, radius * 0.6, 1.0)
	if sp != null:
		var g := _ground_y(root, sp)
		_coll_cyl(Vector3(sp.x, g, sp.y), 0.36, 0.5)
		_add_mesh(root, _cyl(0.32, 0.36, 0.5, 10), wood, Vector3(sp.x, g + 0.25, sp.y))
		_add_mesh(root, _cyl(0.025, 0.03, 0.8, 5), dark_wood, Vector3(sp.x + 0.12, g + 0.85, sp.y), Vector3(0, 0, 0.7))
		_add_mesh(root, _box(0.22, 0.14, 0.03), iron, Vector3(sp.x + 0.38, g + 1.08, sp.y), Vector3(0, 0, 0.7))

	_build_extra_props(root, rng, radius, kind, yaw, solid)


## More camp life: a feast table with benches, firewood stacks, hay bales, a prisoner cage, a loot pile, a forge and anvil, sharpened stakes and
## scattered clutter. All of it solid.
func _build_extra_props(root: Node3D, rng: RandomNumberGenerator, radius: float, kind: int, yaw: float, solid: Array) -> void:
	var wood := _pmat("wood", Color(0.36, 0.24, 0.14))
	var dark_wood := _pmat("dark_wood", Color(0.22, 0.15, 0.09))
	var iron := _pmat("iron", Color(0.18, 0.18, 0.2), 0.55)
	var stone := _pmat("camp_stone", Color(0.38, 0.37, 0.36), 0.95)
	var hay := _pmat("hay", Color(0.72, 0.6, 0.28), 1.0)
	var gold := _pmat("coin", Color(0.9, 0.7, 0.15), 0.35)
	var cloth := _pmat("cloth", Color(0.45, 0.12, 0.1))
	var hide := _pmat("hide", Color(0.5, 0.36, 0.22))
	var bone := _pmat("bone", Color(0.86, 0.82, 0.7))
	var glow := _pmat("forge_glow", Color(1.0, 0.45, 0.1), 0.5, 3.0)
	var d := prop_density
	# --- a feast table with a bench each side, plates and mugs
	if kind >= 1 or rng.randf() < 0.6:
		var p = _free_spot(rng, solid, radius * 0.3, radius * 0.55, 2.4)
		if p != null:
			solid.append([p, 2.2])
			var g := _ground_y(root, p)
			var ty := rng.randf() * TAU
			var t := Node3D.new()
			t.position = Vector3(p.x, g, p.y)
			t.rotation.y = ty
			root.add_child(t)
			_add_mesh(t, _box(2.6, 0.1, 1.0), wood, Vector3(0, 0.82, 0))
			for lx in [-1.15, 1.15]:
				for lz in [-0.38, 0.38]:
					_add_mesh(t, _box(0.1, 0.8, 0.1), dark_wood, Vector3(lx, 0.4, lz))
			for sd in [-1.0, 1.0]:
				_add_mesh(t, _box(2.4, 0.08, 0.34), wood, Vector3(0, 0.46, sd * 0.85))
				for lx in [-1.0, 1.0]:
					_add_mesh(t, _box(0.08, 0.44, 0.08), dark_wood, Vector3(lx, 0.22, sd * 0.85))
			for i in 4:
				_add_mesh(t, _cyl(0.17, 0.17, 0.02, 10), iron, Vector3(-0.9 + float(i) * 0.6, 0.88, rng.randf_range(-0.25, 0.25)))
			for i in 3:
				_add_mesh(t, _cyl(0.06, 0.05, 0.12, 8), hide, Vector3(rng.randf_range(-1.1, 1.1), 0.93, rng.randf_range(-0.3, 0.3)))
			_coll_box(Vector3(p.x, g, p.y), Vector3(2.7, 0.95, 1.1), ty)
			_coll_box(Vector3(p.x, g, p.y) + Vector3(0, 0, 0), Vector3(2.5, 0.5, 2.2), ty)
	# --- firewood stacks: logs in a stack
	for st in clampi(int(round((1.0 + float(kind)) * d)), 0, 5):
		var p = _free_spot(rng, solid, radius * 0.4, radius * 0.66, 1.6)
		if p == null:
			continue
		solid.append([p, 1.2])
		var g := _ground_y(root, p)
		var sy := rng.randf() * TAU
		var node := Node3D.new()
		node.position = Vector3(p.x, g, p.y)
		node.rotation.y = sy
		root.add_child(node)
		for row in 3:
			for i in 3 - row:
				_add_mesh(node, _cyl(0.14, 0.14, 1.3, 8), wood, Vector3((float(i) - float(2 - row) * 0.5) * 0.3, 0.14 + float(row) * 0.26, 0), Vector3(PI * 0.5, 0, 0))
		_coll_box(Vector3(p.x, g, p.y), Vector3(0.95, 0.75, 1.3), sy)
	# --- hay bales
	for hb in clampi(int(round((1.0 + float(kind)) * d)), 0, 5):
		var p = _free_spot(rng, solid, radius * 0.45, radius * 0.7, 1.4)
		if p == null:
			continue
		solid.append([p, 1.1])
		var g := _ground_y(root, p)
		var hy := rng.randf() * TAU
		_add_mesh(root, _cyl(0.5, 0.5, 0.9, 12), hay, Vector3(p.x, g + 0.5, p.y), Vector3(PI * 0.5, hy, 0))
		_coll_cyl(Vector3(p.x, g, p.y), 0.55, 1.0)
		if rng.randf() < 0.5:
			_add_mesh(root, _cyl(0.5, 0.5, 0.9, 12), hay, Vector3(p.x + 0.4, g + 1.2, p.y + 0.1), Vector3(PI * 0.5, hy + 0.5, 0))
	# --- a prisoner cage (bars and a roof)
	if kind >= 1 and rng.randf() < 0.85:
		var p = _free_spot(rng, solid, radius * 0.4, radius * 0.62, 2.4)
		if p != null:
			solid.append([p, 1.8])
			var g := _ground_y(root, p)
			var cg := Node3D.new()
			cg.position = Vector3(p.x, g, p.y)
			cg.rotation.y = rng.randf() * TAU
			root.add_child(cg)
			for bx in 7:
				var o := -1.0 + float(bx) * (2.0 / 6.0)
				for sd in [-1.0, 1.0]:
					_add_mesh(cg, _cyl(0.03, 0.03, 1.9, 5), iron, Vector3(o, 0.95, sd * 1.0))
					_add_mesh(cg, _cyl(0.03, 0.03, 1.9, 5), iron, Vector3(sd * 1.0, 0.95, o))
			for hy in [0.05, 1.0, 1.9]:
				_add_mesh(cg, _box(2.1, 0.06, 0.06), iron, Vector3(0, hy, -1.0))
				_add_mesh(cg, _box(2.1, 0.06, 0.06), iron, Vector3(0, hy, 1.0))
				_add_mesh(cg, _box(0.06, 0.06, 2.1), iron, Vector3(-1.0, hy, 0))
				_add_mesh(cg, _box(0.06, 0.06, 2.1), iron, Vector3(1.0, hy, 0))
			_add_mesh(cg, _box(2.2, 0.12, 2.2), dark_wood, Vector3(0, 1.98, 0))
			_add_mesh(cg, _box(1.0, 0.04, 0.5), bone, Vector3(0.4, 0.04, 0.3))
			var cy: float = cg.rotation.y
			for sd in [-1.0, 1.0]:                                 # the bars are solid, the middle is open
				_coll_box(Vector3(p.x, g, p.y) + Vector3(sin(cy) * sd * 1.0, 0, cos(cy) * sd * 1.0), Vector3(2.1, 2.0, 0.12), cy)
				_coll_box(Vector3(p.x, g, p.y) + Vector3(cos(cy) * sd * 1.0, 0, -sin(cy) * sd * 1.0), Vector3(0.12, 2.0, 2.1), cy)
	# --- a loot pile: sacks and coins
	var lp = _free_spot(rng, solid, radius * 0.3, radius * 0.55, 1.4)
	if lp != null:
		solid.append([lp, 1.0])
		var g := _ground_y(root, lp)
		for i in 4:
			var o := Vector2(rng.randf_range(-0.5, 0.5), rng.randf_range(-0.5, 0.5))
			_add_mesh(root, _sph(0.3, 8), hide, Vector3(lp.x + o.x, g + 0.25, lp.y + o.y), Vector3.ZERO, Vector3(1.0, 0.85, 0.9))
		for i in 14:
			var o := Vector2(rng.randf_range(-0.7, 0.7), rng.randf_range(-0.7, 0.7))
			_add_mesh(root, _cyl(0.05, 0.05, 0.015, 8), gold, Vector3(lp.x + o.x, g + 0.03 + rng.randf() * 0.08, lp.y + o.y), Vector3(rng.randf_range(-0.3, 0.3), 0, rng.randf_range(-0.3, 0.3)))
		_coll_cyl(Vector3(lp.x, g, lp.y), 0.8, 0.6)
	# --- a forge: stone hearth with embers and an anvil
	if kind >= 1 or rng.randf() < 0.5:
		var p = _free_spot(rng, solid, radius * 0.4, radius * 0.65, 2.2)
		if p != null:
			solid.append([p, 1.8])
			var g := _ground_y(root, p)
			_add_mesh(root, _box(1.2, 0.8, 1.0), stone, Vector3(p.x, g + 0.4, p.y))
			_add_mesh(root, _box(1.0, 0.12, 0.8), glow, Vector3(p.x, g + 0.82, p.y))
			_add_mesh(root, _box(0.5, 1.6, 0.5), stone, Vector3(p.x, g + 1.4, p.y - 0.35))
			_coll_box(Vector3(p.x, g, p.y), Vector3(1.3, 2.2, 1.2))
			var ap := Vector2(p.x + 1.5, p.y + 0.3)
			var ag := _ground_y(root, ap)
			_add_mesh(root, _cyl(0.2, 0.24, 0.5, 8), dark_wood, Vector3(ap.x, ag + 0.25, ap.y))
			_add_mesh(root, _box(0.7, 0.18, 0.28), iron, Vector3(ap.x, ag + 0.6, ap.y))
			_add_mesh(root, _box(0.3, 0.12, 0.2), iron, Vector3(ap.x - 0.5, ag + 0.62, ap.y))
			_coll_cyl(Vector3(ap.x, ag, ap.y), 0.4, 0.8)
	# --- sharpened stakes: a few leaning crossed pairs near the edge
	for sk in clampi(int(round((3.0 + float(kind) * 3.0) * d)), 0, 14):
		var a := yaw + TAU * (float(sk) + rng.randf() * 0.5) / float(maxi(int(round((3.0 + float(kind) * 3.0) * d)), 1))
		var p := Vector2(cos(a), sin(a)) * (radius - 5.2)
		var g := _ground_y(root, p)
		for sd in [-1.0, 1.0]:
			_add_mesh(root, _cyl(0.0, 0.07, 1.8, 5), wood, Vector3(p.x, g + 0.85, p.y) + Vector3(-sin(a), 0, cos(a)) * sd * 0.12, Vector3(0, a, sd * 0.45))
		_coll_cyl(Vector3(p.x, g, p.y), 0.5, 1.5)
	# --- clutter: broken pots, scattered stones, a bucket, dropped bones
	for c in clampi(int(round(10.0 * d)), 0, 30):
		var p = _free_spot(rng, solid, radius * 0.2, radius * 0.72, 0.5)
		if p == null:
			continue
		var g := _ground_y(root, p)
		match rng.randi() % 4:
			0:
				_add_mesh(root, _cyl(0.16, 0.12, 0.22, 8), hide, Vector3(p.x, g + 0.11, p.y), Vector3(rng.randf_range(-0.4, 0.4), 0, rng.randf_range(-0.4, 0.4)))
			1:
				_add_mesh(root, _sph(rng.randf_range(0.1, 0.25), 6), stone, Vector3(p.x, g + 0.08, p.y), Vector3.ZERO, Vector3(1.2, 0.7, 1.0))
			2:
				_add_mesh(root, _cyl(0.17, 0.13, 0.28, 8), wood, Vector3(p.x, g + 0.14, p.y))
				_add_mesh(root, _cyl(0.175, 0.175, 0.02, 8), iron, Vector3(p.x, g + 0.27, p.y))
			3:
				_add_mesh(root, _cyl(0.025, 0.025, rng.randf_range(0.3, 0.6), 5), bone, Vector3(p.x, g + 0.04, p.y), Vector3(PI * 0.5, rng.randf() * TAU, 0))


func _goblin_count(kind: int, rng: RandomNumberGenerator) -> int:
	var r := goblins_small if kind == 0 else (goblins_medium if kind == 1 else goblins_large)
	return rng.randi_range(mini(r.x, r.y), maxi(r.x, r.y))


func _spawn_goblin() -> Node3D:
	if _enemy != null:
		return _enemy.instantiate() as Node3D
	if _enemy_node != null:
		return _enemy_node.duplicate() as Node3D
	return null


# ---------------------------------------------------------------- walls
func _build_walls(root: Node3D, rng: RandomNumberGenerator, rw: float, kind: int, yaw: float) -> void:
	var n := maxi(int(TAU * rw / wall_panel_length), 8)
	var present := PackedByteArray()
	present.resize(n)
	present.fill(1)
	if kind == 0:
		present.fill(0)
		for arc in 3:
			var start := rng.randi_range(0, n - 1)
			for k in rng.randi_range(3, 5):
				present[(start + k) % n] = 1
	elif kind == 1:
		var gate := rng.randi_range(0, n - 1)
		for k in 2:
			present[(gate + k) % n] = 0
		var broken := (gate + n / 2 + rng.randi_range(-3, 3) + n) % n
		for k in 2:
			present[(broken + k) % n] = 0
	else:
		var gate2 := rng.randi_range(0, n - 1)
		for k in 2:
			present[(gate2 + k) % n] = 0
			present[(gate2 + n / 2 + k) % n] = 0
	var plen := TAU * rw / float(n)
	var log_xf: Array = []
	var log_col: Array = []
	var rail_xf: Array = []
	for i in n:
		if present[i] == 0:
			continue
		var a := yaw + (float(i) + 0.5) * TAU / float(n)
		var centre := Vector3(cos(a) * rw, 0.0, sin(a) * rw)
		var th := atan2(-cos(a), -sin(a))
		var basis := Basis(Vector3.UP, th)
		var along := basis.x
		var inward := -Vector3(cos(a), 0.0, sin(a))
		# collision
		var body := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(plen, wall_height, 0.5)
		cs.shape = box
		body.add_child(cs)
		body.position = centre + Vector3(0, wall_height * 0.5, 0)
		body.rotation.y = th
		root.add_child(body)
		if _wall != null:
			var wn := _wall.instantiate() as Node3D
			var ab := _aabb(wn)
			var long_x := ab.size.x >= ab.size.z
			var length := maxf(ab.size.x, ab.size.z)
			var sc := plen / maxf(length, 0.01)
			wn.scale = Vector3.ONE * sc
			var rot := basis if long_x else basis * Basis(Vector3.UP, PI * 0.5)
			var cen := ab.get_center()
			wn.transform = Transform3D(rot * Basis.from_scale(Vector3.ONE * sc), centre + rot * (Vector3(-cen.x, -ab.position.y, -cen.z) * sc))
			root.add_child(wn)
			_far_cull(wn, build_distance * 1.2)
		else:
			var nlogs := int(plen / 0.36) + 1
			for k in nlogs:
				var off := (float(k) / float(nlogs - 1) - 0.5) * (plen - 0.3)
				var h := wall_height * rng.randf_range(0.88, 1.15)
				var tilt := Basis(Vector3(1, 0, 0), rng.randf_range(-0.04, 0.04)) * Basis(Vector3(0, 0, 1), rng.randf_range(-0.04, 0.04))
				var b2 := Basis(Vector3.UP, th + rng.randf_range(-0.1, 0.1)) * tilt
				log_xf.append(Transform3D(b2.scaled(Vector3(1.0, h / 3.2, 1.0)), centre + along * off + Vector3(0, -0.25, 0)))
				var c := rng.randf_range(0.8, 1.15)
				log_col.append(Color(c, c * 0.95, c * 0.9))
			for hh in [0.9, 2.0]:
				rail_xf.append(Transform3D(basis.scaled(Vector3(plen / 1.0, 1.0, 1.0)), centre + inward * 0.26 + Vector3(0, hh * wall_height / 3.2, 0)))
	if log_xf.size() > 0:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = _log_mesh
		mm.instance_count = log_xf.size()
		for i in log_xf.size():
			mm.set_instance_transform(i, log_xf[i])
			mm.set_instance_color(i, log_col[i])
		var mi := MultiMeshInstance3D.new()
		mi.multimesh = mm
		mi.visibility_range_end = build_distance * 1.2
		root.add_child(mi)
		var mr := MultiMesh.new()
		mr.transform_format = MultiMesh.TRANSFORM_3D
		mr.mesh = _rail_mesh
		mr.instance_count = rail_xf.size()
		for i in rail_xf.size():
			mr.set_instance_transform(i, rail_xf[i])
		var mri := MultiMeshInstance3D.new()
		mri.multimesh = mr
		mri.visibility_range_end = build_distance * 1.2
		root.add_child(mri)


# ---------------------------------------------------------------- campfire
## The campfire burns whoever stands in or against it (player and enemies), and its stones/logs are solid.
@export var campfire_damage := 6.0
func _add_fire_hazard(root: Node3D) -> void:
	_coll_cyl(Vector3(0, _ground_y(root, Vector2.ZERO), 0), 0.65, 0.5)
	var area := Area3D.new()
	area.collision_layer = 0
	area.collision_mask = 0xFFFFF
	area.monitoring = true
	var cs := CollisionShape3D.new()
	var c := CylinderShape3D.new()
	c.radius = 1.05
	c.height = 1.6
	cs.shape = c
	cs.position = Vector3(0, 0.8, 0)
	area.add_child(cs)
	var t := Timer.new()
	t.wait_time = 0.4
	t.autostart = true
	area.add_child(t)
	t.timeout.connect(func() -> void:
		if not is_instance_valid(area) or not area.is_inside_tree():
			return
		for b in area.get_overlapping_bodies():
			if b.get("is_dead") == true:
				continue
			if b.has_method("take_damage"):
				b.call("take_damage", campfire_damage * 0.4, area.global_position, null))
	root.add_child(area)


func _make_campfire() -> Node3D:
	var fire := Node3D.new()
	if _fire != null:
		var m := _fire.instantiate() as Node3D
		var ab := _aabb(m)
		var sc := 1.4 / maxf(maxf(ab.size.x, ab.size.z), 0.01)         # a campfire model is made about 1.4 m wide
		m.scale = Vector3.ONE * sc
		m.position = Vector3(-ab.get_center().x * sc, -ab.position.y * sc, -ab.get_center().z * sc)
		fire.add_child(m)
	else:
		if not _rock_parts.is_empty():
			_build_model_fire(fire)
		else:
			_build_basic_fire(fire)
	fire.add_child(_particles(28, 0.95, Vector3(0, 0.25, 0), 0.28, Vector3(0, 1, 0), 18.0, 0.7, 1.5, Vector3(0, 1.4, 0), 0.7, 1.4, _fx_ramp_fire, _fire_mat, 1.0))
	fire.add_child(_particles(12, 3.6, Vector3(0, 0.9, 0), 0.25, Vector3(0, 1, 0), 14.0, 0.8, 1.4, Vector3(0.25, 0.3, 0.1), 1.2, 2.6, _fx_ramp_smoke, _smoke_mat, 1.6))
	fire.add_child(_particles(7, 1.7, Vector3(0, 0.5, 0), 0.2, Vector3(0, 1, 0), 40.0, 1.2, 2.6, Vector3(0, -0.8, 0), 0.07, 0.14, _fx_ramp_fire, _fire_mat, 0.2))
	return fire


func _particles(amount: int, life: float, pos: Vector3, rad: float, dir: Vector3, spread: float, vmin: float, vmax: float, grav: Vector3, smin: float, smax: float, ramp: GradientTexture1D, mat: StandardMaterial3D, quad: float) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.position = pos
	p.local_coords = false
	p.visibility_aabb = AABB(Vector3(-6, -2, -6), Vector3(12, 14, 12))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = rad
	pm.direction = dir
	pm.spread = spread
	pm.initial_velocity_min = vmin
	pm.initial_velocity_max = vmax
	pm.gravity = grav
	pm.scale_min = smin
	pm.scale_max = smax
	pm.color_ramp = ramp
	p.process_material = pm
	var qm := QuadMesh.new()
	qm.size = Vector2(quad, quad)
	qm.material = mat
	p.draw_pass_1 = qm
	return p


func _make_resources() -> void:
	var g := Gradient.new()
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	_glow_tex = GradientTexture2D.new()
	_glow_tex.gradient = g
	_glow_tex.fill = GradientTexture2D.FILL_RADIAL
	_glow_tex.fill_from = Vector2(0.5, 0.5)
	_glow_tex.fill_to = Vector2(1.0, 0.5)
	_glow_tex.width = 64
	_glow_tex.height = 64
	var fr := Gradient.new()
	fr.colors = PackedColorArray([Color(1.0, 0.9, 0.45, 0.0), Color(1.0, 0.7, 0.25, 0.95), Color(1.0, 0.3, 0.05, 0.7), Color(0.3, 0.05, 0.0, 0.0)])
	fr.offsets = PackedFloat32Array([0.0, 0.2, 0.65, 1.0])
	_fx_ramp_fire = GradientTexture1D.new()
	_fx_ramp_fire.gradient = fr
	var sr := Gradient.new()
	sr.colors = PackedColorArray([Color(0.3, 0.3, 0.3, 0.0), Color(0.35, 0.35, 0.35, 0.32), Color(0.5, 0.5, 0.5, 0.0)])
	sr.offsets = PackedFloat32Array([0.0, 0.25, 1.0])
	_fx_ramp_smoke = GradientTexture1D.new()
	_fx_ramp_smoke.gradient = sr
	_fire_mat = StandardMaterial3D.new()
	_fire_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_fire_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_fire_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	_fire_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	_fire_mat.vertex_color_use_as_albedo = true
	_fire_mat.albedo_texture = _glow_tex
	_fire_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_smoke_mat = StandardMaterial3D.new()
	_smoke_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_smoke_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_smoke_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	_smoke_mat.vertex_color_use_as_albedo = true
	_smoke_mat.albedo_texture = _glow_tex
	_smoke_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_bark = StandardMaterial3D.new()
	_bark.albedo_color = Color(0.36, 0.25, 0.15)
	_bark.roughness = 1.0
	_bark.vertex_color_use_as_albedo = true
	_stone_mat = StandardMaterial3D.new()
	_stone_mat.albedo_color = Color(0.32, 0.31, 0.3)
	_stone_mat.roughness = 1.0
	# one palisade log: a rough cylinder with a sharpened point
	_log_mesh = ArrayMesh.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.19
	cyl.bottom_radius = 0.21
	cyl.height = 3.0
	cyl.radial_segments = 7
	cyl.rings = 1
	cyl.cap_top = false
	cyl.cap_bottom = false
	var ca := cyl.get_mesh_arrays()
	var cv: PackedVector3Array = ca[Mesh.ARRAY_VERTEX]
	for i in cv.size():
		cv[i] += Vector3(0, 1.5, 0)
	ca[Mesh.ARRAY_VERTEX] = cv
	_log_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, ca)
	var cone := CylinderMesh.new()
	cone.top_radius = 0.0
	cone.bottom_radius = 0.19
	cone.height = 0.5
	cone.radial_segments = 7
	cone.rings = 1
	cone.cap_bottom = false
	var ka := cone.get_mesh_arrays()
	var kv: PackedVector3Array = ka[Mesh.ARRAY_VERTEX]
	for i in kv.size():
		kv[i] += Vector3(0, 3.25, 0)
	ka[Mesh.ARRAY_VERTEX] = kv
	_log_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, ka)
	_log_mesh.surface_set_material(0, _bark)
	_log_mesh.surface_set_material(1, _bark)
	_rail_mesh = BoxMesh.new()
	_rail_mesh.size = Vector3(1.0, 0.14, 0.12)
	_rail_mesh.material = _bark


# ---------------------------------------------------------------- helpers
func _aabb(n: Node) -> AABB:
	var found := false
	var res := AABB()
	var stack: Array = [[n, Transform3D.IDENTITY]]
	while stack.size() > 0:
		var it: Array = stack.pop_back()
		var node: Node = it[0]
		var xf: Transform3D = it[1]
		if node is Node3D and node != n:
			xf = xf * (node as Node3D).transform
		if node is MeshInstance3D and (node as MeshInstance3D).mesh != null and (node as Node3D).visible:
			var bb: AABB = xf * (node as MeshInstance3D).mesh.get_aabb()
			if found:
				res = res.merge(bb)
			else:
				res = bb
				found = true
		for c in node.get_children():
			stack.append([c, xf])
	return res


func _add_box_collider(model: Node3D, ab: AABB) -> StaticBody3D:
	if ab.size == Vector3.ZERO:
		return null
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = ab.size
	cs.shape = box
	cs.position = ab.get_center()
	body.add_child(cs)
	model.add_child(body)
	return body


func _far_cull(n: Node, dist: float) -> void:
	var stack: Array = [n]
	while stack.size() > 0:
		var node: Node = stack.pop_back()
		if node is GeometryInstance3D:
			(node as GeometryInstance3D).visibility_range_end = dist
		for c in node.get_children():
			stack.append(c)


## The chest's model includes a white "magic mist" box that is not meant to be seen; hide it.
func _hide_vfx(n: Node) -> void:
	var stack: Array = [n]
	while stack.size() > 0:
		var node: Node = stack.pop_back()
		if node is Node3D and node.name.to_lower().begins_with("vfx"):
			(node as Node3D).visible = false
		for c in node.get_children():
			stack.append(c)


func _camp_type(rng: RandomNumberGenerator, i: int, kind: int) -> String:
	if i == 0 and leader_type != "" and rng.randf() < leader_chance:
		return leader_type
	if i == 0 and kind == 2 and chief_type != "":
		return chief_type
	if i == 0 and kind == 1 and rng.randf() < 0.5:
		return "goblin_brute"
	var total := 0.0
	for k in type_weights:
		total += float(type_weights[k])
	var r := rng.randf() * total
	for k in type_weights:
		r -= float(type_weights[k])
		if r <= 0.0:
			return String(k)
	return "goblin"


func _load_fire_models() -> void:
	var rs := _pick(rocks_scene, ["res://rocks.glb"])
	if rs != null:
		var inst := rs.instantiate()
		for m in inst.find_children("*", "MeshInstance3D", true, false):
			var mi := m as MeshInstance3D
			if mi.mesh != null:
				_rock_parts.append({"mesh": mi.mesh, "aabb": mi.mesh.get_aabb()})
		inst.free()
	var ls := _pick(log_scene, ["res://log.glb"])
	if ls != null:
		var inst := ls.instantiate()
		for m in inst.find_children("*", "MeshInstance3D", true, false):
			var mi := m as MeshInstance3D
			if mi.mesh != null:
				_log_part = _simplify(mi.mesh, 1200)
				_log_box = mi.mesh.get_aabb()
				break
		inst.free()


## A mesh with its middle at the origin, so it can be turned and placed by its centre.
func _centred(mesh: Mesh, box: AABB, sc: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.scale = Vector3.ONE * sc
	mi.position = -box.get_center() * sc
	return mi


## The campfire built from your own models: a ring of rocks.glb stones round a heap of log.glb logs on a bed of ash.
func _build_model_fire(fire: Node3D) -> void:
	var n := 10
	for i in n:
		var a := TAU * float(i) / float(n)
		var part: Dictionary = _rock_parts[(i * 3) % _rock_parts.size()]
		var box: AABB = part["aabb"]
		var sc := 1.5 / maxf(maxf(box.size.x, box.size.z), 0.01) * 0.55         # each stone is about 0.8 m across
		var pivot := Node3D.new()
		pivot.position = Vector3(cos(a) * 0.82, -box.position.y * sc * 0.65 + 0.0, sin(a) * 0.82)
		pivot.rotation.y = -a + 0.4 * sin(float(i) * 2.3)
		var mi := MeshInstance3D.new()
		mi.mesh = part["mesh"] as Mesh
		mi.scale = Vector3(sc, sc * (0.9 + 0.2 * sin(float(i))), sc)
		pivot.add_child(mi)
		fire.add_child(pivot)
	var ash := MeshInstance3D.new()
	var dm := CylinderMesh.new()
	dm.top_radius = 0.62
	dm.bottom_radius = 0.66
	dm.height = 0.05
	ash.mesh = dm
	var am := StandardMaterial3D.new()
	am.albedo_color = Color(0.05, 0.04, 0.035)
	am.roughness = 1.0
	ash.material_override = am
	ash.position = Vector3(0, 0.03, 0)
	fire.add_child(ash)
	if _log_part != null:
		var lsc := 2.4                                     # the log model is small: this makes it about 1.1 m long
		for i in 5:
			var a := TAU * float(i) / 5.0 + 0.3
			var dirv := Vector3(-cos(a) * 0.7, 0.45, -sin(a) * 0.7).normalized()      # from the outer end up toward the middle
			var pivot := Node3D.new()
			pivot.position = Vector3(cos(a) * 0.4, 0.3, sin(a) * 0.4)
			pivot.basis = Basis.looking_at(dirv, Vector3.UP)
			pivot.add_child(_centred(_log_part, _log_box, lsc))
			fire.add_child(pivot)
		# log seats lying round the fire
		for i in 3:
			var a := TAU * float(i) / 3.0 + 1.0
			var pivot := Node3D.new()
			pivot.position = Vector3(cos(a) * 2.3, _log_box.size.y * lsc * 0.8 * 0.5, sin(a) * 2.3)
			pivot.rotation.y = -a + PI * 0.5
			pivot.add_child(_centred(_log_part, _log_box, lsc * 1.4))
			fire.add_child(pivot)


func _build_basic_fire(fire: Node3D) -> void:
	for i in 9:
		var a := TAU * float(i) / 9.0
		var st := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = 0.2
		sm.height = 0.3
		sm.radial_segments = 8
		sm.rings = 4
		st.mesh = sm
		st.material_override = _stone_mat
		st.position = Vector3(cos(a) * 0.75, 0.1, sin(a) * 0.75)
		st.scale = Vector3(1.0 + 0.3 * sin(a * 3.0), 0.8, 0.9)
		fire.add_child(st)
	for i in 4:
		var lg := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.09
		cm.bottom_radius = 0.1
		cm.height = 1.1
		cm.radial_segments = 6
		lg.mesh = cm
		lg.material_override = _bark
		var a2 := TAU * float(i) / 4.0 + 0.4
		lg.position = Vector3(cos(a2) * 0.18, 0.2, sin(a2) * 0.18)
		lg.rotation = Vector3(0.0, -a2, deg_to_rad(72.0))
		fire.add_child(lg)
	var ash := MeshInstance3D.new()
	var dm := CylinderMesh.new()
	dm.top_radius = 0.6
	dm.bottom_radius = 0.65
	dm.height = 0.05
	ash.mesh = dm
	var am := StandardMaterial3D.new()
	am.albedo_color = Color(0.05, 0.04, 0.035)
	am.roughness = 1.0
	ash.material_override = am
	ash.position = Vector3(0, 0.03, 0)
	fire.add_child(ash)


## Makes a copy of a mesh with fewer triangles (the log model is a very detailed scan). Picks the first level of detail at or under the target.
func _simplify(mesh: Mesh, target_tris: int) -> Mesh:
	var im := ImporterMesh.new()
	for s in mesh.get_surface_count():
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, mesh.surface_get_arrays(s), [], {}, mesh.surface_get_material(s), "")
	im.generate_lods(25.0, 60.0, [])
	var out := ArrayMesh.new()
	for s in im.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var n := im.get_surface_lod_count(s)
		var pick := -1
		for l in n:
			pick = l
			if im.get_surface_lod_indices(s, l).size() / 3 <= target_tris:
				break
		if pick >= 0:
			arrays[Mesh.ARRAY_INDEX] = im.get_surface_lod_indices(s, pick)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		out.surface_set_material(s, mesh.surface_get_material(s))
	return out
