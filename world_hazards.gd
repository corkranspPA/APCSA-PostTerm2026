extends Node3D
## WORLD HAZARDS: wildfires and volcanoes. Attach it to a plain Node3D (it finds the ground, the player and the weather itself).
##
## FIRES   start on their own now and then on dry ground near you, when lightning strikes (weather.gd calls ignite() for you),
##         or when a volcano throws lava. They grow, spread a little to dry ground, burn out and leave a black scorch mark.
##         Rain, snow and water put them out. Standing in one hurts you and the enemies.
## VOLCANOES  (ground_chunks.gd makes the mountains; this draws the glowing lava in the crater, the smoke plume and sparks, and
##         now and then an eruption that throws lava and starts fires on the slopes.) Stepping on lava hurts.
##
## From any script:  get_tree().get_first_node_in_group("wildfire").ignite(Vector3(x, y, z))

@export var terrain: Node
@export var player: Node3D
@export var weather: Node                                # found automatically

@export_group("Fires")
@export var fires_enabled := true
@export var random_fires := true                          # fires that start by themselves
@export var random_fire_interval := 150.0                 # average seconds between them
@export var random_fire_min_distance := 50.0
@export var random_fire_max_distance := 240.0
@export var burn_time := 55.0                             # average seconds a fire burns
@export var spread_chance := 0.55                         # chance each 8 seconds that a burning fire lights the ground next to it
@export var max_generations := 5                          # a fire's offspring stop spreading after this many steps, so it never takes over the world
@export var max_fires := 36
@export var fire_damage := 14.0                           # health per second to anything standing in the flames
@export var rain_puts_out := true
@export var scorch_marks := true

@export_group("Volcanoes")
@export var volcanoes_enabled := true
@export var volcano_view_distance := 1600.0               # volcanoes this close get their lava, light and smoke
@export var eruptions := true
@export var eruption_interval := 70.0                     # average seconds between eruptions of a volcano
@export var lava_damage := 45.0                           # health per second standing in lava
@export var eruption_fire_count := 4                      # fires each eruption lands on the slopes

var _seed_rng := RandomNumberGenerator.new()
var _fires: Array = []                                    # [{pos, age, life, size, gen, node, spread_t, lava}]
var _soft: Texture2D
var _flame_mat: StandardMaterial3D
var _smoke_mat: StandardMaterial3D
var _flame_ramp: GradientTexture1D
var _smoke_ramp: GradientTexture1D
var _flame_mesh: QuadMesh
var _smoke_mesh: QuadMesh
var _t_random := 60.0
var _t_damage := 0.0
var _t_light := 0.0
var _t_vol := 0.0
var _vols := {}                                           # key -> {node, light, lava, next_erupt, site}
var _lava_shader: Shader
var _pending: Array = []                                  # delayed ignitions [{t, pos, power}]


func _ready() -> void:
	add_to_group("wildfire")
	_seed_rng.randomize()
	call_deferred("_setup")


func _setup() -> void:
	if terrain == null:
		terrain = _find_terrain(get_tree().root)
	if player == null:
		player = get_tree().get_first_node_in_group("player") as Node3D
	if weather == null:
		weather = get_tree().get_first_node_in_group("weather")
	if weather == null:
		weather = _find_weather(get_tree().root)
	_make_assets()
	_t_random = _seed_rng.randf_range(0.3, 1.0) * random_fire_interval


func _find_terrain(n: Node) -> Node:
	if n.has_method("height_at") and n.has_method("is_wet_at"):
		return n
	for c in n.get_children():
		var r := _find_terrain(c)
		if r != null:
			return r
	return null


func _find_weather(n: Node) -> Node:
	if n.get("rain_level") != null and n.has_method("strike_lightning"):
		return n
	for c in n.get_children():
		var r := _find_weather(c)
		if r != null:
			return r
	return null


func _rain() -> float:
	if weather != null and weather.get("rain_level") != null:
		return float(weather.get("rain_level"))
	return 0.0


