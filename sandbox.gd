extends Node
## SANDBOX MODE: dig the ground and mountains, build platforms out of different materials, an inventory, and caves.
## player_hud.gd adds this by itself (or add this script to any Node in your game scene). It finds the ground (ground_chunks.gd) and the player.
##
##   1 shovel  2 pickaxe  3 axe  4 bucket   (you start with all four, bottom right)
##   F  use the tool (hold): shovel digs soft ground (dirt, sand, snow, clay), pickaxe digs stone and breaks stone pieces,
##      axe chops trees and wooden pieces, bucket scoops water and pours it (puts out fires)
##   G  build the ground up (hold, costs the selected earth)
##   B  build mode on / off   V  place the piece       C  remove the piece you look at
##   R  turn the piece        T  next shape            Z / X  previous / next material
##   I  inventory (click a material to pick it)
##   Walk into a cave mouth on a rocky hillside to go underground; walk into the glowing ring to come back out.

@export var enabled := true
@export var reach := 9.0
@export var dig_radius := 1.9                          # the dug-out ball
@export var dig_depth := 0.3                           # metres taken off per dig tick
@export var dig_interval := 0.1
@export var starting_amount := 40
@export_group("Tool attacks")
@export var damage_shovel := 10.0                    # tools also work as melee weapons on enemies
@export var damage_pickaxe := 14.0
@export var damage_axe := 18.0
@export var melee_reach := 3.2
@export_group("Stamina")
@export var stamina_cost_shovel := 1.0                 # per swing
@export var stamina_cost_pickaxe := 1.5
@export var stamina_cost_axe := 1.2
@export var stamina_cost_bucket := 0.4
@export_group("")                      # how much of each material you begin with
@export var autosave_seconds := 20.0
@export var font: Font
@export_group("Keys")
@export var key_dig: Key = KEY_NONE                    # (no key: the tool is used with the left mouse button only)
@export var tool_keys := PackedInt32Array([KEY_1, KEY_2, KEY_3, KEY_4, KEY_5])   # shovel, pickaxe, axe, bucket, blueprint (press the same key again to go back to your weapon)
@export var key_fill: Key = KEY_G
@export var key_build: Key = KEY_B
@export var key_place: Key = KEY_V
@export var key_remove: Key = KEY_C
@export var key_rotate: Key = KEY_R
@export var key_shape: Key = KEY_T
@export var key_next_mat: Key = KEY_X
@export var key_prev_mat: Key = KEY_Z
@export var key_inventory: Key = KEY_I
@export_group("Caves")
@export var caves_enabled := false                       # (old separate cave areas: off. Caves are now tunnels inside the ground)
@export var cave_spacing := 110.0                      # one possible cave mouth per square this big
@export var cave_chance := 0.6
@export var cave_show_distance := 170.0

const MATS := {
	"dirt": {"c": Color(0.36, 0.25, 0.15), "r": 1.0},
	"stone": {"c": Color(0.5, 0.5, 0.52), "r": 0.95},
	"sand": {"c": Color(0.8, 0.72, 0.5), "r": 1.0},
	"snow": {"c": Color(0.93, 0.95, 1.0), "r": 0.9},
	"clay": {"c": Color(0.62, 0.38, 0.28), "r": 0.9},
	"wood": {"c": Color(0.55, 0.38, 0.2), "r": 0.8},
	"brick": {"c": Color(0.6, 0.25, 0.2), "r": 0.85},
	"ice": {"c": Color(0.6, 0.85, 1.0, 0.55), "r": 0.1},
	"gold": {"c": Color(1.0, 0.8, 0.25), "r": 0.25, "m": 0.9},
	"crystal": {"c": Color(0.45, 0.7, 1.0, 0.8), "r": 0.1, "e": 1.2},
}
const SHAPES := [
	{"n": "Platform", "s": Vector3(4, 0.5, 4), "cost": 2, "tilt": 0.0},
	{"n": "Wall", "s": Vector3(4, 3, 0.5), "cost": 2, "tilt": 0.0},
	{"n": "Pillar", "s": Vector3(1, 3.5, 1), "cost": 1, "tilt": 0.0},
	{"n": "Ramp", "s": Vector3(4, 0.5, 5), "cost": 2, "tilt": 0.44},
	{"n": "Block", "s": Vector3(1, 1, 1), "cost": 1, "tilt": 0.0},
]
const CAVE_ORIGIN := Vector3(400, 1500, 400)

var terrain: Node
var player: Node3D
var stats: Node
var inv := {}
var _order: Array = []
var _sel := 0
var _shape := 0
var _yaw := 0.0
var _build: bool:
	get:
		return _tool == 4
var _pieces: Array = []
var _ghost: MeshInstance3D
var _mat_cache := {}
var _dig_t := 0.0
var _save_t := 0.0
var _loaded := false
var _world_seed := 0
# ui
var _ui: CanvasLayer
var _hotbar: HBoxContainer
var _info: Label
var _panel: PanelContainer
var _grid: GridContainer
var _shape_row: HBoxContainer
var _inv_open := false
var _fade: ColorRect
var _tool := -1                                        # -1 = your weapon, 0 shovel, 1 pickaxe, 2 axe, 3 bucket, 4 blueprint (build mode)
var _swinging := false
var _swing_t := 0.0
var _hit_done := false
var _pending_full := false
var _weapons: Array = []
var _us := 1.0
var _fill_t := 0.0
var _bucket_full := false
var _tool_icons: Array = []
var _tool_root: Node3D
var _tool_models: Array = []
var _swing := 0.0
var _tree_nodes: Array = []
var _fire_nodes: Array = []
var _chop_hits := {}
const TOOL_NAMES := ["Shovel", "Pickaxe", "Axe", "Bucket", "Blueprint"]
const SWING_TIME := [0.7, 0.75, 0.75, 0.85]
const SWING_HIT := [0.45, 0.45, 0.45, 0.32]
# caves
var _sites := {}
var _site_t := 0.0
var _in_cave := false
var _cave_root: Node3D
var _return_pos := Vector3.ZERO
var _cooldown := 0.0
var _saved_world := {}


func _ready() -> void:
	if not enabled:
		set_process(false)
		set_process_unhandled_key_input(false)
		return
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_order = MATS.keys()
	for k in _order:
		inv[k] = starting_amount if k != "crystal" and k != "gold" else 0
	stats = GameUI.stats(get_tree())
	_build_ui()
	await get_tree().process_frame
	await get_tree().process_frame
	_find_refs()
	if stats != null:
		_world_seed = int(stats.get("world_seed"))
	_load()
	_loaded = true
	_refresh_ui()


func _find_refs() -> void:
	player = get_tree().get_first_node_in_group("player") as Node3D
	for n in get_tree().root.find_children("*", "Node3D", true, false):
		if n.has_method("edit_terrain") and n.has_method("height_at"):
			terrain = n
			break
	_weapons.clear()
	if player != null:
		for n in player.find_children("*", "Node3D", true, false):
			var sc: Script = n.get_script()
			if sc != null and sc.resource_path.get_file() == "weapon.gd":
				_weapons.append(n)
	_tree_nodes.clear()
	_fire_nodes.clear()
	for n in get_tree().root.find_children("*", "Node", true, false):
		if n.has_method("chop_tree") or n.has_method("fell_tree_at"):
			_tree_nodes.append(n)
		if n.has_method("extinguish_at"):
			_fire_nodes.append(n)


# -------------------------------------------------------------------------------------------------
# INPUT
# -------------------------------------------------------------------------------------------------
func _unhandled_key_input(event: InputEvent) -> void:
	if not _loaded or get_tree().paused:
		return
	var e := event as InputEventKey
	if e == null or not e.pressed or e.echo:
		return
	var k := e.physical_keycode
	if k == key_inventory:
		_toggle_inventory()
	elif _inv_open:
		return
	elif tool_keys.has(k):
		var i := tool_keys.find(k)
		_equip(-1 if _tool == i else i)
	elif k == key_build:
		_equip(-1 if _tool == 4 else 4)
	elif k == key_next_mat:
		_sel = (_sel + 1) % _order.size()
		_refresh_ui()
	elif k == key_prev_mat:
		_sel = (_sel - 1 + _order.size()) % _order.size()
		_refresh_ui()
	elif k == key_shape:
		_shape = (_shape + 1) % SHAPES.size()
		_refresh_ui()
	elif k == key_rotate:
		_yaw = fposmod(_yaw + PI / 12.0, TAU)
	elif k == key_place and _build:
		_place()
	elif k == key_remove and _build:
		_remove()


func _input(event: InputEvent) -> void:
	if _tool >= 0 and event.is_action("fire"):
		Input.action_release("fire")


func _unhandled_input(event: InputEvent) -> void:
	if not _loaded or get_tree().paused or _inv_open or _tool < 0:
		return
	var mb := event as InputEventMouseButton
	if mb == null or not mb.pressed:
		return
	if _build:
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_place()                                     # left click builds the piece
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			_remove()                                    # right click destroys the piece you look at
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_sel = (_sel - 1 + _order.size()) % _order.size()
			_refresh_ui()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_sel = (_sel + 1) % _order.size()
			_refresh_ui()


## Digging, mining and chopping tire you out: takes stamina from the player (false if there is too little left).
func _spend_stamina(cost: float) -> bool:
	if player == null or player.get("stamina") == null:
		return true
	var st := float(player.get("stamina"))
	if st < cost * 0.6:
		return false
	player.set("stamina", maxf(st - cost, 0.0))
	if player.get("stamina_regen_timer") != null:
		player.set("stamina_regen_timer", float(player.get("stamina_regen_delay")))      # no regen for a moment after working
	if player.has_signal("stats_changed"):
		player.emit_signal("stats_changed")
	return true


func _equip(i: int) -> void:
	_tool = i
	_swinging = false
	_pending_full = false
	_set_weapon(i < 0)
	_refresh_tools()
	_refresh_ui()
	if i >= 0:
		_flash("%s equipped  (press %s again for your weapon)" % [TOOL_NAMES[i], OS.get_keycode_string(tool_keys[i])])


func _set_weapon(on: bool) -> void:
	if player != null:
		player.set_meta("tool_equipped", not on)                  # weapon.gd checks this, so it cannot shoot while a tool is in your hand
		_weapons.clear()
		for n in player.find_children("*", "Node", true, false):
			var sc: Script = n.get_script()
			if sc != null and sc.resource_path.get_file() == "weapon.gd":
				_weapons.append(n)
	for w in _weapons:
		if is_instance_valid(w):
			(w as Node3D).visible = on
			(w as Node).process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED
	if not on and player != null and player.get("is_zooming") != null:
		player.set("is_zooming", false)
	# the plain held block / viewmodel that stands in for the weapon is hidden while a tool is in your hand
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		for n in cam.find_children("*", "MeshInstance3D", true, false):
			var mi := n as MeshInstance3D
			if _tool_root != null and _tool_root.is_ancestor_of(mi):
				continue
			if on:
				if mi.has_meta("sb_hidden"):
					mi.visible = true
					mi.remove_meta("sb_hidden")
			elif mi.visible:
				mi.visible = false
				mi.set_meta("sb_hidden", true)


