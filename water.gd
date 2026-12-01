extends Node3D
## WATER — draws the surface of the oceans, lakes, ponds and rivers that ground_chunks.gd carves into the ground, lets the
## player and enemies wade and swim in it, and tints the screen when you are under the surface.
##
## Setup: add a Node3D to your main scene (call it "Water"), attach this script. That's it — it finds the terrain, the player and
## the weather by itself. Water only exists where ground_chunks.gd has cut a hollow below its `water_level`.

@export var terrain: Node                               # found automatically (the node that has water_level)
@export var player: Node3D                              # found automatically (group "player")
@export var weather: Node                               # found automatically (the weather script), used for wind and rain ripples

@export_group("Look")
@export var shallow_color := Color(0.10, 0.55, 0.58)
@export var deep_color := Color(0.02, 0.13, 0.27)
@export var foam_color := Color(0.92, 0.96, 1.0)
@export var clarity := 0.9                              # lower = murkier water, you see less of the bottom
@export var wave_scale := 1.0                           # ripple strength (the wind adds to it)
@export var surface_size := 20000.0                     # the water sheet is this big and follows you, so oceans reach the horizon

@export_group("Swimming")
@export var swim_enabled := true
@export var wade_depth := 0.35                          # water deeper than this (metres over the feet) slows you down
@export var swim_depth := 1.15                          # deeper than this and you float and swim
@export var swim_speed := 4.5                           # top speed while swimming (m/s). A big ocean takes many minutes to cross
@export var wade_slow := 0.35                           # share of speed lost while wading at swim_depth
@export var swim_up_action := "jump"                   # swim up / surface
@export var swim_down_action := "crouch"               # dive (press it once in deep water; press jump to surface)
@export var dive_speed := 3.2                          # how fast you sink or rise with the keys held (m/s)
@export var dive_steer := true                         # while diving, forward/back/left/right move you the way the camera points (look up to rise, down to sink)
@export var shore_search_radius := 420.0               # how far a swimming goblin looks for dry land
@export var affect_enemies := true                      # goblins wade and swim too

@export_group("Underwater")
@export var underwater_tint := Color(0.05, 0.28, 0.40, 0.55)

const WATER_SHADER := """
shader_type spatial;
render_mode cull_disabled, depth_draw_opaque, shadows_disabled, specular_schlick_ggx;

uniform sampler2D normal_a : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D normal_b : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 shallow_color : source_color = vec3(0.1, 0.55, 0.58);
uniform vec3 deep_color : source_color = vec3(0.02, 0.13, 0.27);
uniform vec3 foam_color : source_color = vec3(0.92, 0.96, 1.0);
uniform float clarity = 0.9;
uniform float wave = 1.0;
uniform float rain = 0.0;
uniform float tm = 0.0;

varying vec2 wpos;
varying float vdist;

void vertex() {
	vec4 w = MODEL_MATRIX * vec4(VERTEX, 1.0);
	wpos = w.xz;
	vdist = length((VIEW_MATRIX * w).xyz);
}

void fragment() {
	vec2 u1 = wpos / 19.0 + vec2(tm * 0.018, tm * 0.011);
	vec2 u2 = wpos / 6.5 + vec2(-tm * 0.03, tm * 0.022);
	vec2 u3 = wpos / 1.7 + vec2(tm * 0.05, -tm * 0.04);
	vec3 n1 = texture(normal_a, u1).xyz * 2.0 - 1.0;
	vec3 n2 = texture(normal_b, u2).xyz * 2.0 - 1.0;
	vec3 n3 = texture(normal_a, u3).xyz * 2.0 - 1.0;
	float far_fade = 1.0 - smoothstep(60.0, 900.0, vdist);
	float w1 = wave * (0.55 + 0.45 * far_fade);
	vec3 nrm = normalize(vec3((n1.xy * 0.8 + n2.xy * 0.6) * w1 + n3.xy * (0.25 + rain * 0.9) * far_fade * (0.4 + wave * 0.6), 1.0));
	NORMAL_MAP = nrm * 0.5 + 0.5;
	NORMAL_MAP_DEPTH = 1.0;

	// how much water is behind this pixel (for colour, see-through and the foam at the shore)
	float d = texture(depth_tex, SCREEN_UV).x;
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, d);
	vec4 vp = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	vp.xyz /= vp.w;
	float thick = max(-vp.z + VERTEX.z, 0.0);
	if (!FRONT_FACING) {
		thick = 6.0;
	}

	float depth_k = 1.0 - exp(-thick * (0.35 - clarity * 0.25));
	vec3 col = mix(shallow_color, deep_color, clamp(depth_k, 0.0, 1.0));

	float foam_n = texture(normal_b, wpos / 3.0 + vec2(tm * 0.02)).x;
	float shore = 1.0 - smoothstep(0.0, 0.55 + 0.25 * sin(tm * 0.9 + wpos.x * 0.3), thick);
	float foam = shore * smoothstep(0.35, 0.6, foam_n + shore * 0.4) * far_fade;

	ALBEDO = mix(col, foam_color, foam);
	ROUGHNESS = mix(0.05, 0.6, foam);
	SPECULAR = 0.6;
	METALLIC = 0.0;
	ALPHA = clamp(mix(0.0, 0.93, 1.0 - exp(-thick * (1.2 + (1.0 - clarity) * 3.0))) + foam * 0.7, 0.0, 1.0);
}
"""

