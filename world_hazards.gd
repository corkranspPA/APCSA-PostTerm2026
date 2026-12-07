extends Node3D
## WORLD HAZARDS: wildfires and volcanoes. Attach it to a plain Node3D (it finds the ground, the player and the weather itself).
##
## FIRES   start when lightning strikes and when lava lands on wood (random fires are off unless you turn them on) (weather.gd calls ignite() for you),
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
@export var random_fires := false                         # fires that start by themselves (off: fires now come only from lightning, and from lava landing on wood)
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
@export var trees_burn := true                            # trees next to a fire (and struck by lightning) catch fire, burn, and fall
@export var tree_burn_time := 18.0                        # seconds a tree burns before it falls
@export var tree_catch_chance := 0.45                     # chance each 2 seconds that a tree beside a fire catches
@export var burning_trees_spread := true                  # a burning tree lights the ground round it, so a wood burns patch by patch
@export var max_burning_trees := 40

@export_group("Volcanoes")
@export var volcanoes_enabled := true
@export var volcano_view_distance := 1600.0               # volcanoes this close get their lava, light and smoke
@export var eruptions := true
@export var eruption_interval := 70.0                     # average seconds between eruptions of a volcano
@export var lava_damage := 45.0                           # health per second standing in lava
@export var eruption_bomb_count := 70                       # molten rocks thrown out by each eruption
@export var eruption_range := 1.3                          # how far they land, as a share of the volcano's cone radius
@export var eruption_fire_count := 4                      # fires each eruption lands on the slopes