func _process(delta: float) -> void:
	if not _loaded:
		return
	if player == null or not is_instance_valid(player):
		_find_refs()
		return
	_cooldown = maxf(_cooldown - delta, 0.0)
	_save_t += delta
	if _save_t >= autosave_seconds:
		_save_t = 0.0
		_save()
	if _inv_open or _in_cave and _cave_root == null:
		return
	if not _in_cave and natural_caves and terrain != null:
		_natural_caves_step()
	if not _vol_dirty.is_empty():
		_rebuild_volumes()
	_update_lamp()
	_update_ghost()
	_update_tool_model(delta)
	if _tool >= 0 and Input.is_action_pressed("fire"):
		Input.action_release("fire")                                # no shooting with a tool: the left button swings it
	if not _in_cave and terrain != null:
		var click := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) or (key_dig != KEY_NONE and Input.is_physical_key_pressed(key_dig))
		var rclick := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT) or Input.is_physical_key_pressed(key_fill)
		if _tool >= 0 and _tool <= 3 and click and not _swinging:
			if _spend_stamina([stamina_cost_shovel, stamina_cost_pickaxe, stamina_cost_axe, stamina_cost_bucket][_tool]):
				_swinging = true                                     # left click: swing the tool (the hit lands partway through)
				_swing_t = 0.0
				_hit_done = false
			elif _fill_t <= 0.0:
				_fill_t = 0.5
				_flash("Out of stamina - rest a moment")
		_fill_t -= delta
		if _tool >= 0 and _tool <= 1 and rclick and _fill_t <= 0.0:
			_fill_t = dig_interval                                   # right click with a shovel or pickaxe: build the ground up
			_dig(false)
		elif _tool < 0 and Input.is_physical_key_pressed(key_fill) and _fill_t <= 0.0:
			_fill_t = dig_interval
			_dig(false)
		if caves_enabled:
			_site_t -= delta
			if _site_t <= 0.0:
				_site_t = 1.0
				_update_sites()


# -------------------------------------------------------------------------------------------------
# DIGGING
# -------------------------------------------------------------------------------------------------
func _ray(length: float) -> Dictionary:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return {}
	var from := cam.global_position
	var to := from - cam.global_transform.basis.z * length
	var q := PhysicsRayQueryParameters3D.create(from, to)
	if player is CollisionObject3D:
		q.exclude = [(player as CollisionObject3D).get_rid()]
	return cam.get_world_3d().direct_space_state.intersect_ray(q)


func _is_ground_hit(hit: Dictionary) -> bool:
	if hit.is_empty() or terrain == null:
		return false
	var col := hit["collider"] as Node
	if col == null or col.is_in_group("sandbox_piece"):
		return false
	if col is StaticBody3D:
		return true                                     # ground, a dug hollow, rocks: any wall, floor or ceiling you can reach
	return false


func _ground_material(p: Vector3) -> String:
	if float(terrain.call("stone_at", p.x, p.z)) > 0.35:
		return "stone"
	if bool(terrain.call("is_wet_at", p.x, p.z, 2.0)):
		return "sand"
	if p.y > 40.0:
		return "snow"
	return "dirt"


func _dig(dig: bool) -> void:
	var hit := _ray(reach)
	if not _is_ground_hit(hit):
		return
	var p: Vector3 = hit["position"]
	if dig:
		terrain.call("edit_terrain", p, dig_radius, dig_depth)
		var m := _ground_material(p)
		inv[m] = int(inv.get(m, 0)) + 1
	else:
		var m := String(_order[_sel])
		if not ["dirt", "stone", "sand", "snow", "clay"].has(m):
			m = "dirt"
		if int(inv.get(m, 0)) <= 0:
			return
		inv[m] = int(inv[m]) - 1
		terrain.call("edit_terrain", p, dig_radius, -dig_depth)
	_refresh_ui()


# -------------------------------------------------------------------------------------------------
# PLATFORMS
# -------------------------------------------------------------------------------------------------
func _material(name: String) -> StandardMaterial3D:
	if _mat_cache.has(name):
		return _mat_cache[name]
	var d: Dictionary = MATS[name]
	var m := StandardMaterial3D.new()
	var c: Color = d["c"]
	m.albedo_color = c
	m.roughness = float(d["r"])
	m.metallic = float(d.get("m", 0.0))
	if c.a < 0.99:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	if d.has("e"):
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = float(d["e"])
	m.uv1_triplanar = true
	_mat_cache[name] = m
	return m


func _piece_basis(shape_i: int, yaw: float) -> Basis:
	return Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, -float(SHAPES[shape_i]["tilt"]))


func _make_piece(shape_i: int, mat: String, pos: Vector3, yaw: float) -> StaticBody3D:
	var sz: Vector3 = SHAPES[shape_i]["s"]
	var body := StaticBody3D.new()
	body.add_to_group("sandbox_piece")
	body.collision_layer = 1
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = sz
	mi.mesh = bm
	mi.material_override = _material(mat)
	body.add_child(mi)
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = sz
	cs.shape = bs
	body.add_child(cs)
	body.transform = Transform3D(_piece_basis(shape_i, yaw), pos)
	return body


func _target_transform() -> Variant:
	var hit := _ray(reach + 3.0)
	if hit.is_empty():
		return null
	var sz: Vector3 = SHAPES[_shape]["s"]
	var n: Vector3 = hit["normal"]
	var p: Vector3 = hit["position"]
	var tilt := float(SHAPES[_shape]["tilt"])
	var lift := sz.y * 0.5 + sin(tilt) * sz.z * 0.5
	if n.y > 0.5:
		p.y += lift
	else:
		var nh := Vector3(n.x, 0.0, n.z).normalized()
		p += nh * (maxf(sz.x, sz.z) * 0.5)
		p.y += sz.y * 0.5
	p.x = snappedf(p.x, 0.5)
	p.z = snappedf(p.z, 0.5)
	p.y = snappedf(p.y, 0.25)
	return p


func _update_ghost() -> void:
	if not _build:
		if _ghost != null:
			_ghost.visible = false
		return
	if _ghost == null:
		_ghost = MeshInstance3D.new()
		_ghost.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var gm := StandardMaterial3D.new()
		gm.albedo_color = Color(0.4, 0.9, 1.0, 0.35)
		gm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		gm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_ghost.material_override = gm
		get_tree().current_scene.add_child.call_deferred(_ghost)
	var t = _target_transform()
	if t == null:
		_ghost.visible = false
		return
	var bm := BoxMesh.new()
	bm.size = SHAPES[_shape]["s"]
	_ghost.mesh = bm
	_ghost.transform = Transform3D(_piece_basis(_shape, _yaw), t as Vector3)
	_ghost.visible = true


func _place() -> void:
	var t = _target_transform()
	if t == null:
		return
	var m := String(_order[_sel])
	var cost := int(SHAPES[_shape]["cost"])
	if int(inv.get(m, 0)) < cost:
		_flash("Not enough %s" % m)
		return
	inv[m] = int(inv[m]) - cost
	var pd := {"s": _shape, "m": m, "p": [(t as Vector3).x, (t as Vector3).y, (t as Vector3).z], "y": _yaw}
	_pieces.append(pd)
	_spawn_piece(pd)
	_refresh_ui()


func _spawn_piece(pd: Dictionary) -> void:
	var p: Array = pd["p"]
	var b := _make_piece(int(pd["s"]), String(pd["m"]), Vector3(p[0], p[1], p[2]), float(pd["y"]))
	b.set_meta("pd", pd)
	get_tree().current_scene.add_child.call_deferred(b)


func _remove() -> void:
	var hit := _ray(reach + 3.0)
	if hit.is_empty():
		return
	var col := hit["collider"] as Node
	if col == null or not col.is_in_group("sandbox_piece"):
		return
	_remove_body(col)


func _remove_body(col: Node) -> void:
	var pd: Dictionary = col.get_meta("pd")
	_pieces.erase(pd)
	var m := String(pd["m"])
	inv[m] = int(inv.get(m, 0)) + int(SHAPES[int(pd["s"])]["cost"])
	col.queue_free()
	_refresh_ui()


# -------------------------------------------------------------------------------------------------
# TOOLS: shovel (soft earth), pickaxe (stone), axe (wood), bucket (water)
# -------------------------------------------------------------------------------------------------
func _tool_for(mat: String) -> int:
	if mat == "wood":
		return 2
	if ["stone", "brick", "gold", "ice", "crystal"].has(mat):
		return 1
	return 0


func _gain(m: String, n: int) -> void:
	inv[m] = int(inv.get(m, 0)) + n
	_refresh_ui()


func _use_tool() -> void:
	var hit := _ray(reach)
	if hit.is_empty():
		return
	var p: Vector3 = hit["position"]
	var col := hit["collider"] as Node
	if _tool == 3:
		_use_bucket(hit)
		return
	if col != null and col.is_in_group("sandbox_piece"):
		var pd: Dictionary = col.get_meta("pd")
		if _tool_for(String(pd["m"])) != _tool:
			_flash("Use the %s for %s" % [String(TOOL_NAMES[_tool_for(String(pd["m"]))]).to_lower(), String(pd["m"])])
			return
		var n := int(col.get_meta("hits", 0)) + 1
		col.set_meta("hits", n)
		if n >= 3:
			_remove_body(col)
		return
	if col != null and col.is_in_group("sandbox_ore"):
		_mine_ore(col, p)
		return
	if _tool == 2:
		_chop(p)
		return
	if _mine_rock(p):
		return
	if not _is_ground_hit(hit):
		return
	var m := _ground_material(p)
	var hard := m == "stone"
	if hard != (_tool == 1):
		_flash("Use the %s to dig %s" % ["pickaxe" if hard else "shovel", m])
		return
	var nrm: Vector3 = hit["normal"]
	if nrm.y > 0.7:
		terrain.call("dig_hole", p, 1.25, 0.9)                                # digging down makes a real round hole in the ground
	else:
		_carve(p - nrm * 0.6, 1.2)                                            # a wall or ceiling: a ball is dug out of the rock
	_gain(m, 1)


## The tool swing hits the nearest enemy in front of you (so you can still fight while holding a tool).
## The pickaxe breaks the rock you are hitting (a few swings; big boulders take more) and gives stone, sometimes gold or crystal.
func _mine_rock(p: Vector3) -> bool:
	for n in _tree_nodes:
		if not is_instance_valid(n) or not n.has_method("rock_near"):
			continue
		var rk: Dictionary = n.call("rock_near", p, 1.1)
		if rk.is_empty():
			continue
		if _tool != 1:
			_flash("Use the pickaxe to mine rocks")
			return true
		var key := "r" + str(rk["id"])
		var need := 10 if bool(rk.get("boulder", false)) else clampi(int(float(rk["s"]) * 0.9) + 2, 3, 8)
		var h := int(_chop_hits.get(key, 0)) + 1
		_chop_hits[key] = h
		_gain("stone", 1)
		_rock_chips(p, 3)
		if h < need:
			n.call("shrink_rock", rk["id"], 1.0 - 0.8 * float(h) / float(need))      # it wears down a bit with every swing
		if h >= need:
			_chop_hits.erase(key)
			n.call("mine_rock", rk["id"])
			_gain("stone", clampi(int(float(rk["s"]) * 2.0), 3, 24))
			if randf() < 0.18:
				_gain("gold", 1)
			if randf() < 0.1:
				_gain("crystal", 1)
			_rock_chips(rk["pos"] + Vector3(0, float(rk["r"]) * 0.5, 0), 14)
			_flash("Rock broken")
		return true
	return false


func _rock_chips(at: Vector3, count: int) -> void:
	for i in count:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		var sz := randf_range(0.07, 0.2)
		bm.size = Vector3(sz, sz, sz)
		mi.mesh = bm
		mi.material_override = _material("stone")
		mi.top_level = true
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		get_tree().current_scene.add_child(mi)
		mi.global_position = at
		var to := at + Vector3(randf_range(-1.2, 1.2), randf_range(0.2, 1.3), randf_range(-1.2, 1.2))
		var tw := mi.create_tween()
		tw.tween_property(mi, "global_position", to, 0.25).set_ease(Tween.EASE_OUT)
		tw.tween_property(mi, "global_position:y", at.y - 0.3, 0.35).set_ease(Tween.EASE_IN)
		tw.tween_callback(mi.queue_free)


func _melee_hit() -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null or player == null:
		return false
	var fwd := -cam.global_transform.basis.z
	var best: Node3D = null
	var bd := melee_reach + 1.0
	for e in get_tree().get_nodes_in_group("enemy"):
		var n3 := e as Node3D
		if n3 == null or n3.get("is_dead") == true or not n3.has_method("take_damage"):
			continue
		var centre := n3.global_position + Vector3(0, 1.0, 0)
		var to := centre - cam.global_position
		var d := to.length()
		if d > melee_reach + 0.8 or d < 0.01:
			continue
		if to.normalized().dot(fwd) < 0.55:
			continue                                            # not in front of you
		if d < bd:
			bd = d
			best = n3
	if best == null:
		return false
	var dmg: float = [damage_shovel, damage_pickaxe, damage_axe][_tool]
	best.call("take_damage", dmg, best.global_position + Vector3(0, 1.0, 0), player)
	return true


