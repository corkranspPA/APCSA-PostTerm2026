extends Node
## The goblin leader's powers. enemy.gd adds this under any enemy whose type says "leader": true.
##  * Bow: when it sees you from a distance it stops and shoots arrows at you.
##  * Shadow warp (transport): it melts into shadow and steps out beside you when you are far away, or to get away when you are hurting it.
##  * Shadow warp (arrows): it opens a shadow gate in front of itself and a second one near you, and fires arrows through it,
##    so they come out of the dark right next to you, even when it can't see you.

@export var bow_range := 45.0
@export var bow_min_range := 6.0                  # closer than this it fights with its claws
@export var shot_interval := 1.3
@export var arrow_speed := 42.0
@export var arrow_damage_factor := 0.5            # of the leader's claw damage
@export var arrow_spread_degrees := 1.5
@export var warp_far_distance := 26.0             # farther away than this it warps next to you
@export var warp_cooldown := 7.0
@export var warp_arrive_distance := 9.0
@export var volley_cooldown := 9.0
@export var volley_arrows := 4
@export var volley_range := 70.0
@export var shadow_color := Color(0.28, 0.08, 0.45)

var enemy: CharacterBody3D
var _sz := 2.0
var _shot_cd := 1.0
var _warp_cd := 3.0
var _volley_cd := 5.0
var _warp_t := -1.0                  # >=0 while it is melted into shadow
var _warp_dest := Vector3.ZERO
var _warp_moved := false
var _then_volley := false
var _pending: Array = []             # arrows waiting to come out of a gate: {t, from, dir}
var _arrows: Array = []              # flying arrows: {node, vel, life, stuck}
var _bow: Node3D
var _old_layer := 0
var _old_mask := 0
var _hurt_warp_hp := 1.0
var _shadow_mat: StandardMaterial3D
var _arrow_mat: StandardMaterial3D
var _wood_mat: StandardMaterial3D


func _ready() -> void:
	enemy = get_parent() as CharacterBody3D
	_sz = float(enemy.get("variant_size")) if enemy.get("variant_size") != null else 2.0
	enemy.set("sight_range", maxf(float(enemy.get("sight_range")), bow_range + 10.0))      # an archer sees far
	enemy.set("detection_radius", maxf(float(enemy.get("detection_radius")), 18.0))
	_hurt_warp_hp = float(enemy.get("max_health")) * 0.7
	_shadow_mat = StandardMaterial3D.new()
	_shadow_mat.albedo_color = Color(shadow_color.r * 0.4, shadow_color.g * 0.4, shadow_color.b * 0.5, 0.75)
	_shadow_mat.emission_enabled = true
	_shadow_mat.emission = shadow_color
	_shadow_mat.emission_energy_multiplier = 1.4
	_shadow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_shadow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_arrow_mat = StandardMaterial3D.new()
	_arrow_mat.albedo_color = Color(0.7, 0.45, 1.0)
	_arrow_mat.emission_enabled = true
	_arrow_mat.emission = Color(0.55, 0.25, 1.0)
	_arrow_mat.emission_energy_multiplier = 2.0
	_wood_mat = StandardMaterial3D.new()
	_wood_mat.albedo_color = Color(0.5, 0.31, 0.14)
	_wood_mat.roughness = 0.8
	_build_bow()