var _seed_rng := RandomNumberGenerator.new()
var _fires: Array = []                                    # [{pos, age, life, size, gen, node, spread_t, lava}]
var _soft: Texture2D
var _puff: Texture2D                                      # a cloudy, uneven puff for smoke and ash
var _ash_mat: StandardMaterial3D
var _ash_mesh: QuadMesh
var _bombs: Array = []                                    # lava bombs in flight
var _burning: Array = []                                  # trees that are on fire
var _providers: Array = []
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
	_find_providers()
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
	_flame_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	_flame_mat.billboard_keep_scale = true
	_flame_mat.vertex_color_use_as_albedo = true
	_flame_mat.albedo_texture = _soft
	_flame_mat.disable_receive_shadows = true
	_smoke_mat = StandardMaterial3D.new()
	_smoke_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_smoke_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_smoke_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	_smoke_mat.billboard_keep_scale = true
	_smoke_mat.vertex_color_use_as_albedo = true
	_puff = _make_puff(128)
	_smoke_mat.albedo_texture = _puff
	_ash_mat = StandardMaterial3D.new()
	_ash_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ash_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	_ash_mat.billboard_keep_scale = true
	_ash_mat.vertex_color_use_as_albedo = true
	_ash_mat.albedo_texture = _puff
	_ash_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ash_mat.disable_receive_shadows = true
	_ash_mesh = QuadMesh.new()
	_ash_mesh.size = Vector2(1.0, 1.0)
	_ash_mesh.material = _ash_mat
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
render_mode cull_disabled, shadows_disabled;
uniform float tm = 0.0;
uniform float sc = 6.0;
vec2 h22(vec2 p) { p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3))); return fract(sin(p) * 43758.5453); }
float h21(vec2 p) { p = fract(p * vec2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
float vn(vec2 p) { vec2 i = floor(p); vec2 f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h21(i), h21(i + vec2(1, 0)), f.x), mix(h21(i + vec2(0, 1)), h21(i + vec2(1, 1)), f.x), f.y); }
// distance to the nearest cell wall: small = on a crack between crust plates
float cracks(vec2 p, float t) {
	vec2 i = floor(p); vec2 f = fract(p);
	float d1 = 8.0; float d2 = 8.0;
	for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
		vec2 g = vec2(float(x), float(y));
		vec2 o = h22(i + g);
		o = 0.5 + 0.45 * sin(t + 6.2831 * o);
		float d = length(g + o - f);
		if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) { d2 = d; }
	}
	return d2 - d1;
}
void fragment() {
	vec2 p = UV * sc;
	vec2 flow = vec2(tm * 0.05, tm * 0.03);
	float warp = vn(p * 0.8 + flow) * 1.6;
	float c = cracks(p + warp + flow * 2.0, tm * 0.15);
	float c2 = cracks(p * 2.1 - warp, tm * 0.22) ;
	float vein = 1.0 - smoothstep(0.0, 0.13, c);                // glowing seams
	float vein2 = (1.0 - smoothstep(0.0, 0.08, c2)) * 0.45;
	float pool = vn(p * 0.45 - flow * 3.0);
	float heat = clamp(vein + vein2, 0.0, 1.0);
	vec3 crust = vec3(0.07, 0.04, 0.035) * (0.7 + 0.6 * vn(p * 6.0));
	vec3 glow = mix(vec3(0.9, 0.12, 0.01), vec3(1.0, 0.72, 0.18), heat * heat);
	glow = mix(glow, vec3(1.0, 0.9, 0.5), smoothstep(0.9, 1.0, heat) * 0.6);
	float molten = clamp(vein + vein2 + pool * pool * 0.18, 0.0, 1.0);
	ALBEDO = mix(crust, glow, molten);
	EMISSION = glow * molten * 1.7 + vec3(0.8, 0.12, 0.01) * 0.12 * (0.5 + pool);
	ROUGHNESS = mix(0.95, 0.35, molten);
}
"""


func _make_puff(size: int) -> ImageTexture:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var nz := FastNoiseLite.new()
	nz.seed = 7
	nz.frequency = 0.025
	nz.fractal_octaves = 3
	var half := float(size) * 0.5
	for y in size:
		for x in size:
			var d := Vector2(float(x) - half + 0.5, float(y) - half + 0.5).length() / half
			var fall := smoothstep(1.0, 0.0, d)
			var n := nz.get_noise_2d(float(x), float(y)) * 0.5 + 0.5
			var a := clampf(fall * (0.65 + 0.7 * n), 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			img.set_pixel(x, y, Color(1, 1, 1, a))
	return ImageTexture.create_from_image(img)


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
	_fires.append({"pos": pos, "age": 0.0, "life": burn_time * power * _seed_rng.randf_range(0.7, 1.4), "size": 0.0, "power": power, "gen": gen, "node": node, "light": light, "flame": flame, "smoke": smoke, "spread_t": _seed_rng.randf_range(5.0, 9.0), "tree_t": _seed_rng.randf_range(0.5, 2.0), "ph": _seed_rng.randf() * 10.0})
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
	if trees_burn:
		_update_burning(delta)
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
		# trees next to the flames catch fire
		if trees_burn and sz > 0.45:
			f["tree_t"] = float(f["tree_t"]) - delta
			if float(f["tree_t"]) <= 0.0:
				f["tree_t"] = 2.0
				_check_trees(pos, sz, int(f["gen"]), rain)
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


## Water poured here puts out the fires near pos. Returns how many.
func extinguish_at(pos: Vector3, r: float) -> int:
	var n := 0
	for f in _fires:
		if (f["pos"] as Vector3).distance_to(pos) < r:
			f["age"] = float(f["life"]) + 1.0
			n += 1
	return n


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
func _ramp(cols: Array, offs: Array) -> GradientTexture1D:
	var g := Gradient.new()
	g.colors = PackedColorArray(cols)
	g.offsets = PackedFloat32Array(offs)
	var t := GradientTexture1D.new()
	t.gradient = g
	return t


func _grow_curve(a: float, b: float) -> CurveTexture:
	var c := Curve.new()
	c.add_point(Vector2(0, a))
	c.add_point(Vector2(1, b))
	var t := CurveTexture.new()
	t.curve = c
	return t


func _ash_particles(amount: int, life: float, one_shot: bool, vmin: float, vmax: float, spread: float, damp_min: float, damp_max: float, smin: float, smax: float, grow: float, rad: float, ramp: GradientTexture1D) -> CPUParticles3D:
	var p := CPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.one_shot = one_shot
	p.explosiveness = 0.9 if one_shot else 0.0
	p.local_coords = false
	p.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = rad
	p.direction = Vector3.UP
	p.spread = spread
	p.initial_velocity_min = vmin
	p.initial_velocity_max = vmax
	p.damping_min = damp_min
	p.damping_max = damp_max
	p.gravity = Vector3(5.0, 1.5, 2.0)
	p.scale_amount_min = smin
	p.scale_amount_max = smax
	var c := Curve.new()
	c.min_value = 0.0
	c.max_value = 4.0
	c.add_point(Vector2(0, 0.35))
	c.add_point(Vector2(1, grow))
	p.scale_amount_curve = c
	p.angle_min = 0.0
	p.angle_max = 360.0
	p.angular_velocity_min = -12.0
	p.angular_velocity_max = 12.0
	p.color_ramp = ramp.gradient
	p.mesh = _ash_mesh
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return p


func _glow_particles(amount: int, life: float, one_shot: bool, vmin: float, vmax: float, spread: float, smin: float, smax: float, rad: float, grav: float) -> CPUParticles3D:
	var p := CPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.one_shot = one_shot
	p.explosiveness = 0.95 if one_shot else 0.0
	p.local_coords = false
	p.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = rad
	p.direction = Vector3.UP
	p.spread = spread
	p.initial_velocity_min = vmin
	p.initial_velocity_max = vmax
	p.gravity = Vector3(0, -grav, 0)
	p.scale_amount_min = smin
	p.scale_amount_max = smax
	p.angle_min = 0.0
	p.angle_max = 360.0
	p.color_ramp = _flame_ramp.gradient
	p.mesh = _flame_mesh
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return p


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
	var cr: float = maxf(float(s[2]), 8.0)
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
	cm.radial_segments = 40
	disc.mesh = cm
	var lm := ShaderMaterial.new()
	lm.shader = _lava_shader
	lm.set_shader_parameter("sc", maxf(cr * 0.5, 6.0))
	disc.material_override = lm
	disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(disc)
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.45, 0.12)
	light.omni_range = maxf(cr * 8.0, 160.0)
	light.light_energy = 3.0
	light.position = Vector3(0, 8.0, 0)
	node.add_child(light)
	# the ash column: dark, billowing, climbing a few hundred metres and leaning with the wind
	var col_ramp := _ramp([Color(0.9, 0.38, 0.1, 0.0), Color(0.55, 0.22, 0.09, 0.85), Color(0.16, 0.14, 0.13, 0.92), Color(0.34, 0.32, 0.31, 0.8), Color(0.5, 0.49, 0.48, 0.0)], [0.0, 0.05, 0.22, 0.65, 1.0])
	var plume: CPUParticles3D = _ash_particles(300, 26.0, false, 20.0, 40.0, 9.0, 0.9, 1.4, 28.0, 60.0, 2.3, cr * 0.5, col_ramp)
	plume.position = Vector3(0, 3.0, 0)
	node.add_child(plume)
	# the glow at the foot of the column
	var glow: CPUParticles3D = _glow_particles(26, 2.6, false, 10.0, 20.0, 14.0, 22.0, 44.0, cr * 0.6, -1.0)
	glow.position = Vector3(0, 2.0, 0)
	node.add_child(glow)
	# a steady fountain of sparks
	var sparks: CPUParticles3D = _glow_particles(50, 3.4, false, 14.0, 40.0, 38.0, 0.7, 1.6, cr * 0.8, 9.8)
	node.add_child(sparks)
	return {"node": node, "light": light, "lava": lm, "cr": cr, "ly": ly, "cx": cx, "cz": cz, "cone": float(s[4]),
		"next": _seed_rng.randf_range(0.3, 1.0) * eruption_interval, "ph": _seed_rng.randf() * 10.0, "flash": 0.0}


func _update_volcanoes(delta: float, pp: Vector3) -> void:
	var t := float(Time.get_ticks_msec()) / 1000.0
	var hurt := false
	for key in _vols.keys():
		var v: Dictionary = _vols[key]
		(v["lava"] as ShaderMaterial).set_shader_parameter("tm", t)
		var fl: float = maxf(float(v["flash"]) - delta * 0.9, 0.0)
		v["flash"] = fl
		(v["light"] as OmniLight3D).light_energy = 3.0 + 0.8 * sin(t * 1.7 + float(v["ph"])) + 0.4 * sin(t * 4.1) + fl * 30.0
		if eruptions:
			v["next"] = float(v["next"]) - delta
			if float(v["next"]) <= 0.0:
				v["next"] = eruption_interval * _seed_rng.randf_range(0.5, 1.5)
				_erupt(v)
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
	_update_bombs(delta)


var _lava_t := 0.0


func _boom(pos: Vector3, power: float) -> void:
	if weather == null or player == null:
		return
	var d := player.global_position.distance_to(pos)
	var q = weather.get("_thunder_queue")
	if q is Array:
		(q as Array).append({"delay": minf(d / 343.0, 6.0), "dist": d, "power": power})
	if weather.get("camera_shake") == true and d < 900.0:
		weather.set("_shake", maxf(float(weather.get("_shake")), (1.0 - d / 900.0) * 0.9))


func _erupt(v: Dictionary) -> void:
	var node: Node3D = v["node"]
	var cr: float = v["cr"]
	var base := node.global_position
	v["flash"] = 1.0
	_boom(base, 1.6)
	# 1. the blast: a flash of light and a ball of fire
	var fl := MeshInstance3D.new()
	var fq := QuadMesh.new()
	fq.size = Vector2(1.0, 1.0)
	var fm := StandardMaterial3D.new()
	fm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	fm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	fm.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	fm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	fm.albedo_texture = _soft
	fm.albedo_color = Color(1.0, 0.7, 0.3, 1.0)
	fq.material = fm
	fl.mesh = fq
	fl.top_level = true
	fl.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(fl)
	fl.global_position = base + Vector3(0, 10.0, 0)
	fl.scale = Vector3.ONE * cr * 2.0
	var tw := create_tween().set_parallel(true)
	tw.tween_property(fl, "scale", Vector3.ONE * cr * 9.0, 1.4).set_ease(Tween.EASE_OUT)
	tw.tween_property(fm, "albedo_color:a", 0.0, 1.4)
	tw.chain().tween_callback(fl.queue_free)
	# 2. the shockwave ring
	_shock_ring(base + Vector3(0, 25.0, 0), cr)
	# 3. a thick burst of ash that rushes up and then spreads
	var burst_ramp := _ramp([Color(1.0, 0.5, 0.15, 0.0), Color(0.6, 0.25, 0.1, 0.9), Color(0.14, 0.12, 0.11, 0.95), Color(0.36, 0.34, 0.33, 0.7), Color(0.5, 0.49, 0.48, 0.0)], [0.0, 0.04, 0.2, 0.7, 1.0])
	var ash: CPUParticles3D = _ash_particles(160, 22.0, true, 55.0, 110.0, 32.0, 1.2, 2.2, 30.0, 70.0, 2.4, cr * 0.7, burst_ramp)
	ash.top_level = true
	add_child(ash)
	ash.global_position = base + Vector3(0, 4.0, 0)
	ash.emitting = true
	get_tree().create_timer(24.0).timeout.connect(ash.queue_free)
	# 4. fire and sparks thrown out
	var fire: CPUParticles3D = _glow_particles(160, 5.0, true, 45.0, 120.0, 55.0, 0.8, 2.6, cr * 0.6, 9.8)
	fire.top_level = true
	add_child(fire)
	fire.global_position = base + Vector3(0, 3.0, 0)
	fire.emitting = true
	get_tree().create_timer(7.0).timeout.connect(fire.queue_free)
	# 5. lava bombs that arc out and land on the slopes
	if terrain == null:
		return
	for i in eruption_bomb_count:
		var a := _seed_rng.randf() * TAU
		var cone := float(v["cone"])
		var d := _seed_rng.randf_range(cr * 1.5, cone * eruption_range * sqrt(_seed_rng.randf()))
		var x: float = float(v["cx"]) + cos(a) * d
		var z: float = float(v["cz"]) + sin(a) * d
		var target := Vector3(x, float(terrain.call("height_at", x, z)), z)
		var sz := _seed_rng.randf_range(0.6, 1.4) * (2.4 if _seed_rng.randf() < 0.12 else 1.0)    # now and then a huge boulder
		var from := base + Vector3(cos(a) * cr * 0.4, 4.0, sin(a) * cr * 0.4)
		var fire_it := _seed_rng.randf() < 0.5
		var delay := _seed_rng.randf_range(0.0, 5.0)
		if i < 12:
			delay = _seed_rng.randf_range(0.0, 0.6)
		get_tree().create_timer(delay).timeout.connect(_launch_bomb.bind(from, target, sz, fire_it))


## A pool of molten rock where a bomb lands: it glows, then cools to black rock and fades.
func _lava_splat(pos: Vector3, size: float) -> void:
	var mi := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 1.6 * size
	cyl.bottom_radius = 2.2 * size
	cyl.height = 0.25
	cyl.radial_segments = 12
	cyl.rings = 1
	mi.mesh = cyl
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.25, 0.1, 0.05)
	m.emission_enabled = true
	m.emission = Color(1.0, 0.4, 0.08)
	m.emission_energy_multiplier = 2.5
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mi.material_override = m
	mi.top_level = true
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	mi.global_position = pos + Vector3(0, 0.1, 0)
	mi.scale = Vector3(0.3, 1.0, 0.3)
	var tw := create_tween()
	tw.tween_property(mi, "scale", Vector3.ONE, 0.5).set_ease(Tween.EASE_OUT)
	tw.tween_property(m, "emission_energy_multiplier", 0.0, 14.0 * size).set_delay(1.0)
	tw.parallel().tween_property(m, "albedo_color:a", 0.0, 8.0).set_delay(12.0 * size)
	tw.tween_callback(mi.queue_free)


func _shock_ring(pos: Vector3, cr: float) -> void:
	var mi := MeshInstance3D.new()
	var pl := PlaneMesh.new()
	pl.size = Vector2(2.0, 2.0)
	mi.mesh = pl
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, shadows_disabled;
uniform float fade = 1.0;
void fragment() {
	float d = length(UV * 2.0 - 1.0);
	float ring = smoothstep(0.78, 0.94, d) * (1.0 - smoothstep(0.94, 1.0, d));
	ALBEDO = vec3(1.0, 0.8, 0.55) * 1.3;
	ALPHA = ring * fade * 0.6;
}
"""
	var m := ShaderMaterial.new()
	m.shader = sh
	mi.material_override = m
	mi.top_level = true
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	mi.global_position = pos
	mi.scale = Vector3.ONE * cr
	var tw := create_tween().set_parallel(true)
	tw.tween_property(mi, "scale", Vector3.ONE * 700.0, 4.5).set_ease(Tween.EASE_OUT)
	tw.tween_method(func(f: float) -> void: m.set_shader_parameter("fade", f), 1.0, 0.0, 4.5)
	tw.chain().tween_callback(mi.queue_free)