func _snow() -> float:
	if weather != null and weather.get("snow_cover") != null:
		return float(weather.get("snow_cover"))
	return 0.0


# ---------------------------------------------------------------- assets
func _make_assets() -> void:
	var g := Gradient.new()
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 64
	gt.height = 64
	_soft = gt
	_flame_mat = StandardMaterial3D.new()
	_flame_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_flame_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_flame_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	_flame_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	_flame_mat.vertex_color_use_as_albedo = true
	_flame_mat.albedo_texture = _soft
	_flame_mat.disable_receive_shadows = true
	_smoke_mat = StandardMaterial3D.new()
	_smoke_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_smoke_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_smoke_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	_smoke_mat.vertex_color_use_as_albedo = true
	_smoke_mat.albedo_texture = _soft
	_flame_mesh = QuadMesh.new()
	_flame_mesh.size = Vector2(1.0, 1.0)
	_flame_mesh.material = _flame_mat
	_smoke_mesh = QuadMesh.new()
	_smoke_mesh.size = Vector2(1.0, 1.0)
	_smoke_mesh.material = _smoke_mat
	var fg := Gradient.new()
	fg.colors = PackedColorArray([Color(1.0, 0.9, 0.4, 0.0), Color(1.0, 0.75, 0.25, 0.9), Color(1.0, 0.35, 0.08, 0.7), Color(0.2, 0.1, 0.06, 0.0)])
	fg.offsets = PackedFloat32Array([0.0, 0.12, 0.55, 1.0])
	_flame_ramp = GradientTexture1D.new()
	_flame_ramp.gradient = fg
	var sg := Gradient.new()
	sg.colors = PackedColorArray([Color(0.1, 0.1, 0.1, 0.0), Color(0.16, 0.15, 0.15, 0.55), Color(0.35, 0.34, 0.34, 0.0)])
	sg.offsets = PackedFloat32Array([0.0, 0.2, 1.0])
	_smoke_ramp = GradientTexture1D.new()
	_smoke_ramp.gradient = sg
	_lava_shader = Shader.new()
	_lava_shader.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;