# -------------------------------------------------------------------------------------------------
# THE UNDERGROUND
# Caves and sideways tunnels are real hollows inside the ground of the world: every spot you dig out (a ball) or a natural tunnel
# (a string of balls) is stored as a sphere, and the rock around it is drawn as a smooth surface (marching through 16 m blocks).
# Where a hollow reaches the open air the ground is cut back too (dig_sphere), so tunnels open onto hillsides and you can walk in.
# -------------------------------------------------------------------------------------------------
const VOL_N := 16
@export_group("Natural caves")
@export var natural_caves := true                         # cave systems are carved under hills and mountains around you
@export var cave_cell := 90.0                             # one possible cave system per square this wide (metres)
@export_range(0.0, 1.0) var natural_cave_chance := 0.65
@export var cave_generate_range := 170.0                  # caves get carved this close to you
@export var cave_tunnel_radius := 2.1
@export var cave_min_height := 4.0                        # caves only start in ground higher than this
@export_range(0.0, 1.0) var ore_chance := 0.3             # chance that a bit of tunnel wall has an ore vein
@export var cave_lamp := true                             # a warm light follows you when you are underground
@export var bucket_drain := 0.08                          # metres a pond's water drops for every bucket scooped from it
@export_group("")
var _cave_cells := {}                                     # squares whose caves have been made (saved, so they aren't dug again)
var _cave_queue: Array = []                               # spheres waiting to be carved: [centre, radius]
var _spheres: Array = []                                  # every hollow: Vector4(x, y, z, radius)
var _sph_idx := {}                                        # Vector3i block -> indices into _spheres that touch it
var _vol_dirty := {}                                      # blocks to redraw
var _vol_nodes := {}
var _ores := {}                                           # id -> {p, n, kind, node}; ore veins in tunnel walls (saved)
var _ore_seq := 0
var _lamp: OmniLight3D
var _vn: FastNoiseLite


func _vnoise() -> FastNoiseLite:
	if _vn == null:
		_vn = FastNoiseLite.new()
		_vn.seed = 4242
		_vn.frequency = 0.11
	return _vn


func _carve(p: Vector3, r: float) -> void:
	_add_sphere(Vector4(p.x, p.y, p.z, r))
	terrain.call("dig_sphere", p, r)                       # where the ball reaches the open air the ground is cut back


func _add_sphere(s: Vector4) -> void:
	var idx := _spheres.size()
	_spheres.append(s)
	var pad := s.w + 1.6
	for bx in range(floori((s.x - pad) / VOL_N), floori((s.x + pad) / VOL_N) + 1):
		for by in range(floori((s.y - pad) / VOL_N), floori((s.y + pad) / VOL_N) + 1):
			for bz in range(floori((s.z - pad) / VOL_N), floori((s.z + pad) / VOL_N) + 1):
				var k := Vector3i(bx, by, bz)
				if not _sph_idx.has(k):
					_sph_idx[k] = []
				(_sph_idx[k] as Array).append(idx)
				_vol_dirty[k] = true


func _natural_caves_step() -> void:
	var n := 0
	while not _cave_queue.is_empty() and n < 4:
		var it: Array = _cave_queue.pop_front()
		_carve(it[0], float(it[1]))
		n += 1
	if not _cave_queue.is_empty() or player == null:
		return
	var pp := player.global_position
	var c0 := Vector2i(floori((pp.x - cave_generate_range) / cave_cell), floori((pp.z - cave_generate_range) / cave_cell))
	var c1 := Vector2i(floori((pp.x + cave_generate_range) / cave_cell), floori((pp.z + cave_generate_range) / cave_cell))
	for i in range(c0.x, c1.x + 1):
		for j in range(c0.y, c1.y + 1):
			var key := Vector2i(i, j)
			if _cave_cells.has(key):
				continue
			_cave_cells[key] = true
			_plan_cave(key)
			if not _cave_queue.is_empty():
				return                                           # one cave system at a time


func _plan_cave(cell: Vector2i) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(Vector3i(cell.x, cell.y, _world_seed)) | 1
	if rng.randf() > natural_cave_chance:
		return
	var x0 := float(cell.x) * cave_cell
	var z0 := float(cell.y) * cave_cell
	# the mouth goes on a hillside: a spot that is high enough and slopes (so the tunnel can run into the hill)
	var start := Vector3.INF
	var into := Vector2.ZERO
	for t in 16:
		var x := x0 + rng.randf_range(12.0, cave_cell - 12.0)
		var z := z0 + rng.randf_range(12.0, cave_cell - 12.0)
		if Vector2(x, z).length() < 70.0:
			continue
		var h := float(terrain.call("height_at", x, z))
		if h < cave_min_height or float(terrain.call("water_level_at", x, z)) > -1.0e8 or bool(terrain.call("is_wet_at", x, z, 6.0)):
			continue
		var gx := float(terrain.call("height_at", x + 3.0, z)) - float(terrain.call("height_at", x - 3.0, z))
		var gz := float(terrain.call("height_at", x, z + 3.0)) - float(terrain.call("height_at", x, z - 3.0))
		var gv := Vector2(gx, gz)
		if gv.length() < 1.0:
			continue                                              # too flat: no hillside to dig into
		start = Vector3(x, h, z)
		into = gv.normalized()                                    # uphill = into the hill
		break
	if not start.is_finite():
		return
	var plan: Array = []
	_plan_tunnel(rng, plan, Vector2(start.x, start.z), into, rng.randi_range(38, 64), 0.0, true, true)
	for s in plan:
		_cave_queue.append([Vector3(s.x, s.y, s.z), s.w])
	_plan_ore(rng, plan)


## One tunnel: it climbs out to the open air at its mouth, then runs down into the hill, wandering; side tunnels branch off at different depths and
## the ends open into round chambers.
func _plan_tunnel(rng: RandomNumberGenerator, plan: Array, from: Vector2, dir0: Vector2, steps: int, depth0: float, can_branch: bool, is_main: bool) -> void:
	var pos := from
	var yaw := atan2(dir0.y, dir0.x)
	var step := 1.5
	var dive := rng.randf_range(2.0, 9.0) if is_main else rng.randf_range(-3.0, 5.0)         # how much deeper the tunnel gets by its end
	var branch_a := rng.randi_range(steps / 4, steps / 2)
	var branch_b := rng.randi_range(steps / 2, steps * 3 / 4)
	var extra := depth0
	for i in steps:
		yaw += rng.randf_range(-0.32, 0.32)
		pos += Vector2(cos(yaw), sin(yaw)) * step
		var r := cave_tunnel_radius * rng.randf_range(0.8, 1.3)
		var h := float(terrain.call("height_at", pos.x, pos.y))
		extra = maxf(depth0 + dive * float(i) / float(steps), 0.0)
		var full := r + 0.9 + extra + 0.6 * sin(float(i) * 0.37)               # how far under the ground the middle of the tunnel runs
		var ramp := clampf(float(i) / 8.0, 0.0, 1.0) if is_main else 1.0       # at the mouth it climbs out to the open air
		var depth := lerpf(0.1, full, ramp * ramp)
		plan.append(Vector4(pos.x, h - depth, pos.y, r))
		if i > 10 and rng.randf() < 0.045:
			var cr := rng.randf_range(3.4, 5.0)                                # a round chamber off the tunnel
			plan.append(Vector4(pos.x, h - cr - 1.0 - extra, pos.y, cr))
		if can_branch and (i == branch_a or i == branch_b) and rng.randf() < 0.8:
			var side := yaw + (PI * 0.5 if rng.randf() < 0.5 else -PI * 0.5) + rng.randf_range(-0.5, 0.5)
			_plan_tunnel(rng, plan, pos, Vector2(cos(side), sin(side)), steps / 2, extra + 0.5, false, false)
	var hf := float(terrain.call("height_at", pos.x, pos.y))
	var big := rng.randf_range(4.0, 5.8)
	plan.append(Vector4(pos.x, hf - big - 1.4 - extra, pos.y, big))            # the end opens into a chamber


## Ore veins sit in the tunnel walls: dig them out with the pickaxe (gold in the shallower rock, crystal deeper down).
func _plan_ore(rng: RandomNumberGenerator, plan: Array) -> void:
	for sv in plan:
		var s: Vector4 = sv
		if rng.randf() > ore_chance:
			continue
		for t in 6:
			var dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.8, 0.5), rng.randf_range(-1, 1)).normalized()
			var q: Vector3 = Vector3(s.x, s.y, s.z) + dir * (s.w - 0.1)
			var ok: bool = q.y < float(terrain.call("height_at", q.x, q.z)) - 1.2
			if ok:
				for ov in plan:                                                  # the wall must be solid: not inside another hollow
					var o: Vector4 = ov
					if o != s and Vector3(o.x, o.y, o.z).distance_to(q) < o.w + 0.35:
						ok = false
						break
			if not ok:
				continue
			var depth: float = float(terrain.call("height_at", q.x, q.z)) - q.y
			var kind := "crystal" if (depth > 6.0 and rng.randf() < 0.55) else "gold"
			_add_ore(q, -dir, kind)
			break


func _add_ore(p: Vector3, n: Vector3, kind: String, id: int = -1) -> void:
	if id < 0:
		_ore_seq += 1
		id = _ore_seq
	else:
		_ore_seq = maxi(_ore_seq, id)
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.add_to_group("sandbox_ore")
	body.set_meta("ore_id", id)
	body.set_meta("kind", kind)
	body.set_meta("hits", 0)
	var rock := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.62
	sm.height = 1.1
	rock.mesh = sm
	rock.material_override = _material("stone")
	body.add_child(rock)
	var rng := RandomNumberGenerator.new()
	rng.seed = id * 7919 + 13
	var nm := _material(kind)
	for i in 7:
		var m := MeshInstance3D.new()
		if kind == "crystal":
			var pm := PrismMesh.new()
			pm.size = Vector3(0.2, rng.randf_range(0.4, 0.8), 0.2)
			m.mesh = pm
		else:
			var bm := BoxMesh.new()
			var sz := rng.randf_range(0.18, 0.34)
			bm.size = Vector3(sz, sz * 0.8, sz)
			m.mesh = bm
		m.material_override = nm
		m.position = Vector3(rng.randf_range(-0.4, 0.4), rng.randf_range(0.0, 0.5), rng.randf_range(-0.4, 0.4))
		m.rotation = Vector3(rng.randf_range(-0.6, 0.6), rng.randf() * TAU, rng.randf_range(-0.6, 0.6))
		body.add_child(m)
	var cs := CollisionShape3D.new()
	var sh := SphereShape3D.new()
	sh.radius = 0.75
	cs.shape = sh
	cs.position = Vector3(0, 0.25, 0)
	body.add_child(cs)
	get_tree().current_scene.add_child(body)
	body.global_position = p
	var up := n.normalized()
	var side := up.cross(Vector3.RIGHT if absf(up.dot(Vector3.RIGHT)) < 0.9 else Vector3.FORWARD).normalized()
	body.global_transform.basis = Basis(side, up, side.cross(up).normalized())      # grows out of the wall, into the tunnel
	_ores[id] = {"p": p, "n": n, "kind": kind, "node": body}


func _mine_ore(body: Node, p: Vector3) -> void:
	var id := int(body.get_meta("ore_id"))
	var kind := String(body.get_meta("kind"))
	if _tool != 1:
		_flash("Use the pickaxe to mine ore")
		return
	var h := int(body.get_meta("hits")) + 1
	body.set_meta("hits", h)
	_rock_chips(p, 4)
	var need := 4
	(body as Node3D).scale = Vector3.ONE * lerpf(1.0, 0.25, float(h) / float(need))         # it wears away with each swing
	_gain("stone", 1)
	if h >= need:
		_gain(kind, randi_range(2, 4) if kind == "gold" else randi_range(1, 3))
		_flash("%s ore mined" % kind.capitalize())
		_rock_chips((body as Node3D).global_position, 14)
		_ores.erase(id)
		body.queue_free()