func _launch_bomb(from: Vector3, target: Vector3, size: float, starts_fire: bool) -> void:
	var flight := _seed_rng.randf_range(7.0, 11.0)
	var g := Vector3(0, -9.8, 0)
	var vel := (target - from - 0.5 * g * flight * flight) / flight
	var node := Node3D.new()
	node.top_level = true
	add_child(node)
	node.global_position = from
	var core := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.9 * size
	sm.height = 1.8 * size
	sm.radial_segments = 12
	sm.rings = 8
	core.mesh = sm
	var bm := StandardMaterial3D.new()
	bm.albedo_color = Color(0.2, 0.08, 0.04)
	bm.emission_enabled = true
	bm.emission = Color(1.0, 0.42, 0.08)
	bm.emission_energy_multiplier = 3.0
	core.material_override = bm
	core.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(core)
	var trail := CPUParticles3D.new()
	trail.amount = 30
	trail.lifetime = 2.2
	trail.local_coords = false
	trail.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	trail.emission_sphere_radius = 0.6 * size
	trail.gravity = Vector3(0, 1.0, 0)
	trail.scale_amount_min = 3.0 * size
	trail.scale_amount_max = 6.0 * size
	trail.color_ramp = _ramp([Color(1.0, 0.55, 0.15, 0.0), Color(0.9, 0.4, 0.1, 0.8), Color(0.18, 0.16, 0.15, 0.7), Color(0.3, 0.3, 0.3, 0.0)], [0.0, 0.05, 0.4, 1.0]).gradient
	trail.mesh = _ash_mesh
	trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(trail)
	_bombs.append({"node": node, "p0": from, "v": vel, "t": 0.0, "T": flight, "target": target, "fire": starts_fire, "trail": trail, "size": size})