const UNDER_SHADER := """
shader_type canvas_item;
uniform vec4 tint : source_color = vec4(0.05, 0.28, 0.4, 0.55);
uniform float depth_k = 0.0;
uniform float tm = 0.0;
void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float vig = smoothstep(0.35, 1.5, length(p));
	float wob = sin(UV.y * 24.0 + tm * 1.6) * 0.5 + sin(UV.x * 17.0 - tm * 1.1) * 0.5;
	vec3 c = tint.rgb * (1.0 - depth_k * 0.7);
	COLOR = vec4(c, clamp(tint.a + vig * 0.25 + wob * 0.03, 0.0, 0.95));
}
"""

var _mesh: MeshInstance3D
var _mat: ShaderMaterial
var _level := -3.0
var _on := false
var _t := 0.0
var _find_timer := 0.0
var _noise_a: NoiseTexture2D
var _noise_b: NoiseTexture2D
var _layer: CanvasLayer
var _under: ColorRect
var _under_mat: ShaderMaterial
var _env: Environment
var _fog_saved := false
var _fog_prev := {}
var _under_amount := 0.0
var _enemy_cache: Array = []
var _enemy_timer := 0.0

## True while the player's head is under the surface (other scripts can read this).
var player_underwater := false
## True while the player is floating / swimming.
var player_swimming := false
## True while the player is diving (under the surface on purpose).
var player_diving := false
var _dive := false
var _shore_queue: Array = []
var _shore_time := {}
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	process_physics_priority = 100                      # runs after the player and enemies have moved, so the swimming push is applied on top
	_find_things()
	_make_surface()
	_make_overlay()


func _find_things() -> void:
	if player == null:
		player = get_tree().get_first_node_in_group("player") as Node3D
	var root := get_tree().current_scene
	if root == null:
		return
	if terrain == null:
		for n in root.find_children("*", "Node3D", true, false):
			if n.has_method("height_at") and n.get("water_level") != null:
				terrain = n
				break
	if weather == null:
		for n in root.find_children("*", "Node3D", true, false):
			if n.get("wind_speed") != null and n.get("rain_level") != null:
				weather = n
				break
	if _env == null:
		for n in root.find_children("*", "WorldEnvironment", true, false):
			_env = (n as WorldEnvironment).environment
			break


func _make_noise_tex(seed_v: int, freq: float, strength: float) -> NoiseTexture2D:
	var fn := FastNoiseLite.new()
	fn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	fn.seed = seed_v
	fn.frequency = freq
	fn.fractal_octaves = 3
	var t := NoiseTexture2D.new()
	t.noise = fn
	t.width = 512
	t.height = 512
	t.seamless = true
	t.as_normal_map = true
	t.bump_strength = strength
	return t