var _hcache := {}                                          # ground heights by column, for the cave meshes


func _hcol(x: int, z: int) -> float:
	var k := Vector2i(x, z)
	if _hcache.has(k):
		return _hcache[k]
	if _hcache.size() > 80000:
		_hcache.clear()
	var h := float(terrain.call("height_at", float(x), float(z)))
	_hcache[k] = h
	return h


func _build_vol_block(blk: Vector3i) -> void:
	if _vol_nodes.has(blk):
		(_vol_nodes[blk] as Node).queue_free()
		_vol_nodes.erase(blk)
	var idxs: Array = _sph_idx.get(blk, [])
	if idxs.is_empty():
		return
	var N := VOL_N
	var M := N + 2
	var C := M - 1                                          # cells per axis (indexed by their lowest corner)
	var ox := blk.x * N
	var oy := blk.y * N
	var oz := blk.z * N
	var f := PackedFloat32Array()
	var ft := PackedFloat32Array()
	var fc := PackedFloat32Array()
	f.resize(M * M * M)
	ft.resize(M * M * M)
	fc.resize(M * M * M)
	fc.fill(40.0)
	var act := PackedByteArray()                            # cells that could hold a surface: near a hollow
	act.resize(C * C * C)
	for z in M:
		for x in M:
			var hh := _hcol(ox + x - 1, oz + z - 1)
			for y in M:
				ft[x + M * (y + M * z)] = hh - float(oy + y - 1)
	for i in idxs:
		var sp: Vector4 = _spheres[i]
		var ext := sp.w + 1.6
		var x0 := maxi(int(floor(sp.x - ext)) - ox + 1, 0)
		var x1 := mini(int(ceil(sp.x + ext)) - ox + 1, M - 1)
		var y0 := maxi(int(floor(sp.y - ext)) - oy + 1, 0)
		var y1 := mini(int(ceil(sp.y + ext)) - oy + 1, M - 1)
		var z0 := maxi(int(floor(sp.z - ext)) - oz + 1, 0)
		var z1 := mini(int(ceil(sp.z + ext)) - oz + 1, M - 1)
		for z in range(z0, z1 + 1):
			var dz := float(oz + z - 1) - sp.z
			for y in range(y0, y1 + 1):
				var dy := float(oy + y - 1) - sp.y
				var base := M * (y + M * z)
				for x in range(x0, x1 + 1):
					var dx := float(ox + x - 1) - sp.x
					var d := sqrt(dx * dx + dy * dy + dz * dz) - sp.w
					if d < fc[x + base]:
						fc[x + base] = d
				
		for z in range(maxi(z0 - 1, 0), mini(z1, C - 1) + 1):
			for y in range(maxi(y0 - 1, 0), mini(y1, C - 1) + 1):
				for x in range(maxi(x0 - 1, 0), mini(x1, C - 1) + 1):
					act[x + C * (y + C * z)] = 1
	var neg_any := false
	var pos_any := false
	for i in f.size():
		var v := minf(ft[i], fc[i])
		f[i] = v
		if v < 0.0:
			neg_any = true
		else:
			pos_any = true
	if not (neg_any and pos_any):
		return
	var vid := PackedInt32Array()
	vid.resize(C * C * C)
	vid.fill(-1)
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var colr := PackedColorArray()
	var o := Vector3(ox, oy, oz)
	for z in C:
		for y in C:
			for x in C:
				if act[x + C * (y + C * z)] == 0:
					continue
				var vals: Array[float] = []
				var neg := 0
				for ci in 8:
					var co: Vector3i = CORNERS[ci]
					var v := f[(x + co.x) + M * ((y + co.y) + M * (z + co.z))]
					vals.append(v)
					if v < 0.0:
						neg += 1
				if neg == 0 or neg == 8:
					continue
				var sum := Vector3.ZERO
				var cnt := 0
				for e in EDGES:
					var v0: float = vals[e[0]]
					var v1: float = vals[e[1]]
					if (v0 < 0.0) != (v1 < 0.0):
						var t := v0 / (v0 - v1)
						var a: Vector3i = CORNERS[e[0]]
						var b: Vector3i = CORNERS[e[1]]
						sum += Vector3(a) + (Vector3(b) - Vector3(a)) * t
						cnt += 1
				var gp := Vector3(x, y, z) + sum / float(cnt)
				var pos := o + gp - Vector3.ONE
				vid[x + C * (y + C * z)] = verts.size()
				verts.append(pos)
				var xi := clampi(int(gp.x + 0.5), 1, M - 2)
				var yi := clampi(int(gp.y + 0.5), 1, M - 2)
				var zi := clampi(int(gp.z + 0.5), 1, M - 2)
				var gx := f[(xi + 1) + M * (yi + M * zi)] - f[(xi - 1) + M * (yi + M * zi)]
				var gy := f[xi + M * ((yi + 1) + M * zi)] - f[xi + M * ((yi - 1) + M * zi)]
				var gz := f[xi + M * (yi + M * (zi + 1))] - f[xi + M * (yi + M * (zi - 1))]
				var nrm := Vector3(gx, gy, gz)
				nrm = nrm.normalized() if nrm.length() > 0.0001 else Vector3.UP
				norms.append(nrm)                              # f is negative in the open air, so its gradient points into the rock
				var surf := _hcol(roundi(pos.x), roundi(pos.z))
				var depth := clampf((surf - pos.y) / 7.0, 0.0, 1.0)
				var tone := 0.5 + 0.5 * _vnoise().get_noise_3d(pos.x * 1.7, pos.y * 1.7, pos.z * 1.7)
				var rock := Color(0.36, 0.28, 0.21).lerp(Color(0.4, 0.38, 0.38), depth)
				colr.append(rock.lerp(rock.darkened(0.3), tone * 0.8))
	var idx := PackedInt32Array()
	var axes := [[Vector3i(1, 0, 0), Vector3.RIGHT], [Vector3i(0, 1, 0), Vector3.UP], [Vector3i(0, 0, 1), Vector3.BACK]]
	for z in range(1, M - 1):
		for y in range(1, M - 1):
			for x in range(1, M - 1):
				if vid[x + C * (y + C * z)] < 0:
					continue
				var id := x + M * (y + M * z)
				var v0 := f[id]
				var inside := v0 < 0.0
				for ax in axes:
					var d: Vector3i = ax[0]
					var id2 := (x + d.x) + M * ((y + d.y) + M * (z + d.z))
					var v1 := f[id2]
					if (v1 < 0.0) == inside:
						continue
					var t := v0 / (v0 - v1)
					if lerpf(fc[id], fc[id2], t) > lerpf(ft[id], ft[id2], t) + 0.05:
						continue                                # this surface is the plain ground, which the ground chunks already draw
					var cells: Array
					if d.x == 1:
						cells = [Vector3i(x, y - 1, z - 1), Vector3i(x, y, z - 1), Vector3i(x, y, z), Vector3i(x, y - 1, z)]
					elif d.y == 1:
						cells = [Vector3i(x - 1, y, z - 1), Vector3i(x, y, z - 1), Vector3i(x, y, z), Vector3i(x - 1, y, z)]
					else:
						cells = [Vector3i(x - 1, y - 1, z), Vector3i(x, y - 1, z), Vector3i(x, y, z), Vector3i(x - 1, y, z)]
					_vol_quad(idx, vid, C, cells, verts, (ax[1] as Vector3) * (-1.0 if inside else 1.0))
	if idx.is_empty():
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = colr
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.add_to_group("sandbox_cavity")
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = _cav_material()
	body.add_child(mi)
	var cs := CollisionShape3D.new()
	var sh := mesh.create_trimesh_shape()
	(sh as ConcavePolygonShape3D).backface_collision = true
	cs.shape = sh
	body.add_child(cs)
	get_tree().current_scene.add_child(body)
	_vol_nodes[blk] = body


func _vol_quad(idx: PackedInt32Array, vid: PackedInt32Array, C: int, cells: Array, verts: PackedVector3Array, wanted: Vector3) -> void:
	var ids: Array = []
	for c in cells:
		var cc: Vector3i = c
		var i := vid[cc.x + C * (cc.y + C * cc.z)]
		if i < 0:
			return
		ids.append(i)
	var a := verts[ids[0]]
	var b := verts[ids[1]]
	var d := verts[ids[2]]
	var n := (b - a).cross(d - a)
	if n.dot(wanted) > 0.0:                                  # (Godot draws clockwise faces as the front)
		ids.reverse()
	idx.append_array(PackedInt32Array([ids[0], ids[1], ids[2], ids[0], ids[2], ids[3]]))


func _rebuild_volumes() -> void:
	if not _cave_queue.is_empty():
		return                                               # a cave is still being carved: draw it once, when it is complete
	var t0 := Time.get_ticks_usec()
	for blk in _vol_dirty.keys():
		_build_vol_block(blk)
		_vol_dirty.erase(blk)
		if Time.get_ticks_usec() - t0 > 6000:
			return                                           # a few blocks a frame: never a hitch


func _cav_material() -> StandardMaterial3D:
	if _mat_cache.has("_cav"):
		return _mat_cache["_cav"]
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 1.0
	m.cull_mode = BaseMaterial3D.CULL_BACK
	_mat_cache["_cav"] = m
	return m


## A warm light that follows you when you are down in a tunnel.
func _update_lamp() -> void:
	if not cave_lamp or player == null or terrain == null:
		return
	var pp := player.global_position
	var under := pp.y < float(terrain.call("height_at", pp.x, pp.z)) - 1.6
	if _lamp == null:
		_lamp = OmniLight3D.new()
		_lamp.omni_range = 17.0
		_lamp.light_energy = 2.4
		_lamp.light_color = Color(1.0, 0.82, 0.55)
		_lamp.shadow_enabled = false
		_lamp.visible = false
		add_child(_lamp)
	_lamp.visible = under
	if under:
		_lamp.global_position = pp + Vector3(0, 1.2, 0)


func _chop(p: Vector3) -> void:
	var cam := get_viewport().get_camera_3d()
	var push := Vector3.ZERO
	if cam != null:
		push = -cam.global_transform.basis.z
		push.y = 0.0
	for n in _tree_nodes:
		if not is_instance_valid(n):
			continue
		if n.has_method("trees_near") and n.has_method("chop_tree"):
			var best = null
			var bd := 3.0
			for t in n.call("trees_near", p, 2.5):
				var tp: Vector3 = t["pos"]
				var d := Vector2(tp.x - p.x, tp.z - p.z).length()
				if d < bd:
					bd = d
					best = t
			if best != null:
				var key := str(best["id"])
				var h := int(_chop_hits.get(key, 0)) + 1
				_chop_hits[key] = h
				_gain("wood", 1)
				if h < 3:
					n.call("chop_mark", best["id"], p.y, cam.global_position if cam != null else p)
				if h >= 3:
					if bool(n.call("chop_tree", best["id"], push)):
						_gain("wood", 4)
					_chop_hits.erase(key)
				return
		elif n.has_method("fell_tree_at"):
			var key2 := "s%d_%d" % [roundi(p.x / 2.5), roundi(p.z / 2.5)]
			var near := false
			if n.has_method("trees_in_radius"):
				near = (n.call("trees_in_radius", p, 2.5) as PackedVector3Array).size() > 0
			else:
				near = true
			if near:
				var h2 := int(_chop_hits.get(key2, 0)) + 1
				_chop_hits[key2] = h2
				_gain("wood", 1)
				if h2 < 3 and n.has_method("chop_mark_at"):
					n.call("chop_mark_at", p, cam.global_position if cam != null else p)
				if h2 >= 3:
					if bool(n.call("fell_tree_at", p, push * 4.0, 3.0)):
						_gain("wood", 4)
					_chop_hits.erase(key2)
				return