func _update_bombs(delta: float) -> void:
	for i in range(_bombs.size() - 1, -1, -1):
		var b: Dictionary = _bombs[i]
		var node: Node3D = b["node"]
		if not is_instance_valid(node):
			_bombs.remove_at(i)
			continue
		var t: float = float(b["t"]) + delta
		b["t"] = t
		var T: float = b["T"]
		if t >= T:
			var tp: Vector3 = b["target"]
			var bsz: float = b["size"]
			_burst_embers(tp, int(14.0 + 14.0 * bsz), 12.0 + 6.0 * bsz)
			_boom(tp, 0.4 + 0.3 * bsz)
			_lava_splat(tp, bsz)
			if _wood_near(tp, 3.5 + 1.5 * bsz):                        # lava only starts a fire where it hits something that burns
				ignite(tp, 0.8 + 0.4 * bsz, true)
			_bomb_hit(tp, bsz)
			(b["trail"] as CPUParticles3D).emitting = false
			node.get_child(0).visible = false
			get_tree().create_timer(3.0).timeout.connect(node.queue_free)
			_bombs.remove_at(i)
			continue
		node.global_position = (b["p0"] as Vector3) + (b["v"] as Vector3) * t + Vector3(0, -4.9, 0) * t * t


## True when a tree (sakura or oak) stands within r of pos: what lava can set alight.
func _wood_near(pos: Vector3, r: float) -> bool:
	if _providers.is_empty():
		_find_providers()
	for p in _providers:
		var node: Node = p["node"]
		if not is_instance_valid(node):
			continue
		if p["kind"] == "weather":
			if not (node.call("_trees_in_radius", pos, r, false) as Array).is_empty():
				return true
		elif not (node.call("trees_near", pos, r) as Array).is_empty():
			return true
	return false