func _make_surface() -> void:
	_noise_a = _make_noise_tex(11, 0.012, 5.0)
	_noise_b = _make_noise_tex(23, 0.02, 4.0)
	var sh := Shader.new()
	sh.code = WATER_SHADER
	_mat = ShaderMaterial.new()
	_mat.shader = sh
	_mat.set_shader_parameter("normal_a", _noise_a)
	_mat.set_shader_parameter("normal_b", _noise_b)
	_apply_colours()
	var pm := PlaneMesh.new()
	pm.size = Vector2(surface_size, surface_size)
	pm.subdivide_width = 0
	pm.subdivide_depth = 0
	_mesh = MeshInstance3D.new()
	_mesh.mesh = pm
	_mesh.material_override = _mat
	_mesh.top_level = true
	_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mesh.extra_cull_margin = 16384.0
	add_child(_mesh)
	_mesh.visible = false


func _apply_colours() -> void:
	if _mat == null:
		return
	_mat.set_shader_parameter("shallow_color", shallow_color)
	_mat.set_shader_parameter("deep_color", deep_color)
	_mat.set_shader_parameter("foam_color", foam_color)
	_mat.set_shader_parameter("clarity", clarity)


func _make_overlay() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 5
	add_child(_layer)
	_under = ColorRect.new()
	_under.set_anchors_preset(Control.PRESET_FULL_RECT)
	_under.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sh := Shader.new()
	sh.code = UNDER_SHADER
	_under_mat = ShaderMaterial.new()
	_under_mat.shader = sh
	_under.material = _under_mat
	_under.visible = false
	_layer.add_child(_under)


func _process(delta: float) -> void:
	_t += delta
	_find_timer -= delta
	if _find_timer <= 0.0:
		_find_timer = 1.0
		if terrain == null or player == null or weather == null or _env == null:
			_find_things()
	if terrain == null:
		return
	_on = terrain.get("water_enabled") == true
	_mesh.visible = _on
	if not _on:
		_under.visible = false
		return
	_level = float(terrain.get("water_level"))

	var cam := get_viewport().get_camera_3d()
	var cp := cam.global_position if cam else (player.global_position if player else Vector3.ZERO)
	# the sheet follows the camera in whole steps, so the ripples (which are tied to the world) never slide
	var snap := 64.0
	_mesh.global_position = Vector3(snappedf(cp.x, snap), _level, snappedf(cp.z, snap))

	var wind := 0.0
	var rain := 0.0
	if weather != null and is_instance_valid(weather):
		wind = float(weather.get("wind_speed"))
		rain = float(weather.get("rain_level"))
	_mat.set_shader_parameter("tm", _t)
	_mat.set_shader_parameter("wave", wave_scale * (0.8 + clampf(wind / 14.0, 0.0, 1.5)))
	_mat.set_shader_parameter("rain", clampf(rain, 0.0, 1.0))

	# under the surface: a blue-green tint, and denser fog
	var under := false
	if cam != null:
		under = cp.y < _level - 0.02 and float(terrain.call("height_at", cp.x, cp.z)) < cp.y
	player_underwater = under
	_under_amount = move_toward(_under_amount, 1.0 if under else 0.0, delta * 6.0)
	_under.visible = _under_amount > 0.01
	if _under.visible:
		var tc := underwater_tint
		tc.a *= _under_amount
		_under_mat.set_shader_parameter("tint", tc)
		_under_mat.set_shader_parameter("tm", _t)
		_under_mat.set_shader_parameter("depth_k", clampf((_level - cp.y) / 25.0, 0.0, 1.0))