func _use_bucket(hit: Dictionary) -> void:
	var p: Vector3 = hit["position"]
	var on_water := false
	if terrain != null:
		on_water = float(terrain.call("water_level_at", p.x, p.z)) > -1.0e8
	if not _bucket_full:
		if on_water:
			_pending_full = true                                  # the water arrives in the bucket as it is lifted
			terrain.call("drain_water", p.x, p.z, bucket_drain)   # ... and the pond or lake it came from sinks a little
			_flash("Bucket filled")
			_scoop_water(p)
		else:
			_flash("Aim at water to fill the bucket")
		return
	if on_water:
		_flash("The bucket is already full")
		return
	_bucket_full = false
	_refresh_tools()
	_pour(p)


## A blob of water is scooped up from the surface and carried toward the bucket.
func _scoop_water(p: Vector3) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.35
	sm.height = 0.7
	mi.mesh = sm
	mi.material_override = _water_mat()
	mi.top_level = true
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	get_tree().current_scene.add_child(mi)
	mi.global_position = p
	var tw := mi.create_tween()
	tw.set_parallel(true)
	var to := cam.global_position + (-cam.global_transform.basis.z) * 0.9 + Vector3(0.25, -0.5, 0)
	tw.tween_property(mi, "global_position", to, 0.45).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(mi, "scale", Vector3(0.25, 0.25, 0.25), 0.45)
	tw.chain().tween_callback(mi.queue_free)


func _pour(p: Vector3) -> void:
	for n in _fire_nodes:
		if is_instance_valid(n):
			n.call("extinguish_at", p, 5.0)
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 1.5
	cm.bottom_radius = 1.5
	cm.height = 0.03
	mi.mesh = cm
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.25, 0.5, 0.75, 0.55)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.roughness = 0.1
	m.metallic = 0.3
	mi.material_override = m
	mi.top_level = true
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	get_tree().current_scene.add_child(mi)
	mi.global_position = p + Vector3(0, 0.04, 0)
	var tw := mi.create_tween()
	tw.tween_interval(15.0)
	tw.tween_property(m, "albedo_color:a", 0.0, 10.0)
	tw.tween_callback(mi.queue_free)


class ToolIcon extends Control:
	var kind := 0
	var chosen := false
	var full := false
	var key_text := "1"

	func _init(k: int, t: String, sz: float) -> void:
		kind = k
		key_text = t
		custom_minimum_size = Vector2(sz, sz)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		draw_rect(r, Color(0.05, 0.06, 0.09, 0.88))
		draw_rect(r, Color(1, 0.8, 0.3) if chosen else Color(1, 1, 1, 0.2), false, 3.0 if chosen else 1.0)
		var wood := Color(0.62, 0.43, 0.22)
		var iron := Color(0.78, 0.8, 0.85)
		var k := size.x / 64.0
		if kind == 3 and full:
			pass
		match kind:
			0:
				draw_line(Vector2(46, 10) * k, Vector2(26, 40) * k, wood, 5.0 * k)
				draw_colored_polygon(PackedVector2Array([Vector2(24, 38) * k, Vector2(38, 46) * k, Vector2(28, 60) * k, Vector2(14, 52) * k]), iron)
			1:
				draw_line(Vector2(20, 56) * k, Vector2(44, 16) * k, wood, 5.0 * k)
				draw_colored_polygon(PackedVector2Array([Vector2(12, 24) * k, Vector2(30, 8) * k, Vector2(54, 18) * k, Vector2(50, 24) * k, Vector2(30, 16) * k, Vector2(16, 30) * k]), iron)
			2:
				draw_line(Vector2(22, 56) * k, Vector2(40, 12) * k, wood, 5.0 * k)
				draw_colored_polygon(PackedVector2Array([Vector2(38, 10) * k, Vector2(56, 14) * k, Vector2(54, 36) * k, Vector2(40, 28) * k]), iron)
			3:
				draw_colored_polygon(PackedVector2Array([Vector2(16, 24) * k, Vector2(48, 24) * k, Vector2(42, 54) * k, Vector2(22, 54) * k]), iron)
				if full:
					draw_colored_polygon(PackedVector2Array([Vector2(18, 24) * k, Vector2(46, 24) * k, Vector2(45, 32) * k, Vector2(19, 32) * k]), Color(0.3, 0.6, 0.95))
				draw_arc(Vector2(32, 24) * k, 16.0 * k, PI, TAU, 16, iron, 2.0 * k)
			4:
				draw_rect(Rect2(Vector2(10, 12) * k, Vector2(44, 40) * k), Color(0.15, 0.35, 0.7))
				var ln := Color(0.8, 0.9, 1.0, 0.85)
				for g in range(1, 4):
					draw_line(Vector2(10 + g * 11, 12) * k, Vector2(10 + g * 11, 52) * k, ln, 1.0 * k)
					draw_line(Vector2(10, 12 + g * 10) * k, Vector2(54, 12 + g * 10) * k, ln, 1.0 * k)
				draw_rect(Rect2(Vector2(10, 12) * k, Vector2(44, 40) * k), Color.WHITE, false, 2.0 * k)
				draw_rect(Rect2(Vector2(22, 24) * k, Vector2(20, 16) * k), ln, false, 2.0 * k)
		var f := ThemeDB.fallback_font
		draw_string(f, Vector2(6, 6 + 16.0 * k), key_text, HORIZONTAL_ALIGNMENT_LEFT, -1, int(16.0 * k), Color.WHITE)


func _refresh_tools() -> void:
	for i in _tool_icons.size():
		var ic: ToolIcon = _tool_icons[i]
		ic.chosen = i == _tool
		ic.full = _bucket_full and i == 3
		ic.queue_redraw()
	_update_models()


func _metal() -> StandardMaterial3D:
	if _mat_cache.has("_metal"):
		return _mat_cache["_metal"]
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.7, 0.72, 0.76)
	m.metallic = 0.8
	m.roughness = 0.35
	_mat_cache["_metal"] = m
	return m


func _part(parent: Node3D, mesh: Mesh, mat: Material, pos: Vector3, rot := Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


## A simple blocky hand: a palm, four fingers wrapped round the grip and a thumb, with the grip running through the fist.
func _add_hand(root: Node3D, at: Vector3) -> void:
	var skin := StandardMaterial3D.new()
	skin.albedo_color = Color(0.86, 0.66, 0.54)
	skin.roughness = 0.8
	var palm := BoxMesh.new()
	palm.size = Vector3(0.09, 0.1, 0.075)
	_part(root, palm, skin, at)
	var fm := BoxMesh.new()
	fm.size = Vector3(0.085, 0.022, 0.03)
	for i in 4:
		_part(root, fm, skin, at + Vector3(0.0, 0.036 - 0.024 * i, 0.05), Vector3.ZERO)
	var tm := BoxMesh.new()
	tm.size = Vector3(0.03, 0.026, 0.06)
	_part(root, tm, skin, at + Vector3(-0.05, 0.03, 0.02), Vector3(0, 0.5, 0))
	var wm := BoxMesh.new()
	wm.size = Vector3(0.075, 0.1, 0.07)
	_part(root, wm, skin, at + Vector3(0.0, -0.095, -0.01))                   # the wrist


func _make_tool_model(kind: int) -> Node3D:
	var root := Node3D.new()
	var wood := _material("wood")
	var iron := _metal()
	var hm := CylinderMesh.new()
	hm.top_radius = 0.018
	hm.bottom_radius = 0.022
	hm.height = 0.8
	if kind == 3:
		var bm := CylinderMesh.new()
		bm.top_radius = 0.13
		bm.bottom_radius = 0.1
		bm.height = 0.22
		_part(root, bm, iron, Vector3(0, 0.1, 0))
		var wm := CylinderMesh.new()
		wm.top_radius = 0.115
		wm.bottom_radius = 0.115
		wm.height = 0.01
		var w := _part(root, wm, _water_mat(), Vector3(0, 0.19, 0))
		w.name = "Water"
		var tm := TorusMesh.new()
		tm.inner_radius = 0.125
		tm.outer_radius = 0.135
		_part(root, tm, iron, Vector3(0, 0.24, 0), Vector3(0.0, 0.0, 0.0))
		_add_hand(root, Vector3(0.0, -0.05, 0.0))
		return root
	if kind == 4:
		var pm := BoxMesh.new()
		pm.size = Vector3(0.34, 0.5, 0.012)
		var bmat := StandardMaterial3D.new()
		bmat.albedo_color = Color(0.15, 0.4, 0.8)
		bmat.emission_enabled = true
		bmat.emission = Color(0.1, 0.3, 0.7)
		bmat.emission_energy_multiplier = 0.6
		_part(root, pm, bmat, Vector3(0, 0.25, 0))
		var lm := BoxMesh.new()
		lm.size = Vector3(0.22, 0.02, 0.014)
		for yy in [0.1, 0.2, 0.3, 0.4]:
			_part(root, lm, _material("snow"), Vector3(0, yy, 0))
		_add_hand(root, Vector3(0.0, 0.0, 0.0))
		return root
	_part(root, hm, wood, Vector3(0, 0.3, 0))
	match kind:
		0:
			var b := BoxMesh.new()
			b.size = Vector3(0.14, 0.2, 0.015)
			_part(root, b, iron, Vector3(0, -0.02, 0))
		1:
			var b2 := BoxMesh.new()
			b2.size = Vector3(0.5, 0.05, 0.05)
			_part(root, b2, iron, Vector3(0, 0.68, 0))
			var tip := BoxMesh.new()
			tip.size = Vector3(0.07, 0.05, 0.05)
			_part(root, tip, iron, Vector3(0.27, 0.64, 0), Vector3(0, 0, -0.5))
			_part(root, tip, iron, Vector3(-0.27, 0.64, 0), Vector3(0, 0, 0.5))
		2:
			var b3 := BoxMesh.new()                       # the head: a thick poll on the handle ...
			b3.size = Vector3(0.1, 0.13, 0.05)
			_part(root, b3, iron, Vector3(0.0, 0.66, 0))
			var edge := BoxMesh.new()                     # ... and the blade, which points the way the swing goes (to the left)
			edge.size = Vector3(0.16, 0.22, 0.014)
			_part(root, edge, iron, Vector3(-0.12, 0.66, 0))
	_add_hand(root, Vector3(0, 0.3, 0))
	return root


func _water_mat() -> StandardMaterial3D:
	if _mat_cache.has("_water"):
		return _mat_cache["_water"]
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.25, 0.5, 0.85, 0.8)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.roughness = 0.1
	_mat_cache["_water"] = m
	return m


func _update_models() -> void:
	for i in _tool_models.size():
		var m: Node3D = _tool_models[i]
		m.visible = i == _tool
		if i == 3:
			var w := m.get_node_or_null("Water") as Node3D
			if w != null:
				w.visible = _bucket_full


# keyframes: [time, position, rotation] in camera space. Right-handed: the weapon's place is the lower right.
const REST_P := Vector3(0.42, -0.5, -0.85)
const REST_R := Vector3(-0.35, -0.35, -0.25)
const KEYS := {
	# axe and pickaxe: wind up high on the right, then a slow slash across the screen to the lower left
	"slash": [[0.0, REST_P, REST_R], [0.28, Vector3(0.62, -0.12, -0.8), Vector3(-0.15, -0.2, -1.1)], [0.62, Vector3(-0.5, -0.6, -0.78), Vector3(-0.5, 0.2, 1.25)], [0.8, Vector3(-0.58, -0.66, -0.8), Vector3(-0.55, 0.25, 1.4)], [1.0, REST_P, REST_R]],
	# shovel: lift, push down into the ground, pull back up
	"dig": [[0.0, REST_P, REST_R], [0.2, Vector3(0.42, -0.34, -0.8), Vector3(-0.1, -0.25, -0.2)], [0.45, Vector3(0.22, -0.82, -1.2), Vector3(-1.35, -0.1, -0.05)], [0.58, Vector3(0.22, -0.82, -1.2), Vector3(-1.35, -0.1, -0.05)], [0.85, Vector3(0.36, -0.3, -0.95), Vector3(-0.55, -0.3, -0.2)], [1.0, REST_P, REST_R]],
	# bucket: dip forward, scoop out and lift
	"scoop": [[0.0, REST_P, REST_R], [0.32, Vector3(0.3, -0.72, -1.15), Vector3(-1.25, 0.0, 0.0)], [0.6, Vector3(0.22, -0.55, -1.3), Vector3(-0.7, 0.0, 0.0)], [0.85, Vector3(0.36, -0.4, -0.95), Vector3(-0.3, -0.3, -0.2)], [1.0, REST_P, REST_R]],
}