## A landing bomb hurts anything right under it.
func _bomb_hit(pos: Vector3, size: float) -> void:
	var r := 3.0 * size + 1.0
	if player != null and player.global_position.distance_to(pos) < r and player.has_method("take_damage"):
		player.call("take_damage", lava_damage * 0.6 * size, pos, null)
	for e in get_tree().get_nodes_in_group("enemy"):
		if e is Node3D and e.get("is_dead") != true and (e as Node3D).global_position.distance_to(pos) < r and e.has_method("take_damage"):
			e.call("take_damage", lava_damage * 1.2 * size, pos, null)


# ---------------------------------------------------------------- burning trees
## Where trees can be found: the weather script knows the sakura trees (it is also what fells them), nature_scatter has the oaks.
func _find_providers() -> void:
	_providers.clear()
	if weather != null and weather.has_method("_trees_in_radius"):
		_providers.append({"kind": "weather", "node": weather})
	for n in get_tree().get_nodes_in_group("nature_scatter"):
		_providers.append({"kind": "scatter", "node": n})


func _check_trees(pos: Vector3, sz: float, gen: int, rain: float) -> void:
	if _burning.size() >= max_burning_trees:
		return
	if _providers.is_empty() or Engine.get_physics_frames() % 120 == 0:
		_find_providers()
	var chance := tree_catch_chance * (1.4 if gen == 0 else 1.0) * clampf(1.0 - rain * 2.5, 0.0, 1.0)
	var r := 2.6 * sz + 1.4
	for p in _providers:
		var node: Node = p["node"]
		if not is_instance_valid(node):
			continue
		if p["kind"] == "weather":
			for e in node.call("_trees_in_radius", pos, r, false):
				var key: Vector2i = e[0]
				var i: int = e[1]
				var tid := "w%d,%d,%d" % [key.x, key.y, i]
				if _is_burning(tid) or _seed_rng.randf() > chance:
					continue
				var d = node.call("_tree_cell", key, false)
				if d == null:
					continue
				var o: Vector3 = node.call("_tree_origin", d, key, i)
				_start_burning({"tid": tid, "kind": "weather", "node": node, "key": key, "i": i, "pos": o, "h": 6.0})
		else:
			for e in node.call("trees_near", pos, r):
				var tid := "o%d,%d,%d" % [e["id"].x, e["id"].y, e["id"].z]
				if _is_burning(tid) or _seed_rng.randf() > chance:
					continue
				_start_burning({"tid": tid, "kind": "scatter", "node": node, "id": e["id"], "pos": e["pos"], "h": e["h"]})
				node.call("burn_start", e["id"])
		if _burning.size() >= max_burning_trees:
			return