func _physics_process(delta: float) -> void:
	if not swim_enabled or terrain == null or not _on:
		return
	if player != null and player is CharacterBody3D:
		player_swimming = _swim(player as CharacterBody3D, delta, true)
		if player.get("in_water") != null:
			player.set("in_water", player_swimming)
		if not player_swimming:
			_dive = false
		player_diving = _dive and player_swimming
	if affect_enemies:
		_enemy_timer -= delta
		if _enemy_timer <= 0.0:
			_enemy_timer = 1.0
			_enemy_cache = get_tree().get_nodes_in_group("enemy")
		var searched := 0
		for e in _enemy_cache:
			if not is_instance_valid(e) or not (e is CharacterBody3D) or e.get("is_dead") == true:
				continue
			if e.get("swimming") != null and e.get("water_terrain") == null:
				e.set("water_terrain", terrain)             # lets walking goblins stop at the edge of deep water
			var sw := _swim(e as CharacterBody3D, delta, false)
			if e.get("swimming") != null:
				e.set("swimming", sw)
				if sw:
					# a swimming goblin looks for the nearest shore (one search per physics frame at most, redone every 2 seconds)
					var id: int = e.get_instance_id()
					var now: int = Time.get_ticks_msec()
					if searched < 1 and (not e.get("swim_shore_valid") or now - int(_shore_time.get(id, -99999)) > 2000):
						searched += 1
						_shore_time[id] = now
						var sp := _find_shore((e as Node3D).global_position)
						e.set("swim_shore", sp)
						e.set("swim_shore_valid", true)
				else:
					e.set("swim_shore_valid", false)


## The nearest dry (or wadeable) ground to a point: it looks outwards in rings in 24 directions and takes the first land it finds.
## If there is none in range (the middle of an ocean) it heads out through the nearest edge of the ocean instead.
func _find_shore(p: Vector3) -> Vector3:
	var wl := _level
	var off := _rng.randf() * TAU
	var step := 6.0
	var r := step
	while r <= shore_search_radius:
		var best := Vector3.ZERO
		var best_score := 1e9
		var found := false
		for i in 24:
			var a := off + TAU * float(i) / 24.0
			var x := p.x + cos(a) * r
			var z := p.z + sin(a) * r
			var h: float = terrain.call("height_at", x, z)
			if h > wl - 0.5:
				# prefer the landing spot with the shallowest slope into it, then the one the goblin is already facing
				var score := absf(h - wl)
				if score < best_score:
					best_score = score
					best = Vector3(x, h, z)
					found = true
		if found:
			# aim a little past the waterline so it swims right up to where its feet touch
			var dir := (best - p)
			dir.y = 0.0
			return best + dir.normalized() * 2.0
		r += step * (1.0 + r / 120.0)                    # rings get wider apart further out
	var oc: Array = terrain.get("ocean_centres")
	if oc != null and oc.size() > 0:
		var nearest := Vector3.ZERO
		var nd := 1e12
		for c in oc:
			var cv: Vector3 = c
			var d := Vector2(p.x - cv.x, p.z - cv.y).length()
			if d < nd:
				nd = d
				nearest = cv
		var out := Vector2(p.x - nearest.x, p.z - nearest.y)
		out = out.normalized() if out.length() > 0.01 else Vector2(1, 0)
		return Vector3(nearest.x + out.x * nearest.z * 1.15, wl, nearest.y + out.y * nearest.z * 1.15)
	return Vector3(0.0, wl, 0.0)


## The soles of a body's feet and its height, worked out from its collision shape: [feet_y, height].
func _body_dims(b: CharacterBody3D) -> Vector2:
	for c in b.get_children():
		if c is CollisionShape3D and (c as CollisionShape3D).shape != null:
			var cs := c as CollisionShape3D
			var half := 0.9
			var sh := cs.shape
			if sh is CapsuleShape3D:
				half = (sh as CapsuleShape3D).height * 0.5
			elif sh is SphereShape3D:
				half = (sh as SphereShape3D).radius
			elif sh is BoxShape3D:
				half = (sh as BoxShape3D).size.y * 0.5
			return Vector2(cs.global_position.y - half, half * 2.0)
	return Vector2(b.global_position.y, 1.8)