func _sample(keys: Array, t: float) -> Array:
	for i in range(1, keys.size()):
		var k1: Array = keys[i]
		if t <= float(k1[0]):
			var k0: Array = keys[i - 1]
			var f := smoothstep(0.0, 1.0, inverse_lerp(float(k0[0]), float(k1[0]), t))
			return [(k0[1] as Vector3).lerp(k1[1], f), (k0[2] as Vector3).lerp(k1[2], f)]
	var last: Array = keys[keys.size() - 1]
	return [last[1], last[2]]


func _update_tool_model(delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	if _tool_root == null:
		_tool_root = Node3D.new()
		for i in 5:
			var m := _make_tool_model(i)
			_tool_root.add_child(m)
			_tool_models.append(m)
		_update_models()
	if _tool_root.get_parent() != cam:
		if _tool_root.get_parent() != null:
			_tool_root.get_parent().remove_child(_tool_root)
		cam.add_child(_tool_root)
	_tool_root.visible = _tool >= 0
	var pose: Array = [REST_P, REST_R]
	if _swinging and _tool >= 0 and _tool <= 3:
		_swing_t += delta / float(SWING_TIME[_tool])
		if not _hit_done and _swing_t >= float(SWING_HIT[_tool]):
			_hit_done = true
			_use_tool()
		if _pending_full and _swing_t >= 0.6:
			_pending_full = false
			_bucket_full = true
			_refresh_tools()
		if _swing_t >= 1.0:
			_swinging = false
			_swing_t = 0.0
		else:
			var kind := "slash" if _tool >= 1 and _tool <= 2 else ("dig" if _tool == 0 else "scoop")
			pose = _sample(KEYS[kind], _swing_t)
	else:
		var bob := sin(Time.get_ticks_msec() * 0.002) * 0.008
		pose = [REST_P + Vector3(0, bob, 0), REST_R]
	_tool_root.scale = Vector3.ONE * 0.5
	_tool_root.position = pose[0]
	_tool_root.rotation = pose[1]


# -------------------------------------------------------------------------------------------------
# UI
# -------------------------------------------------------------------------------------------------
func _build_ui() -> void:
	_us = clampf(get_viewport().get_visible_rect().size.y / 720.0, 1.0, 3.0)      # bigger icons on big / high-resolution screens
	_ui = CanvasLayer.new()
	_ui.layer = 21
	add_child(_ui)
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui.add_child(root)
	var vb := VBoxContainer.new()
	vb.anchor_left = 0.5
	vb.anchor_right = 0.5
	vb.anchor_top = 1.0
	vb.anchor_bottom = 1.0
	vb.grow_horizontal = Control.GROW_DIRECTION_BOTH
	vb.grow_vertical = Control.GROW_DIRECTION_BEGIN
	vb.offset_bottom = -14.0 * _us
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 6)
	root.add_child(vb)
	_info = GameUI.label("", int(20.0 * _us), Color(1, 1, 1, 0.85), font)
	_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(_info)
	_hotbar = HBoxContainer.new()
	_hotbar.alignment = BoxContainer.ALIGNMENT_CENTER
	_hotbar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hotbar.add_theme_constant_override("separation", int(8.0 * _us))
	var rb := VBoxContainer.new()                           # bottom right: the materials above the tools
	rb.anchor_left = 1.0
	rb.anchor_right = 1.0
	rb.anchor_top = 1.0
	rb.anchor_bottom = 1.0
	rb.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	rb.grow_vertical = Control.GROW_DIRECTION_BEGIN
	rb.offset_right = -18.0 * _us
	rb.offset_bottom = -18.0 * _us
	rb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rb.add_theme_constant_override("separation", int(8.0 * _us))
	root.add_child(rb)
	_hotbar.alignment = BoxContainer.ALIGNMENT_END
	rb.add_child(_hotbar)
	var tb := HBoxContainer.new()
	tb.alignment = BoxContainer.ALIGNMENT_END
	tb.anchor_left = 0.0
	tb.add_theme_constant_override("separation", int(8.0 * _us))
	tb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rb.add_child(tb)
	for i in 5:
		var ic := ToolIcon.new(i, str(i + 1), 84.0 * _us)
		ic.chosen = i == _tool
		tb.add_child(ic)
		_tool_icons.append(ic)
	_panel = PanelContainer.new()
	_panel.add_theme_stylebox_override("panel", GameUI.style_box(Color(0.06, 0.07, 0.1, 0.95), 14, Color(0.95, 0.62, 0.25, 0.8), 2))
	_panel.set_anchors_preset(Control.PRESET_CENTER)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_panel.visible = false
	root.add_child(_panel)
	var pv := VBoxContainer.new()
	pv.add_theme_constant_override("separation", 10)
	_panel.add_child(pv)
	pv.add_child(GameUI.label("Inventory  (click a material to use it, I to close)", int(30.0 * _us), Color(0.95, 0.62, 0.25), font))
	_shape_row = HBoxContainer.new()
	_shape_row.add_theme_constant_override("separation", int(10.0 * _us))
	pv.add_child(_shape_row)
	_grid = GridContainer.new()
	_grid.columns = 5
	_grid.add_theme_constant_override("h_separation", int(14.0 * _us))
	_grid.add_theme_constant_override("v_separation", int(14.0 * _us))
	pv.add_child(_grid)
	_fade = ColorRect.new()
	_fade.color = Color.BLACK
	_fade.set_anchors_preset(Control.PRESET_FULL_RECT)
	_fade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fade.modulate.a = 0.0
	root.add_child(_fade)


func _refresh_ui() -> void:
	if _hotbar == null:
		return
	for c in _hotbar.get_children():
		c.queue_free()
	for i in _order.size():
		var m := String(_order[i])
		var pc := PanelContainer.new()
		var chosen := i == _sel
		var sbx := GameUI.style_box(Color(0.05, 0.06, 0.09, 0.8), 8, Color(1, 0.8, 0.3) if chosen else Color(1, 1, 1, 0.15), 3 if chosen else 1)
		sbx.content_margin_left = 5.0 * _us
		sbx.content_margin_right = 5.0 * _us
		sbx.content_margin_top = 5.0 * _us
		sbx.content_margin_bottom = 4.0 * _us
		pc.add_theme_stylebox_override("panel", sbx)
		pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var v := VBoxContainer.new()
		v.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pc.add_child(v)
		var sw := ColorRect.new()
		sw.custom_minimum_size = Vector2(46.0 * _us, 28.0 * _us)
		var col: Color = MATS[m]["c"]
		sw.color = Color(col.r, col.g, col.b, 1.0)
		sw.mouse_filter = Control.MOUSE_FILTER_IGNORE
		v.add_child(sw)
		var l := GameUI.label(str(int(inv.get(m, 0))), int(20.0 * _us), Color.WHITE, font)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		v.add_child(l)
		_hotbar.add_child(pc)
	var txt := "%s%s" % [String(_order[_sel]).capitalize(), "" if not _build else "  -  %s" % SHAPES[_shape]["n"]]
	if _build:
		txt = "BLUEPRINT: " + txt + "   (left click build, right click destroy, R turn, T shape, wheel material)"
	elif _tool >= 0:
		txt += "   (left click use %s, 1-5 tools, I inventory)" % String(TOOL_NAMES[_tool]).to_lower()
	else:
		txt += "   (1-5 tools, I inventory)"
	_info.text = txt
	if _shape_row != null:
		for c in _shape_row.get_children():
			c.queue_free()
		var bp := Button.new()
		bp.text = "Blueprint (build mode)"
		bp.custom_minimum_size = Vector2(300.0, 64.0) * _us
		bp.add_theme_font_size_override("font_size", int(22.0 * _us))
		bp.add_theme_stylebox_override("normal", GameUI.style_box(Color(0.15, 0.38, 0.75, 0.9), 10, Color(1, 0.8, 0.3) if _build else Color(1, 1, 1, 0.25), 3))
		bp.pressed.connect(func() -> void:
			_equip(-1 if _build else 4))
		_shape_row.add_child(bp)
		for i in SHAPES.size():
			var sb := Button.new()
			sb.text = String(SHAPES[i]["n"])
			sb.custom_minimum_size = Vector2(130.0, 64.0) * _us
			sb.add_theme_font_size_override("font_size", int(20.0 * _us))
			sb.add_theme_stylebox_override("normal", GameUI.style_box(Color(0.2, 0.22, 0.28, 0.9), 10, Color(1, 0.8, 0.3) if i == _shape else Color(1, 1, 1, 0.15), 3))
			sb.pressed.connect(func() -> void:
				_shape = i
				_refresh_ui())
			_shape_row.add_child(sb)
	if _grid != null:
		for c in _grid.get_children():
			c.queue_free()
		for i in _order.size():
			var m := String(_order[i])
			var b := Button.new()
			var col2: Color = MATS[m]["c"]
			b.text = "%s\n%d" % [m.capitalize(), int(inv.get(m, 0))]
			b.custom_minimum_size = Vector2(190.0, 130.0) * _us
			b.add_theme_font_size_override("font_size", int(24.0 * _us))
			b.add_theme_stylebox_override("normal", GameUI.style_box(Color(col2.r, col2.g, col2.b, 0.6), 12, Color(1, 0.8, 0.3) if i == _sel else Color(0, 0, 0, 0), 4))
			b.pressed.connect(func() -> void:
				_sel = i
				_refresh_ui())
			_grid.add_child(b)


func _flash(t: String) -> void:
	_info.text = t


func _toggle_inventory() -> void:
	_inv_open = not _inv_open
	_panel.visible = _inv_open
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if _inv_open else Input.MOUSE_MODE_CAPTURED
	_refresh_ui()


# -------------------------------------------------------------------------------------------------
# SAVING (inventory, dug ground and placed pieces go with the world slot)
# -------------------------------------------------------------------------------------------------
func _path() -> String:
	var id := "default"
	if stats != null and str(stats.get("slot_id")) != "":
		id = str(stats.get("slot_id"))
	return "user://sandbox_%s.json" % id


func _save() -> void:
	if not _loaded or terrain == null:
		return
	var f := FileAccess.open(_path(), FileAccess.WRITE)
	if f == null:
		return
	var ed: PackedFloat32Array = terrain.call("get_edits")
	var arr: Array = []
	for v in ed:
		arr.append(snappedf(v, 0.01))
	var sph: Array = []
	for q in _spheres:
		sph.append([snappedf(q.x, 0.01), snappedf(q.y, 0.01), snappedf(q.z, 0.01), snappedf(q.w, 0.01)])
	var ores: Array = []
	for id in _ores:
		var o: Dictionary = _ores[id]
		var op: Vector3 = o["p"]
		var on: Vector3 = o["n"]
		ores.append([id, snappedf(op.x, 0.01), snappedf(op.y, 0.01), snappedf(op.z, 0.01), snappedf(on.x, 0.01), snappedf(on.y, 0.01), snappedf(on.z, 0.01), o["kind"]])
	f.store_string(JSON.stringify({"inv": inv, "edits": arr, "pieces": _pieces, "sph": sph, "ore": ores, "ncg": _cave_cells.keys().map(func(k): return [(k as Vector2i).x, (k as Vector2i).y])}))


func _load() -> void:
	if not FileAccess.file_exists(_path()):
		return
	var f := FileAccess.open(_path(), FileAccess.READ)
	if f == null:
		return
	var data = JSON.parse_string(f.get_as_text())
	if typeof(data) != TYPE_DICTIONARY:
		return
	var d: Dictionary = data
	for k in d.get("inv", {}):
		inv[k] = int(d["inv"][k])
	if terrain != null:
		var flat := PackedFloat32Array()
		for v in d.get("edits", []):
			flat.append(float(v))
		if flat.size() > 0:
			terrain.call("set_edits", flat)
	for c in d.get("ncg", []):
		_cave_cells[Vector2i(int(c[0]), int(c[1]))] = true
	for q in d.get("sph", []):
		_add_sphere(Vector4(float(q[0]), float(q[1]), float(q[2]), float(q[3])))
	for o in d.get("ore", []):
		_add_ore(Vector3(float(o[1]), float(o[2]), float(o[3])), Vector3(float(o[4]), float(o[5]), float(o[6])), String(o[7]), int(o[0]))
	for pd in d.get("pieces", []):
		if typeof(pd) == TYPE_DICTIONARY and pd.has("p"):
			_pieces.append(pd)
			_spawn_piece(pd)