func _is_burning(tid: String) -> bool:
	for b in _burning:
		if b["tid"] == tid:
			return true
	return false


func _start_burning(b: Dictionary) -> void:
	var pos: Vector3 = b["pos"]
	var h: float = b["h"]
	var node := Node3D.new()
	node.top_level = true
	add_child(node)
	node.global_position = pos
	var flame := CPUParticles3D.new()
	flame.amount = 34
	flame.lifetime = 1.2
	flame.local_coords = false
	flame.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	flame.emission_sphere_radius = 1.5
	flame.direction = Vector3.UP
	flame.spread = 22.0
	flame.initial_velocity_min = 1.5
	flame.initial_velocity_max = 4.0
	flame.gravity = Vector3(0, 1.5, 0)
	flame.scale_amount_min = 2.4
	flame.scale_amount_max = 4.8
	flame.color_ramp = _flame_ramp.gradient
	flame.mesh = _flame_mesh
	flame.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	flame.position = Vector3(0, h * 0.55, 0)
	node.add_child(flame)
	var smoke := CPUParticles3D.new()
	smoke.amount = 16
	smoke.lifetime = 5.0
	smoke.local_coords = false
	smoke.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	smoke.emission_sphere_radius = 1.4
	smoke.direction = Vector3.UP
	smoke.spread = 14.0
	smoke.initial_velocity_min = 2.0
	smoke.initial_velocity_max = 3.6
	smoke.gravity = Vector3(0.8, 1.0, 0.4)
	smoke.scale_amount_min = 4.0
	smoke.scale_amount_max = 8.0
	smoke.color_ramp = _smoke_ramp.gradient
	smoke.mesh = _smoke_mesh
	smoke.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	smoke.position = Vector3(0, h * 0.8, 0)
	node.add_child(smoke)
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.5, 0.18)
	light.omni_range = 18.0
	light.light_energy = 1.8
	light.position = Vector3(0, h * 0.5, 0)
	light.shadow_enabled = false
	node.add_child(light)
	b["fx"] = node
	b["flame"] = flame
	b["smoke"] = smoke
	b["light"] = light
	b["t"] = 0.0
	b["dur"] = tree_burn_time * _seed_rng.randf_range(0.7, 1.3)
	b["sp"] = _seed_rng.randf_range(1.0, 3.0)
	_burning.append(b)