## Wading slows you, deep water makes you float and swim. Returns true while floating.
func _swim(b: CharacterBody3D, delta: float, is_player: bool) -> bool:
	var p := b.global_position
	var ground: float = terrain.call("height_at", p.x, p.z)
	if ground >= _level - 0.02:
		return false
	var dims := _body_dims(b)
	var feet := dims.x
	var hgt := dims.y
	var over := _level - feet                           # how much water is over the feet
	var sdepth := minf(swim_depth, hgt * 0.5)           # you swim once the water is about waist deep (smaller bodies, like goblins, sooner)
	var wdepth := minf(wade_depth, sdepth * 0.5)
	if over < wdepth:
		return false
	var v := b.velocity
	var flat := Vector2(v.x, v.z)
	if over < sdepth:
		# wading: heavier and heavier going in
		var k := clampf((over - wdepth) / maxf(sdepth - wdepth, 0.01), 0.0, 1.0)
		var cap := lerpf(1.0, 1.0 - wade_slow, k)
		flat *= lerpf(1.0, cap, 1.0 - exp(-delta * 8.0))
		b.velocity = Vector3(flat.x, v.y, flat.y)
		return false

	var top_speed := swim_speed
	if is_player and InputMap.has_action("sprint") and Input.is_action_pressed("sprint"):
		top_speed *= 1.5                                    # hold sprint to swim faster
	if not is_player and b.get("swim_speed") != null:
		top_speed = float(b.get("swim_speed"))
	# --- the player: dive and surface ---
	if is_player:
		var down_pressed := InputMap.has_action(swim_down_action) and Input.is_action_just_pressed(swim_down_action)
		var up_pressed := InputMap.has_action(swim_up_action) and Input.is_action_just_pressed(swim_up_action)
		var cam := get_viewport().get_camera_3d()
		var head_y := cam.global_position.y if cam else feet + hgt
		if down_pressed:
			_dive = true
		elif up_pressed:
			_dive = false
		if _dive:
			var hold_down := InputMap.has_action(swim_down_action) and Input.is_action_pressed(swim_down_action)
			var hold_up := InputMap.has_action(swim_up_action) and Input.is_action_pressed(swim_up_action)
			var target := Vector3.ZERO
			if dive_steer and cam != null and InputMap.has_action("move_forward"):
				var iv := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
				var cb := cam.global_transform.basis
				target = (cb.x * iv.x + cb.z * iv.y) * top_speed * 0.9
			elif InputMap.has_action("move_forward"):
				var iv2 := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
				target = Vector3(iv2.x, 0.0, iv2.y).rotated(Vector3.UP, b.global_rotation.y) * top_speed * 0.9
			if hold_down:
				target.y -= dive_speed
			if hold_up:
				target.y += dive_speed
			# touching the surface from below ends the dive (you float again)
			if head_y > _level - 0.05 and target.y >= -0.1 and (hold_up or target.y > 0.2):
				_dive = false
			b.velocity = v.lerp(target, 1.0 - exp(-delta * 4.0))
			return true

	# --- floating at the surface (and the goblins' swim) ---
	var sp := flat.length()
	if is_player:
		# the player's own walking code is switched off in deep water, so the swimming is steered from the movement keys here
		if InputMap.has_action("move_forward"):
			var iv3 := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
			var wish := (b.global_transform.basis * Vector3(iv3.x, 0.0, iv3.y)) * top_speed
			flat = flat.lerp(Vector2(wish.x, wish.z), 1.0 - exp(-delta * 3.5))
		else:
			flat *= 1.0 - minf(delta * 0.6, 0.5)
	elif sp > top_speed:
		flat = flat / sp * lerpf(sp, top_speed, 1.0 - exp(-delta * 6.0))
	var rest_feet := _level - hgt * 0.7                 # feet hang this far under the surface when floating (head and shoulders stay out)
	var want_vy := clampf((rest_feet - feet) * 2.5, -3.0, 3.0)
	if is_player:
		if InputMap.has_action(swim_up_action) and Input.is_action_pressed(swim_up_action):
			want_vy = dive_speed * 0.8
	# strong enough to hold the body up against gravity, so the head and shoulders really do stay out of the water
	var vy := move_toward(v.y, want_vy, 30.0 * delta)
	b.velocity = Vector3(flat.x, vy, flat.y)
	return true