func _notification(what: int) -> void:
	if what == NOTIFICATION_EXIT_TREE or what == NOTIFICATION_WM_CLOSE_REQUEST:
		if _loaded and is_inside_tree() and not _in_cave:
			_save()


# -------------------------------------------------------------------------------------------------
# CAVE MOUTHS ON THE SURFACE
# -------------------------------------------------------------------------------------------------
static func _hash3(a: int, b: int, c: int) -> int:
	var h := a * 374761393 + b * 668265263 + c * 2147483647
	h = (h ^ (h >> 13)) * 1274126177
	return (h ^ (h >> 16)) & 0x7fffffff


func _site_at(c: Vector2i) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	var sd := _hash3(c.x, c.y, _world_seed + 77)
	rng.seed = sd
	if rng.randf() > natural_cave_chance:
		return {}
	for a in 6:
		var x := (float(c.x) + rng.randf()) * cave_spacing
		var z := (float(c.y) + rng.randf()) * cave_spacing
		if Vector2(x, z).length() < 90.0:
			continue
		if float(terrain.call("stone_at", x, z)) < 0.45 or bool(terrain.call("is_wet_at", x, z, 5.0)):
			continue
		var h := float(terrain.call("height_at", x, z))
		var gx := float(terrain.call("height_at", x + 3.0, z)) - float(terrain.call("height_at", x - 3.0, z))
		var gz := float(terrain.call("height_at", x, z + 3.0)) - float(terrain.call("height_at", x, z - 3.0))
		var dir := Vector2(-gx, -gz)
		if dir.length() < 0.6:
			var ang := rng.randf() * TAU
			dir = Vector2(cos(ang), sin(ang))
		return {"pos": Vector3(x, h, z), "dir": dir.normalized(), "id": sd}
	return {}


func _update_sites() -> void:
	if player == null:
		return
	var pp := player.global_position
	var cc := Vector2i(floori(pp.x / cave_spacing), floori(pp.z / cave_spacing))
	for i in range(cc.x - 2, cc.x + 3):
		for j in range(cc.y - 2, cc.y + 3):
			var key := Vector2i(i, j)
			if not _sites.has(key):
				_sites[key] = {"site": _site_at(key), "node": null}
			var e: Dictionary = _sites[key]
			var s: Dictionary = e["site"]
			if s.is_empty():
				continue
			var d := Vector2(pp.x - (s["pos"] as Vector3).x, pp.z - (s["pos"] as Vector3).z).length()
			if e["node"] == null and d < cave_show_distance:
				var n := _make_mouth(s)
				get_tree().current_scene.add_child(n)
				e["node"] = n
			elif e["node"] != null and d > cave_show_distance * 1.5:
				(e["node"] as Node).queue_free()
				e["node"] = null


func _rock_mat() -> StandardMaterial3D:
	if _mat_cache.has("_rock"):
		return _mat_cache["_rock"]
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.38, 0.37, 0.36)
	m.roughness = 1.0
	_mat_cache["_rock"] = m
	return m


func _make_mouth(site: Dictionary) -> Node3D:
	var root := Node3D.new()
	var dir: Vector2 = site["dir"]
	root.position = site["pos"]
	root.rotation.y = atan2(dir.x, dir.y)                  # the opening faces downhill (+Z)
	var body := StaticBody3D.new()
	body.collision_layer = 1
	root.add_child(body)
	var blobs := [
		[Vector3(-2.7, 1.5, 0.0), 1.7, Vector3(1, 1.9, 1)],
		[Vector3(2.7, 1.5, 0.0), 1.7, Vector3(1, 1.9, 1)],
		[Vector3(0, 4.2, 0.0), 2.2, Vector3(1.9, 0.75, 1.1)],
		[Vector3(0, 2.0, -3.2), 4.2, Vector3(1.3, 1.1, 1.0)],
		[Vector3(-4.6, 0.6, 1.4), 1.3, Vector3(1, 0.8, 1)],
		[Vector3(4.2, 0.5, 1.8), 1.1, Vector3(1, 0.7, 1)],
		[Vector3(-3.4, 3.2, -0.8), 1.5, Vector3(1, 1, 1)],
		[Vector3(3.4, 3.4, -0.6), 1.4, Vector3(1, 1, 1)],
	]
	for b in blobs:
		var mi := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = float(b[1])
		sm.height = float(b[1]) * 2.0
		sm.radial_segments = 14
		sm.rings = 8
		mi.mesh = sm
		mi.material_override = _rock_mat()
		mi.position = b[0]
		mi.scale = b[2]
		root.add_child(mi)
		var cs := CollisionShape3D.new()
		var ss := SphereShape3D.new()
		ss.radius = float(b[1]) * 0.9
		cs.shape = ss
		cs.position = b[0]
		cs.scale = b[2]
		body.add_child(cs)
	var dark := MeshInstance3D.new()
	var qm := QuadMesh.new()
	qm.size = Vector2(3.6, 3.4)
	dark.mesh = qm
	var bm := StandardMaterial3D.new()
	bm.albedo_color = Color.BLACK
	bm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dark.material_override = bm
	dark.position = Vector3(0, 1.7, -0.3)
	root.add_child(dark)
	var lamp := OmniLight3D.new()
	lamp.light_color = Color(1.0, 0.6, 0.3)
	lamp.light_energy = 1.0
	lamp.omni_range = 9.0
	lamp.position = Vector3(0, 2.4, 2.0)
	root.add_child(lamp)
	var area := Area3D.new()
	area.collision_mask = 0xFFFFF
	var ac := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(2.0, 2.4, 1.4)
	ac.shape = bs
	ac.position = Vector3(0, 1.3, -0.7)
	area.add_child(ac)
	area.body_entered.connect(func(b: Node) -> void:
		if b == player and _cooldown <= 0.0 and not _in_cave:
			_enter_cave(site))
	root.add_child(area)
	return root


# -------------------------------------------------------------------------------------------------
# GOING UNDERGROUND
# -------------------------------------------------------------------------------------------------
func _fade_to(a: float, t := 0.3) -> void:
	var tw := create_tween()
	tw.tween_property(_fade, "modulate:a", a, t)
	await tw.finished


func _enter_cave(site: Dictionary) -> void:
	_in_cave = true
	_cooldown = 3.0
	var dir: Vector2 = site["dir"]
	_return_pos = (site["pos"] as Vector3) + Vector3(dir.x, 0.0, dir.y) * 4.5 + Vector3(0, 2.0, 0)
	_return_pos.y = float(terrain.call("height_at", _return_pos.x, _return_pos.z)) + 1.5
	await _fade_to(1.0, 0.25)
	await get_tree().process_frame
	_suspend_world(true)
	var info := _make_cave(int(site["id"]))
	_cave_root = info["root"]
	get_tree().current_scene.add_child(_cave_root)
	_teleport(info["spawn"])
	var lamp := OmniLight3D.new()
	lamp.name = "CaveLamp"
	lamp.light_energy = 1.6
	lamp.omni_range = 16.0
	lamp.light_color = Color(1.0, 0.85, 0.65)
	lamp.position = Vector3(0, 1.4, 0)
	player.add_child(lamp)
	await get_tree().create_timer(0.35).timeout
	await _fade_to(0.0, 0.5)


func _exit_cave() -> void:
	if not _in_cave:
		return
	_cooldown = 3.0
	await _fade_to(1.0, 0.25)
	_teleport(_return_pos)
	var lamp := player.get_node_or_null("CaveLamp")
	if lamp != null:
		lamp.queue_free()
	if _cave_root != null:
		_cave_root.queue_free()
		_cave_root = null
	_suspend_world(false)
	_in_cave = false
	await get_tree().create_timer(0.5).timeout
	await _fade_to(0.0, 0.5)


func _teleport(p: Vector3) -> void:
	player.global_position = p
	if player is CharacterBody3D:
		(player as CharacterBody3D).velocity = Vector3.ZERO


const SUSPEND_SCRIPTS := ["ground_chunks.gd", "nature_scatter.gd", "sakura_trees.gd", "far_terrain.gd", "goblin_camps.gd", "water.gd", "world_hazards.gd", "weather.gd", "enemy_spawner.gd"]


## Freezes the surface (and darkens the sky and sun) while you are underground, and puts it back afterwards.
func _suspend_world(on: bool) -> void:
	if on:
		_saved_world = {"modes": [], "lights": [], "parts": [], "env": null}
		var cs := get_tree().current_scene
		for n in cs.get_children():
			var sc: Script = n.get_script()
			if sc != null and SUSPEND_SCRIPTS.has(sc.resource_path.get_file()):
				(_saved_world["modes"] as Array).append([n, n.process_mode])
				n.process_mode = Node.PROCESS_MODE_DISABLED
		for n in get_tree().get_nodes_in_group("enemy"):
			(_saved_world["modes"] as Array).append([n, n.process_mode])
			n.process_mode = Node.PROCESS_MODE_DISABLED
		for n in cs.find_children("*", "DirectionalLight3D", true, false):
			(_saved_world["lights"] as Array).append([n, (n as Node3D).visible])
			(n as Node3D).visible = false
		for n in cs.find_children("*", "GPUParticles3D", true, false):
			if not player.is_ancestor_of(n):
				(_saved_world["parts"] as Array).append([n, (n as Node3D).visible])
				(n as Node3D).visible = false
		for n in cs.find_children("*", "WorldEnvironment", true, false):
			var env := (n as WorldEnvironment).environment
			if env != null:
				_saved_world["env"] = [env, env.ambient_light_source, env.ambient_light_color, env.ambient_light_energy, env.fog_enabled, env.volumetric_fog_enabled]
				env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
				env.ambient_light_color = Color(0.2, 0.19, 0.22)
				env.ambient_light_energy = 0.7
				env.fog_enabled = false
				env.volumetric_fog_enabled = false
			break
	else:
		for e in _saved_world.get("modes", []):
			if is_instance_valid(e[0]):
				(e[0] as Node).process_mode = e[1]
		for e in _saved_world.get("lights", []):
			if is_instance_valid(e[0]):
				(e[0] as Node3D).visible = e[1]
		for e in _saved_world.get("parts", []):
			if is_instance_valid(e[0]):
				(e[0] as Node3D).visible = e[1]
		var ev = _saved_world.get("env")
		if ev != null:
			var env := ev[0] as Environment
			env.ambient_light_source = ev[1]
			env.ambient_light_color = ev[2]
			env.ambient_light_energy = ev[3]
			env.fog_enabled = ev[4]
			env.volumetric_fog_enabled = ev[5]
		_saved_world = {}


# -------------------------------------------------------------------------------------------------
# THE CAVE ITSELF: rooms and tunnels as a signed distance field, turned into a smooth surface (surface nets)
# -------------------------------------------------------------------------------------------------
const NX := 56
const NY := 24
const NZ := 56

var _rooms: Array = []                                 # [centre Vector3, radius]
var _tunnels: Array = []                               # [a, b, radius]
var _cnoise: FastNoiseLite


static func _smin(a: float, b: float, k: float) -> float:
	var h := clampf(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
	return lerpf(b, a, h) - k * h * (1.0 - h)


static func _seg(p: Vector3, a: Vector3, b: Vector3) -> float:
	var ab := b - a
	var t := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 0.001), 0.0, 1.0)
	return p.distance_to(a + ab * t)


