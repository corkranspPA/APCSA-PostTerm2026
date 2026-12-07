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
@export var dig_radius := 2.2
@export var dig_depth := 0.45                          # metres taken off per dig tick
@export var dig_interval := 0.12
@export var starting_amount := 40                      # how much of each material you begin with
@export var autosave_seconds := 20.0
@export var font: Font
@export_group("Keys")
@export var key_dig: Key = KEY_F                       # uses the selected tool
@export var tool_keys := PackedInt32Array([KEY_1, KEY_2, KEY_3, KEY_4])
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
@export var caves_enabled := true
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
var _build := false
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
var _inv_open := false
var _fade: ColorRect
var _tool := 0
var _bucket_full := false
var _tool_icons: Array = []
var _tool_root: Node3D
var _tool_models: Array = []
var _swing := 0.0
var _tree_nodes: Array = []
var _fire_nodes: Array = []
var _chop_hits := {}
const TOOL_NAMES := ["Shovel", "Pickaxe", "Axe", "Bucket"]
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
		_tool = tool_keys.find(k)
		_refresh_tools()
	elif k == key_build:
		_build = not _build
		_refresh_ui()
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
	_update_ghost()
	_update_tool_model(delta)
	if not _in_cave and terrain != null:
		_dig_t -= delta
		if _dig_t <= 0.0:
			if Input.is_physical_key_pressed(key_dig):
				_dig_t = dig_interval
				_use_tool()
			elif Input.is_physical_key_pressed(key_fill):
				_dig_t = dig_interval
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
	var p: Vector3 = hit["position"]
	return absf(p.y - float(terrain.call("height_at", p.x, p.z))) < 2.5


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
	_swing = 1.0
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
	if _tool == 2:
		_chop(p)
		return
	if not _is_ground_hit(hit):
		return
	var m := _ground_material(p)
	var hard := m == "stone"
	if hard != (_tool == 1):
		_flash("Use the %s to dig %s" % ["pickaxe" if hard else "shovel", m])
		return
	terrain.call("edit_terrain", p, dig_radius, dig_depth)
	_gain(m, 1)
	if hard:
		var r := randf()
		if r < 0.03:
			_gain("gold", 1)
		elif r < 0.05:
			_gain("crystal", 1)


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
			_bucket_full = true
			_flash("Bucket filled")
			_refresh_tools()
		else:
			_flash("Aim at water to fill the bucket")
		return
	if on_water:
		_flash("The bucket is already full")
		return
	_bucket_full = false
	_refresh_tools()
	_pour(p)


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

	func _init(k: int, t: String) -> void:
		kind = k
		key_text = t
		custom_minimum_size = Vector2(70, 70)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		draw_rect(r, Color(0.05, 0.06, 0.09, 0.88))
		draw_rect(r, Color(1, 0.8, 0.3) if chosen else Color(1, 1, 1, 0.2), false, 3.0 if chosen else 1.0)
		var wood := Color(0.62, 0.43, 0.22)
		var iron := Color(0.78, 0.8, 0.85)
		var k := size.x / 64.0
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
		var f := ThemeDB.fallback_font
		draw_string(f, Vector2(5, 14), key_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color.WHITE)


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
			var b3 := BoxMesh.new()
			b3.size = Vector3(0.22, 0.17, 0.03)
			_part(root, b3, iron, Vector3(0.1, 0.66, 0))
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


func _update_tool_model(delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	if _tool_root == null:
		_tool_root = Node3D.new()
		for i in 4:
			var m := _make_tool_model(i)
			_tool_root.add_child(m)
			_tool_models.append(m)
		_update_models()
	if _tool_root.get_parent() != cam:
		if _tool_root.get_parent() != null:
			_tool_root.get_parent().remove_child(_tool_root)
		cam.add_child(_tool_root)
	_tool_root.visible = not _in_cave or true
	_swing = maxf(_swing - delta * 3.5, 0.0)
	var sw := sin(_swing * PI)
	_tool_root.scale = Vector3.ONE * 0.5
	_tool_root.position = Vector3(-0.42, -0.5 + 0.04 * sw, -0.85 + 0.08 * sw)
	_tool_root.rotation = Vector3(-0.35 - 0.9 * sw, 0.35, 0.3)


# -------------------------------------------------------------------------------------------------
# UI
# -------------------------------------------------------------------------------------------------
func _build_ui() -> void:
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
	vb.offset_bottom = -14
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 6)
	root.add_child(vb)
	_info = GameUI.label("", 18, Color(1, 1, 1, 0.85), font)
	_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(_info)
	_hotbar = HBoxContainer.new()
	_hotbar.alignment = BoxContainer.ALIGNMENT_CENTER
	_hotbar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hotbar.add_theme_constant_override("separation", 6)
	vb.add_child(_hotbar)
	var tb := HBoxContainer.new()
	tb.anchor_left = 1.0
	tb.anchor_right = 1.0
	tb.anchor_top = 1.0
	tb.anchor_bottom = 1.0
	tb.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	tb.grow_vertical = Control.GROW_DIRECTION_BEGIN
	tb.offset_right = -18
	tb.offset_bottom = -18
	tb.add_theme_constant_override("separation", 8)
	tb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(tb)
	for i in 4:
		var ic := ToolIcon.new(i, str(i + 1))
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
	pv.add_child(GameUI.label("Inventory  (click a material to use it, I to close)", 22, Color(0.95, 0.62, 0.25), font))
	_grid = GridContainer.new()
	_grid.columns = 2
	_grid.add_theme_constant_override("h_separation", 14)
	_grid.add_theme_constant_override("v_separation", 8)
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
		sbx.content_margin_left = 4
		sbx.content_margin_right = 4
		sbx.content_margin_top = 4
		sbx.content_margin_bottom = 3
		pc.add_theme_stylebox_override("panel", sbx)
		pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var v := VBoxContainer.new()
		v.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pc.add_child(v)
		var sw := ColorRect.new()
		sw.custom_minimum_size = Vector2(26, 16)
		var col: Color = MATS[m]["c"]
		sw.color = Color(col.r, col.g, col.b, 1.0)
		sw.mouse_filter = Control.MOUSE_FILTER_IGNORE
		v.add_child(sw)
		var l := GameUI.label(str(int(inv.get(m, 0))), 14, Color.WHITE, font)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		v.add_child(l)
		_hotbar.add_child(pc)
	var txt := "%s%s" % [String(_order[_sel]).capitalize(), "" if not _build else "  -  %s" % SHAPES[_shape]["n"]]
	if _build:
		txt = "BUILD: " + txt + "   (V place, C remove, R turn, T shape)"
	else:
		txt += "   (F use tool, 1-4 tools, G fill, B build, I inventory)"
	_info.text = txt
	if _grid != null:
		for c in _grid.get_children():
			c.queue_free()
		for i in _order.size():
			var m := String(_order[i])
			var b := Button.new()
			var col2: Color = MATS[m]["c"]
			b.text = "%s   x %d" % [m.capitalize(), int(inv.get(m, 0))]
			b.custom_minimum_size = Vector2(260, 38)
			b.add_theme_font_size_override("font_size", 18)
			b.add_theme_stylebox_override("normal", GameUI.style_box(Color(col2.r, col2.g, col2.b, 0.55), 8, Color(1, 0.8, 0.3) if i == _sel else Color(0, 0, 0, 0), 3))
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
	f.store_string(JSON.stringify({"inv": inv, "edits": arr, "pieces": _pieces}))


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
	if rng.randf() > cave_chance:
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