func _build_bow() -> void:
	_bow = Node3D.new()
	enemy.add_child(_bow)
	var half_h := 1.0
	var cs := enemy.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if cs != null and cs.shape is CapsuleShape3D:
		half_h = (cs.shape as CapsuleShape3D).height * 0.5
	_bow.position = Vector3(0.62 * _sz * 0.8, half_h * 0.1, -0.62 * _sz * 0.8)
	var r := 0.62 * _sz * 0.8
	var n := 10
	var prev := Vector3.ZERO
	for i in n + 1:
		var a := deg_to_rad(lerpf(-62.0, 62.0, float(i) / float(n)))
		var p := Vector3(0.0, r * sin(a), -r * (cos(a) - cos(deg_to_rad(62.0))) * 0.8)
		if i > 0:
			var seg := MeshInstance3D.new()
			var bm := BoxMesh.new()
			var len := p.distance_to(prev)
			bm.size = Vector3(0.1 * _sz * 0.7, 0.1 * _sz * 0.7, len + 0.03)
			seg.mesh = bm
			seg.material_override = _wood_mat
			_bow.add_child(seg)
			seg.position = (p + prev) * 0.5
			seg.transform = Transform3D(Basis.looking_at(p - prev, Vector3.RIGHT), (p + prev) * 0.5)
		prev = p
	var top := Vector3(0.0, r * sin(deg_to_rad(62.0)), 0.0)
	var str_m := MeshInstance3D.new()
	var sm := BoxMesh.new()
	sm.size = Vector3(0.025, top.y * 2.0, 0.025)
	str_m.mesh = sm
	var smat := StandardMaterial3D.new()
	smat.albedo_color = Color(0.85, 0.8, 0.7)
	str_m.material_override = smat
	_bow.add_child(str_m)
	var nock := MeshInstance3D.new()                       # an arrow held ready on the string
	var nb := BoxMesh.new()
	nb.size = Vector3(0.04, 0.04, r * 1.5)
	nock.mesh = nb
	var nmat := StandardMaterial3D.new()
	nmat.albedo_color = Color(0.85, 0.8, 0.68)
	nock.material_override = nmat
	nock.position = Vector3(0.0, 0.0, -r * 0.55)
	_bow.add_child(nock)
	var tip := MeshInstance3D.new()
	var tb := PrismMesh.new()
	tb.size = Vector3(0.1, 0.16, 0.05)
	tip.mesh = tb
	tip.material_override = _wood_mat
	tip.position = Vector3(0.0, 0.0, -r * 1.33)
	tip.rotation = Vector3(-PI * 0.5, 0.0, 0.0)
	_bow.add_child(tip)
	for c in _bow.get_children():
		if c is GeometryInstance3D:
			(c as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _physics_process(delta: float) -> void:
	_update_arrows(delta)
	if enemy == null or bool(enemy.get("is_dead")):
		if _bow != null and is_instance_valid(_bow):
			_bow.visible = false
		if _warp_t >= 0.0:
			_end_warp()
		return
	if _warp_t >= 0.0:
		_warp_step(delta)
	var k := _pending.size() - 1
	while k >= 0:
		var pd: Dictionary = _pending[k]
		pd["t"] = float(pd["t"]) - delta
		if float(pd["t"]) <= 0.0:
			_fire_arrow(pd["from"], _aim_dir(pd["from"], 0.8), true)
			_spawn_burst(pd["from"], 0.5, 6)
			_pending.remove_at(k)
		k -= 1


## Called by enemy.gd every physics frame while it is chasing you. True = the leader is busy with a power this frame (it stands still,
## faces you and does not walk or claw); false = carry on with the normal chase and claw attack.
func tick(delta: float) -> bool:
	var player := enemy.get("player") as Node3D
	if player == null:
		return false
	_shot_cd -= delta
	_warp_cd -= delta
	_volley_cd -= delta
	if _warp_t >= 0.0:
		enemy.velocity.x = 0.0
		enemy.velocity.z = 0.0
		return true
	var d := player.global_position - enemy.global_position
	d.y = 0.0
	var dist := d.length()
	var los := bool(enemy.get("can_see_player"))
	# Transport: far away, or hurt and being clawed at.
	if _warp_cd <= 0.0 and dist > warp_far_distance:
		_start_warp(warp_arrive_distance, false)
		return true
	if _warp_cd <= 0.0 and dist < 5.0 and float(enemy.get("health")) < _hurt_warp_hp:
		_hurt_warp_hp = float(enemy.get("health")) - float(enemy.get("max_health")) * 0.15
		_start_warp(randf_range(16.0, 22.0), true)             # steps away into the shadows, then shoots through the gates
		return true
	if dist < bow_min_range:
		return false                                           # in claw range: it fights
	# Arrows through the shadow gates (no clear line needed).
	if _volley_cd <= 0.0 and dist < volley_range:
		_open_volley()
		return true
	# The bow.
	if los and dist < bow_range:
		_face(player.global_position, delta)
		enemy.velocity.x = move_toward(enemy.velocity.x, 0.0, 30.0 * delta)
		enemy.velocity.z = move_toward(enemy.velocity.z, 0.0, 30.0 * delta)
		if _shot_cd <= 0.0:
			_shot_cd = shot_interval
			var from := _hand_pos()
			_fire_arrow(from, _aim_dir(from, arrow_spread_degrees), false)
		return true
	return false


func _face(target: Vector3, delta: float) -> void:
	enemy.call("_face_position", target, 9.0, delta)


func _hand_pos() -> Vector3:
	var b := enemy.global_transform.basis
	return enemy.global_position + b * Vector3(0.62 * _sz * 0.8, 0.5 * _sz * 0.8, -0.9 * _sz * 0.8)


func _aim_dir(from: Vector3, spread_deg: float) -> Vector3:
	var player := enemy.get("player") as Node3D
	var target := player.global_position + Vector3(0, 0.2, 0)
	var vel: Vector3 = player.get("velocity") if player.get("velocity") != null else Vector3.ZERO
	var t := from.distance_to(target) / arrow_speed
	target += vel * t * 0.8                                    # leads a moving target
	var dir := (target - from).normalized()
	if spread_deg > 0.0:
		var s := deg_to_rad(spread_deg)
		dir = dir.rotated(Vector3.UP, randf_range(-s, s)).rotated(dir.cross(Vector3.UP).normalized() if absf(dir.y) < 0.95 else Vector3.RIGHT, randf_range(-s, s))
	return dir.normalized()


# ------------------------------------------------------------------------------------------------ arrows
func _fire_arrow(from: Vector3, dir: Vector3, glowing: bool) -> void:
	var a := Node3D.new()
	var shaft := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.025
	cm.bottom_radius = 0.025
	cm.height = 1.2
	shaft.mesh = cm
	shaft.material_override = _arrow_mat if glowing else _wood_mat
	shaft.rotation = Vector3(deg_to_rad(90.0), 0, 0)
	a.add_child(shaft)
	var tip := MeshInstance3D.new()
	var tm := CylinderMesh.new()
	tm.top_radius = 0.0
	tm.bottom_radius = 0.06
	tm.height = 0.2
	tip.mesh = tm
	tip.material_override = _arrow_mat if glowing else _shadow_mat
	tip.rotation = Vector3(deg_to_rad(-90.0), 0, 0)
	tip.position = Vector3(0, 0, -0.65)
	a.add_child(tip)
	enemy.get_tree().current_scene.add_child(a)
	a.global_position = from
	a.look_at(from + dir, Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT)
	_arrows.append({"node": a, "vel": dir * arrow_speed, "life": 5.0, "stuck": 0.0, "glow": glowing})


func _update_arrows(delta: float) -> void:
	var i := _arrows.size() - 1
	while i >= 0:
		var ar: Dictionary = _arrows[i]
		var n := ar["node"] as Node3D
		if n == null or not is_instance_valid(n):
			_arrows.remove_at(i)
			i -= 1
			continue
		if float(ar["stuck"]) > 0.0:
			ar["stuck"] = float(ar["stuck"]) - delta
			if float(ar["stuck"]) <= 0.0:
				n.queue_free()
				_arrows.remove_at(i)
			i -= 1
			continue
		ar["life"] = float(ar["life"]) - delta
		var v: Vector3 = ar["vel"]
		v.y -= 4.0 * delta                                     # a little drop
		ar["vel"] = v
		var a := n.global_position
		var b := a + v * delta
		var q := PhysicsRayQueryParameters3D.create(a, b)
		q.exclude = [enemy.get_rid()]
		var hit := n.get_world_3d().direct_space_state.intersect_ray(q)
		if not hit.is_empty():
			var col := hit["collider"] as Node
			n.global_position = hit["position"]
			if col != null and (col == enemy.get("player") or col.is_in_group("player")):
				var dmg := float(enemy.get("attack_damage")) * arrow_damage_factor
				col.call("take_damage", dmg, hit["position"], enemy)
				n.queue_free()
				_arrows.remove_at(i)
				i -= 1
				continue
			ar["stuck"] = 3.0
			i -= 1
			continue
		n.global_position = b
		if v.length() > 0.1:
			n.look_at(b + v, Vector3.UP if absf(v.normalized().y) < 0.95 else Vector3.RIGHT)
		if float(ar["life"]) <= 0.0:
			n.queue_free()
			_arrows.remove_at(i)
		i -= 1


# ------------------------------------------------------------------------------------------------ shadow warp
func _start_warp(dist: float, then_volley: bool) -> void:
	var player := enemy.get("player") as Node3D
	var dest := _find_spot(player.global_position, dist)
	if not dest.is_finite():
		_warp_cd = 2.0
		return
	_warp_cd = warp_cooldown
	_then_volley = then_volley
	_warp_dest = dest
	_warp_moved = false
	_warp_t = 0.0
	_spawn_burst(enemy.global_position, 1.0, 16)
	_old_layer = enemy.collision_layer
	_old_mask = enemy.collision_mask
	enemy.collision_layer = 0
	enemy.collision_mask = 0
	enemy.velocity = Vector3.ZERO


func _warp_step(delta: float) -> void:
	_warp_t += delta
	enemy.velocity = Vector3.ZERO
	if _warp_t < 0.4:
		enemy.visible = _warp_t < 0.15
	elif not _warp_moved:
		_warp_moved = true
		enemy.global_position = _warp_dest
		_spawn_burst(_warp_dest, 1.0, 16)
	if _warp_t >= 0.7:
		_end_warp()
		if _then_volley:
			_volley_cd = 0.0


func _end_warp() -> void:
	_warp_t = -1.0
	enemy.visible = true
	enemy.collision_layer = _old_layer
	enemy.collision_mask = _old_mask
	enemy.velocity = Vector3.ZERO


func _find_spot(around: Vector3, dist: float) -> Vector3:
	var space := enemy.get_world_3d().direct_space_state
	# how high the origin sits above the ground
	var q0 := PhysicsRayQueryParameters3D.create(enemy.global_position + Vector3.UP * 0.5, enemy.global_position + Vector3.DOWN * 6.0)
	q0.exclude = [enemy.get_rid()]
	var h0 := space.intersect_ray(q0)
	var off := enemy.global_position.y - (float(h0["position"].y) if not h0.is_empty() else enemy.global_position.y - 1.0)
	var wt = enemy.get("water_terrain")
	for t in 10:
		var ang := randf() * TAU
		var p := around + Vector3(cos(ang), 0, sin(ang)) * dist
		var q := PhysicsRayQueryParameters3D.create(Vector3(p.x, around.y + 40.0, p.z), Vector3(p.x, around.y - 60.0, p.z))
		q.exclude = [enemy.get_rid(), (enemy.get("player") as Node3D).get_rid()] if (enemy.get("player") as Node3D) is CollisionObject3D else [enemy.get_rid()]
		var h := space.intersect_ray(q)
		if h.is_empty():
			continue
		var gy: float = h["position"].y
		if absf(gy - around.y) > 12.0:
			continue
		if wt != null and float(wt.call("water_depth_at", p.x, p.z)) > 0.5:
			continue
		return Vector3(p.x, gy + off + 0.05, p.z)
	return Vector3(INF, INF, INF)


func _open_volley() -> void:
	_volley_cd = volley_cooldown
	_shot_cd = shot_interval
	var player := enemy.get("player") as Node3D
	var b := enemy.global_transform.basis
	var gate_a := enemy.global_position + b * Vector3(0, 0.35 * _sz * 0.8, -1.8 * _sz * 0.8)
	var ang := randf() * TAU
	var gate_b := player.global_position + Vector3(cos(ang), 0, sin(ang)) * randf_range(5.0, 8.0) + Vector3(0, randf_range(1.5, 3.2), 0)
	_spawn_gate(gate_a, (player.global_position - gate_a).normalized())
	_spawn_gate(gate_b, (player.global_position - gate_b).normalized())
	for i in volley_arrows:
		_pending.append({"t": 0.7 + 0.28 * i, "from": gate_b})


func _spawn_gate(pos: Vector3, facing: Vector3) -> void:
	var g := Node3D.new()
	enemy.get_tree().current_scene.add_child(g)
	g.global_position = pos
	g.look_at(pos + facing, Vector3.UP if absf(facing.y) < 0.95 else Vector3.RIGHT)
	var ring := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 0.95
	tm.outer_radius = 1.2
	ring.mesh = tm
	ring.material_override = _shadow_mat
	ring.rotation = Vector3(deg_to_rad(90.0), 0, 0)
	g.add_child(ring)
	var disc := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 1.0
	cm.bottom_radius = 1.0
	cm.height = 0.02
	disc.mesh = cm
	var dm := StandardMaterial3D.new()
	dm.albedo_color = Color(0.02, 0.0, 0.05, 0.92)
	dm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	disc.material_override = dm
	disc.rotation = Vector3(deg_to_rad(90.0), 0, 0)
	g.add_child(disc)
	for c in g.get_children():
		(c as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	g.scale = Vector3.ONE * 0.05
	var tw := g.create_tween()
	tw.tween_property(g, "scale", Vector3.ONE * (0.9 + 0.1 * _sz), 0.25).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_interval(1.5)
	tw.tween_property(g, "scale", Vector3.ONE * 0.02, 0.25)
	tw.tween_callback(g.queue_free)


## A puff of shadow: a dark sphere that swells and fades, and wisps that fly out.
func _spawn_burst(pos: Vector3, size: float, wisps: int) -> void:
	var root := Node3D.new()
	enemy.get_tree().current_scene.add_child(root)
	root.global_position = pos
	var s := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.7 * _sz * 0.6 * size
	sm.height = sm.radius * 2.0
	s.mesh = sm
	var m := _shadow_mat.duplicate() as StandardMaterial3D
	s.material_override = m
	s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(s)
	var tw := root.create_tween().set_parallel(true)
	tw.tween_property(s, "scale", Vector3.ONE * 2.2, 0.55)
	tw.tween_property(m, "albedo_color:a", 0.0, 0.55)
	for i in wisps:
		var w := MeshInstance3D.new()
		var wm := SphereMesh.new()
		wm.radius = 0.12
		wm.height = 0.24
		w.mesh = wm
		w.material_override = m
		w.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(w)
		w.position = Vector3(randf_range(-0.4, 0.4), randf_range(0.0, 1.2), randf_range(-0.4, 0.4)) * _sz * 0.5
		var dest := w.position + Vector3(randf_range(-1, 1), randf_range(0.3, 1.6), randf_range(-1, 1)) * _sz
		tw.tween_property(w, "position", dest, 0.7)
	tw.chain().tween_callback(root.queue_free)