func _update_burning(delta: float) -> void:
	var rain := _rain()
	for i in range(_burning.size() - 1, -1, -1):
		var b: Dictionary = _burning[i]
		var fx: Node3D = b["fx"]
		if not is_instance_valid(fx):
			_burning.remove_at(i)
			continue
		var t: float = float(b["t"]) + delta * (1.0 + rain * 2.0)
		b["t"] = t
		var dur: float = b["dur"]
		var grow := clampf(t / 3.0, 0.0, 1.0)
		fx.scale = Vector3.ONE * (0.4 + 0.6 * grow)
		(b["light"] as OmniLight3D).light_energy = (1.8 + 0.6 * sin(t * 11.0 + float(i))) * grow
		if burning_trees_spread:
			b["sp"] = float(b["sp"]) - delta
			if float(b["sp"]) <= 0.0 and t < dur - 2.0:
				b["sp"] = _seed_rng.randf_range(2.5, 5.0)
				if _seed_rng.randf() < 0.6 * clampf(1.0 - rain * 2.5, 0.0, 1.0):
					var a := _seed_rng.randf() * TAU
					var d := _seed_rng.randf_range(2.5, 6.0)
					var bp: Vector3 = b["pos"]
					ignite_spread(bp + Vector3(cos(a) * d, 0.0, sin(a) * d), 0.8, 1)
		if t >= dur:
			_finish_tree(b)
			(b["flame"] as CPUParticles3D).emitting = false
			(b["smoke"] as CPUParticles3D).emitting = false
			(b["light"] as OmniLight3D).visible = false
			get_tree().create_timer(6.0).timeout.connect(fx.queue_free)
			_burning.remove_at(i)


func _finish_tree(b: Dictionary) -> void:
	var node: Node = b["node"]
	if not is_instance_valid(node):
		return
	if b["kind"] == "weather":
		var a := _seed_rng.randf() * TAU
		node.call("_fell_tree", b["key"], b["i"], Vector3(cos(a), 0.0, sin(a)), false, false)
	else:
		node.call("burn_finish", b["id"])
	_burst_embers(b["pos"] + Vector3(0, 1.0, 0), 30, 8.0)