func _sdf(p: Vector3) -> float:
	var d := 1.0e9
	for r in _rooms:
		d = _smin(d, p.distance_to(r[0]) - float(r[1]), 3.0)
	for t in _tunnels:
		d = _smin(d, _seg(p, t[0], t[1]) - float(t[2]), 2.0)
	if d < 5.0:
		d += _cnoise.get_noise_3d(p.x * 1.0, p.y * 1.6, p.z * 1.0) * 2.2
	return d


func _make_cave(id: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = id
	_cnoise = FastNoiseLite.new()
	_cnoise.seed = id
	_cnoise.frequency = 0.11
	_cnoise.fractal_octaves = 2
	_rooms.clear()
	_tunnels.clear()
	var count := rng.randi_range(5, 7)
	var c := Vector3(10.0, 12.0, 28.0)
	for i in count:
		var r := rng.randf_range(5.0, 7.5)
		_rooms.append([c, r])
		var nxt := c + Vector3(rng.randf_range(10.0, 17.0), rng.randf_range(-2.0, 2.0), rng.randf_range(-16.0, 16.0))
		nxt.x = clampf(nxt.x, 9.0, float(NX) - 9.0)
		nxt.z = clampf(nxt.z, 9.0, float(NZ) - 9.0)
		nxt.y = clampf(nxt.y, 11.0, 14.0)
		if nxt.x >= float(NX) - 10.0 and i < count - 1:                    # ran out of room: turn back along the cave
			nxt.x = rng.randf_range(10.0, 30.0)
			nxt.z = clampf(c.z + (22.0 if c.z < 28.0 else -22.0), 9.0, float(NZ) - 9.0)
		if i < count - 1:
			_tunnels.append([c, nxt, rng.randf_range(1.9, 2.6)])
		c = nxt
	if _rooms.size() > 3:
		_tunnels.append([(_rooms[0] as Array)[0], (_rooms[_rooms.size() - 2] as Array)[0] + Vector3(0, -1, 0), 2.0])   # a loop back
	var sx := NX + 1
	var sy := NY + 1
	var f := PackedFloat32Array()
	f.resize(sx * sy * (NZ + 1))
	for z in NZ + 1:
		for y in sy:
			for x in sx:
				var v := 1.0
				if x > 0 and y > 0 and z > 0 and x < NX and y < NY and z < NZ:
					v = _sdf(Vector3(x, y, z))
				f[x + sx * (y + sy * z)] = v
	var mesh := _surface_nets(f)
	var root := Node3D.new()
	root.position = CAVE_ORIGIN
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 1.0
	mi.material_override = mat
	root.add_child(mi)
	var body := StaticBody3D.new()
	body.collision_layer = 1
	var cs := CollisionShape3D.new()
	var shape := mesh.create_trimesh_shape()
	(shape as ConcavePolygonShape3D).backface_collision = true
	cs.shape = shape
	body.add_child(cs)
	root.add_child(body)
	# lights, crystals and the way out
	var first := (_rooms[0] as Array)[0] as Vector3
	var spawn_local := Vector3(first.x - 2.0, _floor_y(first.x - 2.0, first.z, first.y + 3.0) + 1.2, first.z)
	var exit_local := Vector3(first.x + 3.0, _floor_y(first.x + 3.0, first.z, first.y + 3.0), first.z)
	for r in _rooms:
		var l := OmniLight3D.new()
		l.position = r[0] + Vector3(0, 1.0, 0)
		l.omni_range = 22.0
		l.light_energy = 1.3
		l.light_color = Color(1.0, 0.8, 0.55)
		root.add_child(l)
		for k in 3:
			_add_crystal(root, r[0], float(r[1]), rng)
	_add_exit(root, exit_local)
	return {"root": root, "spawn": CAVE_ORIGIN + spawn_local}


func _floor_y(x: float, z: float, from_y: float) -> float:
	var y := from_y
	while y > 1.0:
		if _sdf(Vector3(x, y, z)) > 0.0:
			return y + 0.1
		y -= 0.25
	return 2.0


func _add_crystal(root: Node3D, c: Vector3, rad: float, rng: RandomNumberGenerator) -> void:
	var dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1.0, 0.2), rng.randf_range(-1, 1)).normalized()
	var p := c
	var found := false
	for i in 60:
		p += dir * 0.5
		if _sdf(p) > 0.0:
			found = true
			break
	if not found:
		return
	var e := 0.4
	var n := Vector3(_sdf(p + Vector3(e, 0, 0)) - _sdf(p - Vector3(e, 0, 0)), _sdf(p + Vector3(0, e, 0)) - _sdf(p - Vector3(0, e, 0)), _sdf(p + Vector3(0, 0, e)) - _sdf(p - Vector3(0, 0, e))).normalized() * -1.0
	var gold := rng.randf() < 0.4
	var node := Node3D.new()
	node.position = p
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.0
	cm.bottom_radius = 0.35
	cm.height = 1.1
	mi.mesh = cm
	mi.material_override = _material("gold" if gold else "crystal")
	mi.position = Vector3(0, 0.45, 0)
	node.add_child(mi)
	if n.length() > 0.1:
		var up := Vector3.UP if absf(n.y) < 0.99 else Vector3.RIGHT
		node.look_at_from_position(p, p + n, up)
		node.rotate_object_local(Vector3.RIGHT, -PI * 0.5)
	var area := Area3D.new()
	area.collision_mask = 0xFFFFF
	var ac := CollisionShape3D.new()
	var ss := SphereShape3D.new()
	ss.radius = 1.4
	ac.shape = ss
	area.add_child(ac)
	node.add_child(area)
	area.body_entered.connect(func(b: Node) -> void:
		if b == player:
			var m := "gold" if gold else "crystal"
			inv[m] = int(inv.get(m, 0)) + rng_amount(p)
			_refresh_ui()
			node.queue_free())
	if not gold:
		var l := OmniLight3D.new()
		l.light_color = Color(0.5, 0.75, 1.0)
		l.light_energy = 0.7
		l.omni_range = 6.0
		node.add_child(l)
	root.add_child(node)


static func rng_amount(p: Vector3) -> int:
	return 2 + int(absf(p.x * 7.0 + p.z * 3.0)) % 4


func _add_exit(root: Node3D, at: Vector3) -> void:
	var ring := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 0.9
	tm.outer_radius = 1.2
	ring.mesh = tm
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(1.0, 0.7, 0.3)
	m.emission_enabled = true
	m.emission = Color(1.0, 0.65, 0.25)
	m.emission_energy_multiplier = 2.5
	ring.material_override = m
	ring.position = at + Vector3(0, 1.3, 0)
	ring.rotation.x = PI * 0.5
	root.add_child(ring)
	var l := OmniLight3D.new()
	l.light_color = Color(1.0, 0.7, 0.35)
	l.light_energy = 2.0
	l.omni_range = 10.0
	l.position = at + Vector3(0, 1.5, 0)
	root.add_child(l)
	var area := Area3D.new()
	area.collision_mask = 0xFFFFF
	var ac := CollisionShape3D.new()
	var ss := SphereShape3D.new()
	ss.radius = 1.1
	ac.shape = ss
	area.add_child(ac)
	area.position = at + Vector3(0, 1.3, 0)
	area.body_entered.connect(func(b: Node) -> void:
		if b == player and _cooldown <= 0.0:
			_exit_cave())
	root.add_child(area)


const CORNERS := [Vector3i(0, 0, 0), Vector3i(1, 0, 0), Vector3i(0, 1, 0), Vector3i(1, 1, 0), Vector3i(0, 0, 1), Vector3i(1, 0, 1), Vector3i(0, 1, 1), Vector3i(1, 1, 1)]
const EDGES := [[0, 1], [2, 3], [4, 5], [6, 7], [0, 2], [1, 3], [4, 6], [5, 7], [0, 4], [1, 5], [2, 6], [3, 7]]


## Smooth surface where the field crosses zero (negative = open space), with the faces turned to look into the open space.
func _surface_nets(f: PackedFloat32Array) -> ArrayMesh:
	var sx := NX + 1
	var sy := NY + 1
	var vid := PackedInt32Array()
	vid.resize(NX * NY * NZ)
	vid.fill(-1)
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	for z in NZ:
		for y in NY:
			for x in NX:
				var vals: Array = []
				var neg := 0
				for ci in 8:
					var o: Vector3i = CORNERS[ci]
					var v := f[(x + o.x) + sx * ((y + o.y) + sy * (z + o.z))]
					vals.append(v)
					if v < 0.0:
						neg += 1
				if neg == 0 or neg == 8:
					continue
				var sum := Vector3.ZERO
				var cnt := 0
				for e in EDGES:
					var v0: float = vals[e[0]]
					var v1: float = vals[e[1]]
					if (v0 < 0.0) != (v1 < 0.0):
						var t := v0 / (v0 - v1)
						var a: Vector3i = CORNERS[e[0]]
						var b: Vector3i = CORNERS[e[1]]
						sum += Vector3(a) + (Vector3(b) - Vector3(a)) * t
						cnt += 1
				var pos := Vector3(x, y, z) + sum / float(cnt)
				vid[x + NX * (y + NY * z)] = verts.size()
				verts.append(pos)
				var gx := f[mini(x + 1, NX) + sx * (y + sy * z)] - f[maxi(x - 1, 0) + sx * (y + sy * z)]
				var gy := f[x + sx * (mini(y + 1, NY) + sy * z)] - f[x + sx * (maxi(y - 1, 0) + sy * z)]
				var gz := f[x + sx * (y + sy * mini(z + 1, NZ))] - f[x + sx * (y + sy * maxi(z - 1, 0))]
				var nrm := -Vector3(gx, gy, gz)
				nrm = nrm.normalized() if nrm.length() > 0.0001 else Vector3.UP
				norms.append(nrm)
				var tone := 0.5 + 0.5 * _cnoise.get_noise_3d(pos.x * 2.3, pos.y * 2.3, pos.z * 2.3)
				var base := Color(0.34, 0.31, 0.29).lerp(Color(0.5, 0.44, 0.38), tone)
				if nrm.y > 0.55:
					base = base.lerp(Color(0.27, 0.24, 0.2), 0.5)
				cols.append(base)
	var idx := PackedInt32Array()
	for z in range(1, NZ):
		for y in range(1, NY):
			for x in range(1, NX):
				var v0 := f[x + sx * (y + sy * z)]
				var inside := v0 < 0.0
				# edge along +X
				if x < NX and (f[(x + 1) + sx * (y + sy * z)] < 0.0) != inside:
					_quad(idx, vid, [Vector3i(x, y - 1, z - 1), Vector3i(x, y, z - 1), Vector3i(x, y, z), Vector3i(x, y - 1, z)], verts, Vector3.RIGHT * (-1.0 if inside else 1.0))
				if y < NY and (f[x + sx * ((y + 1) + sy * z)] < 0.0) != inside:
					_quad(idx, vid, [Vector3i(x - 1, y, z - 1), Vector3i(x, y, z - 1), Vector3i(x, y, z), Vector3i(x - 1, y, z)], verts, Vector3.UP * (-1.0 if inside else 1.0))
				if z < NZ and (f[x + sx * (y + sy * (z + 1))] < 0.0) != inside:
					_quad(idx, vid, [Vector3i(x - 1, y - 1, z), Vector3i(x, y - 1, z), Vector3i(x, y, z), Vector3i(x - 1, y, z)], verts, Vector3.BACK * (-1.0 if inside else 1.0))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


## wanted = the way the face should look (toward the open side).
func _quad(idx: PackedInt32Array, vid: PackedInt32Array, cells: Array, verts: PackedVector3Array, wanted: Vector3) -> void:
	var ids: Array = []
	for c in cells:
		var cc: Vector3i = c
		var i := vid[cc.x + NX * (cc.y + NY * cc.z)]
		if i < 0:
			return
		ids.append(i)
	var a := verts[ids[0]]
	var b := verts[ids[1]]
	var d := verts[ids[2]]
	var n := (b - a).cross(d - a)
	if n.dot(wanted) > 0.0:                                  # (Godot draws clockwise faces as the front)
		ids.reverse()
	idx.append_array(PackedInt32Array([ids[0], ids[1], ids[2], ids[0], ids[2], ids[3]]))