uniform float tm = 0.0;
float h21(vec2 p) { p = fract(p * vec2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
float vn(vec2 p) { vec2 i = floor(p); vec2 f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h21(i), h21(i + vec2(1, 0)), f.x), mix(h21(i + vec2(0, 1)), h21(i + vec2(1, 1)), f.x), f.y); }
void fragment() {
	vec2 p = UV * 14.0;
	float n = vn(p + vec2(tm * 0.06, 0.0)) * 0.55 + vn(p * 2.3 - vec2(0.0, tm * 0.09)) * 0.3 + vn(p * 5.1 + tm * 0.1) * 0.15;
	float crust = smoothstep(0.52, 0.72, vn(p * 1.4 + 9.0 + tm * 0.02));
	vec3 hot = mix(vec3(1.0, 0.25, 0.02), vec3(1.0, 0.85, 0.3), n);
	vec3 cool = vec3(0.12, 0.05, 0.03);
	ALBEDO = mix(hot * 1.4, cool, crust * 0.8);
}
"""


# ---------------------------------------------------------------- fires
## Lights a fire at pos. power scales its size and burn time. force = it burns even in rain (lightning, lava). Returns true if it started.
func ignite(pos: Vector3, power: float = 1.0, force: bool = false) -> bool:
	if not fires_enabled or _flame_mesh == null:
		return false
	if _fires.size() >= max_fires:
		return false
	if terrain != null:
		if terrain.has_method("is_water_at") and terrain.call("is_water_at", pos.x, pos.z):
			return false
		if terrain.has_method("height_at"):
			pos.y = float(terrain.call("height_at", pos.x, pos.z))
	if not force:
		if _rain() > 0.3 or _snow() > 0.35:
			return false
	else:
		if _rain() > 0.5 and _seed_rng.randf() < 0.6:
			return false
	for f in _fires:
		if (f["pos"] as Vector3).distance_to(pos) < 2.0:
			return false
	return _add_fire(pos, power, 0)


func _add_fire(pos: Vector3, power: float, gen: int) -> bool:
	var node := Node3D.new()
	node.top_level = true
	add_child(node)
	node.global_position = pos
	var flame := CPUParticles3D.new()
	flame.amount = 22
	flame.lifetime = 1.0
	flame.local_coords = false
	flame.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	flame.emission_sphere_radius = 0.9
	flame.direction = Vector3.UP
	flame.spread = 14.0
	flame.initial_velocity_min = 1.3
	flame.initial_velocity_max = 3.2
	flame.gravity = Vector3(0, 1.2, 0)
	flame.scale_amount_min = 1.2
	flame.scale_amount_max = 2.4
	flame.color_ramp = _flame_ramp.gradient
	flame.mesh = _flame_mesh
	flame.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	flame.position = Vector3(0, 0.3, 0)
	node.add_child(flame)
	var smoke := CPUParticles3D.new()
	smoke.amount = 10
	smoke.lifetime = 4.0
	smoke.local_coords = false
	smoke.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	smoke.emission_sphere_radius = 0.8
	smoke.direction = Vector3.UP
	smoke.spread = 12.0
	smoke.initial_velocity_min = 1.6
	smoke.initial_velocity_max = 2.8
	smoke.gravity = Vector3(0.4, 0.9, 0.2)
	smoke.scale_amount_min = 2.0
	smoke.scale_amount_max = 4.5
	smoke.color_ramp = _smoke_ramp.gradient
	smoke.mesh = _smoke_mesh
	smoke.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	smoke.position = Vector3(0, 1.4, 0)
	node.add_child(smoke)
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.55, 0.2)
	light.omni_range = 14.0
	light.light_energy = 0.0
	light.shadow_enabled = false
	light.position = Vector3(0, 1.2, 0)
	light.visible = false
	node.add_child(light)
	node.scale = Vector3.ONE * 0.2
	_fires.append({"pos": pos, "age": 0.0, "life": burn_time * power * _seed_rng.randf_range(0.7, 1.4), "size": 0.0, "power": power, "gen": gen, "node": node, "light": light, "flame": flame, "smoke": smoke, "spread_t": _seed_rng.randf_range(5.0, 9.0), "ph": _seed_rng.randf() * 10.0})
	return true


func _process(delta: float) -> void:
	if terrain == null or player == null:
		return
	var pp := player.global_position
	# delayed ignitions (lava bombs landing)
	for i in range(_pending.size() - 1, -1, -1):
		var p: Dictionary = _pending[i]
		p["t"] = float(p["t"]) - delta
		if float(p["t"]) <= 0.0:
			_burst_embers(p["pos"], 24, 14.0)
			ignite(p["pos"], float(p["power"]), true)
			_pending.remove_at(i)
	# random fires
	if fires_enabled and random_fires:
		_t_random -= delta
		if _t_random <= 0.0:
			_t_random = random_fire_interval * _seed_rng.randf_range(0.4, 1.6)
			var a := _seed_rng.randf() * TAU
			var d := _seed_rng.randf_range(random_fire_min_distance, random_fire_max_distance)
			ignite(pp + Vector3(cos(a) * d, 0.0, sin(a) * d), _seed_rng.randf_range(0.7, 1.3), false)
	_update_fires(delta, pp)
	if volcanoes_enabled:
		_t_vol -= delta
		if _t_vol <= 0.0:
			_t_vol = 2.5
			_refresh_volcanoes(pp)
		_update_volcanoes(delta, pp)


func _update_fires(delta: float, pp: Vector3) -> void:
	var rain := _rain()
	var snow := _snow()
	_t_damage -= delta
	var do_damage := _t_damage <= 0.0
	if do_damage:
		_t_damage = 0.4
	_t_light -= delta
	var do_light := _t_light <= 0.0
	if do_light:
		_t_light = 0.5
	var lit: Array = []
	for i in range(_fires.size() - 1, -1, -1):
		var f: Dictionary = _fires[i]
		var age: float = f["age"] + delta
		if rain_puts_out and not bool(f.get("lava", false)):
			age += delta * (rain * 3.0 + snow * 2.0)         # wet weather burns it out faster
		f["age"] = age
		var life: float = f["life"]
		var t := age / life
		var grow := clampf(age / 6.0, 0.0, 1.0)
		var fade := 1.0 - smoothstep(0.78, 1.0, t)
		var sz := (0.25 + 0.75 * grow) * fade * float(f["power"])
		f["size"] = sz
		var node: Node3D = f["node"]
		if not is_instance_valid(node):
			_fires.remove_at(i)
			continue
		node.scale = Vector3.ONE * maxf(sz, 0.05)
		var flame: CPUParticles3D = f["flame"]
		flame.emitting = fade > 0.05
		var pos: Vector3 = f["pos"]
		# spread
		f["spread_t"] = float(f["spread_t"]) - delta
		if float(f["spread_t"]) <= 0.0:
			f["spread_t"] = _seed_rng.randf_range(6.0, 10.0)
			if grow > 0.8 and int(f["gen"]) < max_generations and _seed_rng.randf() < spread_chance * clampf(1.0 - rain * 2.5, 0.0, 1.0):
				var a := _seed_rng.randf() * TAU
				var d := _seed_rng.randf_range(3.5, 7.0)
				var np := pos + Vector3(cos(a) * d, 0.0, sin(a) * d)
				if ignite_spread(np, float(f["power"]) * 0.9, int(f["gen"]) + 1):
					pass
		# damage
		if do_damage and sz > 0.35:
			var r := 2.3 * sz + 0.6
			if player.global_position.distance_to(pos) < r and absf(player.global_position.y - pos.y) < 3.0:
				if player.has_method("take_damage"):
					player.call("take_damage", fire_damage * 0.4 * sz, pos, null)
			for e in get_tree().get_nodes_in_group("enemy"):
				if e is Node3D and e.get("is_dead") != true:
					if (e as Node3D).global_position.distance_to(pos) < r and e.has_method("take_damage"):
						e.call("take_damage", fire_damage * 0.4 * sz * 1.5, pos, null)
		if do_light:
			lit.append([pp.distance_squared_to(pos), f])
		if age >= life:
			_finish_fire(f)
			_fires.remove_at(i)
	if do_light:
		lit.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		for k in lit.size():
			var f: Dictionary = lit[k][1]
			var lt: OmniLight3D = f["light"]
			var near_ok := k < 5 and float(lit[k][0]) < 160.0 * 160.0
			lt.visible = near_ok
			lt.light_energy = (1.6 + 0.5 * sin(float(Time.get_ticks_msec()) * 0.013 + float(f["ph"]))) * float(f["size"]) if near_ok else 0.0


func ignite_spread(pos: Vector3, power: float, gen: int) -> bool:
	if _fires.size() >= max_fires:
		return false
	if terrain != null:
		if terrain.has_method("is_water_at") and terrain.call("is_water_at", pos.x, pos.z):
			return false
		if terrain.has_method("is_wet_at") and terrain.call("is_wet_at", pos.x, pos.z, 0.5):
			return false
		pos.y = float(terrain.call("height_at", pos.x, pos.z))
	for f in _fires:
		if (f["pos"] as Vector3).distance_to(pos) < 2.5:
			return false
	return _add_fire(pos, power, gen)


func _finish_fire(f: Dictionary) -> void:
	var node: Node3D = f["node"]
	var pos: Vector3 = f["pos"]
	if is_instance_valid(node):
		(f["flame"] as CPUParticles3D).emitting = false
		(f["smoke"] as CPUParticles3D).emitting = false
		(f["light"] as OmniLight3D).visible = false
		get_tree().create_timer(5.0).timeout.connect(node.queue_free)
	if scorch_marks:
		var m := QuadMesh.new()
		m.size = Vector2(5.5, 5.5) * float(f["power"])
		m.orientation = PlaneMesh.FACE_Y
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_texture = _soft
		mat.albedo_color = Color(0.02, 0.02, 0.02, 0.7)
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.material = mat
		var mi := MeshInstance3D.new()
		mi.mesh = m
		mi.top_level = true
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
		mi.global_position = pos + Vector3(0, 0.08, 0)
		var tw := create_tween()
		tw.tween_interval(90.0)
		tw.tween_property(mat, "albedo_color:a", 0.0, 120.0)
		tw.tween_callback(mi.queue_free)


func _burst_embers(pos: Vector3, amount: int, speed: float) -> void:
	var p := CPUParticles3D.new()
	p.amount = amount
	p.lifetime = 1.4
	p.one_shot = true
	p.explosiveness = 1.0
	p.direction = Vector3.UP
	p.spread = 70.0
	p.initial_velocity_min = speed * 0.4
	p.initial_velocity_max = speed
	p.gravity = Vector3(0, -9.8, 0)
	p.scale_amount_min = 0.3
	p.scale_amount_max = 0.8
	p.color_ramp = _flame_ramp.gradient
	p.mesh = _flame_mesh
	p.top_level = true
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(p)
	p.global_position = pos + Vector3(0, 0.5, 0)
	p.emitting = true
	get_tree().create_timer(3.0).timeout.connect(p.queue_free)


# ---------------------------------------------------------------- volcanoes
func _refresh_volcanoes(pp: Vector3) -> void:
	if not terrain.has_method("volcano_sites_near"):
		return
	var sites: Array = terrain.call("volcano_sites_near", pp.x, pp.z, volcano_view_distance)
	var keep := {}
	for s in sites:
		if float(s[3]) < 3.0:
			continue                                          # a volcano under the sea or a lake gets no lava
		var key := Vector2i(int(s[0]), int(s[1]))
		keep[key] = true
		if not _vols.has(key):
			_vols[key] = _make_volcano(s)
	for key in _vols.keys():
		if not keep.has(key):
			(_vols[key]["node"] as Node).queue_free()
			_vols.erase(key)


func _make_volcano(s: Array) -> Dictionary:
	var cx: float = s[0]
	var cz: float = s[1]
	var cr: float = maxf(float(s[2]), 6.0)
	var ly: float = s[3]
	var node := Node3D.new()
	node.top_level = true
	add_child(node)
	node.global_position = Vector3(cx, ly, cz)
	# glowing lava lake
	var disc := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = cr * 1.05
	cm.bottom_radius = cr * 1.05
	cm.height = 0.1
	cm.radial_segments = 32
	disc.mesh = cm
	var lm := ShaderMaterial.new()
	lm.shader = _lava_shader
	disc.material_override = lm
	disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(disc)
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.45, 0.12)
	light.omni_range = maxf(cr * 6.0, 120.0)
	light.light_energy = 3.0
	light.position = Vector3(0, 6.0, 0)
	node.add_child(light)
	# smoke plume
	var plume := GPUParticles3D.new()
	plume.amount = 70
	plume.lifetime = 16.0
	plume.local_coords = false
	plume.visibility_aabb = AABB(Vector3(-400, -20, -400), Vector3(800, 700, 800))
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = cr * 0.6
	pm.direction = Vector3.UP
	pm.spread = 12.0
	pm.initial_velocity_min = 14.0
	pm.initial_velocity_max = 26.0
	pm.gravity = Vector3(3.0, 0.5, 1.0)
	pm.scale_min = 12.0
	pm.scale_max = 30.0
	var sg := Gradient.new()
	sg.colors = PackedColorArray([Color(0.35, 0.18, 0.1, 0.0), Color(0.16, 0.14, 0.14, 0.95), Color(0.3, 0.29, 0.29, 0.0)])
	sg.offsets = PackedFloat32Array([0.0, 0.12, 1.0])
	var sgt := GradientTexture1D.new()
	sgt.gradient = sg
	pm.color_ramp = sgt
	plume.process_material = pm
	plume.draw_pass_1 = _smoke_mesh
	plume.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	plume.position = Vector3(0, 2.0, 0)
	node.add_child(plume)
	# sparks
	var sparks := GPUParticles3D.new()
	sparks.amount = 36
	sparks.lifetime = 3.2
	sparks.local_coords = false
	sparks.visibility_aabb = AABB(Vector3(-120, -20, -120), Vector3(240, 200, 240))
	var sm := ParticleProcessMaterial.new()
	sm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	sm.emission_sphere_radius = cr * 0.8
	sm.direction = Vector3.UP
	sm.spread = 35.0
	sm.initial_velocity_min = 8.0
	sm.initial_velocity_max = 26.0
	sm.gravity = Vector3(0, -9.8, 0)
	sm.scale_min = 0.5
	sm.scale_max = 1.2
	sm.color_ramp = _flame_ramp
	sparks.process_material = sm
	sparks.draw_pass_1 = _flame_mesh
	sparks.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(sparks)
	return {"node": node, "light": light, "lava": lm, "cr": cr, "ly": ly, "cx": cx, "cz": cz, "cone": float(s[4]),
		"next": _seed_rng.randf_range(0.3, 1.0) * eruption_interval, "ph": _seed_rng.randf() * 10.0}


func _update_volcanoes(delta: float, pp: Vector3) -> void:
	var t := float(Time.get_ticks_msec()) / 1000.0
	var hurt := false
	for key in _vols.keys():
		var v: Dictionary = _vols[key]
		(v["lava"] as ShaderMaterial).set_shader_parameter("tm", t)
		(v["light"] as OmniLight3D).light_energy = 3.0 + 0.8 * sin(t * 1.7 + float(v["ph"])) + 0.4 * sin(t * 4.1)
		if eruptions:
			v["next"] = float(v["next"]) - delta
			if float(v["next"]) <= 0.0:
				v["next"] = eruption_interval * _seed_rng.randf_range(0.5, 1.5)
				_erupt(v)
		# lava hurts
		var dx := pp.x - float(v["cx"])
		var dz := pp.z - float(v["cz"])
		if sqrt(dx * dx + dz * dz) < float(v["cr"]) * 1.0 and pp.y < float(v["ly"]) + 1.6:
			hurt = true
	if not hurt and terrain.has_method("_volcano_info") and _vols.size() > 0:
		var vi: Vector2 = terrain.call("_volcano_info", pp.x, pp.z)
		if vi.y > 0.6 and pp.y < float(terrain.call("height_at", pp.x, pp.z)) + 1.8:
			hurt = true
	if hurt and player.has_method("take_damage"):
		_lava_t -= delta
		if _lava_t <= 0.0:
			_lava_t = 0.4
			player.call("take_damage", lava_damage * 0.4, player.global_position, null)


var _lava_t := 0.0


func _erupt(v: Dictionary) -> void:
	var node: Node3D = v["node"]
	var cr: float = v["cr"]
	var p := CPUParticles3D.new()
	p.amount = 60
	p.lifetime = 7.0
	p.one_shot = true
	p.explosiveness = 0.95
	p.direction = Vector3.UP
	p.spread = 42.0
	p.initial_velocity_min = 35.0
	p.initial_velocity_max = 75.0
	p.gravity = Vector3(0, -9.8, 0)
	p.scale_amount_min = 1.5
	p.scale_amount_max = 4.0
	p.color_ramp = _flame_ramp.gradient
	p.mesh = _flame_mesh
	p.top_level = true
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(p)
	p.global_position = node.global_position + Vector3(0, 2.0, 0)
	p.emitting = true
	get_tree().create_timer(9.0).timeout.connect(p.queue_free)
	# lava bombs land on the slopes and start fires
	if terrain == null:
		return
	for i in eruption_fire_count:
		var a := _seed_rng.randf() * TAU
		var d := _seed_rng.randf_range(cr * 1.6, float(v["cone"]) * 0.55)
		var x: float = float(v["cx"]) + cos(a) * d
		var z: float = float(v["cz"]) + sin(a) * d
		_pending.append({"t": _seed_rng.randf_range(4.0, 7.0), "pos": Vector3(x, float(terrain.call("height_at", x, z)), z), "power": _seed_rng.randf_range(0.8, 1.3)})
